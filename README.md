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
| `src/storage.ts` | `fetch` to `https://prism.local/fs/…` (GET/PUT/DELETE) with in-memory fallback; `createKVStore` |
| `src/plugins.ts` | Loads `plugins.json`, per-plugin scoped API, start/stop/enable/disable/install/uninstall/reload |
| `src/index.ts` | Installs the Metro hook synchronously, exposes `globalThis.prism`, starts plugins |
| `plugins/accent-text` | Example cosmetic plugin |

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

## Storage layout

- `config.json` — `{ devServer?, safeMode? }`
- `plugins.json` — `{ version: 1, plugins: [{ manifest, enabled, dev? }] }`
- `plugins/<id>.js` — cached plugin code
- `plugins/<id>/settings.json` — plugin settings
