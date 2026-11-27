#!/usr/bin/env python3
"""Tests for prism-patch.py against real arm64 iOS Mach-O files.

Builds a tiny executable and dylib with clang, wraps them in a fake Discord
IPA, and checks what the patcher produces.

    python3 tools/test_prism_patch.py

Toolchain: on macOS, xcrun (Xcode). Elsewhere, clang + ld64.lld (+ llvm-lipo
and llvm-otool for the fat-binary and otool checks). Set CC/LD/LIPO/OTOOL to
override.
"""

import glob
import importlib.util
import io
import os
import plistlib
import shutil
import stat
import struct
import subprocess
import sys
import tempfile
import unittest
import zipfile
from contextlib import redirect_stderr, redirect_stdout

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("prism_patch", os.path.join(HERE, "prism-patch.py"))
pp = importlib.util.module_from_spec(spec)
spec.loader.exec_module(pp)


def which_any(*names):
    for n in names:
        if shutil.which(n):
            return n
        hits = sorted(glob.glob("/usr/bin/" + n + "-[0-9]*"))
        if hits:
            return hits[-1]
    return None


MAC = sys.platform == "darwin" and shutil.which("xcrun")
LIPO = os.environ.get("LIPO") or ("lipo" if MAC else which_any("llvm-lipo"))
OTOOL = os.environ.get("OTOOL") or ("otool" if MAC else which_any("llvm-otool"))


def read(path):
    with open(path, "rb") as f:
        return f.read()


def run(cmd, **kw):
    return subprocess.run(cmd, check=True, capture_output=True, text=True, **kw).stdout


def build(src, out, kind, headerpad=0x200, sign=False, work="."):
    """kind: 'exe' or 'dylib'."""
    c = os.path.join(work, os.path.basename(out) + ".c")
    with open(c, "w") as f:
        f.write(src)
    if MAC:
        cmd = ["xcrun", "-sdk", "iphoneos", "clang", "-arch", "arm64", "-miphoneos-version-min=15.0", c, "-o", out,
               "-Wl,-headerpad,0x%x" % headerpad]
        if kind == "dylib":
            cmd += ["-dynamiclib", "-install_name", "@rpath/Prism.dylib"]
        run(cmd)
        # Whether ld signed it depends on the Xcode version; normalise.
        subprocess.run(["xcrun", "codesign", "--remove-signature", out], capture_output=True)
        if sign:
            run(["xcrun", "codesign", "-s", "-", out])
        return
    obj = c + ".o"
    run([os.environ.get("CC", "clang"), "-target", "arm64-apple-ios15.0", "-c", c, "-o", obj])
    ld = os.environ.get("LD") or which_any("ld64.lld")
    cmd = [ld, "-arch", "arm64", "-platform_version", "ios", "15.0", "15.0", "-headerpad", "0x%x" % headerpad,
           obj, "-o", out]
    cmd += ["-dylib", "-install_name", "@rpath/Prism.dylib"] if kind == "dylib" else ["-e", "_main"]
    if sign:
        cmd.append("-adhoc_codesign")
    run(cmd)


def have_toolchain():
    if os.environ.get("CI"):
        return True  # never skip silently in CI: a missing tool should fail
    if MAC:
        return True
    return bool(shutil.which(os.environ.get("CC", "clang")) and (os.environ.get("LD") or which_any("ld64.lld")))


@unittest.skipUnless(have_toolchain(), "needs clang + ld64.lld, or Xcode")
class PatchTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.mkdtemp(prefix="prism-patch-test-")
        t = cls.tmp
        cls.exe = os.path.join(t, "Discord")
        cls.signed = os.path.join(t, "DiscordSigned")
        cls.dylib = os.path.join(t, "Prism.dylib")
        cls.ext = os.path.join(t, "Share")
        main_src = "int main(void) { return 0; }\n"
        build(main_src, cls.exe, "exe", work=t)
        build(main_src, cls.signed, "exe", sign=True, work=t)
        # Fill the header padding with a dummy load command so there's no room left.
        buf = bytearray(read(cls.exe))
        sl = pp.Slice(buf, 0, len(buf))
        filler = sl.header_space() // 8 * 8
        at = pp.HEADER_64 + sl.sizeofcmds
        struct.pack_into("<II", buf, at, 0x7FFFFF00, filler)
        sl._set_cmd_totals(sl.ncmds + 1, sl.sizeofcmds + filler)
        cls.tight = os.path.join(t, "DiscordTight")
        with open(cls.tight, "wb") as f:
            f.write(buf)
        build(main_src, cls.ext, "exe", work=t)
        build("int prism_loaded(void) { return 1; }\n", cls.dylib, "dylib", work=t)

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.tmp, ignore_errors=True)

    # ------------------------------------------------------------ helpers

    def make_ipa(self, binary=None, encrypted_ext=False, extra=None, plist_extra=None, xml_plist=False):
        path = os.path.join(self.tmp, "in-%d.ipa" % len(os.listdir(self.tmp)))
        info = {
            "CFBundleExecutable": "Discord",
            "CFBundleIdentifier": "com.hammerandchisel.discord",
            "CFBundleShortVersionString": "355.0",
            "CFBundleVersion": "1",
            "NSAppTransportSecurity": {"NSExceptionDomains": {"discord.com": {}}},
        }
        info.update(plist_extra or {})
        app = "Payload/Discord.app/"

        def add(zf, name, data, mode=0o644):
            zi = zipfile.ZipInfo(name)
            zi.create_system = 3
            zi.external_attr = (stat.S_IFREG | mode) << 16
            zf.writestr(zi, data)

        ext_bin = bytearray(read(self.ext))
        if encrypted_ext:
            self.set_cryptid(ext_bin, 1)
        with zipfile.ZipFile(path, "w") as zf:
            add(zf, app + "Info.plist", plistlib.dumps(info, fmt=plistlib.FMT_XML if xml_plist else plistlib.FMT_BINARY))
            add(zf, app + "Discord", read(binary or self.signed), 0o755)
            add(zf, app + "_CodeSignature/CodeResources", b"<plist/>")
            add(zf, app + "embedded.mobileprovision", b"provision")
            add(zf, app + "SC_Info/Discord.sinf", b"sinf")
            add(zf, app + "PlugIns/Share.appex/Share", bytes(ext_bin), 0o755)
            add(zf, app + "PlugIns/Share.appex/_CodeSignature/CodeResources", b"<plist/>")
            add(zf, app + "assets/main.jsbundle", b"\xc6\x1f\xbc\x03\xc1\x03\x19\x1f hermes")
            add(zf, "iTunesMetadata.plist", plistlib.dumps({"appleId": "someone@example.com"}))
            for name, data in (extra or {}).items():
                add(zf, name, data)
        return path

    @staticmethod
    def set_cryptid(buf, value):
        for off, size in pp.slices(buf):
            s = pp.Slice(buf, off, size)
            for p, cmd, _ in s.commands():
                if cmd == pp.LC_ENCRYPTION_INFO_64:
                    struct.pack_into("<I", buf, p + 16, value)
                    return
        raise AssertionError("fixture has no LC_ENCRYPTION_INFO_64")

    def patch(self, ipa, *args):
        out = ipa[:-4] + "-out.ipa"
        stdout, stderr = io.StringIO(), io.StringIO()
        with redirect_stdout(stdout), redirect_stderr(stderr):
            code = pp.main([ipa, "--dylib", self.dylib, "-o", out, "--force", *args])
        return code, out, stdout.getvalue() + stderr.getvalue()

    def unpack(self, ipa):
        dest = tempfile.mkdtemp(dir=self.tmp)
        pp.safe_extract(ipa, dest)
        return dest, os.path.join(dest, "Payload", "Discord.app")

    # ------------------------------------------------------------ tests

    def test_patches_a_signed_ipa(self):
        code, out, log = self.patch(self.make_ipa())
        self.assertEqual(code, 0, log)
        root, app = self.unpack(out)
        main = os.path.join(app, "Discord")

        self.assertEqual(os.listdir(root), ["Payload"], "only Payload/ is kept")
        self.assertTrue(os.path.isfile(os.path.join(app, "Frameworks", "Prism.dylib")))
        self.assertTrue(os.stat(main).st_mode & 0o100, "executable bit preserved")
        for gone in ("_CodeSignature", "embedded.mobileprovision", "SC_Info", "PlugIns/Share.appex/_CodeSignature"):
            self.assertFalse(os.path.exists(os.path.join(app, gone)), gone)
        self.assertTrue(os.path.exists(os.path.join(app, "PlugIns/Share.appex/Share")), "extensions kept by default")

        _, slices = pp.read_slices(main)
        self.assertIn(pp.LOAD_PATH, slices[0].dylibs())
        self.assertFalse(slices[0].has_signature())
        self.assertLess(os.path.getsize(main), os.path.getsize(self.signed), "signature blob removed")

        with open(os.path.join(app, "Info.plist"), "rb") as f:
            raw = f.read()
        self.assertTrue(raw.startswith(b"bplist"), "binary plist stays binary")
        plist = plistlib.loads(raw)
        self.assertIs(plist["UIFileSharingEnabled"], True)
        self.assertIs(plist["LSSupportsOpeningDocumentsInPlace"], True)
        self.assertIs(plist["NSAppTransportSecurity"]["NSAllowsLocalNetworking"], True)
        self.assertIn("discord.com", plist["NSAppTransportSecurity"]["NSExceptionDomains"], "existing ATS kept")
        self.assertIn("local network", plist["NSLocalNetworkUsageDescription"])

    @unittest.skipUnless(OTOOL, "needs otool")
    def test_otool_agrees(self):
        code, out, log = self.patch(self.make_ipa())
        self.assertEqual(code, 0, log)
        self.assertIn("otool -L:", log)
        _, app = self.unpack(out)
        main = os.path.join(app, "Discord")
        self.assertIn(pp.LOAD_PATH, run([OTOOL, "-L", main]))
        loads = run([OTOOL, "-l", main])
        self.assertNotIn("LC_CODE_SIGNATURE", loads)
        # __LINKEDIT must now end exactly at the end of the file.
        seg = loads.split("segname __LINKEDIT", 1)[1]
        fields = dict(line.split()[:2] for line in seg.splitlines()[1:6] if len(line.split()) >= 2)
        self.assertEqual(int(fields["fileoff"]) + int(fields["filesize"]), os.path.getsize(main))

    def test_unsigned_binary(self):
        code, out, log = self.patch(self.make_ipa(binary=self.exe))
        self.assertEqual(code, 0, log)
        _, app = self.unpack(out)
        _, slices = pp.read_slices(os.path.join(app, "Discord"))
        self.assertIn(pp.LOAD_PATH, slices[0].dylibs())

    def test_repatching_is_a_no_op(self):
        code, once, log = self.patch(self.make_ipa())
        self.assertEqual(code, 0, log)
        code, twice, log = self.patch(once)
        self.assertEqual(code, 0, log)
        self.assertIn("already present", log)
        _, app = self.unpack(twice)
        _, slices = pp.read_slices(os.path.join(app, "Discord"))
        self.assertEqual(slices[0].dylibs().count(pp.LOAD_PATH), 1)

    def test_strip_extensions(self):
        code, out, log = self.patch(self.make_ipa(), "--strip-extensions")
        self.assertEqual(code, 0, log)
        self.assertIn("removed PlugIns/Share.appex", log)
        _, app = self.unpack(out)
        self.assertFalse(os.path.exists(os.path.join(app, "PlugIns")))

    def test_embed_bundle(self):
        js = os.path.join(self.tmp, "prism.js")
        with open(js, "w") as f:
            f.write('"use strict";(()=>{globalThis.prism={};})();\n')
        code, out, log = self.patch(self.make_ipa(), "--embed-bundle", js)
        self.assertEqual(code, 0, log)
        _, app = self.unpack(out)
        with open(os.path.join(app, "Prism", "prism.js")) as f:
            self.assertIn("globalThis.prism", f.read())

    def test_embed_bundle_rejects_html(self):
        page = os.path.join(self.tmp, "page.js")
        with open(page, "w") as f:
            f.write("<!doctype html><title>404</title>")
        code, _, log = self.patch(self.make_ipa(), "--embed-bundle", page)
        self.assertEqual(code, 1)
        self.assertIn("HTML", log)

    def test_refuses_encrypted_main_binary(self):
        buf = bytearray(read(self.signed))
        self.set_cryptid(buf, 1)
        enc = os.path.join(self.tmp, "DiscordEncrypted")
        with open(enc, "wb") as f:
            f.write(buf)
        code, out, log = self.patch(self.make_ipa(binary=enc))
        self.assertEqual(code, 1)
        self.assertIn("still FairPlay-encrypted", log)
        self.assertIn("Discord", log)
        self.assertFalse(os.path.exists(out))

    def test_refuses_encrypted_extension_unless_stripped(self):
        ipa = self.make_ipa(encrypted_ext=True)
        code, _, log = self.patch(ipa)
        self.assertEqual(code, 1)
        self.assertIn("PlugIns/Share.appex/Share", log)
        code, _, log = self.patch(ipa, "--strip-extensions")
        self.assertEqual(code, 0, log)

    def test_not_enough_header_space(self):
        code, _, log = self.patch(self.make_ipa(binary=self.tight))
        self.assertEqual(code, 1)
        self.assertIn("not enough free space", log)

    def test_refuses_zip_slip(self):
        code, _, log = self.patch(self.make_ipa(extra={"Payload/../../evil.txt": b"x"}))
        self.assertEqual(code, 1)
        self.assertIn("unsafe path", log)

    def test_refuses_a_non_dylib(self):
        ipa = self.make_ipa()
        out = ipa[:-4] + "-out.ipa"
        with redirect_stdout(io.StringIO()), redirect_stderr(io.StringIO()) as err:
            code = pp.main([ipa, "--dylib", self.exe, "-o", out])
        self.assertEqual(code, 1)
        self.assertIn("not a dynamic library", err.getvalue())

    def test_refuses_to_overwrite(self):
        ipa = self.make_ipa()
        with redirect_stdout(io.StringIO()), redirect_stderr(io.StringIO()) as err:
            self.assertEqual(pp.main([ipa, "--dylib", self.dylib, "-o", ipa]), 1)
        self.assertIn("overwrite the input", err.getvalue())

    def test_xml_plist_and_existing_description(self):
        ipa = self.make_ipa(xml_plist=True, plist_extra={"NSLocalNetworkUsageDescription": "Discord's own reason"})
        code, out, log = self.patch(ipa)
        self.assertEqual(code, 0, log)
        _, app = self.unpack(out)
        with open(os.path.join(app, "Info.plist"), "rb") as f:
            raw = f.read()
        self.assertTrue(raw.startswith(b"<?xml"), "XML plist stays XML")
        self.assertEqual(plistlib.loads(raw)["NSLocalNetworkUsageDescription"], "Discord's own reason")

    def test_windows_keeps_executable_bits(self):
        ipa = self.make_ipa()
        real = pp.os.name
        pp.os.name = "nt"  # only zip_mode() looks at this
        try:
            code, out, log = self.patch(ipa)
        finally:
            pp.os.name = real
        self.assertEqual(code, 0, log)
        with zipfile.ZipFile(out) as zf:
            mode = lambda n: (zf.getinfo(n).external_attr >> 16) & 0o777
            self.assertEqual(mode("Payload/Discord.app/Discord"), 0o755, "from the original IPA")
            self.assertEqual(mode("Payload/Discord.app/Frameworks/Prism.dylib"), 0o755, "new Mach-O is executable")
            self.assertEqual(mode("Payload/Discord.app/Info.plist"), 0o644)

    @unittest.skipUnless(LIPO, "needs lipo")
    def test_fat_binary(self):
        # Two arm64 slices with different subtypes stand in for a universal binary.
        other = os.path.join(self.tmp, "DiscordOther")
        buf = bytearray(read(self.signed))
        struct.pack_into("<i", buf, 8, 1)  # cpusubtype ARM64_V8
        with open(other, "wb") as f:
            f.write(buf)
        fat = os.path.join(self.tmp, "DiscordFat")
        run([LIPO, "-create", self.signed, other, "-output", fat])
        code, out, log = self.patch(self.make_ipa(binary=fat))
        self.assertEqual(code, 0, log)
        _, app = self.unpack(out)
        main = os.path.join(app, "Discord")
        _, slices = pp.read_slices(main)
        self.assertEqual(len(slices), 2)
        for s in slices:
            self.assertIn(pp.LOAD_PATH, s.dylibs())
            self.assertFalse(s.has_signature())
        run([LIPO, "-info", main])  # still a well-formed fat file


if __name__ == "__main__":
    unittest.main(verbosity=2)
