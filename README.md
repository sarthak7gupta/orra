# Orra

[Visit the Orra website](https://sarthak7gupta.github.io/orra/)

> **The ultra-fast, private, zero-subscription Mac voice dictation, Tab autocomplete, and local learning auto-correct layer.**

Orra is a native Swift 6 / SwiftUI macOS menu-bar utility (no Electron or WebView, no telemetry, MIT-licensed). It unifies **local-first dictation**, **multi-provider BYOK AI cleanup**, **warm local Tab autocomplete**, and **100% local learning auto-correct** in one Mac app.

---

## Features

### Voice & Dictation

Orra opens Settings on launch. New installations use Apple Speech on device with local cleanup. Home shows **Ready** once permissions, the keyboard listener and all enabled models pass their checks. Local checks use synthetic silence or a short sample prompt. For external providers, choose **Test Models** to send those samples. Your provider may charge for these checks.

- **Hold-to-Talk & Hands-Free (`CGEventTap`):** Zero-polling global hotkey (`Fn / Globe`, `Right Option`, or `Right Command`). Hold to talk, press **`Ctrl + Fn`** (either order) for hands-free mode, tap `Fn` to stop, or `Esc` to cancel. Chord-safe (`Fn+Delete` never triggers recording) and sleep/screen-lock safe.
- **Insertion Modes:** Choose **All at once** (polished on release) or **Sentence by sentence** (live VAD `SilenceChunker` streaming as you pause between sentences).
- **Non-Activating Floating Pill (`NSPanel`):** Live RMS waveform pill floating cleanly over full-screen apps and Spaces without stealing focus.
- **Local-First Speech-to-Text (Stage 1):**
  - **Apple Speech (Strictly On-Device):** Zero-download offline recognition via `Speech.framework` (never silently falls back to Apple cloud servers).
  - **Parakeet TDT v3 (Offline):** Multilingual 0.6B INT8 model via sherpa-onnx.
  - **Local Whisper (Offline):** One-click GGML model manager (Tiny / Base / Small / Large v3 Turbo Q5) with atomic installation, SHA-256 verification, and `whisper-cli` integration.
  - **Cloud BYOK STT:** Groq Whisper, OpenAI, Google Gemini Audio, or custom OpenAI-compatible endpoints.
- **Multi-Provider BYOK AI Cleanup & Command Mode (Stage 2):**
  - **Off** (instant deterministic local cleanup), **Orra Local Models**, **Ollama / LM Studio** (local), **Groq**, **OpenAI (GPT)**, **Anthropic (Claude)**, **Google (Gemini)**, **xAI (Grok)**, or custom OpenAI-compatible endpoints.
  - **Spoken-Number Normalization, Backtrack, Smart Lists, Voice Commands** (`new line`, `new paragraph`, trailing `press enter`), **Styles** (`Clean`, `Email`, `Chat`, `AI Prompt`, `Notes`, `Custom`, `Raw`), **Dictionary**, **Snippets**, and **Command Mode** (highlight text and say `"make it concise"`, or say `"Hey Orra, ..."`).
- **App-Aware Styles & Opt-In Screen Context:** Auto-switches tone by frontmost app (Slack → Chat, Mail → Email, Cursor/Terminal → AI Prompt, Notes → Notes) with custom per-app overrides and opt-in bounded screen context for accurate name/term spelling.

### Context-Aware Tab Autocomplete (Opt-In)
- **Inline Ghost Text & Word-by-Word Tab Acceptance:** Renders baseline-aligned inline ghost text directly at the caret with a compact `⇥ | TAB` indicator pill. Press `Tab` to accept word by word, keep typing to smoothly consume matching characters, or press `Esc` to dismiss.
- **Warm Local `Qwen 3.5 2B Base` Engine (`llama-server`):** Runs raw next-token completion on a localhost-only warm server with KV-cache prompt reuse (~80–150 ms per suggestion) and GBNF prefix-grammar BPE healing for accurate half-word completions (e.g. `sugge` → `stion`). Also supports configurable **Prediction Length** (`Short / Medium / Long`) and cloud BYOK models.
- **Conflict & Privacy Guardrails:** Auto-disabled in IDEs (Xcode, Cursor, VS Code, JetBrains, Android Studio), terminals, Orra itself, password managers (1Password, Keychain, Bitwarden), and `AXSecureTextField` inputs. Revalidates PID, focused `AXUIElement` (`CFEqual`), and exact caret offset before inserting.

### Local Learning Auto-Correct (Opt-In, 100% Offline)
- **Learns Your Vocabulary & Typing Patterns:** Uses QWERTY-weighted edit distance, bigram context, and macOS `NSSpellChecker` while locally learning your personal vocabulary (names, acronyms, jargon) and recurring typo slips.
- **Instant `⌫` Backspace Undo:** Pressing Backspace immediately after an auto-correction reverts it in place and protects that word from future unwanted fixes.
- **Zero Cloud, Full Control:** Stored strictly in local JSON with separate **Dictation** and **Typing** stats on the Home dashboard and per-app blocklists.

### Mac Hygiene & Security
- **Keychain-Only Secrets:** All BYOK API keys stored in macOS Keychain (`SecItem`), scoped by origin for custom endpoints, never written to JSON or `UserDefaults`.
- **AirPods HFP Protection:** Automatically prefers the Built-in Mac Mic (or wired USB mic) over Bluetooth default input so AirPods stay in crisp A2DP stereo output.
- **Crash-Safe Audio Auto-Ducking:** Optional CoreAudio volume ducking during dictation that restores cleanly on stop/cancel/quit/crash without overwriting manual user volume changes.
- **Clipboard Hygiene:** Direct verified native `AXUIElement` insertion where supported; fallback `Cmd+V` tags pasteboard items with `org.nspasteboard.TransientType`, `AutoGeneratedType`, and `ConcealedType`, and restores original clipboard (or clears if originally empty).
- **Launch at Login:** Native `SMAppService.mainApp` toggle.

---

## Local Models

Open **Local Models** in the dashboard and choose **Install**. The first install downloads the required inference engine from Orra’s GitHub release and the model from Hugging Face. The app checks the engine against the SHA-256 digest in its signed resources. Models share engines, so you only download each engine once per compatible build. No Homebrew, Ollama, server or API key is required.

| Job | Available downloads | How to select |
| --- | --- | --- |
| Speech | Parakeet TDT v3, Whisper Tiny/Base/Small English and Large v3 Turbo Q5 | Use |
| Cleanup and commands | Gemma 3 1B, Qwen 2.5 0.5B, Llama 3.2 1B and Mistral 7B v0.3 (Q4_K_M) | Use → Cleanup & commands |
| Tab suggestions | Qwen 3.5 2B Base (Autocomplete) or any installed text model | Use for Autocomplete, then enable Autocomplete |

**Update** checks the current revision of that exact variant on Hugging Face. Unchanged files require no new model download. Changed models are staged in full and verified before replacement, so keep space for a second copy. **Cancel** leaves the installed version in place. **Delete** asks for confirmation and removes the selected model under `~/Library/Application Support/Orra/Models/`. Deleting the last model using an engine removes that engine too. After upgrading from a build with bundled engines, choose **Install engine** for existing models. Deleting a selected speech model restores Apple Speech. Deleting a selected text model disables the features using it. External providers and their libraries are independent.

Model cards link to the publishers and their terms. Local inference works offline after installation. Each request starts a helper process, so larger models can add latency, especially for autocomplete. Whisper and Parakeet use private temporary WAVs. Local text inference uses private temporary prompt files. Orra attempts to remove these files when the request ends.

## Requirements & Permissions

- **macOS 14.0 (Sonoma) or later** (Apple Silicon or Intel).
- **Permissions** (guided on the **Home** tab with live status & System Settings deep links):
  1. **Microphone** — Audio capture.
  2. **Accessibility** — Direct/auto-paste insertion, Command Mode selection, active `Esc`/`Tab` consumption, and opt-in screen context/autocomplete.
  3. **Input Monitoring** — Global `CGEventTap` hotkey listener.
  4. **Speech Recognition** *(optional)* — Only if using on-device Apple Speech.

---

## Build, Test & Package

Packaging requires Xcode, CMake (or `uvx`) and network access on the first build. The build script verifies pinned engine downloads and caches build artifacts under `.build/engines`. Run the packaged app for local model management. Ad hoc builds use the matching engine files beside the app when available. Plain `swift build` builds the Swift targets only.

```bash
# Run the full unit test suite
swift test

# Build & sign local debug Orra.app
./scripts/build-app.sh debug
open dist/Orra.app

# Build signed release DMG (set SIGNING_IDENTITY & NOTARY_PROFILE for Developer ID + notarization)
APP_VERSION=1.0.0 ./scripts/release-dmg.sh

# Optional live smoke test after packaging. Downloads about 1.56 GB into temporary storage.
ORRA_LIVE_MODELS=1 swift test --filter engineSmoke
```

**Release assets** — Upload the three individual binaries from `dist/engines-1.0.0/` alongside the DMG to the GitHub release tagged `v1.0.0` in `sarthak7gupta/orra`. Substitute the same version throughout for future releases. Keep the filenames and signed bytes unchanged. Until publication, run `dist/Orra.app` directly for local tests. A standalone DMG installation requires the published assets to install new engines.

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
│   │   ├── Providers/                  # Apple Speech, Local Whisper, Groq, OpenAI, Anthropic, Gemini, xAI, Ollama
│   │   ├── Security/                   # KeychainStore (SecItem)
│   │   └── Storage/                    # Thread-safe SettingsStore + corrupt-JSON backup
│   └── OrraMac/                        # Native macOS app
│       ├── App/                        # AppController, LaunchAtLoginController (SMAppService)
│       ├── Audio/                      # AudioDuckingController (CoreAudio, crash-safe)
│       ├── Autocomplete/               # AutocompleteCoordinator, GhostSuggestionController
│       ├── Hotkey/                     # GlobalHotkeyMonitor (CGEventTap)
│       ├── Insertion/                  # AccessibilityBridge (PID/CFEqual/AXSecureTextField + clipboard hygiene)
│       ├── Overlay/                    # FloatingPillController (non-activating NSPanel)
│       └── UI/                         # MenuBarExtra & SwiftUI Dashboard
├── Tests/OrraCoreTests/                # 41+ Swift Testing unit tests across 7 suites
├── Packaging/entitlements.mac.plist    # Hardened Runtime entitlements
└── scripts/                            # build-app.sh & release-dmg.sh
```

---

## License

Orra uses the MIT License — see [LICENSE](LICENSE). Downloadable engines have separate licenses in the app’s Resources directory. Individual model weights are subject to their publishers’ terms.
