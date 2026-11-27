# Prism

A cosmetic Discord client mod for iOS. This repo is the JS plugin runtime that
runs inside Discord's Hermes engine.

**Scope:** cosmetic/UI plugins and themes only. Prism never reads, stores or
sends Discord tokens or credentials, and does no self-botting, automation or
scraping. We ship the dylib and patch script, never prepatched IPAs.

## Layout

| File | What it does |
| --- | --- |
| `src/logger.ts` | `nativeLoggingHook` or console, 500-entry ring buffer, scoped loggers |
| `src/metro.ts` | Wraps Metro's `__d`; `find` / `findAll` / `findModule` / `waitFor` / `subscribe` over initialized modules (also checks `.default`) |
| `src/filters.ts` | `byProps`, `byDisplayName`, `byName`, `byStoreName` |
| `src/patcher.ts` | Stackable `before` / `after` / `instead`, clean unpatch, errors logged not thrown, `createScopedPatcher` |
| `src/storage.ts` | `fetch` to `https://prism.local/fs/read|write|delete|exists|list/…` with in-memory fallback; `createKVStore` |
| `src/plugins.ts` | Loads `plugins.json`, per-plugin scoped API, start/stop/enable/disable/install/uninstall/reload |
| `src/index.ts` | Installs the Metro hook synchronously, exposes `globalThis.prism`, starts plugins |
| `plugins/accent-text` | Example cosmetic plugin |
| `native/` | iOS loader dylib (Objective-C, Foundation only); see below |
| `scripts/embed.mjs` | Release build of the runtime as a C header, embedded in the dylib |

## Commands

```bash
npm install
npm run typecheck
npm run build        # dist/prism.js + dist/plugins/*
npm test             # build + Node smoke test with a fake Metro runtime
npm run serve        # watch + serve dist/ on 0.0.0.0:4040
```

`npm run serve` bakes `http://<your LAN IP>:4040` into the runtime it serves,
so a phone on the same Wi-Fi syncs `/plugins.json` from your machine on boot.
Set `PRISM_HOST` to override the detected IP.

## Hermes constraints

Bundles are esbuild IIFEs targeting `es2016` with `supported: { class: false }`,
so any `class` syntax (ours or a dependency's) fails the build. Async functions
are lowered to generators.

## Writing a plugin

`plugins/<id>/manifest.json` (id must match the folder) and `plugins/<id>/index.ts`:

```ts
import type { PluginDefinition } from "../../src/plugins";

const plugin: PluginDefinition = {
  async start({ metro, filters, patcher, logger, storage, active }) {
    const Thing = await metro.waitFor(filters.byProps("someExport"));
    patcher.after(Thing, "someExport", (args, ret) => ret);
  },
};
export default plugin;
```

Everything done through `api.patcher` and `api.metro.subscribe` is undone on
stop. Check `api.active` after any `await` in `start()`.

## Native loader (`native/`)

`Prism.dylib` loads the runtime into React Native before Discord's bundle and
serves `https://prism.local` to it. Build on a Mac with Xcode and Node:

```bash
npm install
make -C native          # native/build/Prism.dylib (iOS arm64, warnings are errors)
make -C native test     # router + URL protocol tests on the Mac
```

CI (`.github/workflows/ci.yml`) runs the same build and tests on a macOS
runner and uploads the dylib as an artifact.

How it works:

- **Hooks.** `-[RCTInstance _loadScriptFromSource:]` (bridgeless, Discord 355)
  and `-[RCTCxxBridge executeApplicationScript:url:async:]` (bridge fallback).
  Each calls the original with Prism's script, then with Discord's, once per
  instance. If React Native isn't loaded yet when the dylib starts, hooks go
  in as soon as its image appears.
- **Bundle source**, first that works: `devServerURL` from `config.json`
  (`<url>/prism.js`, 3 s timeout) → cached `Documents/Prism/prism.js` → the
  copy embedded at build time. If `bundleURL` is set, the cache is refreshed
  from it in the background on every launch, for the next launch.
- **`https://prism.local`** via an `NSURLProtocol`, also added to the default
  and ephemeral `NSURLSessionConfiguration` so React Native's `fetch()` sees it:
  `GET /info`, `GET /fs/read/<p>`, `PUT|POST /fs/write/<p>`,
  `DELETE|POST /fs/delete/<p>`, `GET /fs/exists/<p>`, `GET /fs/list[/<p>]`.
  Paths are confined to `Documents/Prism`: `..`, NUL, backslashes and any
  symlink on the way are refused, and the loader's own `config.json` and
  `prism.js` are read-only from JS.
- **Logs** start with `[Prism]` (Console.app, or `idevicesyslog | grep Prism`).

`Documents/Prism/config.json` (a template is written on first launch):

```json
{
  "enabled": true,
  "devServerURL": "http://192.168.1.20:4040",
  "bundleURL": "https://example.com/prism.js"
}
```

`enabled: false` turns Prism off without reinstalling. `bundleURL` must be
https; `devServerURL` may be plain http, which needs the app to allow it under
App Transport Security (the loader logs when ATS blocks it).

## Storage layout

All paths below are relative to `Documents/Prism`.

- `config.json` — native loader config (read-only from JS)
- `prism.js` — cached runtime bundle (read-only from JS)

- `runtime.json` — `{ devServer?, safeMode? }`
- `plugins.json` — `{ version: 1, plugins: [{ manifest, enabled, dev? }] }`
- `plugins/<id>.js` — cached plugin code
- `plugins/<id>/settings.json` — plugin settings
