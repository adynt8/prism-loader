// Prism desktop loader, main-process half.
//
// Discord's desktop_core/index.js requires this file before Discord's own
// core. It adds one extra preload script to Discord's windows and answers
// that script's requests: the Prism runtime to run, and files inside Prism's
// own data folder. It does not touch Discord's files, cookies, requests or
// security settings.
"use strict";

const electron = require("electron");
const fs = require("fs");
const path = require("path");

const { app, ipcMain, session } = electron;
const { readKeys, verify } = require("./verify");

const LOADER_VERSION = "0.2.2";
const DEFAULT_BUNDLE_URL = "https://raw.githubusercontent.com/adynt8/prism-builds/main/prism-desktop.js";
const FETCH_TIMEOUT_MS = 3000;
const MAX_DOWNLOAD = 5 * 1024 * 1024;
const MAX_LOG = 8 * 1024 * 1024;
// The only places the runtime fetches from: Prism's published files. Any
// script on Discord's page can reach this bridge, so it is not a general
// way to fetch addresses from outside the browser's own rules.
const FETCH_ALLOWED = /^https:\/\/raw\.githubusercontent\.com\/adynt8\/prism-(?:builds|store)\/[A-Za-z0-9._~\/-]+(?:\?[A-Za-z0-9=&._-]*)?$/;

// <Application Support>/Prism: config.json, the cached runtime and the log
// belong to the loader; data/ is what the runtime may read and write.
const ROOT = process.env.PRISM_DATA_DIR || path.join(app.getPath("appData"), "Prism");
const DATA = path.join(ROOT, "data");
const CONFIG = path.join(ROOT, "config.json");
const CACHE = path.join(ROOT, "prism-desktop.js");
const LOG = path.join(ROOT, "prism.log");
const PRELOAD = path.join(__dirname, "preload.js");
// The newest build accepted so far; an older one is refused even if signed.
const STATE = path.join(ROOT, "update-state.json");
// Prism's public signing keys, installed next to this file.
const KEYS = readKeys(path.join(__dirname, "signing-keys.txt"));

// ---------------------------------------------------------------- log

try {
  fs.mkdirSync(DATA, { recursive: true });
  fs.writeFileSync(LOG, "");
} catch (e) {
  console.error("[Prism] Could not prepare " + ROOT + ":", e);
}

function log(line) {
  const text = "[Prism] " + line;
  console.log(text);
  try {
    fs.appendFileSync(LOG, new Date().toISOString() + " " + text + "\n");
  } catch (_) {
    // The log is best effort.
  }
}

// ---------------------------------------------------------------- config

function readConfig() {
  const defaults = { enabled: true, devServerURL: "", bundleURL: DEFAULT_BUNDLE_URL };
  try {
    const parsed = JSON.parse(fs.readFileSync(CONFIG, "utf8"));
    return Object.assign(defaults, parsed && typeof parsed === "object" ? parsed : {});
  } catch (e) {
    if (e.code === "ENOENT") {
      try {
        fs.writeFileSync(CONFIG, JSON.stringify(defaults, null, 2) + "\n");
      } catch (_) {
        // Read-only folder: carry on with the defaults.
      }
    } else {
      log("config.json could not be read (" + e.message + "); using defaults");
    }
    return defaults;
  }
}

const config = readConfig();

function channel() {
  // The app's name, or failing that where it is installed, says which build this is.
  const name = ((app.getName() || "") + " " + (process.execPath || "")).toLowerCase();
  if (name.includes("ptb")) return "ptb";
  if (name.includes("canary")) return "canary";
  if (name.includes("development")) return "development";
  return "stable";
}

// ---------------------------------------------------------------- the runtime bundle

async function download(url, smallest) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), FETCH_TIMEOUT_MS);
  try {
    // GitHub serves raw files from a cache for a few minutes; a changing
    // query string asks for the current one.
    const fresh = url + (url.includes("?") ? "&" : "?") + "t=" + Date.now();
    const res = await fetch(fresh, { signal: controller.signal, redirect: "follow", cache: "no-store" });
    if (!res.ok) throw new Error("HTTP " + res.status);
    const text = await res.text();
    if (text.length > MAX_DOWNLOAD) throw new Error("too large");
    if (text.length < (smallest === undefined ? 1024 : smallest)) throw new Error("only " + text.length + " bytes; not what was expected");
    return text;
  } finally {
    clearTimeout(timer);
  }
}

function lastSeq() {
  try {
    const seq = JSON.parse(fs.readFileSync(STATE, "utf8")).seq;
    return Number.isSafeInteger(seq) && seq > 0 ? seq : 0;
  } catch (_) {
    return 0;
  }
}

/**
 * Downloads a runtime and checks its signature. Throws if it can't be
 * trusted. `dev` marks the developer's own server, which may be unsigned
 * when config.json says "allowUnsigned": true.
 */
async function downloadTrusted(url, dev) {
  const code = await download(url);
  if (dev && config.allowUnsigned === true) {
    log("Running an UNSIGNED build from the dev server (allowUnsigned is on in config.json)");
    return code;
  }
  // No keys means nothing can be checked, so nothing is run. (It used to run
  // the build unchecked.) Run desktop/install.sh again to put the keys back.
  if (!KEYS.length) throw new Error("no signing keys are installed next to the loader, so the build can't be checked");
  let sigText;
  try {
    sigText = await download(url + ".sig", 20);
  } catch (e) {
    throw new Error("no signature could be fetched (" + e.message + ")");
  }
  const result = verify(code, sigText, "desktop", KEYS, lastSeq());
  if (!result.ok) throw new Error("not accepted: " + result.why);
  try {
    fs.writeFileSync(STATE, JSON.stringify({ seq: result.seq }) + "\n");
  } catch (_) {
    // Without the record, an older signed build would be accepted next time; not fatal.
  }
  log("Signature good (build " + result.seq + ")");
  return code;
}

/** First that works: dev server, the published build, the copy saved last time. */
async function loadBundle() {
  if (typeof config.devServerURL === "string" && /^https?:\/\//.test(config.devServerURL)) {
    const url = config.devServerURL.replace(/\/+$/, "") + "/prism-desktop.js";
    try {
      return { code: await downloadTrusted(url, true), source: "dev server" };
    } catch (e) {
      log("Dev server " + url + " unavailable (" + e.message + ")");
    }
  }
  if (typeof config.bundleURL === "string" && /^https:\/\//.test(config.bundleURL)) {
    try {
      const code = await downloadTrusted(config.bundleURL, false);
      try {
        fs.writeFileSync(CACHE, code);
      } catch (e) {
        log("Could not save the runtime for next time (" + e.message + ")");
      }
      return { code, source: "download" };
    } catch (e) {
      log("Download from " + config.bundleURL + " failed (" + e.message + ")");
    }
  } else if (config.bundleURL) {
    log("bundleURL must be https; ignoring it");
  }
  try {
    if (!KEYS.length && config.allowUnsigned !== true) throw new Error("no keys");
    return { code: fs.readFileSync(CACHE, "utf8"), source: "cache" };
  } catch (_) {
    return { code: "", source: "none" };
  }
}

// ---------------------------------------------------------------- files

/** Resolves a runtime-supplied path inside DATA, or throws. */
function safePath(relative) {
  if (typeof relative !== "string" || relative.length > 512) throw new Error("bad path");
  const parts = relative.split("/").filter((p) => p !== "");
  let current = DATA;
  for (const part of parts) {
    if (part === "." || part === ".." || /[\\\0:]/.test(part)) throw new Error("bad path");
    current = path.join(current, part);
    let stat = null;
    try {
      stat = fs.lstatSync(current);
    } catch (_) {
      // Doesn't exist yet: fine.
    }
    if (stat && stat.isSymbolicLink()) throw new Error("bad path");
  }
  return current;
}

const fileOps = {
  read(p) {
    try {
      return fs.readFileSync(safePath(p), "utf8");
    } catch (e) {
      if (e.code === "ENOENT" || e.code === "EISDIR") return null;
      throw e;
    }
  },
  write(p, text) {
    if (typeof text !== "string" || text.length > 20 * 1024 * 1024) throw new Error("bad contents");
    const target = safePath(p);
    if (target === DATA) throw new Error("bad path");
    fs.mkdirSync(path.dirname(target), { recursive: true });
    const tmp = target + ".tmp";
    fs.writeFileSync(tmp, text);
    fs.renameSync(tmp, target);
  },
  delete(p) {
    const target = safePath(p);
    if (target === DATA) throw new Error("bad path");
    fs.rmSync(target, { recursive: true, force: true });
  },
  exists(p) {
    return fs.existsSync(safePath(p));
  },
  list(p) {
    try {
      return fs.readdirSync(safePath(p || ""));
    } catch (e) {
      if (e.code === "ENOENT" || e.code === "ENOTDIR") return [];
      throw e;
    }
  },
};

// ---------------------------------------------------------------- who may ask

/** Only Discord's own page, top frame. */
function allowed(event) {
  try {
    const frame = event.senderFrame;
    if (!frame || frame.parent) return false;
    const url = frame.url || "";
    if (process.env.PRISM_TEST_URL_PREFIX && url.startsWith(process.env.PRISM_TEST_URL_PREFIX)) return true;
    const parsed = new URL(url);
    return parsed.protocol === "https:" && /(^|\.)discord\.com$/.test(parsed.hostname);
  } catch (_) {
    return false;
  }
}

// ---------------------------------------------------------------- start

function start() {
  if (config.enabled === false) {
    log("Loader " + LOADER_VERSION + ": turned off in config.json");
    return;
  }
  log("Loader " + LOADER_VERSION + " starting (" + channel() + ", Electron " + process.versions.electron + ")");

  const bundle = loadBundle().then(
    (b) => {
      log(b.code ? "Using " + b.source + " runtime (" + b.code.length + " bytes)" : "No runtime available; Discord starts without Prism");
      return b;
    },
    (e) => {
      log("Loading the runtime failed: " + e.message);
      return { code: "", source: "none" };
    },
  );

  // The preload asks for everything in one synchronous call, so the runtime
  // can run before Discord's scripts. The reply waits for the bundle.
  ipcMain.on("prism:boot", (event) => {
    if (!allowed(event)) {
      event.returnValue = null;
      return;
    }
    bundle.then((b) => {
      let boot = null;
      try {
        boot = JSON.parse(fs.readFileSync(path.join(DATA, "boot.json"), "utf8"));
      } catch (_) {
        // First run, or unreadable: start fresh.
      }
      event.returnValue = { loaderVersion: LOADER_VERSION, channel: channel(), code: b.code, bundleSource: b.source, boot };
      if (b.code) log("Handing the runtime to " + new URL(event.senderFrame.url).hostname);
    });
  });

  ipcMain.handle("prism:fs", (event, op, p, data) => {
    if (!allowed(event)) throw new Error("not allowed");
    if (!Object.prototype.hasOwnProperty.call(fileOps, op)) throw new Error("unknown operation");
    return fileOps[op](p, data);
  });

  let logged = 0;
  ipcMain.on("prism:log", (event, lines) => {
    if (!allowed(event) || !Array.isArray(lines)) return;
    lines.slice(0, 200).forEach((line) => {
      // A page can't fill the disk through the log.
      if (typeof line === "string" && (logged += line.length + 30) < MAX_LOG) {
        try {
          fs.appendFileSync(LOG, new Date().toISOString() + " " + line.slice(0, 2000) + "\n");
        } catch (_) {
          // Best effort.
        }
      }
    });
  });

  // Plain https GETs for the store, made here so they carry nothing of Discord's.
  ipcMain.handle("prism:fetch", async (event, url) => {
    if (!allowed(event)) throw new Error("not allowed");
    if (typeof url !== "string" || url.length > 600 || !FETCH_ALLOWED.test(url) || url.includes("..")) {
      throw new Error("Prism only fetches its own published files");
    }
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), 15000);
    try {
      const res = await fetch(url, { signal: controller.signal, credentials: "omit", cache: "no-store", redirect: "error" });
      const text = await res.text();
      if (text.length > MAX_DOWNLOAD) throw new Error("response too large");
      return { ok: res.ok, status: res.status, text };
    } finally {
      clearTimeout(timer);
    }
  });

  const done = new WeakSet();
  const addPreload = (ses) => {
    if (done.has(ses)) return;
    done.add(ses);
    try {
      if (typeof ses.registerPreloadScript === "function") {
        ses.registerPreloadScript({ type: "frame", filePath: PRELOAD, id: "prism" });
      } else {
        ses.setPreloads(ses.getPreloads().filter((p) => p !== PRELOAD).concat(PRELOAD));
      }
    } catch (e) {
      log("Could not add the preload script: " + e.message);
    }
  };
  const ready = () => {
    addPreload(session.defaultSession);
    log("Preload added to the default session");
  };
  app.on("session-created", addPreload);
  if (app.isReady()) ready();
  else app.once("ready", ready);
}

try {
  start();
} catch (e) {
  log("Loader failed to start: " + (e && e.stack ? e.stack : e));
}
