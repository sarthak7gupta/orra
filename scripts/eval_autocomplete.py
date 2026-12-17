#!/usr/bin/env python3
"""
Local autocomplete eval & hill-climbing harness for Orra (Qwen3.5-2B-Base via llama-server).
Compares prompt framing, trailing-space BPE handling, GBNF ASCII grammar, and post-processing.
"""
import json, os, re, subprocess, sys, time, urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CASES_PATH = os.path.join(ROOT, "scripts", "autocomplete_eval_cases.json")
SERVER_BIN = os.path.expanduser("~/Library/Application Support/Orra/Models/.engines/llama-server")
MODEL_PATH = os.path.expanduser("~/Library/Application Support/Orra/Models/Qwen3.5-2B-Base.i1-Q4_K_M/Qwen3.5-2B-Base.i1-Q4_K_M.gguf")


def split_partial_word(prefix: str):
    m = re.search(r"(?:^|[\s(\[{\"'/:-])([A-Za-z']{1,24})$", prefix)
    if not m:
        return None
    word = m.group(1)
    return prefix[:-len(word)], word


def build_request(strategy: str, case: dict):
    prefix = case["prefix"]
    app = case.get("app", "Notes")
    style = case.get("style", "clean")
    split = split_partial_word(prefix)

    # Strategy 0: current Orra production (keeps trailing space! causes BPE digit bug)
    if strategy == "v0_current":
        if split:
            ctx, partial = split
            base_prompt = ctx if ctx else " "
            grammar = f'root ::= "{partial}" [^\\n\\r<]*'
        else:
            base_prompt = prefix
            grammar = 'root ::= [^\\n\\r<]*'
        return {
            "prompt": base_prompt,
            "grammar": grammar,
            "n_predict": 24,
            "temperature": 0.0,
            "cache_prompt": True,
            "stop": ["\n", "<think>", "<|endoftext|>", "<|im_end|>"]
        }, (split[1] if split else None), False

    # Strategy 1: strip trailing space before BPE tokenization + ASCII-only GBNF grammar
    if strategy == "v1_strip_space_ascii_gbnf":
        if split:
            ctx, partial = split
            had_space = ctx.endswith(" ")
            base_prompt = ctx.rstrip(" ") if had_space else ctx
            g_prefix = (" " if had_space else "") + partial
            if not base_prompt:
                base_prompt = "Message: "
                base_prompt = base_prompt.rstrip(" ")
                g_prefix = " " + partial
            grammar = f'root ::= "{g_prefix}" [\\x20-\\x7E]*'
            strip_prefix = g_prefix
        else:
            had_space = prefix.endswith(" ")
            base_prompt = prefix.rstrip(" ") if had_space else prefix
            grammar = 'root ::= " " [A-Za-z][\\x20-\\x7E]*' if had_space else 'root ::= [\\x20-\\x7E]*'
            strip_prefix = " " if had_space else None
        return {
            "prompt": base_prompt,
            "grammar": grammar,
            "n_predict": 14,
            "temperature": 0.0,
            "repeat_penalty": 1.12,
            "cache_prompt": True,
            "stop": ["\n", "<think>", "<|endoftext|>", "<|im_end|>"]
        }, strip_prefix, True

    # Strategy 2: App-aware natural messaging header + trailing-space BPE fix + ASCII GBNF + sentence trim
    if strategy == "v2_framed_bpe_healed":
        header_map = {
            "email": "Subject: Quick update\n\nHi there,\n\n",
            "chat": "Direct message in Slack:\n",
            "notes": "Personal work note:\n",
            "clean": "Message:\n"
        }
        header = header_map.get(style, "Message:\n")
        full = header + prefix
        if split:
            ctx, partial = split
            full_ctx = header + ctx
            had_space = full_ctx.endswith(" ")
            base_prompt = full_ctx.rstrip(" ") if had_space else full_ctx
            g_prefix = (" " if had_space else "") + partial
            grammar = f'root ::= "{g_prefix}" [\\x20-\\x7E]*'
            strip_prefix = g_prefix
        else:
            had_space = full.endswith(" ")
            base_prompt = full.rstrip(" ") if had_space else full
            grammar = 'root ::= " " [A-Za-z][\\x20-\\x7E]*' if had_space else 'root ::= [\\x20-\\x7E]*'
            strip_prefix = " " if had_space else None
        return {
            "prompt": base_prompt,
            "grammar": grammar,
            "n_predict": 12,
            "temperature": 0.0,
            "repeat_penalty": 1.12,
            "cache_prompt": True,
            "stop": ["\n", "<think>", "<|endoftext|>", "<|im_end|>"]
        }, strip_prefix, True

    # Strategy 3: Minimal universal conversational header + BPE fix + ASCII GBNF + first-sentence trim
    if strategy == "v3_universal_chat_frame":
        header = "From: Alex\nMessage: "
        if split:
            ctx, partial = split
            full_ctx = header + ctx
            had_space = full_ctx.endswith(" ")
            base_prompt = full_ctx.rstrip(" ") if had_space else full_ctx
            g_prefix = (" " if had_space else "") + partial
            grammar = f'root ::= "{g_prefix}" [\\x20-\\x7E]*'
            strip_prefix = g_prefix
        else:
            full = header + prefix
            had_space = full.endswith(" ")
            base_prompt = full.rstrip(" ") if had_space else full
            grammar = 'root ::= " " [A-Za-z][\\x20-\\x7E]*' if had_space else 'root ::= [\\x20-\\x7E]*'
            strip_prefix = " " if had_space else None
        return {
            "prompt": base_prompt,
            "grammar": grammar,
            "n_predict": 12,
            "temperature": 0.0,
            "repeat_penalty": 1.12,
            "cache_prompt": True,
            "stop": ["\n", "<think>", "<|endoftext|>", "<|im_end|>"]
        }, strip_prefix, True

    # Strategy 4: KV-cached 2-line natural workplace/casual context + BPE-healed clean ASCII GBNF
    if strategy == "v4_cached_work_context":
        header = (
            "Message:\n"
            "Hey, just checking in on the update. Let me know what you think.\n\n"
            "Message:\n"
        )
        if split:
            ctx, partial = split
            full_ctx = header + ctx
            had_space = full_ctx.endswith(" ")
            base_prompt = full_ctx.rstrip(" ") if had_space else full_ctx
            g_prefix = (" " if had_space else "") + partial
            grammar = f'root ::= "{g_prefix}" [A-Za-z0-9 ,.!?\'-]*'
            strip_prefix = g_prefix
        else:
            full = header + prefix
            had_space = full.endswith(" ")
            base_prompt = full.rstrip(" ") if had_space else full
            grammar = 'root ::= " " [A-Za-z][A-Za-z0-9 ,.!?\'-]*' if had_space else 'root ::= [A-Za-z0-9 ,.!?\'-]*'
            strip_prefix = " " if had_space else None
        return {
            "prompt": base_prompt,
            "grammar": grammar,
            "n_predict": 10,
            "temperature": 0.0,
            "repeat_penalty": 1.1,
            "cache_prompt": True,
            "stop": ["\n", "<think>", "<|endoftext|>", "<|im_end|>"]
        }, strip_prefix, True

    # Strategy 5: KV-cached app-aware context + BPE-healed clean ASCII GBNF (no years/quotes, snappy 10 tokens)
    if strategy == "v5_cached_app_aware":
        app_line = {
            "email": "Email reply:\nHi, thanks for the quick note. I will follow up shortly.\n\nEmail:\n",
            "chat": "Slack message:\nHey, sounds good! I'll take a look and get back to you.\n\nSlack message:\n",
            "notes": "Work notes:\n- Review the latest draft and share feedback.\n\nNote:\n",
            "clean": "Message:\nHey, just checking in on the update. Let me know what you think.\n\nMessage:\n"
        }.get(style, "Message:\n")
        if split:
            ctx, partial = split
            full_ctx = app_line + ctx
            had_space = full_ctx.endswith(" ")
            base_prompt = full_ctx.rstrip(" ") if had_space else full_ctx
            g_prefix = (" " if had_space else "") + partial
            grammar = f'root ::= "{g_prefix}" [A-Za-z ,.!?\'-]*'
            strip_prefix = g_prefix
        else:
            full = app_line + prefix
            had_space = full.endswith(" ")
            base_prompt = full.rstrip(" ") if had_space else full
            grammar = 'root ::= " " [A-Za-z][A-Za-z ,.!?\'-]*' if had_space else 'root ::= [A-Za-z ,.!?\'-]*'
            strip_prefix = " " if had_space else None
        return {
            "prompt": base_prompt,
            "grammar": grammar,
            "n_predict": 10,
            "temperature": 0.0,
            "repeat_penalty": 1.1,
            "cache_prompt": True,
            "stop": ["\n", "<think>", "<|endoftext|>", "<|im_end|>"]
        }, strip_prefix, True

    raise ValueError(strategy)


def postprocess(raw: str, strip_prefix, trim_sentence: bool):
    text = raw.split("\n")[0]
    if strip_prefix and text.lower().startswith(strip_prefix.lower()):
        text = text[len(strip_prefix):]
    if trim_sentence:
        # Stop cleanly at first sentence end (. ? !) if followed by space/more text
        m = re.search(r"^(.+?[.?!])(?:\s+|$)", text)
        if m and len(m.group(1).strip()) >= 2:
            text = m.group(1)
        # Drop trailing unbalanced quote or colon + quote hallucination
        if '"' in text and text.count('"') % 2 == 1:
            text = text.split('"')[0].rstrip(" :")
    # Cap to 8 words for crisp inline suggestion
    leading = " " if text.startswith(" ") else ""
    words = text.strip().split()
    if len(words) > 8:
        text = leading + " ".join(words[:8])
    return text.rstrip()


def score_case(case: dict, out: str):
    score = 100
    notes = []
    if not out or not out.strip():
        return 0, ["empty"]

    # 1. CJK / non-ASCII drift
    if any(ord(c) >= 0x2E80 for c in out):
        score -= 40
        notes.append("cjk_drift")

    # 2. Bad signals (BPE digits, benchmark/forum hallucinations)
    low = out.lower()
    for bad in case.get("bad_signals", []):
        if bad.lower() in low:
            score -= 45
            notes.append(f"bad:{bad}")
            break

    # 3. Generic gibberish / quotes / repetitive
    if out.count('"') % 2 == 1 or "http" in low or "0000" in low:
        score -= 25
        notes.append("artifact")

    # 4. Mid-word check
    if "partial_word" in case:
        pw = case["partial_word"]
        first_chunk = out.split()[0] if out.split() else ""
        completed = (pw + first_chunk).rstrip(".,!?;:")
        expected = case.get("expected_word_prefixes", [])
        if any(completed.lower().startswith(e.lower()) for e in expected):
            pass
        else:
            score -= 40
            notes.append(f"midword_miss:{completed}")

    # 5. Good naturalness signals
    good = case.get("good_signals", [])
    if good:
        if not any(g.lower() in low for g in good):
            score -= 25
            notes.append("unnatural")

    return max(0, score), notes


def run():
    with open(CASES_PATH) as f:
        cases = json.load(f)

    port = 54329
    proc = subprocess.Popen(
        [SERVER_BIN, "-m", MODEL_PATH, "--host", "127.0.0.1", "--port", str(port), "--no-webui", "-c", "2048", "-ngl", "99", "-np", "1"],
        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL
    )
    try:
        for _ in range(100):
            try:
                with urllib.request.urlopen(f"http://127.0.0.1:{port}/health", timeout=1) as r:
                    if r.status == 200:
                        break
            except Exception:
                time.sleep(0.1)

        strategies = ["v3_universal_chat_frame", "v4_cached_work_context", "v5_cached_app_aware"]
        summary = []
        for strat in strategies:
            total = 0
            latencies = []
            failures = []
            for case in cases:
                body, strip_prefix, trim_sent = build_request(strat, case)
                t0 = time.time()
                req = urllib.request.Request(
                    f"http://127.0.0.1:{port}/completion",
                    data=json.dumps(body).encode(),
                    headers={"Content-Type": "application/json"}
                )
                with urllib.request.urlopen(req, timeout=15) as r:
                    res = json.loads(r.read())
                dt = (time.time() - t0) * 1000
                latencies.append(dt)
                out = postprocess(res["content"], strip_prefix, trim_sent)
                sc, notes = score_case(case, out)
                total += sc
                if sc < 100:
                    failures.append((case["id"], case["prefix"], out, sc, notes))
            avg_score = total / len(cases)
            avg_ms = sum(latencies) / len(latencies)
            summary.append((strat, avg_score, avg_ms, failures))
            print(f"\n=== {strat}: {avg_score:.1f}/100 (avg {avg_ms:.0f} ms) ===")
            for cid, pfx, out, sc, notes in failures[:8]:
                print(f"  [{sc:3d}] {cid}: {pfx!r} -> {out!r}  ({', '.join(notes)})")
    finally:
        proc.terminate()
        proc.wait()


if __name__ == "__main__":
    run()
