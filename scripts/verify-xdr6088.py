#!/usr/bin/env python3
"""Static verification for XDR6088 V1.0 sysupgrade-tar firmware.

Checks the stock-partition image contract (sysupgrade-tar with kernel/root/
CONTROL), the LZMA FIT kernel, the real BTF section, and every vermagic-bound
kmod that must be built into the image.
"""
import argparse
import hashlib
import lzma
import struct
import sys
import tarfile

REQUIRED_PACKAGES = (
    "kmod-dummy",
    "kmod-netlink-diag",
    "kmod-oaf",
    "kmod-sched-cake",
    "kmod-ipt-ipopt",
    "kmod-nfnetlink-queue",
    "kmod-nft-queue",
    "kmod-sched-bpf",
    "kmod-mediatek_hnat",
    "kmod-ipt-offload",
    "luci-app-turboacc-mtk",
    "luci-app-eqos-mtk",
)
# Userspace OAF plugins are =m attachments, not part of the rootfs.
FORBIDDEN_PACKAGES = ("appfilter", "luci-app-oaf", "honk", "luci-app-honk")
REQUIRED_CONFIG = (
    "CONFIG_TARGET_DEVICE_mediatek_filogic_DEVICE_tplink_tl-xdr6088=y",
    "CONFIG_KERNEL_DEBUG_INFO_BTF=y",
    "# CONFIG_KERNEL_DEBUG_INFO_REDUCED is not set",
    "CONFIG_KERNEL_FUNCTION_TRACER=y",
    "CONFIG_KERNEL_DYNAMIC_FTRACE=y",
    "CONFIG_PACKAGE_kmod-dummy=y",
    "CONFIG_PACKAGE_kmod-netlink-diag=y",
    "CONFIG_PACKAGE_kmod-oaf=y",
    "CONFIG_PACKAGE_luci-app-turboacc-mtk=y",
    "CONFIG_PACKAGE_luci-app-eqos-mtk=y",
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
    pos, stack, nodes = off_struct, [], {}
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


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("image")
    ap.add_argument("manifest")
    ap.add_argument("buildinfo")
    args = ap.parse_args()
    failures = []

    image = open(args.image, "rb").read()
    print(f"image sha256: {hashlib.sha256(image).hexdigest()}")
    with tarfile.open(args.image, "r:") as tf:
        names = tf.getnames()
        print("sysupgrade-tar members:", names)
        # sysupgrade-tar.sh packs everything under "sysupgrade-<board>/", so
        # the tail before the member name is a HYPHEN, not a slash. Match the
        # member file name itself and let the CONTROL content check (below)
        # enforce the board identity.
        for part in ("kernel", "root", "CONTROL"):
            hit = [n for n in names if n.endswith(f"/{part}")]
            print(f"sysupgrade-tar member {part}: {'OK' if hit else 'MISSING'}")
            if not hit:
                failures.append(f"sysupgrade-tar missing {part}")
        kernel_name = next((n for n in names if n.endswith("/kernel")), None)
        control_name = next((n for n in names if n.endswith("/CONTROL")), None)
        if not kernel_name:
            print("cannot verify FIT/BTF: kernel member missing")
            return 1
        kernel = tf.extractfile(kernel_name).read()
        control = tf.extractfile(control_name).read().decode("utf-8", "replace") if control_name else ""
        if "BOARD=tplink_tl-xdr6088" not in control:
            failures.append("CONTROL BOARD is not tplink_tl-xdr6088")

    total, nodes = parse_fit(kernel)
    k = nodes.get("//images/kernel-1", {})
    compression = k.get("compression", b"").rstrip(b"\0").decode("utf-8", "replace")
    print(f"FIT kernel compression: {compression}")
    if compression != "lzma":
        failures.append(f"kernel compression {compression!r}, expected 'lzma'")
    if "data-offset" in k and "data-size" in k:
        payload_offset = total + int.from_bytes(k["data-offset"], "big")
        payload_size = int.from_bytes(k["data-size"], "big")
        payload = kernel[payload_offset:payload_offset + payload_size]
    elif "data" in k:
        # mkimage without the external-data (-E) mode embeds the payload in
        # the kernel-1 node itself.
        payload = k["data"]
        payload_size = len(payload)
    else:
        print("FIT kernel-1 properties:", sorted(k))
        failures.append("FIT kernel-1 has neither data-offset nor data")
        return 1
    raw = lzma.decompress(payload)
    print(f"kernel payload: {payload_size:,} B -> {len(raw):,} B raw")

    btf_magic = b"\x9f\xeb"
    found, pos = False, raw.find(btf_magic)
    while pos >= 0:
        if pos + 8 <= len(raw) and raw[pos + 2] == 1 and \
                int.from_bytes(raw[pos + 4:pos + 8], "little") == 24:
            found = True
            break
        pos = raw.find(btf_magic, pos + 1)
    print(f"BTF section header: {'OK' if found else 'NOT FOUND'}")
    if not found:
        failures.append("no .BTF section (magic 0xeB9F v1 hdr_len 24) in kernel")

    manifest = open(args.manifest, encoding="utf-8", errors="replace").read().splitlines()
    for package in REQUIRED_PACKAGES:
        present = any(line.startswith(f"{package} - ") for line in manifest)
        print(f"manifest {package}: {'OK' if present else 'MISSING'}")
        if not present:
            failures.append(f"manifest missing {package}")
    for package in FORBIDDEN_PACKAGES:
        present = any(line.startswith(f"{package} - ") for line in manifest)
        print(f"manifest {package}: {'BUILT-IN (unexpected)' if present else 'ABSENT'}")
        if present:
            failures.append(f"{package} must be installed after flashing, not built in")

    buildinfo = open(args.buildinfo, encoding="utf-8", errors="replace").read().splitlines()
    for setting in REQUIRED_CONFIG:
        present = setting in buildinfo
        print(f"config {setting}: {'OK' if present else 'MISSING'}")
        if not present:
            failures.append(f"buildinfo missing {setting}")

    if failures:
        print("\nFirmware verification FAILED:")
        for failure in failures:
            print(f"  - {failure}")
        return 1
    print("\nFirmware verification passed: stock partition + LZMA FIT + BTF + kmods")
    return 0


if __name__ == "__main__":
    sys.exit(main())
