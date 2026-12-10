#!/usr/bin/env python3
"""Validate a TP-LINK sysupgrade image before it is allowed to be flashed.

Checks (all offsets are inside the firmware partition, which starts at flash 0x20000):
  * header version 0x01000000, kernel_ofs == 0x200
  * hw_id == 0x32200002 (TL-MR3220 v2)
  * squashfs magic directly after the kernel -> rootfs is found by the parser
  * total size < 0x7C0000 so nothing is written near ART (0x7F0000)
"""
import hashlib
import struct
import sys

TPLINK_HWID_MR3220V2 = 0x32200002
FW_MAX = 0x7C0000          # mktplinkfw 8Mlzma fw_max_len
ART_OFFSET_IN_FLASH = 0x7F0000
PART_OFFSET = 0x20000
SQUASHFS_MAGIC = b"hsqs"

def be32(b, o):
    return struct.unpack(">I", b[o:o + 4])[0]

def main(path):
    with open(path, "rb") as fh:
        data = fh.read()

    ok = True
    def check(cond, msg):
        nonlocal ok
        print(("  [PASS] " if cond else "  [FAIL] ") + msg)
        ok = ok and bool(cond)

    print("image:", path)
    print("  size: %d bytes (%.2f MiB)" % (len(data), len(data) / 1048576.0))

    check(len(data) >= 0x200, "file has a TP-LINK header")
    ver = be32(data, 0)
    check(ver == 0x01000000, "header version 0x%08X == 0x01000000" % ver)
    hw_id = be32(data, 64)
    check(hw_id == TPLINK_HWID_MR3220V2,
          "hw_id 0x%08X == 0x%08X" % (hw_id, TPLINK_HWID_MR3220V2))
    kernel_ofs = be32(data, 128)
    kernel_len = be32(data, 132)
    rootfs_ofs = be32(data, 136)
    rootfs_len = be32(data, 140)
    check(kernel_ofs == 0x200, "kernel_ofs 0x%X == 0x200" % kernel_ofs)
    check(kernel_len > 0, "kernel_len 0x%X > 0" % kernel_len)
    # mktplinkfw aligns the rootfs start (4 KiB) instead of placing it right
    # after the kernel, so the header field at 0x88 is authoritative.
    check(kernel_ofs + kernel_len <= rootfs_ofs <= kernel_ofs + kernel_len + 0xFFF,
          "rootfs_ofs 0x%X follows kernel end 0x%X"
          % (rootfs_ofs, kernel_ofs + kernel_len))
    check(0 < rootfs_ofs < len(data) and rootfs_ofs + rootfs_len <= len(data),
          "rootfs [0x%X, 0x%X) inside image" % (rootfs_ofs, rootfs_ofs + rootfs_len))
    magic = data[rootfs_ofs:rootfs_ofs + 4]
    check(magic == SQUASHFS_MAGIC, "squashfs magic at 0x%X (%r)" % (rootfs_ofs, magic))

    # Everything written must stop before ART (flash 0x7F0000).  Allow the
    # 64 KiB safety gap: 0x7C0000 fits 0x7E0000, ART is at 0x7F0000.
    end_in_flash = PART_OFFSET + len(data)
    check(len(data) <= FW_MAX,
          "size %d <= %d (fw_max_len 8Mlzma, flash end 0x%X)"
          % (len(data), FW_MAX, end_in_flash))
    check(end_in_flash <= ART_OFFSET_IN_FLASH,
          "image end 0x%X <= ART 0x%X" % (end_in_flash, ART_OFFSET_IN_FLASH))

    print("  md5:", hashlib.md5(data).hexdigest())
    if not ok:
        print("RESULT: REJECTED")
        return 1
    print("RESULT: OK - safe to flash (Breed web console or sysupgrade -n)")
    return 0

if __name__ == "__main__":
    sys.exit(main(sys.argv[1]))
