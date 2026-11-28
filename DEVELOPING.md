# Developing the Pillar loader

This repository is the part of Pillar that gets Pillar into the app:

- `native/` builds `Prism.dylib`, which loads the Pillar runtime into Discord's
  React Native before Discord's own code.
- `tools/prism-patch.py` is the script people run on their own decrypted IPA
  to add the dylib.
- `desktop/` is the loader for Discord on a computer: an installer and two
  small Electron scripts. See [desktop/README.md](desktop/README.md).

The runtime itself (`prism.js`) is built in `adynt8/prism` and published to
`adynt8/prism-builds`. Plugins and themes are in `adynt8/prism-store`; the
website is `adynt8/prism-site`.

**Scope, for every change:** never read, store or send Discord tokens or
credentials. Ship the dylib and the patch script, never a prepatched or
decrypted IPA.

## Checks

```bash
python3 tools/test_prism_patch.py  # patcher, against real Mach-O files
make -C native                     # the dylib, warnings are errors (Mac only)
make -C native test                # router + URL protocol (Mac only)
```

CI runs all three and uploads the package as an artifact.

## Releasing

```bash
make -C native package    # native/build/Prism-<version>.zip
```

The zip holds `Prism.dylib`, `prism-patch.py`, the `prism.js` that was
embedded (for `--embed-bundle`) and `README.md`. The version comes from the
`VERSION` file. **Never send a patched or decrypted IPA.** Each person patches
the one they dumped from their own device.

## Signed updates

Both loaders only run a downloaded runtime that comes with a good signature
(`<url>.sig`), made with a key listed in `signing-keys.txt`. The signature
covers the platform, a sequence number and the file's SHA-256, so a build for
the other platform, a changed file, or an older signed build is refused, and
the loader falls back to the copy it already has.

- Builds are signed by the release workflow in `adynt8/prism`, where the
  private key is a repository secret. It is not in `prism-builds`: being able
  to push there is not enough to ship code.
- `signing-keys.txt` is compiled into the dylib and copied next to the
  desktop loader. While it has no keys, loaders accept unsigned builds and
  log that they can't check.
- To add or replace a key, add its line here, release new loaders, and only
  then start signing with it. Keep the old line until installs have updated.
- For developing: `"allowUnsigned": true` in `config.json` lets the
  `devServerURL` build run without a signature. `bundleURL` is always checked.
- The newest build accepted is recorded in `update-state.json`.

## How the loader works

`Prism.dylib` loads the runtime into React Native before Discord's bundle and
serves `https://prism.local` to it. Build on a Mac with Xcode:

```bash
make -C native          # native/build/Prism.dylib (iOS arm64, warnings are errors)
make -C native test     # router + URL protocol tests on the Mac
```

CI (`.github/workflows/ci.yml`) runs the same build and tests on a macOS
runner and uploads the dylib as an artifact.

How it works:

- **Hooks.** `-[RCTInstance _loadScriptFromSource:]` (bridgeless, Discord 355)
  and `-[RCTCxxBridge executeApplicationScript:url:async:]` (bridge fallback).
  Each calls the original three times, once per instance: a one-line prelude
  (`globalThis.__PRISM_NATIVE__` with the loader version and `boot.json`), then
  Pillar's runtime, then Discord's bundle. If React Native isn't loaded yet when the dylib starts, hooks go
  in as soon as its image appears.
- **Bundle source**, first that works: `devServerURL` from `config.json`
  (`<url>/prism.js`, 3 s timeout) → cached `Documents/Prism/prism.js` →
  `Discord.app/Prism/prism.js` (from `prism-patch.py --embed-bundle`) → the
  copy embedded in the dylib at build time (the published `prism.js`,
  downloaded by the Makefile; `make PRISM_JS=<path>` embeds a local one). If `bundleURL` is set, the cache is refreshed
  from it in the background on every launch, for the next launch.
- **`https://prism.local`** via an `NSURLProtocol`, also added to the default
  and ephemeral `NSURLSessionConfiguration` so React Native's `fetch()` sees it:
  `GET /info`, `GET /fs/read/<p>`, `PUT|POST /fs/write/<p>`,
  `DELETE|POST /fs/delete/<p>`, `GET /fs/exists/<p>`, `GET /fs/list[/<p>]`.
  Paths are confined to `Documents/Prism`: `..`, NUL, backslashes and any
  symlink on the way are refused, and the loader's own `config.json` and
  `prism.js` are read-only from JS.
- **Logs** start with `[Prism]`; see [Reading logs](#reading-logs).

`Documents/Prism/config.json` (a template is written on first launch):

```json
{
  "enabled": true,
  "devServerURL": "http://192.168.1.20:4040",
  "bundleURL": "https://example.com/prism.js"
}
```

`enabled: false` turns Pillar off without reinstalling. With no `bundleURL`,
updates come from Pillar's published builds; `"updates": false` turns
updating off. `bundleURL` must be
https; `devServerURL` may be plain http, which needs the app to allow it under
App Transport Security (the loader logs when ATS blocks it).

## Reading logs

Every Pillar line, native and JS, goes to two places:

- **`Documents/Prism/prism.log`**, started fresh each launch, readable in the
  Files app. JS lines get there through `POST https://prism.local/log` once
  `fetch` exists; lines from before that are queued, not lost.
- **The system log**, through `os_log` (subsystem `app.prism`), with Pillar's
  text marked public so Console doesn't show `<private>`.

Native lines start with `[Prism]` and JS lines with `[Prism:<scope>]`, so one
search for `Pillar` catches both. `status.json` in the same folder is a
snapshot of what worked this launch: theme engine, experiments hook,
settings injection (`waiting` → `config-patched` → `section-added`), running
built-ins, plugin count.

In Console.app:

1. Connect the iPhone by USB, unlock it, and tap Trust if asked. If Console
   shows nothing at all for the device, open Xcode → Window → Devices and
   Simulators once to pair it.
2. Pick the iPhone under Devices, click **Start**, search `Pillar`.
3. Force-quit and reopen Discord; Console only shows lines from after Start.

Without a Mac, `idevicesyslog | grep Pillar` (libimobiledevice) does the same.

Lines worth knowing:

| Line | Meaning |
| --- | --- |
| `[Prism] Loader 0.1.0 starting` | The dylib loaded. Missing → the load command or dylib isn't in the app |
| `[Prism] Hooked -[RCTInstance _loadScriptFromSource:]` | Bridgeless hook in place |
| `[Prism] Using … bundle (… bytes)` | Which bundle won (dev server, cache, app, embedded) |
| `[Prism] Dev server … unavailable (…)` | Why the dev server was skipped (timeout, ATS, HTTP status) |
| `[Prism] Injecting … into RCTInstance` | The prelude and runtime were handed to Hermes |
| `[Prism:core] Pillar 0.1.0 loaded` | The JS runtime ran |
| `[Prism:core] Environment ready` | Discord's InitializeCore ran; fetch/timers exist |
| `[Prism:themes] Colour resolver patched` | Themes can work in this build |
| `[Prism:experiments] DeveloperExperimentStore wrapped` | Experiments toggle can work |
| `[Prism:settings] Settings config patched` / `Pillar section added` | The settings section is in place |

If one of the last three never appears, Discord renamed something: tap
**Export diagnostics** (Pillar settings → Help) and look in
`Prism/debug/modules.json` for the new names.

From JS, `fetch("https://prism.local/info")` returns the loader version,
which bundle was injected and from where, and which hooks are installed.
