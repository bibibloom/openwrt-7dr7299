#!/usr/bin/env python3
"""Static verification for the 7DR7299 V8-Lzma firmware."""
import argparse
import glob
import hashlib
import lzma
import os
import struct
import sys
import zlib

# kmod-oaf is vermagic-bound and must be inside the firmware image.
REQUIRED_PACKAGES = ("kmod-oaf",)
# appfilter + luci-app-oaf are userspace (=m). They are built as standalone
# .apk attachments, NOT installed in rootfs, so they must not be in the manifest.
FORBIDDEN_PACKAGES = ("appfilter", "luci-app-oaf")
# Optional APK attachments shipped alongside the firmware for on-demand install.
REQUIRED_ATTACHMENTS = ("appfilter", "luci-app-oaf")
REQUIRED_CONFIG = (
    # NOTE: CONFIG_KERNEL_DEBUG_INFO=y is intentionally NOT required here.
    # In kernel 6.12 DEBUG_INFO_BTF selects DEBUG_INFO implicitly, and OpenWrt
    # does not record the implied KERNEL_ wrapper symbol in config.buildinfo
    # (verified on run 48918619247: BTF=y, REDUCED cleared, BTF_MODULES=y all
    # present while the plain DEBUG_INFO line is absent). Real BTF presence is
    # proven by the .BTF magic scan on the decompressed kernel below.
    "CONFIG_KERNEL_DEBUG_INFO_BTF=y",
    "# CONFIG_KERNEL_DEBUG_INFO_REDUCED is not set",
    "CONFIG_KERNEL_DEBUG_INFO_BTF_MODULES=y",
    "CONFIG_PACKAGE_kmod-oaf=y",
    "CONFIG_PACKAGE_appfilter=m",
    "CONFIG_PACKAGE_luci-app-oaf=m",
)


def cstr(data, offset):
    end = data.find(b"\0", offset)
    if end < 0:
        raise ValueError("unterminated FIT string")
    return data[offset:end].decode("utf-8", "replace")


def parse_fit(data):
    magic, total, off_struct, off_strings, _ = struct.unpack_from(">IIIII", data, 0)
    if magic != 0xD00DFEED:
        raise ValueError(f"bad FIT magic: {magic:#x}")
    strings = data[off_strings:]
    pos = off_struct
    stack = []
    nodes = {}
    while pos < total:
        token = struct.unpack_from(">I", data, pos)[0]
        pos += 4
        if token == 1:
            name = cstr(data, pos)
            pos = (pos + len(name) + 1 + 3) & ~3
            stack.append(name or "/")
        elif token == 2:
            stack.pop()
        elif token == 3:
            length, nameoff = struct.unpack_from(">II", data, pos)
            pos += 8
            value = data[pos:pos + length]
            pos = (pos + length + 3) & ~3
            name = cstr(strings, nameoff)
            path = "/".join(stack)
            if path.startswith("//images/kernel-1"):
                nodes.setdefault(path, {})[name] = value
        elif token == 9:
            break
        else:
            raise ValueError(f"unexpected FIT token {token:#x}")
    return total, nodes


def text_prop(value):
    return value.rstrip(b"\0").decode("utf-8", "replace")


def int_prop(value):
    return int.from_bytes(value, "big")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("image")
    ap.add_argument("manifest")
    ap.add_argument("buildinfo")
    ap.add_argument(
        "plugin_apks_dir",
        nargs="?",
        help="directory holding the on-demand OAF plugin .apk attachments",
    )
    ap.add_argument(
        "--no-lzma",
        action="store_true",
        help="verify the no-LZMA variant: expect stock gzip FIT kernel instead",
    )
    args = ap.parse_args()

    failures = []
    image = open(args.image, "rb").read()
    total, nodes = parse_fit(image)
    kernel = nodes.get("//images/kernel-1", {})
    compression = text_prop(kernel.get("compression", b""))
    expected_compression = "gzip" if args.no_lzma else "lzma"
    print(f"FIT kernel compression: {compression}")
    if compression != expected_compression:
        failures.append(
            f"kernel compression is {compression!r}, expected {expected_compression!r}"
        )

    payload_offset = total + int_prop(kernel["data-offset"])
    payload_size = int_prop(kernel["data-size"])
    payload = image[payload_offset:payload_offset + payload_size]
    crc = int_prop(nodes["//images/kernel-1/hash-1"]["value"])
    sha1 = nodes["//images/kernel-1/hash-2"]["value"].hex()
    if zlib.crc32(payload) != crc:
        failures.append("kernel FIT crc32 mismatch")
    if hashlib.sha1(payload).hexdigest() != sha1:
        failures.append("kernel FIT sha1 mismatch")
    try:
        if args.no_lzma:
            raw = zlib.decompress(payload, 16 + zlib.MAX_WBITS)
        else:
            raw = lzma.decompress(payload)
        print(f"kernel payload: {payload_size:,} B -> {len(raw):,} B raw")
    except (lzma.LZMAError, zlib.error) as exc:
        failures.append(f"kernel payload is not decodable {expected_compression}: {exc}")
        raw = b""

    # Prove BTF is really embedded: scan the decompressed kernel for the .BTF
    # section header (magic 0xeB9F, version 1, header length 24).
    btf_magic = b"\x9f\xeb"
    found = False
    pos = raw.find(btf_magic)
    while pos >= 0:
        if pos + 8 <= len(raw) and raw[pos + 2] == 1 and \
                int.from_bytes(raw[pos + 4:pos + 8], "little") == 24:
            found = True
            break
        pos = raw.find(btf_magic, pos + 1)
    print(f"BTF section header in kernel image: {'OK' if found else 'NOT FOUND'}")
    if not found:
        failures.append("no BTF (.BTF magic 0xeB9F, v1, hdr_len 24) found in kernel image")

    manifest_lines = open(args.manifest, encoding="utf-8", errors="replace").read().splitlines()
    for package in REQUIRED_PACKAGES:
        line = f"{package} - "
        present = any(l.startswith(line) for l in manifest_lines)
        print(f"manifest (built-in) {package}: {'OK' if present else 'MISSING'}")
        if not present:
            failures.append(f"manifest missing built-in package {package}")
    for package in FORBIDDEN_PACKAGES:
        line = f"{package} - "
        present = any(l.startswith(line) for l in manifest_lines)
        print(f"manifest (must be optional) {package}: {'ABSENT' if not present else 'BUILT-IN (unexpected)'}")
        if present:
            failures.append(f"{package} should be an attachment, but is built into the image")

    buildinfo = open(args.buildinfo, encoding="utf-8", errors="replace").read().splitlines()
    for setting in REQUIRED_CONFIG:
        present = setting in buildinfo
        print(f"config {setting}: {'OK' if present else 'MISSING'}")
        if not present:
            failures.append(f"buildinfo missing {setting}")

    if args.plugin_apks_dir:
        print(f"\nOAF plugin APK attachments in {args.plugin_apks_dir}:")
        for package in REQUIRED_ATTACHMENTS:
            pattern = os.path.join(args.plugin_apks_dir, f"{package}-*.apk")
            matches = glob.glob(pattern)
            print(f"  {package}: {'OK ' + os.path.basename(matches[0]) if matches else 'MISSING'}")
            if not matches:
                failures.append(f"missing plugin APK attachment for {package} (matched {pattern})")

    if failures:
        print("\nFirmware verification FAILED:")
        for failure in failures:
            print(f"  - {failure}")
        return 1
    variant = "gzip FIT + BTF + built-in kmod-oaf + OAF plugin APKs" if args.no_lzma \
        else "LZMA FIT + BTF + built-in kmod-oaf + OAF plugin APKs"
    print(f"\nFirmware verification passed: {variant}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
