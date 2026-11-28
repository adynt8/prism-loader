# Pillar for Discord on desktop (Mac, Windows, Linux)

Themes, your own themes and backgrounds, plugins, and the Pillar account.
Works with Discord Stable, PTB and Canary, side by side; they share one Pillar
folder, so your themes and plugins are the same in each. Tested on Discord PTB
for Mac; Linux should work but hasn't been tried.

## Install

In Terminal:

```bash
curl -fsSL https://getpillar.dev/mac.sh | bash
```

It quits Discord if it's open, installs Pillar, and opens Discord again.
Pillar is at the bottom of Discord's settings sidebar.

- `curl -fsSL https://getpillar.dev/mac.sh | bash -s status` shows where Pillar is installed.
- `curl -fsSL https://getpillar.dev/mac.sh | bash -s uninstall` removes it.

On Windows, in PowerShell:

```powershell
irm https://getpillar.dev/win.ps1 | iex
```

It closes Discord if it's open, installs Pillar, and opens Discord again. To
remove it: `powershell -ExecutionPolicy Bypass -File "$env:APPDATA\Prism\loader\install.ps1" uninstall`.
A scheduled task, "Pillar repair", puts the line back after Discord updates
(at sign-in and every fifteen minutes, with no window); it downloads nothing,
needs no administrator rights, and uninstall removes it. Windows support is
early: it's tested on Windows by the `Windows` workflow, including the real
Discord apps, but not yet by a person.

`mac.sh` and `win.ps1` download the files below from a fixed commit of this repository and
check each one's fingerprint before running anything, so a change here alone
can't change what it installs. From a copy of this repository,
`desktop/install.sh` does the same job.

Discord replaces the file Pillar hooks into when it updates itself. On a Mac,
a small launch agent (`dev.getpillar.repair`) checks every ten minutes and puts
the line back; it never downloads anything, and uninstall removes it. On Linux,
run the installer again after an update.

## What it changes

- Copies `main.js`, `preload.js`, `verify.js`, `install.sh` and Pillar's public signing keys to `Prism/loader` in your user
  Application Support folder (`~/.config` on Linux).
- Adds one line to `discord_desktop_core/index.js`, a small loader file
  Discord keeps in your user folder. `Discord.app` is not modified.

It doesn't touch Discord's security settings, requests or cookies, and
nothing in it reads your token or acts as you.

## If something's wrong

Everything is in the `Prism` folder next to Discord's own data folder
(`~/Library/Application Support/Prism` on a Mac):

| File | What it is |
| --- | --- |
| `prism.log` | The log, from every Discord that has Pillar; each line says which (`[stable]`, `[ptb]`, `[canary]`) |
| `repair.log` | Each time the line was put back after a Discord update |
| `config.json` | `enabled`, `bundleURL`, `devServerURL` |
| `prism-desktop.js` | The runtime saved from the last download |
| `update-state.json` | The newest signed build accepted; older ones are refused |
| `data/status.json` | What worked this launch |
| `data/debug/` | Written by **Export diagnostics** in the Pillar panel |

Set `"enabled": false` in `config.json` to turn Pillar off without
uninstalling.

## How it works

`main.js` runs in Discord's main process before Discord's own core. It
downloads the desktop runtime (`prism-desktop.js` from `adynt8/prism-builds`,
falling back to the saved copy), registers `preload.js` as an extra preload
script, and answers its requests: the runtime's code, files inside
`Prism/data`, and plain https GETs for the theme store.

`preload.js` runs in Discord's window beside Discord's own preload, exposes
that small bridge to the page, and runs the runtime before Discord's scripts.
Only Discord's own page, top frame, is answered.
