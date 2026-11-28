// node desktop/test-verify.js
"use strict";
const assert = require("assert");
const crypto = require("crypto");
const fs = require("fs");
const os = require("os");
const path = require("path");
const { readKeys, verify, statement } = require("./verify");

// A throwaway key pair, made here; nothing to do with the real one.
const { privateKey, publicKey } = crypto.generateKeyPairSync("ec", { namedCurve: "prime256v1" });
const jwk = publicKey.export({ format: "jwk" });
const hex = "04" + Buffer.from(jwk.x, "base64url").toString("hex") + Buffer.from(jwk.y, "base64url").toString("hex");
const other = crypto.generateKeyPairSync("ec", { namedCurve: "prime256v1" });

function signed(code, platform, seq, key) {
  const sha256 = crypto.createHash("sha256").update(code).digest("hex");
  const sig = crypto.sign("sha256", Buffer.from(statement(platform, seq, sha256)), { key: key || privateKey, dsaEncoding: "der" }).toString("base64");
  return JSON.stringify({ v: 1, platform, seq, sha256, sig });
}

const code = "console.log('prism');".repeat(100);
const good = signed(code, "desktop", 500);
assert.deepStrictEqual(verify(code, good, "desktop", [hex], 0), { ok: true, seq: 500 });
assert.deepStrictEqual(verify(Buffer.from(code), good, "desktop", [hex], 500), { ok: true, seq: 500 }, "the same build again is fine");
assert.match(verify(code + " ", good, "desktop", [hex], 0).why, /doesn't match/, "a changed build is refused");
assert.match(verify(code, good, "ios", [hex], 0).why, /signed for desktop/, "a build for another platform is refused");
assert.match(verify(code, good, "desktop", [hex], 501).why, /older than/, "an older build is refused");
assert.match(verify(code, signed(code, "desktop", 500, other.privateKey), "desktop", [hex], 0).why, /wasn't made with a Pillar key/);
assert.match(verify(code, good, "desktop", [], 0).why, /wasn't made with a Pillar key/, "no keys, nothing verifies");
// Changing the signed fields without re-signing fails.
const bumped = JSON.parse(good);
bumped.seq = 9999;
assert.match(verify(code, JSON.stringify(bumped), "desktop", [hex], 0).why, /wasn't made with a Pillar key/, "the sequence number is covered by the signature");
for (const junk of ["", "not json", "{}", '{"v":2}', JSON.stringify({ v: 1, platform: "desktop", seq: -1, sha256: "x", sig: "x" })]) {
  assert.strictEqual(verify(code, junk, "desktop", [hex], 0).ok, false);
}
// Any of several keys is accepted.
const otherJwk = other.publicKey.export({ format: "jwk" });
const otherHex = "04" + Buffer.from(otherJwk.x, "base64url").toString("hex") + Buffer.from(otherJwk.y, "base64url").toString("hex");
assert.strictEqual(verify(code, good, "desktop", [otherHex, hex], 0).ok, true);

const file = path.join(os.tmpdir(), "prism-keys-" + process.pid + ".txt");
fs.writeFileSync(file, "# comment\n\n" + hex.toUpperCase() + "  # main\nnot-a-key\n04abcd\n");
assert.deepStrictEqual(readKeys(file), [hex]);
fs.unlinkSync(file);
assert.deepStrictEqual(readKeys(file), [], "a missing file means no keys");
assert.deepStrictEqual(readKeys(path.join(__dirname, "..", "signing-keys.txt")).every((k) => k.length === 130), true);
console.log("desktop signature checks passed");
