# Pillar for Discord on desktop

Themes, your own themes and backgrounds, plugins, and the Pillar account.
Tested on Discord PTB for Mac; Linux should work but hasn't been tried.

## Install

Quit Discord completely (Cmd+Q on a Mac), then in Terminal:

```bash
git clone https://github.com/adynt8/prism-loader
cd prism-loader/desktop
./install.sh
```

Open Discord again. Pillar is at the bottom of Discord's settings sidebar, and
a small button in the bottom right corner opens it too. Themes apply when
Discord's appearance is dark.

- `./install.sh status` shows where Pillar is installed.
- `./install.sh uninstall` removes it.
- Discord replaces the file Pillar hooks into when it updates itself. If the
  button is gone after an update, run `./install.sh` again.

## What it changes

- Copies `main.js`, `preload.js`, `verify.js` and Pillar's public signing keys to `Prism/loader` in your user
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
| `prism.log` | This launch's log, loader and runtime |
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
