# Pilot mode: product requirements and plan

Status: built. Live benchmarks cover small tasks on one model only. Research date: December 22, 2026.

Pilot mode lets you tell D-Shift what to do by voice, and watch it operate your Mac in real time while you talk. The target is feature and speed parity with [OpenAI Skydive](https://openai.com/blog/meet-skydive).

## What Skydive does

Speed figures are OpenAI's own. No independent reproduction was found.

| Area | Skydive |
|---|---|
| Input | Text or voice, switchable in one session. Voice goes into the model as audio tokens |
| Perception | Continuous video of the whole desktop, including while it acts |
| Model | GPT-6.1 Terra, [per MacStories](https://www.macstories.net/stories/openais-skydive-redefines-computer-use-again/) |
| Actions | Click, type, scroll and move between apps. No pinch or zoom |
| Output | On-screen text, drawings and annotations |
| Control | Your mouse always wins. Stop button, Esc twice, or the start shortcut |
| Review | Pauses before actions such as sending a message or permanently deleting files |
| Reaction speed | 17x (Default) and 26x (Fastest) against GPT-6.1 Terra in the older computer-use feature |
| Task speed | About 2 minutes per OSWorld 2.1 task against 11, at similar accuracy |
| Access | macOS and Windows. Pro outside the EEA, UK and Switzerland, and Business Premium. Fastest needs Pro 500 |

OpenAI publishes no frame rate, no latency in milliseconds and no API for Skydive. Pilot mode therefore cannot copy its continuous video-to-action model, and parity on speed has to be measured rather than claimed.

## Model choice

| Option | Use in Pilot mode | Reason |
|---|---|---|
| GPT-6.2 Sol, Ultrafast | Default | Image input, computer use and OpenAI's fastest tier. $6 in and $30 out per million tokens until February 28, 2027, then $12 and $60 |
| GPT-6.1 Sol, Ultrafast | Automatic fallback | Ultrafast is open to every API user. $12 and $60 |
| GPT-6.1 Terra, Fast | Selectable | Skydive's model. Supports no reasoning at all, which cuts time to first action. No Ultrafast tier. $2 and $10 |
| DeepSeek V4.1 Flash | Selectable, open weights | Takes images and speaks the Responses API. No WebSocket mode, so each step resends history |
| Any Responses-compatible server | Configurable | Lets Fireworks, a self-hosted model or another provider be measured |
| GPT-Live-1.2 | Not used for control | Takes live video, but downsamples frames, can misread small text, and hands actions to another model, which adds a hop |
| Claude fast mode | Not used for control | Up to 2.5x output speed. The sidebar chat stays on Claude |
| Gemma 4 31B on Cerebras | Later | About 1,850 tokens per second with image input, in limited preview when announced |

Voice uses `gpt-live-transcribe`, which streams text while you speak at $0.017 per minute. A macOS voice speaks replies, which costs nothing and needs no network. GPT-Live-1.2 would sound better at $0.05 per minute, but it adds a second model between the user and the actions.

Pilot has no separate background reasoning model. In 6 short test turns, GPT-6.2 Sol Ultrafast at low effort used no reasoning tokens and answered in 0.4 to 0.9 s, as fast as Terra with reasoning off. A background planner would add a hop and a second opinion to reconcile. It is worth revisiting if long tasks fail for lack of planning.

Sources: OpenAI [Ultrafast](https://developers.openai.com/api/docs/guides/ultrafast-mode.md), [WebSocket mode](https://developers.openai.com/api/docs/guides/websocket-mode.md), [steering](https://developers.openai.com/api/docs/guides/steering.md) and [pricing](https://developers.openai.com/api/docs/pricing.md); [DeepSeek Responses API](https://api-docs.deepseek.com/guides/responses_api); [Claude fast mode](https://platform.claude.com/docs/en/build-with-claude/fast-mode); [Cerebras](https://www.cerebras.ai/blog/gemma-4-on-cerebras-the-fastest-inference-is-now-multimodal).

## How it gets fast

1. **One warm connection.** Opening the panel opens a WebSocket and preloads instructions and tools with `generate: false`. Later steps send only new input.
2. **Act while the model is still writing.** Each action runs as soon as its JSON object closes, before the rest of the batch arrives.
3. **Batches.** One model step can carry a full sequence such as focus, type, press.
4. **Accessibility first.** Elements carry IDs, so most presses need no pixel guessing. Screenshots go along when the tree is thin or the model asks to look.
5. **Frames already in memory.** A running capture stream keeps the latest frame, so a screenshot costs an encode instead of a capture.
6. **Settle on change, not on a timer.** After a batch, Pilot waits for the screen to go quiet, with a short cap.
7. **Micro-turns while the user talks.** See below.

## Micro-turns

Pilot doesn't wait for the end of a sentence:

1. The live transcript is cut into phrases. A phrase is ready once it ends on a word that could finish a command, so "open my" waits for "email".
2. Each phrase goes to the model with the current screen, marked as still talking or finished. The model sees every earlier phrase and what it already did, and asks whether there is a concrete action it can take now.
3. If there is, it runs at once. If not, the model replies with a dash and Pilot waits for more words.
4. Phrases that arrive while the model is busy wait for its next turn. They don't cancel running actions.
5. When the sentence ends, one last turn finishes the work and gives the reply.

The screen is read as soon as speech starts and again after each empty turn, so a phrase rarely waits for it. If the final transcript changes words already sent, the model gets the corrected sentence. Short commands such as "stop" and "no" are handled on the Mac and never reach the model. Speech that matches the reply being spoken is ignored as an echo.

## Requirements

| ID | Requirement |
|---|---|
| P1 | Double-tap Option opens Pilot. The same shortcut, the stop button, or Esc twice stops it |
| P2 | Voice only. The panel sits at the top of the screen with the microphone on, and replies are spoken and shown |
| P3 | Press, click, drag, scroll, type, use shortcuts, open apps and URLs across apps |
| P4 | Actions start before the model finishes its response |
| P5 | Tasks start while the user is still talking, and new instructions join a running task |
| P6 | Moving the mouse, clicking or typing pauses Pilot at once. It continues only when asked |
| P7 | Sending, deleting, buying and similar actions wait for explicit approval. No answer means no |
| P8 | Terminals, password managers, D-Shift itself, secure fields and system permission prompts are never operated |
| P9 | A visible agent cursor, status, circles, boxes, arrows and text appear on screen and stay out of captures |
| P10 | Fastest, Terra and open-model options can be selected |
| P11 | Every run reports time to first action, step latency, tokens and estimated cost |
| P12 | Screenshots and audio are never written to disk |

## Speed targets

| Measure | Target |
|---|---|
| Harness overhead from an action closing in the stream to its execution | under 10 ms at the median |
| Latest frame to encoded JPEG | under 40 ms at the median |
| Instruction to first action, warm, GPT-6.2 Sol Ultrafast | under 1 s at the median |
| Step to step on a responsive app | under 1.5 s at the median |

The first two are measured without a model, by `DShift --pilot-e2e` on a GitHub `macos-15` runner. The debug-build run on December 23, 2026 (UTC) at commit `c1f3ee1` gave:

| Measure | Result |
|---|---|
| Action closed to execution, including the live safety check | 7.9 ms median over 9 actions. Earlier runs gave 5.4 to 10.5 ms, so the target is met narrowly |
| Latest frame to encoded JPEG | 2 ms median over 20 frames of the runner's display |
| Instruction to first action, scripted model with no thinking time | 265 ms median. Earlier runs gave 154 ms to 1 s |

The last two need a real model. GPT-6.2 Sol Ultrafast ran the benchmark's three small tasks on one Mac on December 23, 2026 (UTC). Over the 10 runs that passed:

| Measure | Result |
|---|---|
| Instruction to first action | about 1.25 s median, from 0.85 to 1.5 s. The 1 s target is **missed** |
| Step to step | about 1.4 to 1.5 s median. The target is met |
| Whole task | about 2.5 s median, for about $0.02 |

Eight other runs failed. In the second batch of nine, where the cause was recorded, another app was in front of the test window in all six failures. The cause of the two in the first batch wasn't recorded. The benchmark now stops when that happens. These are tiny tasks, so they say nothing about parity with Skydive. In the runs with timing detail, about 0.4 s of the first action was Pilot reading the screen before it contacted the model. Micro-turns now read it while the user is speaking. The benchmark hasn't been rerun since.

Micro-turns were checked separately on December 23, 2026 (UTC), with the live model, words fed at speaking pace and a simulated desktop. In three requests, the first app opened 0.4 to 0.9 s after its phrase was sent. In the two longer ones that was mid-sentence. A sentence not meant for Pilot caused no action. One run each, without a microphone or real apps.

## Known differences from Skydive

- Perception is a fresh observation per step, not video tokens during generation. Fast games and motion will favor Skydive.
- Input is voice only. Skydive also takes text.
- Speech is transcribed first, so tone and non-speech sounds are lost.
- Echo is filtered by comparing words, not by removing the speaker's sound from the microphone. Talking over a reply with the same words can be ignored.
- The list of words that can't end a phrase is English. Other languages work, but spend more turns.
- Safety relies on local rules and approval. There is no second model reviewing actions. Rules match known apps and labels in ten languages, so an unusual app, an unlabeled button in a browser or a label in another language can be missed.
- Terminals built into editors are recognized from accessibility data. One that exposes none can be missed.
- Steering and Ultrafast access follow OpenAI's documentation and a scripted server. Ultrafast has run against the live API. Steering has not.
- macOS only.

## Build plan

| Part | Contents |
|---|---|
| Contracts | `PilotTypes.swift` |
| Model link | WebSocket and HTTP transports, model profiles, streaming action parser |
| Hands and eyes | Accessibility index, capture stream, input events, safety policy |
| Voice | Microphone capture, speech detection, live transcription, micro-turn phrases, spoken replies |
| Interface | Shared design components, shortcut, panel, agent cursor, annotations, takeover detection |
| Session | Run loop, approval, steering, metrics, integration with the app |
| Proof | Unit tests, a scripted model server and a real app window driven on a disposable macOS runner, then live benchmarks |
