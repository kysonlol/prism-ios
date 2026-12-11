#!/usr/bin/env python3

# Why didnt I use macholib bruh
# Well, why didnt claude use macholib


import struct
import sys
import os
import subprocess
import shutil
import plistlib

BINARY_PATH = "/Users/kyson/Downloads/com.roblox.robloxmobile_v2.748.1526_und3fined/Payload/Roblox.app/Roblox"
DYLIB_PATH = os.path.join(os.path.dirname(os.path.abspath(__file__)), "build", "libprism.dylib")
BUNDLE_PATH = os.path.join(os.path.dirname(DYLIB_PATH), "libprism.bundle")
DYLIB_INSTALL_NAME = "@executable_path/Frameworks/libprism/libprism.dylib"
KEY_BACKEND_ORIGIN = "https://getprism.getprism.workers.dev"
KEY_LOGIN_SCHEME = "prism-key-login"

MH_MAGIC_64 = 0xFEEDFACF
FAT_MAGIC   = 0xCAFEBABE
LC_SEGMENT_64 = 0x19
LC_LOAD_DYLIB = 0xC


def align_up(val, align):
    return (val + align - 1) & ~(align - 1)


def configure_info_plist(app_path):
    plist_path = os.path.join(app_path, "Info.plist")
    with open(plist_path, "rb") as f:
        original = f.read()
    info = plistlib.loads(original)
    info["PrismKeyBackendOrigin"] = KEY_BACKEND_ORIGIN
    info.pop("PrismKeyCertificateSHA256", None)
    url_types = info.setdefault("CFBundleURLTypes", [])
    if not any(KEY_LOGIN_SCHEME in entry.get("CFBundleURLSchemes", [])
               for entry in url_types):
        url_types.append({"CFBundleURLSchemes": [KEY_LOGIN_SCHEME]})
    updated = plistlib.dumps(info, sort_keys=False,
                            fmt=plistlib.FMT_BINARY if original.startswith(b"bplist00")
                            else plistlib.FMT_XML)
    backup_path = plist_path + ".bak"
    if not os.path.exists(backup_path):
        shutil.copy2(plist_path, backup_path)
    with open(plist_path, "wb") as f:
        f.write(updated)
    print(f"Configured account backend and login URL scheme in {plist_path}")


def build_load_dylib_command(dylib_path):
    enc = dylib_path.encode("utf-8") + b"\x00"
    name_offset = 24
    total_size = align_up(name_offset + len(enc), 8)
    enc = enc.ljust(total_size - name_offset, b"\x00")
    header = struct.pack("<IIIIII", LC_LOAD_DYLIB, total_size, name_offset,
                         2, 0x00010000, 0x00010000)
    return header + enc


def patch_macho_slice(data, base, install_name=DYLIB_PATH):
    """Patch one thin arm64 slice in place. Never changes file length."""
    magic = struct.unpack_from("<I", data, base)[0]
    if magic != MH_MAGIC_64:
        print(f"  Skipping slice, unexpected magic {magic:#010x}")
        return False

    ncmds, sizeofcmds = struct.unpack_from("<II", data, base + 16)
    cmds_start = base + 32
    cmds_end = cmds_start + sizeofcmds
    new_cmd = build_load_dylib_command(install_name)
    cmd_size = len(new_cmd)

    print(f"  Existing load commands: {ncmds}, size: {sizeofcmds} bytes")


    first_content = None
    off = cmds_start
    for _ in range(ncmds):
        cmd, size = struct.unpack_from("<II", data, off)
        if cmd == LC_LOAD_DYLIB:
            name_off = struct.unpack_from("<I", data, off + 8)[0]
            name = data[off + name_off: off + size].split(b"\x00")[0].decode()
            if name == install_name:
                print("  Dylib already injected, skipping.")
                return True
        if cmd == LC_SEGMENT_64:
            nsects = struct.unpack_from("<I", data, off + 64)[0]
            sect = off + 72
            for _ in range(nsects):
                s_size = struct.unpack_from("<Q", data, sect + 40)[0]
                s_off = struct.unpack_from("<I", data, sect + 48)[0]
                if s_size and s_off:
                    abs_off = base + s_off
                    if first_content is None or abs_off < first_content:
                        first_content = abs_off
                sect += 80
        off += size

    free = first_content - cmds_end
    print(f"  Free header padding: {free} bytes, need {cmd_size}")
    if cmd_size > free:
        print("  ERROR: not enough room. Use a shorter dylib path "
              "(e.g. @executable_path/libprism.dylib) or strip LC_CODE_SIGNATURE first.")
        return False

    if any(data[cmds_end:cmds_end + cmd_size]):
        print("  ERROR: padding is not zeroed, refusing to overwrite.")
        return False

    data[cmds_end:cmds_end + cmd_size] = new_cmd
    struct.pack_into("<II", data, base + 16, ncmds + 1, sizeofcmds + cmd_size)
    print(f"  Updated load commands: {ncmds + 1}, size: {sizeofcmds + cmd_size}")
    return True


def process_binary(src, install_name=DYLIB_PATH):
    with open(src, "rb") as f:
        data = bytearray(f.read())

    if struct.unpack_from(">I", data, 0)[0] == FAT_MAGIC:
        print("Detected FAT binary")
        nfat = struct.unpack_from(">I", data, 4)[0]
        ok = False
        for i in range(nfat):
            cputype, _, offset, size, _ = struct.unpack_from(">iiIII", data, 8 + i * 20)
            print(f"  Slice cputype={cputype:#x} offset=0x{offset:x}")
            ok |= patch_macho_slice(data, offset, install_name)
        return bytes(data) if ok else None

    if struct.unpack_from("<I", data, 0)[0] == MH_MAGIC_64:
        print("Detected thin little-endian 64-bit Mach-O")
        return bytes(data) if patch_macho_slice(data, 0, install_name) else None

    print("Unknown Mach-O magic")
    return None


def otool_check(path, label):
    print(f"\n[otool] {label}")
    for args in (["otool", "-L", path],):
        r = subprocess.run(args, capture_output=True, text=True)
        if r.returncode != 0:
            print(f"  otool failed: {r.stderr.strip()}")
            return False
        found_L = DYLIB_INSTALL_NAME in r.stdout
        print(f"  otool -L  : {'FOUND' if found_L else 'NOT FOUND'}")

    r = subprocess.run(["otool", "-l", path], capture_output=True, text=True)
    lines = r.stdout.splitlines()
    found_l = False
    for i, line in enumerate(lines):
        if DYLIB_INSTALL_NAME in line:
            found_l = True
            print("  otool -l  : FOUND, load command:")
            for l in lines[max(0, i - 4): i + 3]:
                print("     " + l.strip())
            break
    if not found_l:
        print("  otool -l  : NOT FOUND")
    return found_L and found_l


def adhoc_sign(path):
    print(f"\nAd-hoc signing: {path}")
    r = subprocess.run(["codesign", "--force", "--sign", "-", "--timestamp=none", path],
                       capture_output=True, text=True)
    if r.returncode != 0:
        print(f"codesign stderr: {r.stderr}")
        sys.exit(1)
    print("Ad-hoc signing complete.")


def main():
    backup = BINARY_PATH + ".bak"
    if not os.path.exists(BINARY_PATH) and not os.path.exists(backup):
        print(f"Binary not found: {BINARY_PATH}")
        sys.exit(1)

    configure_info_plist(os.path.dirname(BINARY_PATH))

    if not os.path.exists(backup):
        shutil.copy2(BINARY_PATH, backup)
        print(f"Backup created: {backup}")
    else:
        print(f"Backup exists, patching from it: {backup}")

    print(f"\nInjecting: {DYLIB_PATH}\n")
    patched = process_binary(backup, DYLIB_INSTALL_NAME)
    if patched is None:
        print("\nPatch failed, binary left untouched.")
        sys.exit(1)

    with open(BINARY_PATH, "wb") as f:
        f.write(patched)
    print(f"\nWrote patched binary ({len(patched)} bytes)")

    print("\nCopying dylib + resource bundle into app Frameworks/libprism/")
    app_frameworks_libprism = os.path.join(os.path.dirname(BINARY_PATH), "Frameworks", "libprism")
    os.makedirs(app_frameworks_libprism, exist_ok=True)

    dest_dylib = os.path.join(app_frameworks_libprism, "libprism.dylib")
    shutil.copy2(DYLIB_PATH, dest_dylib)
    print(f"  Copied libprism.dylib -> {dest_dylib}")

    dest_bundle = os.path.join(app_frameworks_libprism, "libprism.bundle")
    if os.path.exists(dest_bundle):
        shutil.rmtree(dest_bundle)
    shutil.copytree(BUNDLE_PATH, dest_bundle)
    print(f"  Copied libprism.bundle -> {dest_bundle}")

    subprocess.run(["codesign", "--force", "--sign", "-", "--timestamp=none", dest_dylib], check=True)
    print("  Signed libprism.dylib")

    ok_pre = otool_check(BINARY_PATH, "after patch, before signing")
    if not ok_pre:
        print("\nInjection NOT present in binary. Aborting before signing.")
        sys.exit(1)

    adhoc_sign(BINARY_PATH)
    ok_post = otool_check(BINARY_PATH, "after signing")
    print("\nDone." if ok_post else "\nWARNING: dylib missing after signing.")


if __name__ == "__main__":
    main()
