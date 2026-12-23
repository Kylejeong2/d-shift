# D-Shift

A screen-aware AI sidebar for macOS. Double-tap **Shift** anywhere, ask a question, and Claude answers using what's on your screen and a local memory of who you are.

- **Sees your screen without screenshots by default.** It reads the macOS accessibility tree of the window you're looking at, which is exact and cheap. Only when that isn't enough (images, charts, design apps) does the model take a screenshot, at most one per question.
- **Remembers you, locally.** Memory is a plain folder of markdown files on your Mac. The model searches it with `grep`/`rg` and saves what it learns about you in the background, without cluttering the chat.
- **Stays out of the way.** A translucent, non-activating panel that floats over every app and Space and never steals focus from the app you're asking about.
- **Acts in your apps, in the background (optional).** If you have Codex with Computer Use, D-Shift can hand it tasks like "reply to Sam in Messages". Codex operates the app in the background while you keep working, and you approve every task first.
- **Drives your Mac in real time with Pilot (optional).** Double-tap **Option** and say what you want. It starts on the first task while you're still talking. Move your mouse and it pauses. See [Pilot mode](#pilot-mode).
- **Multiple chats.** Tabs, each with its own conversation and model session, plus live token, context-window, cache, and cost stats per chat.

## Demos

Ask about what you're reading without leaving it, then have D-Shift act for you:

[![D-Shift explains a blog post with a diagram, then opens another post in a new tab](docs/media/demo.webp)](https://x.com/kylejeong/status/2108977304202535120)

The sidebar running fully locally on Inkling 2 Mini through Ollama. This is an experiment in [#4](https://github.com/Kylejeong2/d-shift/pull/4) and isn't in the downloads below:

[![D-Shift on a local model explains a page and draws a comparison on screen](docs/media/local-model.webp)](https://x.com/kylejeong/status/2124655496120742238)

Click a demo to watch it in full resolution on X.

> Status: early (v0.x). macOS only. Expect rough edges and breaking changes.

## Install

Two apps are built from this repository. Most people want the first.

| App | Download from the [latest release](https://github.com/Kylejeong2/d-shift/releases/latest) | What it is |
|---|---|---|
| **D-Shift** (blue icon) | `D-Shift-<version>.zip` | The optimized release build |
| **D-Shift Dev** (orange icon) | `D-Shift-Dev-<version>.zip` (releases after 0.2.0) | A debug build, for testing changes without touching your real memory, history, or API keys |

1. Download the zip, unzip it, and drag the app into Applications.
2. Open it. Builds aren't notarized by Apple yet, so macOS blocks the first launch. Go to **System Settings > Privacy & Security**, scroll down, and click **Open Anyway** next to the D-Shift message. Or run:
   ```bash
   xattr -dr com.apple.quarantine /Applications/D-Shift.app      # or "/Applications/D-Shift Dev.app"
   ```
   Releases after 0.2.0 include `SHA256SUMS.txt`. To check a download first, run `shasum -a 256 D-Shift-*.zip` and compare.
3. Grant **Accessibility** when asked (System Settings > Privacy & Security > Accessibility), then quit and reopen D-Shift from the menu bar icon.
4. Double-tap **Shift**, paste your [Anthropic API key](https://console.anthropic.com/settings/keys), and click Save. The key is stored in your Keychain.

Requires macOS 14 (Sonoma) or later, on Apple silicon or Intel.

**Opening it:** use Spotlight, Finder, or a terminal:

```bash
open -a "D-Shift"
open -a "D-Shift Dev"
```

Only one runs at a time, so a single sidebar answers double-Shift. Opening one quits the other. Opening the one that's already running shows its sidebar. D-Shift Dev has "Dev" next to its menu bar icon, asks for its own permissions and API keys, and keeps its data in `~/Library/Application Support/DShift Dev`.

**Updating:** replace the app in Applications. Because builds are ad-hoc signed, macOS may treat each update as a new app. If double-Shift stops working, remove D-Shift from the Accessibility list, add it again, and relaunch.

## Run from source

Requires Swift 5.9+ (Xcode or the Command Line Tools: `xcode-select --install`) and an [Anthropic API key](https://console.anthropic.com).

```bash
git clone https://github.com/Kylejeong2/d-shift.git
cd d-shift
cp .env.example .env        # then set ANTHROPIC_API_KEY
swift run
```

On first launch macOS asks for **Accessibility** access. Grant it, then relaunch. A shift icon appears in the menu bar.

Double-tap **Shift** to open or close the sidebar.

### Install your build as an app

`scripts/app.sh` builds this checkout, copies the app to `/Applications`, and opens it:

```bash
./scripts/app.sh install prod     # D-Shift.app, optimized
./scripts/app.sh install dev      # D-Shift Dev.app, debug
./scripts/app.sh open dev         # switch to one that's installed
./scripts/app.sh stop dev
./scripts/app.sh uninstall dev    # deletes the app and keeps its data
```

Installed apps don't read `./.env`. Paste the API key into the sidebar, or put it in `~/.config/dshift/.env`, which both apps read. Every reinstall is a new ad-hoc signature, so macOS may ask for Accessibility again.

### Permissions

| Permission | Why | When it's requested |
|---|---|---|
| Accessibility | Detect double-Shift, read the focused window's accessibility tree, follow the active app | First launch |
| Screen Recording | The `take_screenshot` tool and Pilot mode | The first time the model takes a screenshot, or the first time you open Pilot |
| Microphone | Speaking to Pilot | The first time you open Pilot |

The downloaded app asks for these as D-Shift. When you launch with `swift run`, macOS attributes them to your **terminal app** instead. Grant them to the terminal and relaunch.

## Using it

| Action | How |
|---|---|
| Open / close | Double-tap Shift, or Esc to close |
| New chat tab | Cmd+T or the + button |
| Close chat tab | Cmd+W or the x on the tab. Closing the last tab hides the sidebar. |
| Resize | Drag the left edge for width, the top or bottom edge for height, or a left corner for both. Size and vertical position are remembered. |
| Send while Claude is replying | Return queues the message; it runs when the current reply finishes |
| Interrupt and send now | Cmd+Return, or the arrow on a queued message |
| Text size | Cmd+= / Cmd+- to zoom, Cmd+0 to reset (remembered) |
| Reset a chat | Type `/clear` |
| Open memory folder | Menu bar icon > Open Memory Folder |

The row above the input shows, for the current chat: how full the context window was on the last request, total input and output tokens, the prompt-cache hit rate, and an estimated cost at list prices.

## Pilot mode

Pilot operates your Mac while you talk to it. It needs an OpenAI API key: menu bar icon > Set OpenAI API Key.

Say a long request in one go. Pilot checks each new phrase for something it can already do, so "open my email and find the invoice from Acme" opens your email before you reach the invoice. It answers aloud and in the panel at the top of the screen.

| Action | How |
|---|---|
| Open Pilot | Double-tap Option |
| Give an instruction | Speak. The microphone is on while the panel is open, and turns off after 3 quiet minutes |
| Change your mind | Keep talking while it works. Speaking also cuts off a spoken reply |
| Mute | Click the microphone |
| Pause | Move the mouse, click or type. Pilot continues when you click Continue, say "continue" or give a new instruction |
| Stop | Double-tap Option, press Esc twice, click Stop or say "stop" |
| Approve | Pilot asks before it sends, deletes, buys and similar. Press Return or click Approve. Speech can decline but never approve |

Pilot never operates terminals, password managers, password fields, system permission prompts or D-Shift itself. These rules and the approval prompts run on your Mac and match known apps and button labels, so they can miss an unusual one. Watch it work, and don't leave it alone with anything you can't undo.

Pick a model, or turn off spoken replies, under menu bar icon > Pilot Options. The default is GPT-6.2 Sol on OpenAI's Ultrafast tier, which costs more than standard processing. If your key can't use it, Pilot moves to GPT-6.1 Sol Ultrafast and then GPT-6.1 Terra, and stays there until you pick a model again or relaunch. Each run logs its time to first action, step time and estimated cost. Talking costs more than one finished instruction would, because each phrase is its own model request: a 15-word sentence cost about $0.05 to $0.07 in testing.

To compare models on your own Mac, run `swift run DShift --pilot-bench`. It opens a test window, uses your API key and takes over the mouse. Research, design and speed targets are in [docs/pilot-prd.md](docs/pilot-prd.md).

## How it works

```
 Double-Shift ──> Sidebar panel (SwiftUI in a non-activating NSPanel)
                        │
                        v
   Accessibility tree of the focused window  +  me.md + memory file list
                        │
                        v
          Claude (Messages API, streaming, tool use loop)
                        │
          ┌─────────────┼────────────────┬───────────────┐
          v             v                v               v
     read_screen   take_screenshot  search_memory   write_memory
     (AX tree)     (last resort,    (read-only      (.md files in
                    1 per question)  shell)          memory folder)
```

1. On send, D-Shift tells the model only which app and window you're looking at. When the question needs the screen, the model calls `read_screen`, which serializes the focused window's accessibility tree into compact indented text. Screenshots work the same way, on demand.
2. Each request also carries `me.md` and the list of memory files, so the model knows what it can look up.
3. Claude streams back text and tool calls. Tools run locally; results go back to Claude until it finishes. Screen refreshes and memory reads and writes run in the background without a card in the chat. Screenshots show as a card with a thumbnail.
4. Streaming text is revealed on a 60 fps clock that drains a fraction of the backlog each frame, so output is smooth rather than bursty.

More detail in [docs/architecture.md](docs/architecture.md).

## Memory

Memory is a folder of markdown files. Nothing is hidden in a database, so you can open, edit, grep, or back it up yourself.

```
~/Library/Application Support/DShift/
├── memory/
│   ├── me.md          # your profile, sent with every request
│   ├── notes.md       # small facts the model saves
│   ├── people/        # one file per person
│   └── projects/      # one file per project
└── history/
    └── 2026-10-01.jsonl   # append-only chat log, one file per day
```

The model treats memory as its own background knowledge. It searches the folder with read-only shell commands (`rg`, `grep`, `find`, `cat`, `ls`, and similar, piped together) before answering anything personal, and it saves durable facts it learns (people, projects, preferences, writing style) without asking or announcing it. Searches can't write, chain commands, or leave the folder. Writes are limited to `.md` files inside the folder. Open the folder any time to see or edit what it knows.

Your data never lives in the repo by default. To keep it somewhere else, set `DSHIFT_DATA_DIR` in `~/.config/dshift/.env` (or `./.env` with `swift run`). D-Shift Dev uses a `DShift Dev` folder inside it. If you point it inside the repo, `data/`, `memory/`, and `history/` are already git-ignored.

See [docs/memory.md](docs/memory.md).

## Configuration

Settings are read from the environment first, then `./.env` (only with `swift run`), then `~/.config/dshift/.env`, then the Keychain (where the in-app setup screen saves the API key).

| Variable | Default | Purpose |
|---|---|---|
| `ANTHROPIC_API_KEY` | none (required) | API key. The app asks for it on first use if it isn't set elsewhere. Change it from the menu bar icon > Change API Key. |
| `OPENAI_API_KEY` | none | Turns on Pilot mode with its voice input, on-screen drawings and 3D models |
| `DSHIFT_DATA_DIR` | `~/Library/Application Support/DShift` (`DShift Dev` for D-Shift Dev) | Memory and chat history location |
| `DEEPSEEK_API_KEY` | none | Pilot's DeepSeek Flash option |
| `DSHIFT_PILOT_MODEL_ID` | `fastest` | Pilot's starting model: `fastest`, `sol61`, `terra`, `deepseek` or `custom`. A choice made in Pilot Options wins |
| `DSHIFT_PILOT_BASE_URL`, `DSHIFT_PILOT_MODEL`, `DSHIFT_PILOT_API_KEY` | none | A custom server that speaks the OpenAI Responses API with image input |
| `DSHIFT_CODEX_PATH` | auto-detected | Path to the `codex` CLI, for computer use ([docs/tools.md](docs/tools.md)) |

Model settings live in `Sources/DShift/Chat/ClaudeClient.swift`: the model (`claude-opus-5-5`) and effort (`low`, for fast sidebar answers).

## Privacy

- Memory and history stay on your Mac.
- Screen context (the app and window name on every message, the accessibility snapshot when the model calls `read_screen`, and screenshots when it takes one) and the memory overview are sent to the Anthropic API with your questions. Don't use D-Shift on screens you aren't comfortable sending.
- If you add an OpenAI key, drawing on your screen sends OpenAI the focused window's accessibility text and a screenshot, without asking each time. Leave the key out to turn this off.
- The sidebar is visible in screen recordings and shared screens. Only D-Shift's own screenshots leave it out.
- Computer-use tasks are sent to Codex (OpenAI) along with whatever Codex sees in the apps it operates. Each task needs your approval, unless you turn on auto mode with `/auto` or Shift+Tab. Auto mode applies to every chat and stays on after a restart until you turn it off.
- Memory search runs with a minimal environment that contains no API keys.
- Password fields are left out of the accessibility text. Screenshots show whatever is on screen.
- While Pilot works, it sends the front app's accessibility text and screenshots of that display to the model you picked. Other windows on the display can be in the screenshot. Password managers that are running are left out.
- While Pilot's panel is open and not muted, any speech the microphone hears is sent to OpenAI for transcription, and the words go to the model you picked. macOS voices speak the replies on your Mac. D-Shift doesn't write Pilot's screenshots or audio to disk.
- Because memory is saved automatically, text on your screen could in principle influence what gets saved (prompt injection). Writes are confined to markdown files in the memory folder; review it occasionally.

## Development

```bash
swift build            # debug build
swift run              # build and launch
./scripts/test.sh      # run tests (works with Xcode or Command Line Tools only)
./scripts/dev.sh       # run, and restart on every source change
./scripts/bundle.sh    # build dist/D-Shift.app and a zip (universal, ad-hoc signed); add --dev for D-Shift Dev
```

### Releasing

Add the version's notes to `CHANGELOG.md`, then push a tag:

```bash
git tag -a v0.3.0 -m "v0.3.0" && git push origin v0.3.0
```

The Release workflow runs the tests, builds both universal apps, and publishes a GitHub release with their zips, checksums, and that version's changelog section. To ship signed and notarized builds, run `scripts/bundle.sh` with `CODESIGN_IDENTITY` (a Developer ID Application identity) and `NOTARY_PROFILE` set; see the comments at the top of the script.

Project layout:

```
Sources/DShift/
├── App/       app lifecycle, panel window, double-Shift monitor, resize, config
├── Chat/      chat model and agent loop, tabs, Claude streaming client, usage
├── Context/   accessibility snapshots, active-app tracking
├── Memory/    memory folder, chat history log
├── Design/    colors, type, motion, controls and loaders shared by the sidebar and Pilot
├── Pilot/     real-time computer control: model link, input, safety policy, voice, panel
├── Tools/     tool protocol and registry, screen tools, memory tools, shell policy
└── UI/        SwiftUI views
Tests/DShiftTests/
docs/
```

Adding a tool: implement the `Tool` protocol in `Sources/DShift/Tools/`, return `true` from `requiresApproval(for:)` for any input that could change something, and register it in `ChatModel`. See [docs/tools.md](docs/tools.md).

## Roadmap

- Inline autocomplete in any text field using the same context and memory, with local inference via MLX ([docs/roadmap-autocomplete.md](docs/roadmap-autocomplete.md))
- Persist chat tabs across restarts
- OCR fallback for apps with thin accessibility trees
- Developer ID signing and notarization for releases, so there's no Gatekeeper warning
- Launch at login

## Contributing

Issues and pull requests are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md). For security issues, see [SECURITY.md](SECURITY.md).

## License

[MIT](LICENSE)
