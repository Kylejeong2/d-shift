# Changelog

All notable changes to this project are documented here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the project uses [Semantic Versioning](https://semver.org).

## [Unreleased]

### Added

- `use_computer` tool: hands a task to Codex (`codex exec`), which operates your apps in the background with its computer-use agent. Every task needs approval, shows live progress, and returns Codex's summary. Offered only when the Codex CLI is installed.
- Pilot mode: double-tap Option and say what you want, and D-Shift operates your Mac in real time. It starts on the first task while you're still talking, and answers aloud. Moving the mouse pauses it, and sending, deleting or buying needs your approval. Needs an OpenAI API key.
- D-Shift Dev: a debug build with its own icon, permissions, API keys, and data, installable next to D-Shift. Opening one quits the other. Releases now include both, with SHA-256 checksums.
- `scripts/app.sh` builds, installs, opens, stops, and uninstalls either app.

### Changed

- Installed apps no longer read `.env` from the folder they were started in. Use `~/.config/dshift/.env` or the in-app key setup. `swift run` still reads it.
- On-screen drawings can load only fixed versions of three.js, D3, and Chart.js.
- Logs record the size of tool results and Codex tasks instead of their text, and only the last few Codex run logs are kept.

### Fixed

- `/clear` during a reply could crash the app or bring the cleared chat back.
- Stop now also skips tool calls that hadn't started yet.
- Memory files added or renamed inside a subfolder show up without restarting.
- After you save an API key, the chat is ready to type in, and drawing tools work in tabs that were already open. Cmd+V works in the key fields.
- Opening D-Shift from Finder or Spotlight while it runs shows its sidebar.
- A diagram no longer hangs the chat when Mermaid can't be loaded.
- A tool call cut off by an error or the length limit no longer shows as running forever.
- An empty reply no longer breaks the rest of the chat.
- A web search that takes long enough to pause the reply shows its results.
- A one-word code block shows its text instead of an empty box.

### Security

- Memory search can no longer be tricked into running other programs, or reading or writing outside the memory folder. Anyone on 0.2.0 or earlier should update.
- Diagrams can't contact other servers, and drawings in the scratchpad can't use the clipboard or overwrite the saved pad.
- The approval card shows the whole computer-use task.
- Password field values are left out of the accessibility text, window titles can't pose as your message, and only web and mail links in replies open.
- Test modes that could borrow D-Shift's permissions are no longer in installed apps.

## [0.2.0] - 2026-10-02

### Added

- Downloadable app: universal (Apple silicon and Intel) `D-Shift.app` attached to each GitHub release, built by `scripts/bundle.sh` and a release workflow on version tags.
- In-app API key setup stored in the macOS Keychain, and a Change API Key menu item, so the app works without a cloned repo or `.env` file.
- Browser-style text zoom: Cmd+= and Cmd+- step the text size from 80% to 200%, Cmd+0 resets. The level is remembered.
- Message queue: send while Claude is replying and messages run in order. Queued messages can be sent immediately or removed; Stop pauses the queue.
- Cmd+Return sends immediately, interrupting the current reply. Interrupted replies stay in the conversation as context.
- Closing the last chat tab hides the sidebar; it reopens with a fresh chat.
- Clicking anywhere in the sidebar that isn't a button focuses the input.
- Resize the panel from the top edge and the top-left and bottom-left corners. Vertical position is remembered along with size, and resize cursors now appear even though the panel never activates the app.

### Changed

- The panel backdrop is more opaque (85%) so busy backgrounds show through less.
- Memory works in the background: `bash` and `save_memory` are replaced by hidden `search_memory` (read-only shell) and `write_memory` (`.md` files in the memory folder) tools. The model consults and updates memory without asking or announcing it.
- Screenshots are a last resort: the model only takes one when the accessibility snapshot lacks the information needed, at most one per question.
- Screen refreshes (`read_screen`) no longer show a card in the chat.

### Fixed

- Diagonal resizing from the left corners: the corner handles were clipped by the rounded corners and clicks passed through to the window behind.
- Commit memory sources that a case-insensitive ignore rule had excluded, which broke CI builds.

## [0.1.0] - 2026-10-01

### Added

- Double-Shift toggled, translucent, non-activating sidebar panel that floats over all apps and Spaces and is excluded from screen capture.
- Screen context from the focused window's accessibility tree, with live tracking of the active app and window title.
- Claude (Opus 5.5) chat with smooth frame-paced streaming and a tool-use agent loop with in-chat approval cards.
- Tools: `read_screen`, `take_screenshot`, `bash` (memory folder, read-only commands auto-approved), and `save_memory`.
- Markdown memory folder and JSONL chat history stored outside the repo (configurable with `DSHIFT_DATA_DIR`).
- Multiple chat tabs with separate model sessions.
- Per-chat usage bar: context window percentage, tokens, cache hit rate, and estimated cost.
- Resizable panel with persisted size, and pinned auto-scroll.

[Unreleased]: https://github.com/Kylejeong2/d-shift/compare/v0.2.0...HEAD
[0.2.0]: https://github.com/Kylejeong2/d-shift/compare/v0.1.0...v0.2.0
[0.1.0]: https://github.com/Kylejeong2/d-shift/releases/tag/v0.1.0
