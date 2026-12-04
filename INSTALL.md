# Install Clipboard Speech

This file is for a coding agent acting on a human's machine, and for a human who wants the same
five steps as raw commands. Read it top to bottom; every step says what to run, what success looks
like, and what to do when it fails.

Expected target: Arch + Wayland + Hyprland, with Omarchy's shell for the optional bar panel.

## Ground rules

- **No `sudo` from the agent.** Missing packages are reported, and the human runs the `pacman` line.
  Everything this project needs lives in the user's home.
- **Never echo the token.** Do not put it in argv, logs, shell history or a commit. It goes through
  stdin or `SPEECHIFY_TOKEN`, and the CLI writes it to `.env.local` with mode `600`.
- **Never overwrite an existing `config.sh`.** It holds the human's settings and token. The
  installer creates it only when it is missing.
- **Do not hand-edit `bindings.lua`** when the installer can do it: it appends idempotently,
  reloads Hyprland and rolls the file back if `hyprctl configerrors` reports anything.
- **One checkout, one path.** Any location works; the installer records the absolute path in the
  panel manifest. Do not move the checkout afterwards without re-running the installer.

## Step 1 — Check the environment

```bash
echo "$XDG_SESSION_TYPE"            # expect: wayland
command -v hyprctl omarchy          # hyprctl required, omarchy only for the panel
grep '^ID=' /etc/os-release         # expect: ID=arch
```

`hyprctl` missing means the keybinding step cannot be applied or reloaded: stop and report it.
`omarchy` missing means plain Hyprland: pass `--no-panel` and tell the human the panel is
Omarchy-only.

## Step 2 — Clone to a stable path

```bash
git clone https://github.com/verdulife/clipboardspeech.git ~/Projects/clipboard-speech
cd ~/Projects/clipboard-speech
```

Any path is fine, but pick one and keep it: keybindings and the panel manifest will point at it.

## Step 3 — Preview the plan

```bash
./install.sh --dry-run
```

Read the output to the human. It prints the dependency check, the files it would create or keep,
the two bind lines and the panel actions, and writes nothing. If it reports missing packages, have
the human run the printed line (on a non-Arch system, translate it yourself):

```bash
sudo pacman -S jq curl mpv socat libnotify wl-clipboard
```

Then run the dry run again; it must come back clean.

## Step 4 — Ask for the Speechify token

Ask the human for a token from <https://platform.speechify.ai>. It may be `sk_...`; they can also
decide to skip it and add it later.

Preferred, nothing valuable in argv or in the transcript:

```bash
read -rsp 'Speechify token: ' SK; echo
printf '%s' "$SK" | ./install.sh
unset SK
```

Non-interactive equivalent, only if the token is already in a variable `$SK`:

```bash
printf '%s' "$SK" | ./install.sh
```

The installer takes no token argument, on purpose: argv shows up in `ps` and stays in the shell
history. A script that already holds the token in its environment can pass it that way instead:

```bash
SPEECHIFY_TOKEN="$SK" ./install.sh
```

Without a token the install still completes: the script lists `./clipboard-speech set-token` as
pending -- it reads the token from stdin, so it never reaches argv or the history -- and speech
answers `401` until then.

## Step 5 — Install

```bash
./install.sh
```

What it does, in order: dependency gate → `config.sh` (mode `600`, created only if missing) → token
validation and `.env.local` (mode `600`) → the two `o.bind(...)` lines in
`~/.config/hypr/bindings.lua` + `hyprctl reload` with rollback → the panel copied to
`~/.config/omarchy/plugins/clipboardspeech-panel`, `scriptPath` pointed at this checkout, validated,
enabled in the `tray` section, shell restarted. A panel that does not validate is taken back out
and the previous one put back before anything else happens.

Useful variants: `--no-panel`, `--no-keys`, `--no-restart`, `--section <name>`.

Re-running it is safe: binds are not duplicated, a bind left over from an older checkout is
repointed at this one, `config.sh` is kept, and the panel directory is replaced instead of nested.

**There is no daemon and no service to enable.** Nothing stays resident: playback is an `mpv`
process that ends with the audio. Persistence after a reboot comes from the bindings file Hyprland
reads and from the panel the Omarchy shell loads. Do not create a `systemd --user` unit for this.

## Step 6 — Verify

```bash
./clipboard-speech keys
# {"speak":"ALT + X","pause":"ALT + C","file":"/home/<you>/.config/hypr/bindings.lua"}

jq -r .barWidget.defaults.scriptPath \
   ~/.config/omarchy/plugins/clipboardspeech-panel/manifest.json
# the absolute path of this checkout

hyprctl configerrors      # expect empty
```

Then, with some text in the clipboard copy:

```bash
DRY_RUN=1 DEBUG=1 ./clipboard-speech speak
# prints the normalised text, no network, no audio; it also reports
# `normalizado: <before> -> <after> caracteres (<n> ahorrados)` when
# normalisation actually removed some, as the default `NORMALIZE=on` does

./clipboard-speech usage
# credit and month spend, needs a key with billing:read
```

Finally the real test, with the human present: copy a paragraph and press the speak chord. Expect
speech in well under a second, and `ALT + C` to pause and resume it.

Report to the human: the two chords, the panel section, the character savings the dry run
reported (when normalisation removed any), the quota line, and every item left in the installer's
**Still to do** list.

## Manual equivalence

The same five steps, by hand, if you want to see each one:

| Step | Command | Result |
|---|---|---|
| Settings | `cp config.example.sh config.sh && chmod 600 config.sh` | defaults in place, token file private |
| Token | `./clipboard-speech set-token` (paste the token, then Enter) | validated, `.env.local` written mode `600` |
| Binds | add `o.bind("ALT + X", "Speak clipboard", "/abs/path/clipboard-speech speak")` and the same with `"ALT + C"`, `"Pause / resume speech"`, `... pause`, then `hyprctl reload` | `./clipboard-speech keys` lists both |
| Panel | `mkdir -p ~/.config/omarchy/plugins && cp -a panel ~/.config/omarchy/plugins/clipboardspeech-panel` — if the target exists, remove it first, otherwise you get `clipboardspeech-panel/panel/` | `~/.config/omarchy/plugins/clipboardspeech-panel/manifest.json` exists |
| Panel on | edit `barWidget.defaults.scriptPath` in that copied manifest to the absolute script path, then `omarchy plugin validate ~/.config/omarchy/plugins/clipboardspeech-panel && omarchy plugin enable clipboardspeech.panel --section tray && omarchy restart shell` | the icon appears in the bar |

## Roll back

```bash
# bindings: delete the two binds that run this CLI, in the quoted and the legacy bare form; a
# wrapper such as run-clipboard-speech is left alone
sed -i "/[\"'/]clipboard-speech'\? \(speak\|pause\)\"/d" ~/.config/hypr/bindings.lua && hyprctl reload
rm -rf ~/.config/omarchy/plugins/clipboardspeech-panel && omarchy restart shell
rm -rf ~/.cache/clipboard-speech        # last audio, hash, quota, voice catalogue
```

`config.sh` and `.env.local` are yours: delete them only if the human wants the token gone.

## When something fails

- **`missing executable: .../clipboard-speech`** — the checkout is incomplete; `git pull` and retry.
- **The installer stops on dependencies** — install the printed packages and re-run; nothing was
  written before the gate.
- **`hyprctl reported config errors`** — the bindings file was restored automatically. Check
  `hyprctl configerrors`, and note that a global `ALT + <letter>` may already belong to another
  widget; the panel's chord editor refuses such a chord.
- **Token rejected** — `set-token` validates against the API before saving; check the key at
  <https://platform.speechify.ai> and that it is not pinned to a project (usage needs
  `billing:read`).
- **Panel does not appear** — `omarchy plugin validate` output first, then `omarchy restart shell`.
  The panel is a copy: after `git pull` the installer must run again.
- **`hyprctl reload failed` / `Hyprland has not read the new binds`** — the binds are written but no
  compositor read them (plain TTY, SSH, no running session). It is listed under **Still to do**:
  reload from inside a Hyprland session, then `hyprctl configerrors`.
- **`usage` answers `403`** — the key lacks `billing:read`; create an unrestricted one.
