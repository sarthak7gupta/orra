# Orra — Product & Technical Brief

> **The ultra-fast, private, zero-subscription Mac voice & autocomplete layer for talking to AI and writing anywhere.**

Orra is a native Swift/SwiftUI macOS input utility designed to live in your menu bar 24/7. It unifies **local-first dictation** and **context-aware Tab autocomplete** (like Cotypist/Cotabby) with multi-provider BYOK (Bring Your Own Key) AI models and obsessive macOS ergonomics — distributed as a tiny, auditable, MIT-licensed app with zero telemetry and zero paywalls.

---

## 1. Why Orra Exists

The Mac dictation market is split between **$12–15/mo cloud-only subscriptions** (Wispr Flow, Aqua, Willow) and **bloated multi-tool suites** (meeting recorders, file transcribers, complex mode managers). Meanwhile, daily workflows have shifted: people spend their day directing AI agents in plain English and writing messages/docs, where the real bottleneck is turning messy spoken thoughts into crisp text without friction.

### Core Differentiators
1. **Unified Voice + Tab Autocomplete ("One Input Layer"):** Speak when you have a full thought, or type + `Tab` for fast context-aware completions — sharing one permission grant, one Keychain, one Dictionary/App-Rules config, and one menu-bar app.
2. **Decoupled Local-First + Multi-Provider BYOK Pipeline:** Mix and match fast on-device STT (Parakeet TDT / WhisperKit on Apple Neural Engine) with any LLM you already pay for (Claude, Gemini, GPT, Grok, Groq, OpenRouter, Ollama, LM Studio, or Apple Foundation Models) — or run 100% offline.
3. **Universal Opt-In Screen Context & "Ramble → Clear Prompt":** Reads active app + opt-in nearby text (`AXUIElement`) so names, product terms, and references on screen are spelled accurately without maintaining a massive manual dictionary. Resolves self-corrections and structures rambling speech into clean prompts, replies, or notes.
4. **Apple-Native Mac Hygiene ("Rectangle / Ice" Standard):** Sub-300 ms local transcription, never degrades AirPods into muffled Bluetooth HFP mode, auto-pauses playing media while speaking, preserves clipboard contents, and renders buttery non-activating overlays over full-screen Spaces.

---

## 2. v1.0 Feature Scope

### Capture, Triggers & Floating Pill
- **Hold to talk:** Event-driven `CGEventTap` (zero polling). `Fn / Globe` by default, plus any customizable key/modifier for external keyboards. Ignores chords (e.g., `Fn+Delete`).
- **Hands-free lock:** Double-tap to lock recording, single tap to stop, `Esc` to cancel. Clean recovery across sleep/wake and screen lock.
- **Floating waveform pill:** Non-activating `NSPanel` (`.nonactivatingPanel`, `.canJoinAllSpaces`, `.fullScreenAuxiliary`) with live audio levels, the current style, the stop and cancel keys, and subtle state indicators (Listening / Transcribing / Polishing / Error).

### Decoupled Two-Stage Pipeline
- **Stage 1 — Speech-to-Text (STT):**
  - *Local (one-click download in Settings):* Parakeet TDT / WhisperKit (CoreML + ANE), plus Apple Speech as a zero-download fallback.
  - *Cloud BYOK:* Groq Whisper (`whisper-large-v3-turbo`), OpenAI (`gpt-4o-transcribe` / Whisper), Google Gemini audio, custom OpenAI-compatible endpoint.
- **Stage 2 — Cleanup, Formatting & Command Mode (LLM):**
  - *Off:* Instant deterministic local cleanup (whitespace, punctuation, voice commands, dictionary, snippets).
  - *Local:* Ollama, LM Studio, Apple Foundation Models (macOS 26+).
  - *Cloud BYOK:* Anthropic (Claude), OpenAI (GPT), Google (Gemini), xAI (Grok), Groq, OpenRouter, custom OpenAI-compatible endpoint.

### Smart Text & Context
- **Auto clean-up & Backtrack:** Removes filler words and resolves mid-sentence self-corrections (*"meet at 2, actually 3"* → *"meet at 3"*).
- **Smart lists:** Formats spoken sequences into clean bulleted or numbered lists.
- **Voice commands:** `new line`, `new paragraph`, and trailing `press enter` (with safe post-paste delay so `Return` never races `Cmd+V`).
- **Command Mode (`"Hey Orra, ..."`):** Configurable wake phrase. Reads selected text via `AXUIElement` (no clipboard clobbering) to rewrite in place, or generates text when nothing is selected.
- **Styles & App-Aware Auto-Switching:** Clean, Email, Chat, AI Prompt, Notes, Custom, Raw — automatically mapped by frontmost app (`NSWorkspace`) with per-app overrides (e.g., Slack/Messages → Chat, Mail → Email, Cursor/Ghostty/AI chats → AI Prompt, browsers and documents → Clean). Presets for installed apps are listed and editable; apps are added from Finder, by drop, or by name.
- **Dictionary & Snippets:** Custom spellings passed as STT hints and applied safely post-transcription (boundary-safe for symbols like `C++`, `.env`, `$`). Spoken triggers expand to multi-line snippets.
- **Any language:** Auto-detect, or one or more chosen languages, across local and cloud STT engines.

### Context-Aware Tab Autocomplete (Opt-In Module)
- **Inline & Fallback Ghost Text:** Watches typing pauses (250–350 ms debounce, instant cancel on next keystroke), reads text before/after the cursor via `AXUIElement`, and renders inline ghost text at `AXBoundsForRange` when available — gracefully falling back to a compact floating suggestion pill anchored to the focused text field in Electron/web apps.
- **Smart Controls:** `Tab` (or configurable `→` / `Option+Tab`) to accept, `Esc` to dismiss, word-by-word partial accept option.
- **Dedicated Fast Model Slot:** Separate ultra-low-latency model config (e.g., local Ollama/Apple Foundation Models, Groq, or Gemini Flash-Lite) independent of the dictation cleanup model.
- **Conflict & Privacy Guardrails:** Auto-disabled by default in IDEs and terminals (Cursor, Xcode, VS Code, Ghostty, Terminal) where `Tab` is already owned. Hard-blocked on `AXSecureTextField` (password inputs) and user-excluded apps (e.g., 1Password).

### Mac Hygiene, Controls & Stats
- **Mic picker & AirPods protection:** Live `AVAudioEngine` device selector with hot-swap handling (`AVAudioEngineConfigurationChange`) and an option to lock the Built-in Mic so Bluetooth headphones stay in high-quality A2DP output.
- **Media auto-pause/duck:** Optional automatic pause of playing media while recording, resuming on release.
- **Clipboard preservation:** Direct `AXUIElement` text insertion where supported; fallback to `Cmd+V` with full `NSPasteboard` save and restore.
- **Usage & History:** Rolling provider usage bars, words this week, average WPM, time saved vs. typing, and a searchable local History (with one-click copy/re-paste).

---

## 3. Explicit Non-Goals (v1.0)

To stay under ~15 MB, ~20–30 MB idle RAM, and dead-simple to use, v1.0 will **not** include:
- Meeting recording, system-audio capture, or call transcription bots.
- Batch audio/video file transcription.
- Cloud accounts, sync servers, telemetry, analytics, or paid tiers.
- An iOS app or keyboard extension (keep `OrraCore` platform-agnostic so a future iOS companion remains clean, without letting iOS dictate Mac architecture).

---

## 4. Architecture & Tech Stack

- **Language & Frameworks:** Swift 6, SwiftUI, AppKit (`NSPanel`, `CGEventTap`, `AXUIElement`, `NSPasteboard`), `AVFoundation` (`AVAudioEngine`), `Security` (`SecItem` Keychain), `ServiceManagement` (`SMAppService`).
- **Networking:** Zero heavy cloud SDKs — three lightweight `URLSession` adapters (`OpenAICompatibleProvider`, `AnthropicProvider`, `GeminiProvider`).
- **Repo Layout:**
  ```text
  orra/
  ├── docs/BRIEF.md
  ├── Package.swift                 # Swift Package (macOS 14+)
  ├── Sources/
  │   ├── OrraCore/                 # Platform-clean core (Audio, STT, LLM, Pipeline, Storage, Keychain)
  │   └── OrraMac/                  # macOS app (CGEventTap, AXUIElement, NSPanel pill, MenuBarExtra, Views)
  ├── Tests/OrraCoreTests/          # Unit tests (gesture state machine, pipeline, snippets, dictionary, prompts)
  └── scripts/                      # .app bundle, codesign, notarize, DMG build scripts
  ```
- **Distribution:** Direct download (global `CGEventTap` + `AXUIElement` require running outside the Mac App Store sandbox). Developer ID–signed, Apple-notarized DMG with **Sparkle** EdDSA-signed auto-updates.

---

## 5. Security, Privacy & Permissions

- **Required macOS Permissions:** Microphone, Accessibility (selection read, insertion, opt-in screen context), and Input Monitoring (global `CGEventTap`). Guided onboarding with live status checks and direct System Settings links.
- **Keychain-Only Secrets:** All BYOK API keys stored exclusively in macOS Keychain (`SecItem`), never in `UserDefaults` or plaintext JSON.
- **Prompt-Injection Defense:** Strict `system` vs. `user` message separation with explicit untrusted-text delimiters before any auto-paste.
- **Privacy Guardrails:** Hard-skip `AXSecureTextField` (password fields) and excluded apps for both screen context and autocomplete.
- **Audio & Data Hygiene:** Audio buffered in RAM (16 kHz mono PCM/WAV); no temporary recordings left on disk. Local-only history that can be turned off or cleared instantly.

---

## 6. Milestones

| Milestone | Deliverable |
| :--- | :--- |
| **M1 — Vertical Slice** | Swift Package + `.app` scaffold, `AVAudioEngine` capture, `CGEventTap` Fn/custom hotkey + hands-free state machine, `NSPanel` waveform pill, Groq/OpenAI BYOK adapters, deterministic pipeline + clipboard-safe paste, unit tests. |
| **M2 — Local-First & All BYOK** | One-click local STT model manager (WhisperKit / Parakeet CoreML + Apple Speech fallback), Anthropic Claude, Google Gemini, xAI Grok, Ollama/LM Studio adapters, Keychain store. |
| **M3 — Context, Styles & Mac Craft** | App-aware styles, opt-in `AXUIElement` screen context, Command Mode (`"Hey Orra"`), Dictionary, Snippets, AirPods HFP mic lock, media auto-pause, History & Stats UI. |
| **M4 — Context-Aware Autocomplete** | Keystroke pause detector, `AXTextField` prefix/suffix reader (skipping `AXSecureTextField`), inline ghost-text + fallback pill `NSPanel`, `Tab`-to-accept / `Esc`-to-dismiss, per-app allow/deny defaults, dedicated fast-model slot. |
| **M5 — Distribution Polish** | Permissions onboarding, sleep/wake & mic hot-swap hardening, Launch at Login (`SMAppService`), Developer ID signing, notarization, Sparkle updates, MIT `LICENSE` + `README.md`. |

---

## 7. Design plan (Mac app)

- **Archetype:** menu bar extra + floating pill + one Settings window with a sidebar. The real entry points are the global hotkey (hold Fn), Tab in any text field, and the status item menu.
- **Information architecture:** one level of sidebar pages: Home, History, Styles, Autocomplete, Auto-Correct, Dictionary & Snippets, Local Models, Providers & Mic.
- **Command map:**

  | Action | Where | Shortcut |
  |---|---|---|
  | Dictate | Global | Hold Fn (or Right ⌥) |
  | Hands-free dictation | Global | Ctrl + Fn, Fn to stop |
  | Cancel dictation | Global, status menu | Esc |
  | Accept next suggested word | Any text field | Tab |
  | Undo an auto-correction | Any text field | ⌫ right after the fix |
  | Turn Dictation, Text Completion, Visual Context, Auto-Correct on/off | Status menu, Home | — |
  | Pause / resume Orra, Local Only | Status menu, Home | — |
  | Edit selected text | Status menu, talk key | ⌃⌥E |
  | Settings | App menu, status menu | ⌘, |
  | Close / minimize Settings | File, Window menus | ⌘W / ⌘M |
  | Quit | App menu, status menu | ⌘Q |

- **Empty states:** Home lists missing permissions under "Finish setup" and a test box to try every feature; History shows an empty-state message until the first dictation.
- **Feeling:** quick and calm. Orra stays out of the way; colour marks features and status, and the accent is Orra pink.
