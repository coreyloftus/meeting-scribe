# meeting-scribe

Record a meeting on your Mac, transcribe it **locally** with Parakeet (MLX), then use
Claude to turn it into labelled notes, action items, and key decisions — filed
automatically into Notion and/or a local markdown vault.

- **No virtual audio device, no menu-bar app.** System audio is captured with
  Apple's **ScreenCaptureKit** (macOS 13+) — so there's nothing living in your
  menu bar, and your volume keys keep working. (No BlackHole, no Background Music.)
- **Speaker labels for free.** Your mic and the system audio are recorded to
  separate files, so the transcript is a real `Me:` / `Them:` dialogue.
- **Local transcription.** Audio never leaves your machine for transcription —
  Parakeet runs on-device (Apple Silicon GPU). Only the (text) transcript is sent to Claude.
- **Config-driven.** Model, API keys, prompts, and output destinations all live in
  a `config.json`. Bring your own keys.

---

## How it works

```
            ┌──────────────────────────┐
 system  →  │ bin/syscap (Swift / SCK)  │ →  <stamp>.system.wav  ┐
            └──────────────────────────┘                        │  resample each
            ┌──────────────────────────┐                        │  independently
 mic     →  │ ffmpeg (avfoundation)     │ →  <stamp>.mic.wav     ┘  → 16 kHz mono
            └──────────────────────────┘                        │
                                                                ▼
                                 Parakeet per channel  →  Me: … / Them: … transcript
                                                                ▼
                                  Claude (Anthropic API)  →  slug + action-items summary
                                                                ▼
                                       outputs:  Notion API  +  local markdown
```

---

## Prerequisites

macOS 13 (Ventura) or newer, plus:

```bash
# CLI tools
brew install ffmpeg whisper-cpp switchaudio-osx
xcode-select --install   # provides swiftc to build the helper

# Parakeet (the default engine) downloads its model from Hugging Face on first
# use (~1.2 GB). The whisper models below are only needed for "engine": "whisper".

# A whisper model (English base is a good default; medium is more accurate)
mkdir -p ~/.local/share/whisper-cpp/models
curl -L -o ~/.local/share/whisper-cpp/models/ggml-base.en.bin \
  https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.en.bin

# The silero VAD model — skips silence before decoding, which prevents
# whisper hallucinating text (or [BLANK_AUDIO] loops) during quiet stretches
curl -L -o ~/.local/share/whisper-cpp/models/ggml-silero-v5.1.2.bin \
  https://huggingface.co/ggml-org/whisper-vad/resolve/main/ggml-silero-v5.1.2.bin
```

You'll also need an **Anthropic API key** (<https://console.anthropic.com>), and —
if you want Notion output — a Notion account (connect it from the app's Settings).

---

## Install

```bash
git clone <this repo> meeting-scribe && cd meeting-scribe

# 1. Build the system-audio helper (compiles bin/syscap)
bash scripts/build_helper.sh

# 2. Install the CLI (creates the `scribe` command)
pip install -e . -c constraints.txt   # or: pipx install .

# 3. Create your config and add your keys
scribe config --init      # writes ~/.config/meeting-scribe/config.json
$EDITOR ~/.config/meeting-scribe/config.json

# 4. Sanity-check everything
scribe doctor
```

### Grant Screen Recording permission

ScreenCaptureKit needs **Screen Recording** permission for whatever terminal you
run `scribe` from (Terminal, iTerm, VS Code, …):

> System Settings → Privacy & Security → Screen Recording → enable your terminal,
> then fully quit and reopen it.

The first `scribe start` will fail with a clear message if this isn't granted.

---

## Usage

```bash
scribe start      # begins recording system audio + mic
# … have your meeting …
scribe stop       # stops, transcribes, summarises, and files the notes

# Reprocess a past recording (or any audio file) without re-recording:
scribe process ~/Recordings/meetings/2026-06-13_10-00-00
scribe process ~/Downloads/some-call.m4a
```

`scribe stop` prints where each note landed (markdown path, Notion URL). If
processing fails for any reason, your raw audio is kept — just rerun
`scribe process <base-path>`.

### Using AirPods (or any Bluetooth headset)

When macOS uses a Bluetooth headset's *microphone*, the link drops into
hands-free (HFP) mode and the mic is captured at telephone quality (≤24 kHz).
If `recording.mic_device` is `null`, scribe follows the system default input —
so the moment your AirPods connect, your side of the transcript degrades.

The fix costs nothing: what the *call* uses and what *scribe records* are
independent. Pin scribe to the built-in mic and keep wearing the AirPods:

```jsonc
"recording": { "mic_device": "MacBook Pro Microphone" }
```

Your meeting app keeps using the AirPods both ways; scribe records your voice
acoustically at 48 kHz from the built-in mic. There's no crosstalk — the other
side plays into your headphones, so the room mic only hears you. The one
trade-off: if you walk out of the room, your side goes quiet in the recording.

---

## Desktop app & daemon (Granola-style)

The app (Dock icon + menu-bar badge) and the `scribed` daemon add live status, background
processing, a meetings browser, live in-meeting notes, and one-click pushes.
See `docs/desktop-app-spec.md` for the full design.

```bash
# install python deps for the daemon (+ Google outputs)
.venv/bin/pip install -e ".[daemon,google]" -c constraints.txt

# build & run the app (starts the daemon itself if needed)
bash scripts/build_app.sh --install
open /Applications/MeetingScribe.app

# or drive everything from the CLI — it talks to the daemon when it's running
scribe daemon serve            # foreground daemon (dev)
scribe daemon install          # launchd LaunchAgent (see note below)
scribe daemon status
scribe list                    # meetings index, statuses, output links
scribe process <meeting-id>    # reprocess via the daemon (background job)
scribe start --local           # bypass the daemon entirely (original behavior)
```

- **Live notes:** while recording, type rough bullets in the app's notes pane —
  they're saved next to the audio (`<base>.notes.md`) and woven into the Claude
  summary as high-signal anchors. Edit notes later + **Reprocess** to re-summarize.
- **Everything is rebuildable:** the SQLite index at
  `~/.local/state/meeting-scribe/meetings.db` is a cache over the recordings
  dir + markdown notes; delete it and the daemon re-scans on next start.
- **API:** `http://127.0.0.1:48237/v1/…` with `Authorization: Bearer
  $(cat ~/.local/state/meeting-scribe/daemon.token)`; SSE stream on `/v1/events`.
- **launchd caveat:** under `scribe daemon install`, macOS folder-privacy
  prompts can't appear (the daemon may not be able to read your recordings
  folder). Prefer letting the app start the daemon, or grant Python
  Full Disk Access if you want the LaunchAgent.

### Google Docs & Drive outputs

In Settings → Integrations, click **Connect Google** and approve access in your
browser. Release packages can include the shared Meeting Scribe desktop OAuth
client. Users do not need a Google Cloud project. `scribe google connect` uses
the same client and browser flow.

Maintainer setup: create a Google Cloud OAuth client of type **Desktop app**,
enable the Drive API, and configure the consent screen for external users.
Download its JSON to `meeting_scribe/google_oauth_client.json` before building
the Python distribution. The package includes this file; git ignores it.
Desktop client credentials are public application identifiers, not server secrets.
Never use a Web application client JSON here. Release builds must include the
Python package with this file; rebuilding only the Swift app does not supply it.
Publish the Google consent app and complete any required Google verification
before distributing it beyond test users.

Google uses a local browser callback supported for desktop apps, with PKCE.
It does not need a LoftusLogic callback. Notion already uses the hosted broker
in `broker/`; that broker can move to LoftusLogic by registering its exact
`/api/notion/callback` URL and updating `NOTION_REDIRECT_URI` and
`DEFAULT_BROKER_URL` together. This requires server routes, not a static page.

For development or a custom Google client, expand **Advanced: use your own
Google OAuth client** in Settings, or set `google.client_id` and
`google.client_secret` in config. Environment variables override those values.
Complete explicit credentials take precedence over the bundled client. Partial or
blank credentials fall back to the bundle. Use **Use shared Google client** under
Advanced to clear saved custom credentials; remove environment overrides separately.

In Settings → Integrations, choose **Use a Meeting Scribe folder**. The app creates
it in My Drive, or reuses a matching folder it can access. This saves the Drive
folder ID without enabling uploads. Google Docs keeps its separate folder setting.

Choose **Summary**, **Full transcript**, and/or **Full recording (FLAC)**, these choices save immediately. Enable **Google Drive** under **Upload automatically
after processing** to send those files after each meeting is transcribed and summarized.
You can also push a processed meeting manually using the same choices.

Summaries and transcripts are separate files. Audio uploads include each captured
channel as a separate FLAC file. WAV sources are converted temporarily without
deleting the originals. Audio uploads are off by default. Upload failures appear
in the meeting's output result; local transcripts and recordings remain available.
Retrying a push creates new files, including files that succeeded on an earlier attempt.

The config keys are `outputs.gdrive.summary`, `transcript`, and `recording`.
In the app, Drive uploads run as a separate queued job after the summary is saved
and local compression finishes. The queue is serial, so an active upload still delays
later jobs. Interrupted uploads can be retried with a manual push.

The `enabled` key controls automatic uploads; `folder_id` controls their destination.
An empty folder ID uploads to My Drive. Existing Drive users receive separate summary
and transcript files by default. Google Docs output remains a combined native document.

---

## Configuration

`config.json` is discovered in this order: `$MEETING_SCRIBE_CONFIG`, then
`./config.json`, then `~/.config/meeting-scribe/config.json`. Secrets can live in
the file **or** in the environment (`ANTHROPIC_API_KEY`, `NOTION_TOKEN` — env wins).

```jsonc
{
  "anthropic": {
    "backend": "api",                    // "api" (key) or "claude_cli" (local Claude Code)
    "api_key": "",                       // or set ANTHROPIC_API_KEY  (backend "api" only)
    "claude_cli": "claude",              // command to run            (backend "claude_cli" only)
    "model": "claude-haiku-4-5-20251001",// haiku = cheap/fast; sonnet/opus = higher quality
    "max_tokens": 4096
  },
  "recording": {
    "dir": "~/Recordings/meetings",
    "capture_system_audio": true,
    "capture_mic": true,
    "mic_device": null                   // null = current default input; or "MacBook Pro Microphone"
  },
  "transcription": {
    "engine": "parakeet",                // or "whisper" (whisper.cpp)
    "parakeet_model": "mlx-community/parakeet-tdt-0.6b-v2",
    "whisper_cli": "whisper-cli",
    "whisper_model": "~/.local/share/whisper-cpp/models/ggml-base.en.bin",
    "language": "auto",
    "threads": 8,
    "speaker_labels": true,
    "me_label": "Me",
    "them_label": "Them"
  },
  "prompts": {
    "slug": "…",                          // customise the filename/title slug prompt
    "summary": "…"                        // customise the summary/action-items format
  },
  "outputs": {
    "markdown": { "enabled": true,  "dir": "~/Documents/meeting-transcripts" },
    "notion":   { "enabled": false, "token": "", "database_id": "",
                  "title_property": "Name", "date_property": "Date" }
  }
}
```

### Which Claude backend? (billing)

`anthropic.backend` chooses how the summary is generated:

- **`"api"`** — calls the Anthropic API with `anthropic.api_key` (or `ANTHROPIC_API_KEY`).
  Billed as **pay-as-you-go API usage** at console.anthropic.com, separate from any
  Claude.ai subscription. This is the portable option — anyone with a key can run it.
- **`"claude_cli"`** — shells out to your local **`claude`** command (Claude Code) with
  `claude -p`. It runs against **whatever that CLI is logged in with** — so if you're
  signed into Claude Code on a Pro/Max plan, this uses your **subscription** instead of
  API credits, and no API key is needed. For this backend, set `model` to a Claude Code
  alias (`haiku`, `sonnet`, `opus`) or a full model ID.

Either way, only the text transcript is sent to Claude — never the audio.

### Notion setup

1. In the app, open **Settings → Integrations → Notion → Connect Notion**.
2. Approve access in the browser. Choose **Duplicate template** to get a ready
   "Meeting Scribe Notes" database — Meeting Scribe selects it for you and you're done.
   Or select an existing database of yours on the Notion page instead.
3. If you picked your own database, choose it from the **Database** menu in Settings.

From the CLI, `scribe notion connect` does steps 1–2; pick the database in the app.
To share more pages later, click **Connect Notion** again and select them.

One-click connect goes through a small hosted broker (`broker/`) that holds the
Notion OAuth client secret. It defaults to `https://notion-broker.vercel.app`;
override with `notion.broker_url` in config (or `MEETING_SCRIBE_BROKER_URL`).

#### Manual setup (advanced)

1. Create an internal integration at <https://www.notion.com/my-integrations> and
   copy its token (`ntn_…` / `secret_…`).
2. Open the target database → **⋯ → Connections → add your integration**.
3. Copy the database ID from its URL
   (`notion.so/<workspace>/<DATABASE_ID>?v=…`).
4. Set `outputs.notion.enabled: true`, fill in `token` and `database_id`, and make
   sure `title_property` / `date_property` match your database's column names.
   In the app these fields are under **Advanced: use an internal integration token**.

The Notion writer talks to the Notion REST API directly — it does **not** depend on
Claude Code or any MCP server, so it's fully portable.

---

## AirPods (and other Bluetooth headsets)

When AirPods are used as a **microphone**, macOS switches them into Bluetooth
hands-free (HFP) mode — which drops everything to 24 kHz and noticeably degrades
audio quality. Because meeting-scribe captures system audio via ScreenCaptureKit
(not the AirPods mic), the fix is simple: **set your input to the built-in
MacBook microphone and leave AirPods as output only.** Your AirPods stay in
high-quality A2DP mode and the mic stays at full quality.

`scribe` will warn you after a recording if it detects the mic was captured below
32 kHz.

---

## Troubleshooting

| Symptom | Fix |
|---|---|
| `System-audio helper exited immediately` | Grant Screen Recording permission to your terminal, then restart it. |
| `swiftc: ... SDK is not supported by the compiler` | Your Command Line Tools are out of date/mismatched. `softwareupdate -i "Command Line Tools for Xcode <version>"` (or reinstall via `xcode-select --install`), then re-run `scripts/build_helper.sh`. |
| `whisper model not found` | Download a `ggml-*.bin` model and point `transcription.whisper_model` at it. |
| System channel is silent | Make sure something was actually playing through your **system output** during the meeting. |
| Other person sounds slow / underwater | Shouldn't happen anymore — but if it does, you're on an old recording; re-record. The new pipeline resamples each channel independently. |

---

## Project layout

```
helper/syscap.swift        ScreenCaptureKit system-audio capture (compiles to bin/syscap)
scripts/build_helper.sh    Builds the helper
scripts/build_app.sh       Builds MeetingScribe.app (SwiftUI app)
scripts/make_icon.sh       Regenerates app/Resources/AppIcon.icns
app/                       SwiftUI app: Dock icon, menu-bar badge, meetings window, live notes
broker/                    Stateless Vercel broker for Notion OAuth (holds the client secret)
meeting_scribe/
  cli.py                   `scribe` entry point (daemon-aware; --local fallback)
  client.py                HTTP client for the daemon (used by the CLI)
  recorder.py              Starts/stops the two capture processes; session state
  audio.py                 ffmpeg resample + level/quality checks (the bug fix lives here)
  transcribe.py            Parakeet/whisper.cpp per-channel + Me/Them speaker labelling
  llm.py                   Anthropic API: slug + summary (+ user-notes weaving)
  process.py               Pipeline stages: transcribe → summarise → write outputs
  outputs/                 Plugin registry: markdown, notion, gdrive, gdocs
  integrations/            google_auth.py (desktop OAuth + Drive upload), notion_auth.py (Notion OAuth via broker/)
  daemon/                  scribed: FastAPI server, SQLite index, job queue, SSE, launchd
config.example.json        Template config
```

---

## Privacy

Audio is transcribed entirely on your machine. Only the resulting **text**
transcript is sent to the Anthropic API (for the summary) and, if enabled, to
Notion. Nothing is uploaded unless you configure an output that does so.

If you connect Google and turn on the Google Drive output, Meeting Scribe saves the
items you choose (summary, transcript, audio recording) to your own Google Drive.
The Google Docs output saves the notes as a document there. Meeting Scribe can only
access Drive files it created or that you opened with it, and it reads your email
address to show which account is connected. The sign-in token is stored on your Mac.
