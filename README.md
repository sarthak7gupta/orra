# Orra

[Visit the Orra website](https://orra.sarthak7gupta.com/)

> **The ultra-fast, private, zero-subscription Mac voice dictation, Tab autocomplete, and local learning auto-correct layer.**

Orra is a native Swift 6 / SwiftUI macOS menu-bar utility (no Electron or WebView, no telemetry, MIT-licensed). It unifies **local-first dictation**, **multi-provider BYOK AI cleanup**, **warm local Tab autocomplete**, and **100% local learning auto-correct** in one Mac app.

---

## Features

### Voice & Dictation

Orra opens Settings on launch. New installations use Apple Speech on device with local cleanup. Home shows **Ready** once permissions, the keyboard listener and all enabled models pass their checks. Local checks use synthetic silence or a short sample prompt. For external providers, choose **Test Models** to send those samples. Your provider may charge for these checks.

- **Hold-to-Talk & Hands-Free (`CGEventTap`):** Zero-polling global hotkey (`Fn / Globe`, `Right Option`, or `Right Command`). Hold to talk, press **`Ctrl + Fn`** (either order) for hands-free mode, tap `Fn` to stop, or `Esc` to cancel. Chord-safe (`Fn+Delete` never triggers recording) and sleep/screen-lock safe.
- **Insertion Modes:** Choose **All at once** (polished on release) or **Sentence by sentence** (live VAD `SilenceChunker` streaming as you pause between sentences).
- **Non-Activating Floating Pill (`NSPanel`):** Live waveform, the writing style in use, and the stop and cancel keys, floating over full-screen apps and Spaces without stealing focus.
- **Local-First Speech-to-Text (Stage 1):**
  - **Apple Speech (Strictly On-Device):** Zero-download offline recognition via `Speech.framework` (never silently falls back to Apple cloud servers).
  - **Parakeet TDT v3 (Offline):** Multilingual 0.6B INT8 model (25 languages) via `sherpa-onnx-offline`.
  - **TinyASR (Fast Offline):** Ultra-light 35 MB INT4 model (~96× realtime on Apple Silicon, ~177 MB peak RAM) with Silero VAD and built-in hotword/context biasing, via a separate standalone `tinyasr-cli` helper (GPL-3.0-or-later).
  - **Local Whisper (Offline):** One-click GGML model manager (Tiny / Base / Small / Large v3 Turbo Q5) with atomic installation, SHA-256 verification, and `whisper-cli` integration.
  - **Cloud BYOK STT:** Groq Whisper, OpenAI, Google Gemini Audio, or custom OpenAI-compatible endpoints.
- **Multi-Provider BYOK AI Cleanup & Command Mode (Stage 2):**
  - **Off** (instant deterministic local cleanup), **Orra Local Models**, **Ollama / LM Studio** (local), **Groq**, **OpenAI (GPT)**, **Anthropic (Claude)**, **Google (Gemini)**, **xAI (Grok)**, or custom OpenAI-compatible endpoints. **Same as Autocomplete** shares one loaded model between cleanup and Tab suggestions.
  - **Spoken-Number Normalization, Backtrack, Smart Lists, Voice Commands** (`new line`, `new paragraph`, trailing `press enter`), **Styles** (`Clean`, `Email`, `Chat`, `AI Prompt`, `Notes`, `Custom`, `Raw`), **Dictionary**, **Snippets**, and **Command Mode** (highlight text and say `"make it concise"`, or say `"Hey Orra, ..."`).
- **App-Aware Styles & Opt-In Screen Context:** Auto-switches tone by frontmost app (Slack → Chat, Mail → Email, Claude/ChatGPT/Cursor/Terminal → AI Prompt, browsers → Clean, Notes → Notes). Change any preset or add apps from Finder. Opt-in bounded screen context for accurate name/term spelling.

### Context-Aware Tab Autocomplete (Opt-In)
- **Inline ghost text** appears at the caret with a small key hint. Orra floats the suggestion below the line if there is text to its right or too little room. Press Tab to accept one word, keep typing to consume matching text, or press Esc to dismiss it.
- **Predict while typing** is on by default for managed Qwen 3.5 2B Base. Orra starts work locally as you type and checks the draft, field, selection and cursor again before displaying the remaining words. Turn it off in Autocomplete to wait for a pause.
- **Local context** includes up to 14,000 characters before and 200 after the cursor, subject to a 4,096-token model window. With Screen Context enabled, Qwen Tab suggestions also use up to 900 characters of static text visible above the editor in the same window. This uses macOS Accessibility, takes no screenshots, and sends no conversation text to hosted autocomplete providers. The signed, authenticated loopback worker warms up during the model check and exits after ten idle minutes. The Mac spelling checker can repair an invalid suggested word ending without changing any text already typed.
- **Visual Context** is off by default. Under **Autocomplete → Visual Context**, enable the toggle and grant Screen Recording permission to let Apple Vision read text above the editor. During eligible typing Orra captures only the window you’re typing in, never other windows or the rest of the screen, reads it with on-device text recognition in about 70 ms, and reuses the result for three seconds. A suggestion never waits more than 150 ms for it; a late result serves the next keystroke. Up to 4,000 recognized characters go to local Qwen. Images are never saved or sent to a provider. Exclude apps containing sensitive text. If capture is unavailable, Orra uses Accessibility context when Screen Context is on, or just your draft and window metadata otherwise.
- **Other providers** wait for the configured pause. Their prompt includes up to 500 characters before and 200 after the cursor, app and window context, and the chosen style. Only select a hosted provider if you want it to receive that data.
- **Benchmarks (MacBook Air M5, 16 GB, on battery, managed Qwen 3.5 2B Base):**

  | Measure | Result |
  |---|---|
  | Live typing, keystroke to visible ghost text (60 scenarios) | 93 ms median, 274 ms p90 (previous build: 540 ms median) |
  | Warm model + filtering, 82 drafts × 5 passes | 161 ms median, 227 ms p90, 336 ms p99; 89% shown; identical output in all 5 passes |
  | Keystroke-by-keystroke replay (264 requests) | 166 ms median, 282 ms p99; 95% shown |
  | Context before the cursor: 500 / 2,000 / 6,000 / 14,000 characters | 203 / 406 / 440 / 503 ms median |
  | First request after the worker starts | 0.6–1.2 s typical |
  | Peak worker memory | 1.9 GB resident |

  Replay times exclude typing and UI. Predict While Typing hides part of that time in live use, which is why the live median is lower. Times vary with the Mac, editor and typing speed.
- **Evaluation** runs locally with `python3 scripts/eval_autocomplete.py` after packaging and installing Qwen. It prints the actual Swift provider results for synthetic drafts, checks targeted word starts and suppressions, and reports warm inference and postprocessing time. Live display timing also depends on typing, the editor and Accessibility.
- **Conflict & Privacy Guardrails:** Auto-disabled in IDEs (Xcode, Cursor, VS Code, JetBrains, Android Studio), terminals, Orra itself, password managers (1Password, Keychain, Bitwarden), and `AXSecureTextField` inputs. Revalidates PID, focused `AXUIElement` (`CFEqual`), and exact caret offset before inserting.

### Local Learning Auto-Correct (Opt-In, 100% Offline)
- **Learns Your Vocabulary & Typing Patterns:** Uses QWERTY-weighted edit distance, bigram context, and macOS `NSSpellChecker` while locally learning your personal vocabulary (names, acronyms, jargon) and recurring typo slips.
- **Instant `⌫` Backspace Undo:** Pressing Backspace immediately after an auto-correction reverts it in place and protects that word from future unwanted fixes.
- **Zero Cloud, Full Control:** Stored strictly in local JSON with separate **Dictation** and **Typing** stats on the Home dashboard and per-app blocklists.

### Mac Hygiene & Security
- **Keychain-Only Secrets:** All BYOK API keys stored in macOS Keychain (`SecItem`), scoped by origin for custom endpoints, never written to JSON or `UserDefaults`.
- **AirPods HFP Protection:** Automatically prefers the Built-in Mac Mic (or wired USB mic) over Bluetooth default input so AirPods stay in crisp A2DP stereo output.
- **Crash-Safe Audio Auto-Ducking:** Optional CoreAudio volume ducking during dictation that restores cleanly on stop/cancel/quit/crash without overwriting manual user volume changes.
- **Edit Selected Text:** Select text in any app and press `⌃⌥E` to fix grammar, shorten it, or make it friendlier or more professional. Or hold the talk key and say the edit, such as “translate this to Spanish”. It uses your cleanup provider, or on-device Qwen 3.5 2B when cleanup is off. Orra replaces the text only if the same text is still selected, and never with a cut-off answer.
- **Local Only:** One switch on Home or in the menu bar blocks every cloud provider for dictation, cleanup, commands and autocomplete. If your speech provider is in the cloud, dictation tells you before you speak; if only cleanup is, your words are inserted with offline formatting. Servers on this Mac still work, except Ollama's `cloud` models. Orra cannot tell if another local server forwards requests. Model downloads you start still use the network.
- **Search settings:** Press `/` in the Settings window, type, and press Return to jump to a setting.
- **Pause Orra:** Removes the keyboard listener and unloads the autocomplete model until you resume, including after a restart. From the menu bar, right-click the icon to pause for 5, 15 or 30 minutes, or until 6 AM tomorrow. You can also pause only in the app you’re using: no dictation, suggestions, corrections or edits there until the time is up.
- **Clipboard privacy** — Dictation, Tab completion, autocorrect and Backspace undo **never touch the clipboard**. Orra uses direct Accessibility insertion where supported and types whole-character Unicode chunks (with `Shift+Return` for line breaks) in web and Electron apps, so your copied items and clipboard manager stay untouched. If Accessibility permission is missing, the target app changes, or Orra detects a secure field, the transcript stays in History (until you quit, if **Save history on this Mac** is off) where you can choose **Copy** explicitly.
- **Launch at Login:** Native `SMAppService.mainApp` toggle.

---

## Local Models

Open **Local Models** in the dashboard and choose **Install**. The first install downloads the required inference engine from Orra’s GitHub release and the model from Hugging Face. The app checks the engine against the SHA-256 digest in its signed resources. Models share engines, so you only download each engine once per compatible build. No Homebrew, Ollama, server or API key is required.

| Job | Available downloads | How to select |
| --- | --- | --- |
| Speech | Parakeet TDT v3, TinyASR (35 MB), Whisper Tiny/Base/Small English and Large v3 Turbo Q5 | Use |
| Cleanup and commands | Gemma 3 1B, Qwen 2.5 0.5B, Llama 3.2 1B and Mistral 7B v0.3 (Q4_K_M) | Use → Cleanup & commands |
| Tab suggestions | Qwen 3.5 2B Base (Autocomplete) or any installed text model | Use for Autocomplete, then enable Autocomplete |

**Your own models:** choose **Use a Model You Have…** to run a file another app already downloaded. Orra lists models it finds from Ollama, LM Studio, Hugging Face, llama.cpp and Spotlight, or you can pick any GGUF text model or whisper.cpp speech model. It reads the file in place and never changes or deletes it. Models in other formats, such as MLX or safetensors, don't work, and neither do files newer than Orra's engine supports.

**Spoken languages:** choose one or more in Styles. Local Whisper detects the language and tries again with your languages if it hears another one. Apple Speech and TinyASR use one language at a time (TinyASR supports English, Russian and Ukrainian), OpenAI-style services detect when you choose several, and Parakeet always detects.

**Update** checks the current revision of that exact variant on Hugging Face. Unchanged files require no new model download. Changed models are staged in full and verified before replacement, so keep space for a second copy. **Cancel** leaves the installed version in place. **Delete** asks for confirmation and removes the selected model under `~/Library/Application Support/Orra/Models/`. Deleting the last model using an engine removes that engine too. After upgrading from a build with bundled engines, choose **Install engine** for existing models. Deleting a selected speech model restores Apple Speech. Deleting a selected text model disables the features using it. External providers and their libraries are independent.

Model cards link to the publishers and their terms. Local inference works offline after installation. Whisper, Parakeet and TinyASR use private temporary WAVs (TinyASR also passes optional context biasing via a private temporary text file). Command-line text inference uses private temporary prompt files. Orra attempts to remove these files when the request ends. Warm Qwen autocomplete sends the prompt to the local worker in memory.

## Set up with an agent

Paste this into Claude Code or Codex on your Mac:

```text
Set up Orra on this Mac for me. Orra is a free, open source menu bar app for voice dictation and Tab autocomplete that runs on device. Go step by step, and wait for me whenever I need to act.

1. Check that this Mac runs macOS 14 or later. If not, tell me and stop.
2. Read the latest release from https://api.github.com/repos/sarthak7gupta/orra/releases/latest. Download its .dmg asset with curl and check the file's SHA-256 against the asset's "digest". If they differ, delete the file and stop.
3. If Orra is running, quit it. Mount the DMG, copy Orra.app to /Applications (replace any older copy), then eject the DMG. Run codesign --verify --deep --strict on the installed app.
4. Open Orra. Don't change Gatekeeper settings or remove quarantine flags. If macOS blocks the app, guide me to System Settings → Privacy & Security → Open Anyway.
5. Guide me through Microphone, Accessibility, Input Monitoring and Speech Recognition, one at a time. I'll allow each one myself. Orra's Home tab shows the status of each permission.
6. Ask whether I want Tab autocomplete. If I do, have me open Local Models, install "Qwen 3.5 2B Base (Autocomplete)" (1.27 GB), and turn on Autocomplete. Leave Visual Context off unless I ask for it.
7. Never ask me for a password or API key in this chat.
8. Finish with a test: I open Notes, hold Fn, say "Hello from Orra" and release.
```

## Requirements & Permissions

- **macOS 14.0 (Sonoma) or later** (Apple Silicon or Intel).
- **Permissions** (guided on the **Home** tab with live status & System Settings deep links):
  1. **Microphone** — Audio capture.
  2. **Accessibility** — Direct/auto-paste insertion, Command Mode selection, active `Esc`/`Tab` consumption, and opt-in screen context/autocomplete.
  3. **Input Monitoring** — Global `CGEventTap` hotkey listener.
  4. **Speech Recognition** *(optional)* — Only if using on-device Apple Speech.
  5. **Screen Recording** *(optional)* — Only for Visual Context with local Qwen.

---

## Build, Test & Package

Packaging requires Xcode, CMake (or `uvx`), Rust (`cargo`) and network access on the first build. The build script verifies pinned engine downloads and caches build artifacts under `.build/engines`. Run the packaged app for local model management. Ad hoc builds use the matching engine files beside the app when available. Plain `swift build` builds the Swift targets only.

```bash
# Run the full unit test suite
swift test

# Build & sign local debug Orra.app
./scripts/build-app.sh debug
open dist/Orra.app

# Build a release DMG and its .sha256. Ad-hoc signing is refused.
# Without NOTARY_PROFILE (needs a Developer ID identity) the script warns that the DMG is not notarized.
SIGNING_IDENTITY="Your Identity" APP_VERSION=1.0.0 ./scripts/release-dmg.sh

# Optional live smoke test after packaging. Downloads about 1.56 GB into temporary storage.
ORRA_LIVE_MODELS=1 swift test --filter engineSmoke
```

**Release assets** — Upload the individual binaries from `dist/engines-1.0.0/` alongside the DMG to the GitHub release tagged `v1.0.0` in `sarthak7gupta/orra`. Substitute the same version throughout for future releases. Keep the filenames and signed bytes unchanged. Until publication, run `dist/Orra.app` directly for local tests. A standalone DMG installation requires the published assets to install new engines.

> **Developer tip:** Pass `SIGNING_IDENTITY="Your Local Dev Cert"` to `./scripts/build-app.sh` so macOS Accessibility & Input Monitoring permissions persist across local rebuilds.

---

## Architecture

```text
orra/
├── docs/BRIEF.md                       # Product & technical brief
├── Package.swift                       # Swift 6 Package (macOS 14+)
├── Sources/
│   ├── OrraCore/                       # Platform-clean core library
│   │   ├── Audio/                      # AVAudioEngine capture (RAM-only), WAVEncoder, HFP policy
│   │   ├── Autocomplete/               # Policy, JSON-isolated prompts, overlap sanitizer
│   │   ├── Gesture/                    # Deterministic push-to-talk & double-tap state machine
│   │   ├── Models/                     # Forward-compatible Codable settings & types
│   │   ├── Pipeline/                   # Voice commands, single-pass Dictionary/Snippets, AppContextResolver
│   │   ├── Providers/                  # Apple Speech, Parakeet, TinyASR, Local Whisper, Groq, OpenAI, Anthropic, Gemini, xAI, Ollama
│   │   ├── Security/                   # KeychainStore (SecItem)
│   │   └── Storage/                    # Thread-safe SettingsStore + corrupt-JSON backup
│   └── OrraMac/                        # Native macOS app
│       ├── App/                        # AppController, LaunchAtLoginController (SMAppService)
│       ├── Audio/                      # AudioDuckingController (CoreAudio, crash-safe)
│       ├── Autocomplete/               # AutocompleteCoordinator, GhostSuggestionController
│       ├── Hotkey/                     # GlobalHotkeyMonitor (CGEventTap)
│       ├── Insertion/                  # AccessibilityBridge (PID/CFEqual/AXSecureTextField + clipboard-free typing)
│       ├── Overlay/                    # FloatingPillController (non-activating NSPanel)
│       └── UI/                         # MenuBarExtra & SwiftUI Dashboard
├── Tests/                              # 100+ Swift Testing unit tests across OrraCore & OrraMac
├── Packaging/entitlements.mac.plist    # Hardened Runtime entitlements
└── scripts/                            # build-app.sh, build-engines.sh, release-dmg.sh & tinyasr-cli
```

---

## Acknowledgements

Orra’s local autocomplete pipeline was redesigned after studying [Cotabby](https://github.com/FuJacob/cotabby) by Jacob Fu, especially its public [architecture notes](https://github.com/FuJacob/cotabby/blob/v0.7.0-beta/ARCHITECTURE.md) on predicting while typing, long caret context and word-completion repair. Orra contains no Cotabby source code. Cotabby is licensed separately under AGPL-3.0.

## License

Orra uses the MIT License — see [LICENSE](LICENSE). Downloadable engines have separate licenses in the app’s Resources directory. Individual model weights are subject to their publishers’ terms.
