// Prism desktop loader, page half. Runs in Discord's window before Discord's
// scripts, next to Discord's own preload (which is left alone). It asks the
// main-process half for the Prism runtime, gives the page a small bridge to
// Prism's data folder, and runs the runtime in the page.
"use strict";

const { contextBridge, ipcRenderer, webFrame } = require("electron");

(function () {
  // Top frame only; the main process also checks that this is Discord's page.
  if (window.top !== window) return;
  let boot;
  try {
    boot = ipcRenderer.sendSync("prism:boot");
  } catch (e) {
    console.error("[Prism] Loader did not answer:", e);
    return;
  }
  if (!boot || !boot.code) return;

  const file = (op) => (path, data) => ipcRenderer.invoke("prism:fs", op, String(path || ""), data);
  const bridge = {
    loaderVersion: boot.loaderVersion,
    platform: "desktop",
    channel: boot.channel,
    bundleSource: boot.bundleSource,
    boot: boot.boot,
    fs: { read: file("read"), write: file("write"), delete: file("delete"), exists: file("exists"), list: file("list") },
    log: (lines) => ipcRenderer.send("prism:log", lines),
    fetchText: (url) => ipcRenderer.invoke("prism:fetch", String(url)),
    // The Prism account lives in the main process; the page asks by name and never holds the sign-in.
    account: (op, arg) => ipcRenderer.invoke("prism:account", String(op), arg),
    image: (url) => ipcRenderer.invoke("prism:image", String(url)),
  };

  try {
    contextBridge.exposeInMainWorld("__PRISM_NATIVE__", bridge);
    webFrame.executeJavaScript(boot.code + "\n//# sourceURL=prism-desktop.js").catch((e) => {
      console.error("[Prism] Runtime threw:", e);
      ipcRenderer.send("prism:log", ["[Prism] Runtime threw: " + (e && e.message ? e.message : e)]);
    });
  } catch (e) {
    // Without context isolation there is no bridge to expose through.
    window.__PRISM_NATIVE__ = bridge;
    try {
      (0, eval)(boot.code);
    } catch (err) {
      console.error("[Prism] Runtime threw:", err);
    }
  }
})();
