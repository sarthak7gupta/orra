// Standalone CLI helper for Telegram's TinyASR (GPL-3.0-or-later).
// Built and distributed as a separate helper binary, never linked into Orra.

use std::env;
use std::ffi::{CString, c_char, c_int, c_uint, c_void};
use std::fs;
use std::process;

#[link(name = "z")]
unsafe extern "C" {
    fn gzopen(path: *const c_char, mode: *const c_char) -> *mut c_void;
    fn gzread(file: *mut c_void, buf: *mut c_void, len: c_uint) -> c_int;
    fn gzclose(file: *mut c_void) -> c_int;
}

/// Reads either a plain file or a gzip-compressed file transparently via macOS libz.
fn read_maybe_gz(path: &str) -> Result<Vec<u8>, String> {
    let c_path = CString::new(path).map_err(|_| format!("invalid path: {path}"))?;
    let c_mode = CString::new("rb").unwrap();
    let gz = unsafe { gzopen(c_path.as_ptr(), c_mode.as_ptr()) };
    if gz.is_null() {
        return Err(format!("cannot open {path}"));
    }
    let mut out = Vec::new();
    let mut buf = [0u8; 65536];
    loop {
        let n = unsafe { gzread(gz, buf.as_mut_ptr() as *mut c_void, buf.len() as c_uint) };
        if n < 0 {
            unsafe { gzclose(gz) };
            return Err(format!("error reading {path}"));
        }
        if n == 0 {
            break;
        }
        out.extend_from_slice(&buf[..n as usize]);
    }
    unsafe { gzclose(gz) };
    Ok(out)
}

fn read_wav_f32(path: &str) -> Result<Vec<f32>, String> {
    let data = fs::read(path).map_err(|e| format!("cannot read wav {path}: {e}"))?;
    if data.len() < 12 || &data[0..4] != b"RIFF" || &data[8..12] != b"WAVE" {
        return Err("not a valid WAV file".into());
    }
    let mut i = 12;
    while i + 8 <= data.len() {
        let id = &data[i..i + 4];
        let size = u32::from_le_bytes(data[i + 4..i + 8].try_into().unwrap()) as usize;
        if id == b"data" {
            let start = i + 8;
            let end = (start + size).min(data.len());
            return Ok(data[start..end]
                .chunks_exact(2)
                .map(|c| i16::from_le_bytes([c[0], c[1]]) as f32 / 32768.0)
                .collect());
        }
        i += 8 + size + (size & 1);
    }
    Err("no data chunk in WAV file".into())
}

fn json_escape(s: &str) -> String {
    let mut out = String::with_capacity(s.len() + 2);
    out.push('"');
    for ch in s.chars() {
        match ch {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c if (c as u32) < 0x20 => {
                out.push_str(&format!("\\u{:04x}", c as u32));
            }
            c => out.push(c),
        }
    }
    out.push('"');
    out
}

fn run() -> Result<(), String> {
    let mut model_path = None;
    let mut vad_path = None;
    let mut lang = String::from("en");
    let mut threads: usize = 4;
    let mut context_file = None;
    let mut wav_path = None;

    for arg in env::args().skip(1) {
        if let Some(v) = arg.strip_prefix("--model=") {
            model_path = Some(v.to_string());
        } else if let Some(v) = arg.strip_prefix("--vad=") {
            vad_path = Some(v.to_string());
        } else if let Some(v) = arg.strip_prefix("--lang=") {
            if !v.trim().is_empty() {
                lang = v.trim().to_string();
            }
        } else if let Some(v) = arg.strip_prefix("--threads=") {
            threads = v.parse::<usize>().unwrap_or(4).max(1);
        } else if let Some(v) = arg.strip_prefix("--context-file=") {
            context_file = Some(v.to_string());
        } else if !arg.starts_with("--") {
            wav_path = Some(arg);
        }
    }

    let model_path = model_path.ok_or("missing --model=<path>")?;
    let vad_path = vad_path.ok_or("missing --vad=<path>")?;
    let wav_path = wav_path.ok_or("missing <wav-path>")?;

    let asr_bytes = read_maybe_gz(&model_path)?;
    let vad_bytes = read_maybe_gz(&vad_path)?;
    let samples = read_wav_f32(&wav_path)?;

    let mut models = tinyasr::Models::load(tinyasr::Files {
        asr: &asr_bytes,
        vad: &vad_bytes,
    })
    .map_err(|e| format!("failed to load tinyasr model: {e}"))?;
    models.set_threads(threads);

    // Fall back to the model's first language if the requested code is unsupported.
    let chosen_lang = match tinyasr::Transcription::new(&models, &lang, tinyasr::DEFAULT_BEAM) {
        Ok(tr) => tr,
        Err(_) => {
            let fallback = models
                .langs()
                .first()
                .copied()
                .ok_or("model contains no languages")?;
            tinyasr::Transcription::new(&models, fallback, tinyasr::DEFAULT_BEAM)
                .map_err(|e| format!("failed to start transcription: {e}"))?
        }
    };
    let mut tr = chosen_lang;

    if let Some(ctx_path) = context_file {
        if let Ok(ctx) = fs::read_to_string(&ctx_path) {
            let trimmed = ctx.trim();
            if !trimmed.is_empty() {
                tr.set_context(&[(trimmed, 1.5)], 0.0);
            }
        }
    }

    tr.push(&samples);
    tr.finish();

    let mut text = String::new();
    for piece in tr {
        for w in piece {
            if !text.is_empty() && !w.join {
                text.push(' ');
            }
            text.push_str(&w.text);
        }
    }

    println!("{{\"text\":{}}}", json_escape(text.trim()));
    Ok(())
}

fn main() {
    if let Err(e) = run() {
        eprintln!("tinyasr-cli: {e}");
        process::exit(1);
    }
}
