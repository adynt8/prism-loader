// Checks that a downloaded Pillar runtime was signed by Pillar, is for this
// platform, and is not older than the build already running. Plain Node, no
// Electron, so it can be tested on its own.
"use strict";

const crypto = require("crypto");
const fs = require("fs");

/** Reads signing-keys.txt: 130-hex-character lines, comments and blanks ignored. */
function readKeys(file) {
  let text = "";
  try {
    text = fs.readFileSync(file, "utf8");
  } catch (_) {
    return [];
  }
  return text
    .split(/\r?\n/)
    .map((line) => line.replace(/#.*/, "").trim().toLowerCase())
    .filter((line) => /^04[0-9a-f]{128}$/.test(line));
}

function publicKey(hex) {
  const raw = Buffer.from(hex, "hex");
  return crypto.createPublicKey({
    format: "jwk",
    key: { kty: "EC", crv: "P-256", x: raw.subarray(1, 33).toString("base64url"), y: raw.subarray(33, 65).toString("base64url") },
  });
}

function statement(platform, seq, sha256) {
  return "prism-update-v1\n" + platform + "\n" + seq + "\n" + sha256 + "\n";
}

/**
 * Returns { ok: true, seq } or { ok: false, why }.
 *   code      the downloaded runtime (string or Buffer)
 *   sigText   the contents of <url>.sig
 *   minSeq    the sequence number of the build last accepted (0 if none)
 */
function verify(code, sigText, platform, keys, minSeq) {
  let sig;
  try {
    sig = JSON.parse(sigText);
  } catch (_) {
    return { ok: false, why: "the signature file isn't readable" };
  }
  if (!sig || sig.v !== 1 || typeof sig.sig !== "string" || typeof sig.sha256 !== "string" || !Number.isSafeInteger(sig.seq) || sig.seq <= 0) {
    return { ok: false, why: "the signature file isn't in a form this loader knows" };
  }
  if (sig.platform !== platform) return { ok: false, why: "the build is signed for " + sig.platform + ", not " + platform };
  const sha256 = crypto.createHash("sha256").update(code).digest("hex");
  if (sha256 !== sig.sha256.toLowerCase()) return { ok: false, why: "the build doesn't match its signature file" };
  const message = Buffer.from(statement(platform, sig.seq, sha256));
  let signature;
  try {
    signature = Buffer.from(sig.sig, "base64");
  } catch (_) {
    return { ok: false, why: "the signature isn't readable" };
  }
  const signed = keys.some((hex) => {
    try {
      return crypto.verify("sha256", message, { key: publicKey(hex), dsaEncoding: "der" }, signature);
    } catch (_) {
      return false;
    }
  });
  if (!signed) return { ok: false, why: "the signature wasn't made with a Pillar key" };
  if (sig.seq < minSeq) return { ok: false, why: "it is older than the build already installed (" + sig.seq + " < " + minSeq + ")" };
  return { ok: true, seq: sig.seq };
}

module.exports = { readKeys, verify, statement };
