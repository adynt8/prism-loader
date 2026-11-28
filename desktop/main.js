// Pillar desktop loader, main-process half.
//
// Discord's desktop_core/index.js requires this file before Discord's own
// core. It adds one extra preload script to Discord's windows and answers
// that script's requests: the Pillar runtime to run, and files inside Pillar's
// own data folder. It does not touch Discord's files, cookies, requests or
// security settings.
"use strict";

const electron = require("electron");
const fs = require("fs");
const path = require("path");

const { app, ipcMain, session, shell } = electron;
const crypto = require("crypto");
const { readKeys, verify } = require("./verify");

const LOADER_VERSION = "0.3.3";
const DEFAULT_BUNDLE_URL = "https://raw.githubusercontent.com/adynt8/prism-builds/main/prism-desktop.js";
const FETCH_TIMEOUT_MS = 3000;
const MAX_DOWNLOAD = 5 * 1024 * 1024;
const MAX_LOG = 8 * 1024 * 1024;
// The only places the runtime fetches from: Pillar's published files. Any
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
// Pillar's public signing keys, installed next to this file.
const KEYS = readKeys(path.join(__dirname, "signing-keys.txt"));

// ---------------------------------------------------------------- log

// Stable, PTB and Canary share this folder and this log, and can run at the
// same time, so a launch adds to the log rather than wiping it (another
// Discord may be writing to it). It is started afresh once it gets large.
const MAX_LOG_KEEP = 2 * 1024 * 1024;
try {
  fs.mkdirSync(DATA, { recursive: true });
  let size = 0;
  try {
    size = fs.statSync(LOG).size;
  } catch (_) {
    // No log yet.
  }
  if (size > MAX_LOG_KEEP) fs.renameSync(LOG, path.join(ROOT, "prism.old.log"));
} catch (e) {
  console.error("[Prism] Could not prepare " + ROOT + ":", e);
}

function log(line) {
  const text = "[Prism] [" + channel() + "] " + line;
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

// ---------------------------------------------------------------- the Pillar account
//
// Signing in, and every request to the account backend, happens here in the
// main process. The page asks for things by name ("save my settings") and
// never holds the sign-in itself: it is kept in a file outside the folder the
// page can read, and attached to requests here.

const BACKEND = "https://uixhvwzeouzxmeftwmdd.supabase.co";
const BACKEND_KEY = "sb_publishable_NZWpk7JviUASobn9Q1ORVQ_BHFhaKDi"; // public by design
const RETURN_PAGE = "https://getpillar.dev/signed-in.html";
const ACCOUNT = path.join(ROOT, "account.json");
// What the page may ask the backend for: its own settings row, the theme
// functions, and the public list of themes. Nothing else.
const BACKEND_PATHS = /^\/rest\/v1\/(?:prism_settings|theme_submissions|rpc\/(?:submit_theme|my_themes|withdraw_theme|review_queue|review_theme|prism_is_admin))(?:\?[A-Za-z0-9_.,=&()*:%-]{0,300})?$/;

let account = { session: null, verifier: null };
try {
  const saved = JSON.parse(fs.readFileSync(ACCOUNT, "utf8"));
  if (saved && typeof saved === "object") account = { session: saved.session || null, verifier: saved.verifier || null };
} catch (_) {
  // Not signed in.
}

function saveAccount() {
  try {
    fs.writeFileSync(ACCOUNT, JSON.stringify(account), { mode: 0o600 });
  } catch (e) {
    log("Could not save the account (" + e.message + ")");
  }
}

async function backend(pathname, init) {
  const headers = { apikey: BACKEND_KEY, "Content-Type": "application/json" };
  if (init.token) headers.Authorization = "Bearer " + init.token;
  if (init.prefer) headers.Prefer = init.prefer;
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 15000);
  try {
    const res = await fetch(BACKEND + pathname, {
      method: init.method || "GET",
      headers,
      body: init.body === undefined ? undefined : JSON.stringify(init.body),
      signal: controller.signal,
      redirect: "error",
      cache: "no-store",
    });
    const text = await res.text();
    let json = null;
    try {
      json = text ? JSON.parse(text) : null;
    } catch (_) {
      // Not JSON; the status says enough.
    }
    return { ok: res.ok, status: res.status, json };
  } finally {
    clearTimeout(timer);
  }
}

function adopt(reply) {
  const j = reply && reply.json;
  if (!reply.ok || !j || typeof j.access_token !== "string" || typeof j.refresh_token !== "string") {
    throw new Error((j && (j.error_description || j.msg || j.message)) || "Sign-in was not accepted (HTTP " + reply.status + ")");
  }
  const meta = (j.user && j.user.user_metadata) || {};
  const name = String((meta.custom_claims && meta.custom_claims.global_name) || meta.full_name || meta.name || "Signed in").slice(0, 60);
  return {
    access: j.access_token,
    refresh: j.refresh_token,
    expiresAt: Date.now() + (Number(j.expires_in) || 3600) * 1000,
    name: account.session && !j.user ? account.session.name : name,
    userId: j.user && typeof j.user.id === "string" ? j.user.id : account.session ? account.session.userId : "",
  };
}

let renewing = null;
/** A token that is good for at least another minute. One renewal at a time. */
function accountToken() {
  if (!account.session) return Promise.reject(new Error("Sign in first"));
  if (account.session.expiresAt - Date.now() > 60000) return Promise.resolve(account.session.access);
  if (!renewing) {
    renewing = backend("/auth/v1/token?grant_type=refresh_token", { method: "POST", body: { refresh_token: account.session.refresh } })
      .then((reply) => {
        if (reply.status === 400 || reply.status === 401) {
          account.session = null;
          saveAccount();
          throw new Error("Your sign-in ran out. Sign in again.");
        }
        account.session = adopt(reply);
        saveAccount();
        return account.session.access;
      })
      .finally(() => {
        renewing = null;
      });
  }
  return renewing;
}

const accountOps = {
  status() {
    return { signedIn: !!account.session, name: account.session ? account.session.name : "", pending: !!account.verifier };
  },
  async begin() {
    account.verifier = crypto.randomBytes(48).toString("base64url");
    saveAccount();
    const challenge = crypto.createHash("sha256").update(account.verifier).digest("base64url");
    await shell.openExternal(
      BACKEND + "/auth/v1/authorize?provider=discord&redirect_to=" + encodeURIComponent(RETURN_PAGE) + "&code_challenge=" + challenge + "&code_challenge_method=s256",
    );
    return accountOps.status();
  },
  async finish(code) {
    const clean = String(code || "").trim();
    if (!/^[A-Za-z0-9-]{8,200}$/.test(clean)) throw new Error("That doesn't look like the code from the sign-in page");
    if (!account.verifier) throw new Error("Start signing in again");
    account.session = adopt(await backend("/auth/v1/token?grant_type=pkce", { method: "POST", body: { auth_code: clean, code_verifier: account.verifier } }));
    account.verifier = null;
    saveAccount();
    return accountOps.status();
  },
  cancel() {
    account.verifier = null;
    saveAccount();
    return accountOps.status();
  },
  async signOut() {
    const s = account.session;
    account = { session: null, verifier: null };
    saveAccount();
    if (s) await backend("/auth/v1/logout", { method: "POST", token: s.access }).catch(() => undefined);
    return accountOps.status();
  },
  async call(req) {
    if (!req || typeof req.path !== "string" || !BACKEND_PATHS.test(req.path)) throw new Error("Pillar doesn't make that request");
    const method = ["GET", "POST", "DELETE"].indexOf(req.method) === -1 ? "GET" : req.method;
    if (req.body !== undefined && JSON.stringify(req.body).length > 400000) throw new Error("too large");
    // The public theme list needs no sign-in; everything else does.
    const open = method === "GET" && req.path.indexOf("/rest/v1/theme_submissions") === 0;
    const token = open && !account.session ? undefined : await accountToken();
    let body = req.body;
    let prefer;
    if (method === "POST" && req.path.indexOf("/rest/v1/prism_settings") === 0) {
      // The row is always the signed-in person's own; the page doesn't get to say whose.
      body = { user_id: account.session.userId, data: body && body.data, updated_at: new Date().toISOString() };
      prefer = "resolution=merge-duplicates,return=minimal";
    }
    return backend(req.path, { method, body, token, prefer });
  },
};

// ---------------------------------------------------------------- pictures
//
// Discord's page may only load pictures from Discord's own addresses, so a
// theme's background is fetched here and handed over as data. Pictures only,
// https only, nothing on this computer or its network.

const MAX_IMAGE = 8 * 1024 * 1024;
const LOCAL_HOST = /^(?:localhost|.*\.local|.*\.internal|\[.*\]|127\.|10\.|192\.168\.|169\.254\.|172\.(?:1[6-9]|2\d|3[01])\.|0\.)/i;

async function fetchImage(url) {
  let parsed;
  try {
    parsed = new URL(String(url));
  } catch (_) {
    throw new Error("bad address");
  }
  if (parsed.protocol !== "https:" || parsed.username || parsed.password || LOCAL_HOST.test(parsed.hostname)) throw new Error("only pictures at public https addresses");
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 20000);
  try {
    const res = await fetch(parsed.href, { signal: controller.signal, credentials: "omit", redirect: "follow", referrerPolicy: "no-referrer" });
    const final = new URL(res.url);
    if (final.protocol !== "https:" || LOCAL_HOST.test(final.hostname)) throw new Error("only pictures at public https addresses");
    if (!res.ok) throw new Error("HTTP " + res.status);
    const type = String(res.headers.get("content-type") || "").split(";")[0].trim().toLowerCase();
    if (!/^image\/(?:png|jpeg|webp|gif|avif)$/.test(type)) throw new Error("that address isn't a picture");
    const bytes = Buffer.from(await res.arrayBuffer());
    if (bytes.length > MAX_IMAGE) throw new Error("the picture is too large");
    return { type, base64: bytes.toString("base64") };
  } finally {
    clearTimeout(timer);
  }
}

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
      log(b.code ? "Using " + b.source + " runtime (" + b.code.length + " bytes)" : "No runtime available; Discord starts without Pillar");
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
      throw new Error("Pillar only fetches its own published files");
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

  ipcMain.handle("prism:account", (event, op, arg) => {
    if (!allowed(event)) throw new Error("not allowed");
    if (!Object.prototype.hasOwnProperty.call(accountOps, op)) throw new Error("unknown operation");
    return accountOps[op](arg);
  });

  ipcMain.handle("prism:image", (event, url) => {
    if (!allowed(event)) throw new Error("not allowed");
    return fetchImage(url);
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
