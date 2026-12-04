# Clipboard Speech

Press a chord and your clipboard is read aloud through [Speechify](https://platform.speechify.ai).
No window, no interface: first sound in about 150 ms.

| Chord | Action |
|---|---|
| `ALT + X` | speak the clipboard (press again to restart) |
| `ALT + C` | pause / resume |

Both binds are global: they take that combination away from every application, so pick chords you do
not use (AltGr symbols are unaffected, and `set-key` refuses a chord another widget already owns).

## Why listen, and when

- **Eyes free, hands busy.** The clipboard fills faster than you can read when you are looking at
  something else: a diff, a terminal, a soldering iron.
- **Long text, short patience.** 3,000 characters is about four minutes of audio you can hear while
  walking; the alternative is four minutes of scrolling.
- **Cheaper than it looks.** Summarising a 3,000-character paste bills about half of it, replaying
  any text bills zero, and `NORMALIZE=on` drops characters nobody hears (measured 118 → 94).

| Situation | What you do |
|---|---|
| A long pull request or issue | Copy the thread, `ALT + X`, listen while you read the diff |
| Article, docs, release notes | Copy, listen at 1.25× away from the screen |
| Your own draft or slide notes | Copy the block, hear whether it reads well |
| Eye strain, tiredness, language practice | Speak instead of reading, at the speed and voice you choose |

## How it works

```mermaid
flowchart LR
  A["wl-paste<br/>clipboard"] --> B["normalize<br/>same words, fewer chars"]
  B --> C{"SUMMARY=on<br/>and text ≥ 400 chars?"}
  C -- yes --> D["local agent CLI<br/>opencode, else codex"]
  C -- no --> E["read verbatim"]
  D --> F["POST /v1/audio/stream"]
  E --> F
  F --> G["chunked mp3<br/>straight into mpv"]
  G --> H["speech<br/>≈150 ms"]
```

`curl --no-buffer` hands each chunk to `mpv` as it arrives, so audio starts with the first byte;
input beyond 19,000 characters is split into sequential requests inside the same player, and `mpv`'s
own IPC socket is what makes pause and stop work mid-stream. Measured here with a 5,500-character
text: **158 ms to first sound**, against 9.6 s if the mp3 were buffered first.

## Summarising: what it saves

The summary is made by a local agent CLI (`opencode` by default, `codex` as fallback), never by
Speechify. Text of **400 characters or more** is summarised (`MIN_CHARS_SUMMARY=400`); below that it
is read verbatim, because summarising a short paste is not worth the wait.

Characters actually spoken, measured with the default prompt on dense technical prose — one run
each, so read them as estimates (`≈`):

| Copied | Spoken after summarising | Saved |
|---|---|---|
| 1,700 | ≈1,190 | ≈ −30 % |
| 2,000 | ≈1,350 | ≈ −32 % |
| 3,000 | ≈1,460 | ≈ −51 % |

```mermaid
pie showData
    title 3,000 characters copied
    "≈1,460 spoken" : 1460
    "≈1,540 not billed" : 1540
```

- The prompt asks for *20–40 % of the original*, but nothing enforces it: dense text lands higher
  and repetitive text can collapse to a tenth. Change the target with `SUMMARY_PROMPT`.
- Longer input does not mean a proportionally longer summary (3,000 → ≈1,460, not 3× of
  1,700 → ≈1,190), so summarising pays off on long text.
- The first summary after an idle period takes 25–35 s while the free model loads, later ones a few
  seconds; on failure or timeout (`SUMMARY_TIMEOUT=25`) the first `FALLBACK_CHARS=2500` characters
  are read instead of nothing.

## Install

### With your agent (recommended)

Paste this into any coding agent working in this repository:

> Read `INSTALL.md` and install Clipboard Speech on my machine. Ask me for the Speechify token when
> you get to that step, and tell me what is still pending at the end.

`INSTALL.md` is written for that: exact commands, what to ask the human, what to verify, how to roll
back. It never runs `sudo`, never prints the token and never overwrites an existing `config.sh`.

### By hand, automated

```bash
git clone https://github.com/verdulife/clipboardspeech.git ~/Projects/clipboard-speech
cd ~/Projects/clipboard-speech
./install.sh --dry-run    # print the plan, write nothing
./install.sh              # apply
```

`install.sh` performs every step the old instructions asked for by hand, and is idempotent: it
checks the dependencies and prints the `pacman` line when one is missing (no `sudo`), creates
`config.sh` mode `600` only if absent, validates the token into `.env.local` mode `600`, appends the
two `o.bind(...)` lines and reloads Hyprland (rolling the file back on `configerrors`), then copies
the panel to `~/.config/omarchy/plugins/`, points its `scriptPath` at your checkout, enables it and
restarts the shell.

Flags: `--dry-run`, `--no-panel`, `--no-keys`, `--no-restart`, `--section <name>`. The token is
never a flag: it comes on stdin, in `SPEECHIFY_TOKEN`, or from the files the CLI already wrote.
Update with `git pull && ./install.sh`: the panel is a copy, so the installer is what refreshes it, and
the keybinding step repoints a bind that still points at an older checkout.

**Nothing is daemonised.** There is no service to enable: playback is an `mpv` process that ends with
the audio, and what survives a reboot are the keybindings (a file Hyprland reads) and the panel
(loaded by the Omarchy shell). A `systemd --user` unit would supervise nothing.

Requirements: Wayland with Hyprland, plus `wl-clipboard` (`wl-paste`), `curl`, `jq`, `mpv`, `socat`
and `notify-send` (`libnotify`). For `SUMMARY=on`, `opencode` (free models, no login) or `codex`.
Plain Hyprland works for the CLI and the binds; the bar panel is Omarchy-only (Quickshell).
`INSTALL.md` has the same five steps as raw commands if you want to see each one.

## Usage

```bash
./clipboard-speech speak          # speak the clipboard (same as no argument)
./clipboard-speech pause          # toggle pause
./clipboard-speech stop           # stop and free the audio device
./clipboard-speech usage          # credit, month spend, characters billed
./clipboard-speech usage --since 2026-12-01T00:00:00Z --until 2026-12-02T00:00:00Z
./clipboard-speech state          # JSON for the panel: settings, voices, quota
./clipboard-speech voices es      # voices of a language
./clipboard-speech set summary on # also: set speed 1.25, set voice bernat
./clipboard-speech set-token      # read a token from stdin, validate, save (mode 600)
./clipboard-speech keys           # the chords currently bound
./clipboard-speech set-key speak 'ALT + Y'   # rewrite that bind and reload Hyprland
DRY_RUN=1 ./clipboard-speech speak           # print what would be spoken, no network
DEBUG=1 ./clipboard-speech speak             # also report normalisation savings
TIMING=1 ./clipboard-speech speak            # report synthesis timings
```

## Settings

`config.sh` holds the defaults; `settings.conf` is written by the bar panel and wins, because it is
sourced after. The panel only ever writes `settings.conf`.

| Variable | Default | Meaning |
|---|---|---|
| `SPEECHIFY_TOKEN` | empty | API token (also read from `.env.local`) |
| `VOICE_ID` | `vega` | Voice id from `voices` |
| `MODEL` | `simba-3.0` | `simba-3.0`, `simba-3.2`, `simba-3.5` |
| `SUMMARY` / `MIN_CHARS_SUMMARY` | `off` / `400` | Summarise long text; shorter is read verbatim |
| `MPV_SPEED` | `1` | Playback speed (0.5–2.0), applied by the player |
| `NORMALIZE` | `on` | Collapse whitespace and invisible marks before billing |

Every other setting, with its default, is listed in `config.example.sh`. The one-shot switches
`DRY_RUN`, `DEBUG` and `TIMING` are shown under Usage, and the token is also read from
`SPEECHIFY_API_KEY` or `TOKEN`.

## What it costs

Speechify bills **per spoken character**, the same rate in every language: 1 USD per 100,000
characters on the free tier. That tier includes 500,000 characters a month with `simba-3.0`/`3.2`
and 333,000 with `simba-3.5`. `usage` reads the balance and the month; both need a key with
`billing:read`.

## What it stores

The last audio and a 16-hex hash of its text in `~/.cache/clipboard-speech/`, plus the voice
catalogue and the quota line — one slot, so the text you speak is never stored. The token lives in a
`600` file. Delete the whole cache with `rm -rf ~/.cache/clipboard-speech`.

## Troubleshooting

- **Nothing sounds**: check the token with `set-token`; API errors surface as a notification.
- **Slow start**: that is the summary loading its model; raise `MIN_CHARS_SUMMARY`.
- **Stutters**: `MPV_CACHE=--cache=yes` in `config.sh`.
- **`usage` answers 403**: the key lacks `billing:read`; create an unrestricted one.
- **Panel icon gone after an update**: `git pull && ./install.sh` (the panel is a copy). For a
  broken install, `./install.sh --dry-run` prints every planned change and writes nothing.

## License

MIT. See [LICENSE](LICENSE).
