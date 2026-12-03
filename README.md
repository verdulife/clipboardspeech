# ClipboardSpeech

Read whatever is in your clipboard out loud, through [Speechify](https://platform.speechify.ai),
on an Omarchy/Hyprland desktop. No window, no interface: press a key and it speaks in about
150 ms.

```
ALT + X   speak the clipboard (pressing it again restarts)
ALT + C   pause / resume
```

Optional summarisation, player-side speed control, a bar panel with your remaining quota, and a
single-slot cache so replaying the same text costs nothing.

## How it works

1. `wl-paste` reads the clipboard.
2. `normalize_text` collapses indentation, hard-wrapped lines and invisible marks — same words,
   fewer billed characters.
3. Optionally the text is summarised (OpenCode, falling back to codex) when it is long.
4. The text goes to `POST /v1/audio/stream`. Speechify answers with **chunked mp3**; `curl
   --no-buffer` hands it straight to `mpv`, so audio starts with the first byte instead of waiting
   for the whole file. Input beyond 19,000 characters is split into sequential requests inside the
   same pipeline, so the audio stays continuous.
5. `mpv` exposes an IPC socket, which is what makes pause and cancel work while streaming.

Measured on this machine with a 5,500-character text: **158 ms to first sound** while streaming,
against 9.6 s if the mp3 is buffered first. Speechify synthesises roughly 28× realtime, which is
why buffering costs seconds proportional to the audio length.

## Requirements

- Wayland with Hyprland (uses `wl-clipboard`, `hyprctl` conventions from Omarchy)
- `curl`, `jq`, `mpv`, `socat`, `notify-send` (package group `libnotify`)
- Optional, **only for `SUMMARY=on`**: `opencode` (the default) or `codex`. The summary is not a
  Speechify feature: it runs a local agent CLI, and `opencode` works as a bridge to a free model.
  With neither installed the summary is unavailable — the panel disables the **Resumir** switch,
  greys it and says why, and from the command line the text is read in full with a notice.
- A Speechify API token

On Arch:

```bash
sudo pacman -S jq curl mpv socat libnotify wl-clipboard
```

## Install

```bash
git clone https://github.com/verdulife/clipboardspeech.git ~/Projects/clipboard-speech
cd ~/Projects/clipboard-speech

cp config.example.sh config.sh
chmod 600 config.sh
$EDITOR config.sh          # or leave it and set the token from the bar panel
```

The token can live in `config.sh` (`SPEECHIFY_TOKEN=`) **or** in a `.env.local` next to the script.
Either file is git-ignored; nothing else is needed.

### Keybindings

Add to `~/.config/hypr/bindings.lua` (or wherever you keep your binds):

```lua
o.bind("ALT + X", "Speak clipboard", "/home/YOU/Projects/clipboardspeech/clipboard-speech speak")
o.bind("ALT + C", "Pause / resume speech", "/home/YOU/Projects/clipboardspeech/clipboard-speech pause")
```

Then `hyprctl reload`. Note that a global `ALT + <letter>` bind takes that combination away from
every application; AltGr symbols (`@`, `€`, `#`) are unaffected because AltGr is not Alt.

### Bar panel (optional)

The panel is a Quickshell plugin, so it lives in the shell rather than in a separate process:

```bash
cp -a panel ~/.config/omarchy/plugins/clipboardspeech-panel
omarchy plugin validate panel/
omarchy plugin enable clipboardspeech.panel --section tray
omarchy restart shell
```

The manifest ships with the author's path in `barWidget.defaults.scriptPath`. If your checkout
lives elsewhere, either edit `panel/manifest.json` or set it per widget in
`~/.config/omarchy/shell.json`.

Editing the plugin does **not** hot-reload (the shell watches its own plugin directory, and this
one is a copy): re-copy and `omarchy restart shell` after changes.

## Where it works

| Part | Needs |
|---|---|
| The CLI (`speak`, `pause`, `stop`, `usage`) | Any Wayland compositor with `wl-clipboard`, `mpv`, `socat`, `jq`, `curl` and a notification daemon |
| The bar panel | Omarchy's shell (Quickshell) — it uses `Panel`, `BarIconButton`, `KeyboardPanel` and the kit's controls, so it does **not** load in a plain Hyprland setup |
| The keybindings editor | A Hyprland config at `~/.config/hypr/bindings.lua` using the `o.bind(...)` style |

Tested on Omarchy (Arch + Hyprland + Wayland). Nothing is Omarchy-specific in the script itself.

## Read this before installing

- **A token costs money.** Speechify bills per spoken character (1 USD per 100k). The free tier
  includes 500,000 characters a month with `simba-3.0`/`3.2`, 333,000 with `simba-3.5`. The panel's
  ring shows where you stand.
- **`ALT + <letter>` is global.** Those two binds take the combination away from every application.
  Pick something you do not use; the panel refuses combos another widget already owns.
- **The panel is a copy, not a link.** It lives in `~/.config/omarchy/plugins/`, so editing this
  repo does not update it; re-copy and `omarchy restart shell`.
- **The keybinding editor writes your Hyprland config.** It rewrites a single line, reloads
  Hyprland and restores the file if `hyprctl configerrors` complains, but keep your own backup the
  first time.
- **Summarising needs a local agent CLI.** `SUMMARY=on` shells out to `opencode` (a bridge to a free
  model) or `codex`. OpenCode's free models need no login, so having the binary is enough; if it is
  missing entirely the summary cannot run, and the panel greys the switch with the reason while the
  CLI reads the text whole.
- **The first summary after an idle period is slow** (25–35 s while the free model loads); the
  following ones take 5–8 s. Raise `MIN_CHARS_SUMMARY` if you would rather read text verbatim.
- **What is stored:** the last audio and a truncated hash of its text, nothing else. The token
  lives in a `600` file. See the table further down.
- A panel taller than the screen is not scrollable: keep the sections short if you add to it.

## Usage

From the keybindings, or by hand:

```bash
./clipboard-speech speak          # speak the clipboard
./clipboard-speech pause          # toggle pause
./clipboard-speech stop           # stop and release the audio device
./clipboard-speech usage          # credit, month spend, characters billed
./clipboard-speech usage --since 2026-12-01T00:00:00Z --until 2026-12-02T00:00:00Z
./clipboard-speech state          # JSON for the panel: settings, voices, quota
./clipboard-speech voices es      # voices of a language (es-ES for one region only)
./clipboard-speech set speed 1.25 # write a setting
./clipboard-speech set summary on
./clipboard-speech set voice bernat
printf 'sk_...' | ./clipboard-speech set-token   # validated, then saved with mode 600
./clipboard-speech keys                          # the current chords, read from bindings.lua
./clipboard-speech set-key speak 'ALT + Y'       # rewrites that bind and reloads Hyprland
DRY_RUN=1 ./clipboard-speech speak               # print what would be spoken, no network
TIMING=1 ./clipboard-speech speak                # report synthesis timings
DEBUG=1 ./clipboard-speech speak                 # report normalisation savings too
```

## Keybindings from the panel

The panel's **Configura los botones** section edits the two chords in
`~/.config/hypr/bindings.lua` directly. `set-key` refuses a chord without a modifier, a key it
does not recognise, or one another widget already owns (checked against `hyprctl binds`), rewrites
only the matching line, reloads Hyprland and **rolls the file back** if `hyprctl configerrors`
reports anything.

## Settings

`config.sh` holds the manual defaults; `settings.conf` is written by the bar panel and wins,
because it is sourced after. Neither is ever written by the panel except `settings.conf`.

| Variable | Default | Meaning |
|---|---|---|
| `SPEECHIFY_TOKEN` | empty | API token (also read from `.env.local`) |
| `VOICE_ID` | `vega` | Voice id from `GET /v1/voices` |
| `MODEL` | `simba-3.0` | `simba-3.0`, `simba-3.2`, `simba-3.5` |
| `LANGUAGE` | empty | `es-ES`, `en-US`… empty lets the voice's locale decide |
| `SUMMARY` | `off` | Summarise long text before speaking |
| `MIN_CHARS_SUMMARY` | `400` | With `SUMMARY=on`, shorter text is read verbatim |
| `NORMALIZE` | `on` | Collapse whitespace and invisible marks before billing |
| `TEXT_NORMALIZATION` | `true` | Let Speechify turn figures and dates into words |
| `MPV_SPEED` | `1` | Playback speed (0.5–2.0), applied by the player |
| `MPV_CACHE` | `--cache=no` | Set `--cache=yes` if you hear stutters |
| `FREE_QUOTA_CHARS` | by model | Characters your plan includes, for the ring. `0` hides it |
| `APP_NAME` | `ClipboardSpeech` | Name shown by notifications |
| `NOTIFY_ICON` | `audio-volume-high` | Notification icon |
| `OPENCODE_MODEL` | `opencode/deepseek-v4.1-flash-free` | Model used for summaries |
| `SUMMARY_TIMEOUT` | `25` | Seconds before falling back to codex |

The catalogue has ~1,100 voices across 45 languages. `es` groups every Spanish variant (5 in
`es-ES`, 47 in `es-MX`); `es-ES` filters one region.

## Cost

Speechify bills **per spoken character**, the same rate in every language: 1 USD per 100,000
characters on the free tier, which includes 500,000 characters a month with `simba-3.0`/`3.2`
(333,000 with `simba-3.5`).

Two things keep the bill down: replaying a cached text costs **zero**, and `NORMALIZE=on` strips
characters nobody hears (measured 118 → 94 on a deliberately dirty paste).

`./clipboard-speech usage` reads `GET /v1/workspaces/current/balance` and
`GET /v1/workspaces/current/usage?group_by=model`. Both need a key with `billing:read`, or an
unrestricted key; a key pinned to a project gets `403`.

## What it stores

| Path | Contents | Lifetime |
|---|---|---|
| `~/.cache/clipboard-speech/last.mp3` | Last audio | Replaced when you speak something else |
| `~/.cache/clipboard-speech/last.key` | First 16 hex of a sha256 of that text | Same |
| `~/.cache/clipboard-speech/usage.state` | Month and characters billed | Refreshed silently |
| `~/.cache/clipboard-speech/voices.json` | Cached voice catalogue | One day |
| `/run/user/1000/clipboard-speech/` | IPC socket, pidfile, partial audio | Deleted when playback ends |

One slot only: **the text you speak is never stored**, just a truncated hash of it. Pausing
touches no file. A failed synthesis leaves the previous audio intact.

Delete everything with `rm ~/.cache/clipboard-speech/last.*`.

## Troubleshooting

- **Nothing sounds**: check the token; API errors surface as a notification and on stderr.
- **Slow start**: that is the summary. The first call after an idle period can take 25–35 s while
  the free model loads; the following ones take 5–8 s. Raise `MIN_CHARS_SUMMARY` to summarise less.
- **Stutters**: `MPV_CACHE=--cache=yes`.
- **`usage` answers 403**: the key lacks `billing:read`; create an unrestricted one.
- **The panel icon shows nothing or is misplaced**: the widget is sized by its implicit size; if you
  rewrite `Panel.qml`, keep `implicitWidth/implicitHeight` bound to the button.
- **Live photo of the quota**: the meter trails real traffic by up to a minute, so two reads in a
  row can disagree. That is normal.

## License

MIT. See [LICENSE](LICENSE).
