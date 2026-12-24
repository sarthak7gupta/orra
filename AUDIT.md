# Orra audit

22 December 2026. Checked against `b95ffe4` plus uncommitted work (local build 65), on a MacBook Air M5 with 16 GB. It covers the P0 list of the improvement plan. P1 and P2 items were only checked for overlap with what exists.

## Fixed

| Issue | Severity | Fix | Proof |
|---|---|---|---|
| Dictation checked the app but not the window, so text (or Return) could land in another chat or document | High | `insertText` compares the focused window; rewrites also need the same selection | Live TextEdit run: blocked in the other window and on a changed selection, inserted in the original |
| Provider requests followed redirects, which could forward key headers, audio and text | Medium | `URLSession.provider` refuses redirects and has no disk cache | Test against a loopback server |
| A crash left `llama-server` holding about 1.3 GB | Medium | The next launch stops a server whose parent has exited | Test, plus `kill -9` on build 58 |
| A crash left audio or prompt files in the temporary folder | Medium | The next launch deletes `orra-<UUID>` files | Test, plus `kill -9` on build 58 |
| History could not be turned off | Medium | **Save history on this Mac**. When off, entries stay in memory until quit | Test reads the file on disk |
| Local server key was visible in `ps` | Low | Passed as `LLAMA_API_KEY` | 401 without the key, completions with it |
| `history.json` was readable by others if its folder was opened up | Low | Folder `0700`, files `0600` on save | Test |
| Unpinned Whisper downloader | Low | Deleted; the app did not use it | Build and tests |
| Missing password managers | Low | Added KeePassXC, Proton Pass, Strongbox, Enpass, Keeper, NordPass | Test for two of the IDs |
| A release could be signed ad hoc | Medium | `release-dmg.sh` refuses it, verifies the result and writes a `.sha256` | Run with a stub build |
| No single switch for cloud access or for stopping Orra | Medium | **Local Only**, enforced in `ProviderFactory`; **Pause Orra**, which removes the event tap | Test over every provider; pause checked in build 59, including a restart |
| Every build was linked as a macOS 14 app, so macOS turned Liquid Glass off | Medium | `scripts/build-app.sh` passes the real SDK and refuses a binary that records an old one | Binary reports SDK 27.3; every settings page checked in build 63 |
| An edit could delete text: selections over 12,000 characters were cut, and cut-off provider replies were accepted | High | Longer selections are refused; replies stopped by the token limit are errors for cloud providers and on-device Qwen | `EditTests`, `cutOffReplies` |
| GitHub had no secret scanning or branch rules | Medium | Secret scanning, push protection, and a rule against deleting or force-pushing `main` | Read back from the GitHub API |
| No CI and no tests for the Mac target | Medium | `.github/workflows/ci.yml`, `OrraMacTests` | Both jobs passed on `f785c66` |

## Already in place

- Tab insertion rechecks app, field and caret. Autocorrect resets on clicks, shortcuts, navigation and app switches.
- Password fields are blocked for reading, typing features and dictation.
- Screen text is opt-in, comes only from the window being typed in, is read above the field, and goes only to on-device Qwen. Screenshots are never saved.
- There is no automatic fallback from a local model to a cloud provider, and no logging or telemetry in the app.
- API keys are kept in the Keychain. Remote endpoints must use HTTPS.
- Engines are pinned by size and SHA-256 and checked before every launch. Models are checked against the SHA-256 published by Hugging Face.
- The model server listens on 127.0.0.1 with a random key, and stops after 10 idle minutes.
- Word-by-word acceptance, type-through, request cancellation, snippets, a personal dictionary, per-app styles, command mode on selected text, and Backspace undo.

## Open

| Item | Why it is open |
|---|---|
| Notarization | Needs a paid Apple Developer ID. The current certificate is Apple Development, so users must choose Open Anyway |
| Tab switches inside one browser window | The window stays the same, so dictation cannot tell. Page titles change too often to compare |
| Apps that expose no focused field | Dictation still pastes, unless macOS reports secure input. Blocking would break those apps |
| History encryption | Files are private to the account, but not encrypted by Orra |
| Custom model files | Orra checks the file type but cannot verify the publisher. The pinned llama.cpp or whisper.cpp engine parses the file, so use files you trust |
| Other servers on this Mac under Local Only | Orra blocks Ollama's cloud models by name, but cannot tell if another local server forwards requests |

## Baseline

| Measure | Result | Plan target |
|---|---|---|
| Idle CPU, Orra, 30 s | about 0.03% | below 0.5% |
| Idle memory, Orra | 16 MB footprint, 45 MB resident | below 100 MB |
| Idle memory, loaded Qwen server | 1.3 GB resident | none set |
| SHA-256 of `llama-server` | about 50 ms with `shasum` | none set |

Not measured here: suggestion latency, hotkey latency, energy, Intel Macs.

## Suggested order

1. Notarization, once there is a Developer ID.
2. Measure suggestion and hotkey latency, then decide on any speed work.
3. Split `AppController` and `DashboardView` only when one of the above needs it.

Left out on purpose: an inference scheduler, vector storage, SQLite history and an SBOM. Nothing measured so far calls for them.
