#!/usr/bin/env python3
"""Pillar patcher: adds Prism.dylib to your own decrypted Discord IPA.

    python3 prism-patch.py Discord.ipa
    python3 prism-patch.py Discord.ipa --dylib Prism.dylib -o Discord-Pillar.ipa
    python3 prism-patch.py Discord.ipa --strip-extensions --embed-bundle prism.js

What it does, in order:
  1. Unpacks the IPA and refuses it if any Mach-O is still FairPlay-encrypted.
  2. Removes the old signature (_CodeSignature, embedded.mobileprovision,
     SC_Info, and the main binary's LC_CODE_SIGNATURE) and everything outside
     Payload/ (iTunesMetadata.plist carries the Apple ID that bought the app).
  3. Optionally removes app extensions (--strip-extensions).
  4. Copies Prism.dylib into Frameworks/ and adds an LC_LOAD_DYLIB for
     @executable_path/Frameworks/Prism.dylib, then checks it with otool -L.
  5. Edits Info.plist: Files app access, local-network ATS exception and the
     local network usage description.
  6. Zips the result. Sign and install it with SideStore or AltStore.

Python 3.8+, standard library only. Nothing is uploaded anywhere.
"""

import argparse
import os
import plistlib
import shutil
import stat
import struct
import subprocess
import sys
import tempfile
import zipfile

DYLIB_NAME = "Prism.dylib"
LOAD_PATH = "@executable_path/Frameworks/" + DYLIB_NAME
BUNDLE_DIR = "Prism"  # <App>.app/Prism/prism.js, read by the loader
DISCORD_BUNDLE_ID = "com.hammerandchisel.discord"
LOCAL_NETWORK_REASON = (
    "Pillar uses your local network to load plugins from a development server on your computer."
)

# Mach-O constants (mach-o/loader.h, mach-o/fat.h)
MH_MAGIC_64 = 0xFEEDFACF
MH_MAGIC = 0xFEEDFACE
FAT_MAGIC = 0xCAFEBABE
FAT_MAGIC_64 = 0xCAFEBABF
CPU_TYPE_ARM64 = 0x0100000C
MH_EXECUTE = 0x2
MH_DYLIB = 0x6
LC_SEGMENT_64 = 0x19
LC_LOAD_DYLIB = 0xC
LC_LOAD_WEAK_DYLIB = 0x80000018
LC_CODE_SIGNATURE = 0x1D
LC_ENCRYPTION_INFO = 0x21
LC_ENCRYPTION_INFO_64 = 0x2C
HEADER_64 = 32
PAGE = 0x4000


class PatchError(Exception):
    pass


def info(msg):
    print("  " + msg)


def step(msg):
    print("\n» " + msg)


def warn(msg):
    print("  ! " + msg)


# ---------------------------------------------------------------- Mach-O


def slices(buf):
    """Yields (offset, size) of each Mach-O slice in a thin or fat binary."""
    if len(buf) < 8:
        return
    magic_be = struct.unpack_from(">I", buf, 0)[0]
    if magic_be in (FAT_MAGIC, FAT_MAGIC_64):
        count = struct.unpack_from(">I", buf, 4)[0]
        for i in range(count):
            if magic_be == FAT_MAGIC:
                _, _, off, size, _ = struct.unpack_from(">iiIII", buf, 8 + i * 20)
            else:
                _, _, off, size, _, _ = struct.unpack_from(">iiQQII", buf, 8 + i * 32)
            yield off, size
        return
    magic_le = struct.unpack_from("<I", buf, 0)[0]
    if magic_le in (MH_MAGIC_64, MH_MAGIC):
        yield 0, len(buf)


def is_macho(path):
    try:
        with open(path, "rb") as f:
            head = f.read(4)
    except OSError:
        return False
    if len(head) < 4:
        return False
    return struct.unpack(">I", head)[0] in (FAT_MAGIC, FAT_MAGIC_64) or struct.unpack("<I", head)[0] in (
        MH_MAGIC_64,
        MH_MAGIC,
    )


class Slice:
    """A parsed 64-bit Mach-O slice inside `buf` (a bytearray of the whole file)."""

    def __init__(self, buf, off, size):
        self.buf, self.off, self.size = buf, off, size
        magic, self.cputype, _, self.filetype, self.ncmds, self.sizeofcmds = struct.unpack_from(
            "<IiiIII", buf, off
        )
        if magic == MH_MAGIC:
            raise PatchError("32-bit Mach-O slices are not supported")
        if magic != MH_MAGIC_64:
            raise PatchError("not a Mach-O slice at offset %d" % off)

    def commands(self):
        """Yields (absolute offset, cmd, cmdsize)."""
        p = self.off + HEADER_64
        end = p + self.sizeofcmds
        for _ in range(self.ncmds):
            if p + 8 > end:
                raise PatchError("load commands are truncated")
            cmd, cmdsize = struct.unpack_from("<II", self.buf, p)
            if cmdsize < 8 or p + cmdsize > end:
                raise PatchError("malformed load command")
            yield p, cmd, cmdsize
            p += cmdsize

    def cryptid(self):
        for p, cmd, _ in self.commands():
            if cmd in (LC_ENCRYPTION_INFO, LC_ENCRYPTION_INFO_64):
                return struct.unpack_from("<I", self.buf, p + 16)[0]
        return 0

    def dylibs(self):
        out = []
        for p, cmd, cmdsize in self.commands():
            if cmd in (LC_LOAD_DYLIB, LC_LOAD_WEAK_DYLIB):
                name_off = struct.unpack_from("<I", self.buf, p + 8)[0]
                raw = bytes(self.buf[p + name_off : p + cmdsize])
                out.append(raw.split(b"\0", 1)[0].decode("utf-8", "replace"))
        return out

    def has_signature(self):
        return any(cmd == LC_CODE_SIGNATURE for _, cmd, _ in self.commands())

    def header_space(self):
        """Bytes free between the end of the load commands and the first file data."""
        first = self.size
        for p, cmd, _ in self.commands():
            if cmd != LC_SEGMENT_64:
                continue
            fileoff, filesize = struct.unpack_from("<QQ", self.buf, p + 40)
            nsects = struct.unpack_from("<I", self.buf, p + 64)[0]
            if filesize and fileoff:
                first = min(first, fileoff)
            for i in range(nsects):
                s = p + 72 + i * 80
                size = struct.unpack_from("<Q", self.buf, s + 40)[0]
                offset = struct.unpack_from("<I", self.buf, s + 48)[0]
                if offset and size:
                    first = min(first, offset)
        return first - (HEADER_64 + self.sizeofcmds)

    def _set_cmd_totals(self, ncmds, sizeofcmds):
        self.ncmds, self.sizeofcmds = ncmds, sizeofcmds
        struct.pack_into("<II", self.buf, self.off + 16, ncmds, sizeofcmds)

    def remove_signature(self):
        """Drops LC_CODE_SIGNATURE and the signature blob. Returns the new slice size."""
        for p, cmd, cmdsize in self.commands():
            if cmd != LC_CODE_SIGNATURE:
                continue
            dataoff, datasize = struct.unpack_from("<II", self.buf, p + 8)
            # Shift the following load commands down and zero the freed tail.
            end = self.off + HEADER_64 + self.sizeofcmds
            self.buf[p : end - cmdsize] = self.buf[p + cmdsize : end]
            self.buf[end - cmdsize : end] = bytes(cmdsize)
            self._set_cmd_totals(self.ncmds - 1, self.sizeofcmds - cmdsize)
            if dataoff + datasize != self.size:
                # Not at the end: leave the bytes, the signer will add its own.
                return self.size
            for q, c, _ in self.commands():
                if c != LC_SEGMENT_64:
                    continue
                segname = bytes(self.buf[q + 8 : q + 24]).split(b"\0", 1)[0]
                if segname == b"__LINKEDIT":
                    fileoff = struct.unpack_from("<Q", self.buf, q + 40)[0]
                    filesize = dataoff - fileoff
                    vmsize = (filesize + PAGE - 1) // PAGE * PAGE
                    struct.pack_into("<Q", self.buf, q + 32, vmsize)
                    struct.pack_into("<Q", self.buf, q + 48, filesize)
            return dataoff
        return self.size

    def add_dylib(self, path):
        """Appends an LC_LOAD_DYLIB. Returns False if it was already there."""
        if path in self.dylibs():
            return False
        name = path.encode("utf-8") + b"\0"
        cmdsize = (24 + len(name) + 7) // 8 * 8
        space = self.header_space()
        if space < cmdsize:
            raise PatchError(
                "not enough free space in the Mach-O header for a new load command "
                "(%d bytes free, %d needed)" % (space, cmdsize)
            )
        at = self.off + HEADER_64 + self.sizeofcmds
        if any(self.buf[at : at + cmdsize]):
            raise PatchError("the Mach-O header padding is not empty; refusing to overwrite it")
        cmd = struct.pack("<IIIIII", LC_LOAD_DYLIB, cmdsize, 24, 2, 0, 0) + name
        self.buf[at : at + cmdsize] = cmd + bytes(cmdsize - len(cmd))
        self._set_cmd_totals(self.ncmds + 1, self.sizeofcmds + cmdsize)
        return True


def read_slices(path):
    with open(path, "rb") as f:
        buf = bytearray(f.read())
    return buf, [Slice(buf, off, size) for off, size in slices(buf)]


def check_dylib(path):
    if not os.path.isfile(path):
        raise PatchError("dylib not found: %s" % path)
    try:
        _, parsed = read_slices(path)
    except (PatchError, struct.error) as e:
        raise PatchError("%s is not a valid Mach-O file (%s)" % (path, e))
    arm64 = [s for s in parsed if s.cputype == CPU_TYPE_ARM64]
    if not arm64:
        raise PatchError("%s has no arm64 slice" % path)
    if any(s.filetype != MH_DYLIB for s in arm64):
        raise PatchError("%s is not a dynamic library" % path)


def patch_main_binary(path):
    """Removes the signature and adds the load command on every slice."""
    buf, parsed = read_slices(path)
    if not parsed:
        raise PatchError("main executable is not a Mach-O file")
    if not any(s.cputype == CPU_TYPE_ARM64 for s in parsed):
        raise PatchError("main executable has no arm64 slice")
    if any(s.filetype != MH_EXECUTE for s in parsed):
        raise PatchError("main executable is not an executable")

    fat = len(parsed) > 1 or parsed[0].off != 0
    added = False
    new_sizes = []
    for s in parsed:
        if s.cryptid():
            raise PatchError("main executable is still encrypted")
        if s.has_signature():
            new_size = s.remove_signature()
            if fat and new_size < s.size:
                buf[s.off + new_size : s.off + s.size] = bytes(s.size - new_size)
            s.size = new_size
        added = s.add_dylib(LOAD_PATH) or added
        new_sizes.append(s.size)

    if fat:
        magic = struct.unpack_from(">I", buf, 0)[0]
        for i, size in enumerate(new_sizes):
            if magic == FAT_MAGIC:
                struct.pack_into(">I", buf, 8 + i * 20 + 12, size)
            else:
                struct.pack_into(">Q", buf, 8 + i * 32 + 16, size)
    else:
        del buf[new_sizes[0] :]

    mode = os.stat(path).st_mode
    with open(path, "wb") as f:
        f.write(buf)
    os.chmod(path, mode)
    return added


def verify_main_binary(path):
    _, parsed = read_slices(path)
    for s in parsed:
        if LOAD_PATH not in s.dylibs():
            raise PatchError("verification failed: load command missing from a slice")
        if s.has_signature():
            raise PatchError("verification failed: old code signature still present")


def find_otool():
    for name in ("otool", "llvm-otool"):
        if shutil.which(name):
            return [name]
    if shutil.which("xcrun"):
        return ["xcrun", "otool"]
    for d in os.environ.get("PATH", "").split(os.pathsep):
        try:
            for f in sorted(os.listdir(d)):
                if f.startswith("llvm-otool-"):
                    return [os.path.join(d, f)]
        except OSError:
            pass
    return None


def otool_verify(path):
    tool = find_otool()
    if not tool:
        warn("otool not found (it comes with Xcode Command Line Tools); used the built-in check only")
        return
    try:
        out = subprocess.run(tool + ["-L", path], capture_output=True, text=True, check=True).stdout
    except (OSError, subprocess.CalledProcessError) as e:
        raise PatchError("otool -L failed: %s" % e)
    for line in out.splitlines():
        if DYLIB_NAME in line:
            info("otool -L: " + line.strip())
    if LOAD_PATH not in out:
        raise PatchError("otool -L does not list %s" % LOAD_PATH)


# ---------------------------------------------------------------- IPA


def safe_extract(ipa, dest):
    """Extracts safely. Returns {archive name: unix mode} from the original IPA."""
    modes = {}
    try:
        zf = zipfile.ZipFile(ipa)
    except zipfile.BadZipFile:
        raise PatchError("%s is not a valid IPA (zip) file" % ipa)
    root = os.path.realpath(dest)
    with zf:
        for zi in zf.infolist():
            name = zi.filename
            target = os.path.realpath(os.path.join(dest, name))
            if name.startswith("/") or not (target == root or target.startswith(root + os.sep)):
                raise PatchError("IPA contains an unsafe path: %s" % name)
            mode = (zi.external_attr >> 16) & 0xFFFF
            if mode:
                modes[name.rstrip("/")] = mode
            if zi.is_dir():
                os.makedirs(target, exist_ok=True)
                continue
            os.makedirs(os.path.dirname(target), exist_ok=True)
            if stat.S_ISLNK(mode):
                link = zf.read(zi).decode("utf-8")
                resolved = os.path.realpath(os.path.join(os.path.dirname(target), link))
                if os.path.isabs(link) or not resolved.startswith(root + os.sep):
                    raise PatchError("IPA contains a symlink pointing outside it: %s" % name)
                try:
                    os.symlink(link, target)
                except OSError:
                    raise PatchError("could not create a symlink from the IPA (on Windows, turn on Developer Mode)")
                continue
            with zf.open(zi) as src, open(target, "wb") as out:
                shutil.copyfileobj(src, out)
            if mode & 0o777:
                os.chmod(target, mode & 0o777)
    return modes


def zip_mode(full, arc, modes):
    """Unix mode to store. Windows can't keep permission bits, so reuse the IPA's."""
    st = os.lstat(full)
    if os.name != "nt":
        return st.st_mode & 0xFFFF
    if arc.rstrip("/") in modes:
        return modes[arc.rstrip("/")]
    if stat.S_ISDIR(st.st_mode):
        return stat.S_IFDIR | 0o755
    return stat.S_IFREG | (0o755 if is_macho(full) else 0o644)


def write_ipa(src_dir, out_path, modes=None):
    modes = modes or {}
    tmp = out_path + ".partial"
    with zipfile.ZipFile(tmp, "w", zipfile.ZIP_DEFLATED, compresslevel=6) as zf:
        for dirpath, dirnames, filenames in os.walk(src_dir):
            dirnames.sort()
            rel_dir = os.path.relpath(dirpath, src_dir)
            entries = []
            if rel_dir != ".":
                entries.append((dirpath, rel_dir.replace(os.sep, "/") + "/"))
            for f in sorted(filenames) + [d for d in dirnames if os.path.islink(os.path.join(dirpath, d))]:
                full = os.path.join(dirpath, f)
                entries.append((full, os.path.relpath(full, src_dir).replace(os.sep, "/")))
            for full, arc in entries:
                mode = zip_mode(full, arc, modes)
                zi = zipfile.ZipInfo(arc, date_time=(2020, 1, 1, 0, 0, 0))
                zi.create_system = 3  # unix, so modes and links survive
                zi.external_attr = mode << 16
                if os.path.islink(full):
                    zf.writestr(zi, os.readlink(full), zipfile.ZIP_STORED)
                elif os.path.isdir(full):
                    zi.external_attr |= 0x10
                    zf.writestr(zi, b"", zipfile.ZIP_STORED)
                else:
                    zi.compress_type = zipfile.ZIP_DEFLATED
                    big = os.path.getsize(full) > 0x7FFFFFFF
                    with open(full, "rb") as src, zf.open(zi, "w", force_zip64=big) as dst:
                        shutil.copyfileobj(src, dst, 1024 * 1024)
    os.replace(tmp, out_path)


def find_app(payload):
    if not os.path.isdir(payload):
        raise PatchError("IPA has no Payload folder")
    apps = [d for d in os.listdir(payload) if d.endswith(".app")]
    if len(apps) != 1:
        raise PatchError("expected one .app in Payload, found %d" % len(apps))
    return os.path.join(payload, apps[0])


def macho_files(app):
    for dirpath, _, filenames in os.walk(app):
        for f in filenames:
            full = os.path.join(dirpath, f)
            if not os.path.islink(full) and is_macho(full):
                yield full


def check_encryption(app):
    encrypted = []
    for path in macho_files(app):
        try:
            _, parsed = read_slices(path)
        except (PatchError, struct.error):
            continue
        if any(s.cryptid() for s in parsed):
            encrypted.append(os.path.relpath(path, app))
    if encrypted:
        raise PatchError(
            "this IPA is still FairPlay-encrypted (%s). Pillar only works on a decrypted IPA "
            "that you dumped from your own device." % ", ".join(encrypted[:5])
        )


def remove_signatures(app):
    removed = 0
    for dirpath, dirnames, filenames in os.walk(app, topdown=True):
        for d in list(dirnames):
            if d in ("_CodeSignature", "SC_Info"):
                shutil.rmtree(os.path.join(dirpath, d))
                dirnames.remove(d)
                removed += 1
        for f in filenames:
            if f == "embedded.mobileprovision":
                os.remove(os.path.join(dirpath, f))
                removed += 1
    return removed


def strip_extensions(app):
    removed = []
    for sub in ("PlugIns", "Extensions", "Watch"):
        d = os.path.join(app, sub)
        if os.path.isdir(d):
            for name in sorted(os.listdir(d)):
                removed.append(sub + "/" + name)
            shutil.rmtree(d)
    return removed


def edit_info_plist(app):
    path = os.path.join(app, "Info.plist")
    with open(path, "rb") as f:
        raw = f.read()
    fmt = plistlib.FMT_BINARY if raw.startswith(b"bplist") else plistlib.FMT_XML
    plist = plistlib.loads(raw)

    plist["UIFileSharingEnabled"] = True
    plist["LSSupportsOpeningDocumentsInPlace"] = True
    ats = plist.get("NSAppTransportSecurity")
    if not isinstance(ats, dict):
        ats = {}
    ats["NSAllowsLocalNetworking"] = True
    plist["NSAppTransportSecurity"] = ats
    if not plist.get("NSLocalNetworkUsageDescription"):
        plist["NSLocalNetworkUsageDescription"] = LOCAL_NETWORK_REASON

    with open(path, "wb") as f:
        plistlib.dump(plist, f, fmt=fmt)
    return plist


def embed_bundle(app, bundle):
    if not os.path.isfile(bundle):
        raise PatchError("bundle not found: %s" % bundle)
    with open(bundle, "rb") as f:
        data = f.read()
    if not data or len(data) > 32 * 1024 * 1024:
        raise PatchError("bundle %s is empty or too large" % bundle)
    try:
        text = data.decode("utf-8")
    except UnicodeDecodeError:
        raise PatchError("bundle %s is not a UTF-8 JavaScript file" % bundle)
    if text.lstrip().startswith("<"):
        raise PatchError("bundle %s looks like an HTML page, not JavaScript" % bundle)
    dest = os.path.join(app, BUNDLE_DIR)
    os.makedirs(dest, exist_ok=True)
    shutil.copyfile(bundle, os.path.join(dest, "prism.js"))
    return len(data)


# ---------------------------------------------------------------- main


def patch(ipa, dylib, out, bundle=None, strip=False):
    check_dylib(dylib)
    work = tempfile.mkdtemp(prefix="prism-patch-")
    try:
        step("Unpacking " + os.path.basename(ipa))
        modes = safe_extract(ipa, work)
        # Only Payload/ is needed; iTunesMetadata.plist holds the buyer's Apple ID.
        for name in os.listdir(work):
            if name != "Payload":
                full = os.path.join(work, name)
                shutil.rmtree(full) if os.path.isdir(full) and not os.path.islink(full) else os.remove(full)
                info("removed " + name)
        app = find_app(os.path.join(work, "Payload"))
        with open(os.path.join(app, "Info.plist"), "rb") as f:
            plist = plistlib.load(f)
        executable = plist.get("CFBundleExecutable")
        if not executable or not os.path.isfile(os.path.join(app, executable)):
            raise PatchError("Info.plist has no valid CFBundleExecutable")
        bundle_id = plist.get("CFBundleIdentifier", "?")
        info("%s %s (%s)" % (bundle_id, plist.get("CFBundleShortVersionString", "?"), plist.get("CFBundleVersion", "?")))
        if bundle_id != DISCORD_BUNDLE_ID:
            warn("this doesn't look like Discord (%s); continuing anyway" % bundle_id)

        if strip:
            step("Removing app extensions")
            removed = strip_extensions(app)
            for r in removed:
                info("removed " + r)
            if not removed:
                info("none found")

        step("Checking encryption")
        check_encryption(app)
        info("not encrypted")

        step("Removing the old signature")
        info("removed %d signature files" % remove_signatures(app))

        step("Adding " + DYLIB_NAME)
        frameworks = os.path.join(app, "Frameworks")
        os.makedirs(frameworks, exist_ok=True)
        shutil.copyfile(dylib, os.path.join(frameworks, DYLIB_NAME))
        os.chmod(os.path.join(frameworks, DYLIB_NAME), 0o755)
        main = os.path.join(app, executable)
        if patch_main_binary(main):
            info("added load command " + LOAD_PATH)
        else:
            info("load command already present (IPA was patched before)")
        verify_main_binary(main)
        otool_verify(main)

        step("Editing Info.plist")
        edit_info_plist(app)
        info("UIFileSharingEnabled, LSSupportsOpeningDocumentsInPlace, NSAllowsLocalNetworking, "
             "NSLocalNetworkUsageDescription")

        if bundle:
            step("Embedding the runtime bundle")
            info("%s/prism.js (%d bytes)" % (BUNDLE_DIR, embed_bundle(app, bundle)))

        step("Writing " + out)
        write_ipa(work, out, modes)
        info("%.1f MB" % (os.path.getsize(out) / 1e6))
    finally:
        shutil.rmtree(work, ignore_errors=True)


def main(argv=None):
    here = os.path.dirname(os.path.abspath(__file__))
    p = argparse.ArgumentParser(
        description="Add Pillar to your own decrypted Discord IPA.",
        epilog="Install the result with SideStore or AltStore; they sign it with your Apple ID.",
    )
    p.add_argument("ipa", help="your decrypted Discord .ipa")
    p.add_argument("--dylib", default=os.path.join(here, DYLIB_NAME), help="path to Prism.dylib (default: next to this script)")
    p.add_argument("-o", "--output", help="output path (default: <input>-Pillar.ipa)")
    p.add_argument("--embed-bundle", metavar="PRISM_JS", help="also ship this prism.js inside the app")
    p.add_argument("--strip-extensions", action="store_true",
                   help="remove app extensions (free Apple IDs are limited to 10 app IDs a week)")
    p.add_argument("--force", action="store_true", help="overwrite the output file if it exists")
    args = p.parse_args(argv)

    ipa = os.path.abspath(args.ipa)
    out = os.path.abspath(args.output or os.path.splitext(ipa)[0] + "-Pillar.ipa")
    try:
        if not os.path.isfile(ipa):
            raise PatchError("no such file: %s" % args.ipa)
        if out == ipa:
            raise PatchError("output would overwrite the input IPA")
        if os.path.exists(out) and not args.force:
            raise PatchError("%s already exists (use --force to overwrite)" % out)
        patch(ipa, os.path.abspath(args.dylib), out, args.embed_bundle, args.strip_extensions)
    except PatchError as e:
        print("\n✗ " + str(e), file=sys.stderr)
        return 1
    except KeyboardInterrupt:
        return 130
    print("\n✓ Done: %s\n  Install it with SideStore or AltStore." % out)
    return 0


if __name__ == "__main__":
    sys.exit(main())
