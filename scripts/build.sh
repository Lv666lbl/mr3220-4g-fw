#!/usr/bin/env bash
# Build OpenWrt for TP-LINK TL-MR3220 v2 (AR9330) with the real 8MiB flash layout.
#
# Why this works without touching mach-*.c / DTS:
#   ar71xx uses the "tp-link" mtd parser (drivers/mtd/tplinkpart.c). It reads the
#   TP-LINK header at 0x20000 and computes:
#       art_offset = flash_size - 0x10000        -> 0x7F0000 on this device
#       kernel     = [0x20000, rootfs_start)
#       rootfs     = [rootfs_start, art_offset)
#   So the only thing that must change versus stock is the flash layout template:
#   tplink-4mlzma (IMAGE_SIZE 3904k) -> tplink-8mlzma (IMAGE_SIZE 7936k,
#   fw_max_len 0x7c0000, rootfs aligned dynamically right after the kernel).
#   Verified against the vendor dump: header says fw_length=0x7C0000, hw_id=0x32200002,
#   kernel_ofs=0x200, raw-lzma kernel (no uImage magic) => exactly tplink-8mlzma.
set -euo pipefail

BRANCH="${BRANCH:-v19.07.10}"
DEVICE="${DEVICE:-tl-mr3220-v2}"
EXTRA_PACKAGES="${EXTRA_PACKAGES:-}"
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="${WORK:-$REPO_DIR/openwrt}"
OUT="${OUT:-$REPO_DIR/out}"

log() { printf '\n\033[1;32m==> %s\033[0m\n' "$*"; }

rm -rf "$WORK"
mkdir -p "$OUT"

log "clone openwrt $BRANCH"
git clone --depth 1 -b "$BRANCH" https://github.com/openwrt/openwrt.git "$WORK"

cd "$WORK"

log "patch device profile: 4M -> 8M template"
FILE=target/linux/ar71xx/image/tiny-tp-link.mk
sed -i '/^define Device\/tl-mr3220-v2$/,/^endef$/ s|\$(Device/tplink-4mlzma)|$(Device/tplink-8mlzma)|' "$FILE"
if ! sed -n '/^define Device\/tl-mr3220-v2$/,/^endef$/p' "$FILE" | grep -q 'tplink-8mlzma'; then
	echo "FATAL: device profile patch did not apply" >&2
	sed -n '/^define Device\/tl-mr3220-v2$/,/^endef$/p' "$FILE" >&2
	exit 1
fi
sed -n '/^define Device\/tl-mr3220-v2$/,/^endef$/p' "$FILE"

log "overlay files"
mkdir -p files
cp -a "$REPO_DIR/files/." files/
chmod 0755 files/etc/uci-defaults/* files/usr/bin/* 2>/dev/null || true

log "feeds"
./scripts/feeds update -a
./scripts/feeds install -a

log "config"
case "$BRANCH" in
	v18.06.*) PKGLIST="$REPO_DIR/configs/packages-1806.txt" ;;
	*)        PKGLIST="$REPO_DIR/configs/packages-1907.txt" ;;
esac

: > .config
{
	echo 'CONFIG_TARGET_ar71xx=y'
	echo 'CONFIG_TARGET_ar71xx_tiny=y'
	echo "CONFIG_TARGET_ar71xx_tiny_DEVICE_${DEVICE}=y"
	echo "CONFIG_TARGET_DEVICE_ar71xx_tiny_DEVICE_${DEVICE}=y"
	echo 'CONFIG_TARGET_PER_DEVICE_ROOTFS=y'
	echo 'CONFIG_TARGET_MULTI_PROFILE=n'
	echo 'CONFIG_TARGET_ALL_PROFILES=n'
	echo 'CONFIG_DEVEL=y'
	echo 'CONFIG_IMAGEOPT=y'
	echo 'CONFIG_SIGNED_PACKAGES=n'
	echo 'CONFIG_CCACHE=n'
} >> .config

grep -v '^\s*#' "$PKGLIST" | grep -v '^\s*$' | while read -r pkg; do
	echo "CONFIG_PACKAGE_${pkg}=y"
done >> .config

if [ -n "$EXTRA_PACKAGES" ]; then
	for pkg in $EXTRA_PACKAGES; do echo "CONFIG_PACKAGE_${pkg}=y"; done >> .config
fi

make defconfig

grep -q "CONFIG_TARGET_ar71xx_tiny_DEVICE_${DEVICE}=y" .config || {
	echo "FATAL: device symbol not selected, .config device lines:" >&2
	grep -E '^CONFIG_TARGET_ar71xx' .config >&2 || true
	exit 1
}

log "selected packages (review)"
for p in luci luci-proto-3g luci-proto-qmi uqmi comgt chat kmod-ath9k \
         kmod-usb-net-qmi-wwan kmod-usb-net-cdc-ether kmod-usb-serial-option; do
	if grep -q "^CONFIG_PACKAGE_${p}=y" .config; then
		echo "  [ok]   $p"
	else
		echo "  [MISS] $p"
	fi
done

log "download"
make download -j"$(nproc)" || true

log "patch spi-nor: add Fudan FM25Q64 (JEDEC a1 4017, 8MiB) support"
make target/linux/prepare -j"$(nproc)" || { echo "FATAL: target/linux/prepare failed" >&2; exit 1; }
KDIR=$(ls -d build_dir/target-*/linux-ar71xx*/linux-4.14* 2>/dev/null | head -n1)
[ -n "$KDIR" ] || { echo "FATAL: kernel source dir not found" >&2; exit 1; }
python3 - "$KDIR" <<'PY'
import os, re, sys
path = os.path.join(sys.argv[1], 'drivers/mtd/spi-nor/spi-nor.c')
src = open(path).read()
if 'fm25q64' in src:
    print('already present')
    raise SystemExit(0)
pat = re.compile(r'^(\s*)\{ "w25q64",.*$', re.M)
m = pat.search(src)
if not m:
    raise SystemExit('FATAL: anchor { "w25q64" not found in spi-nor.c')
entry = m.group(1) + '{ "fm25q64", INFO(0xa14017, 0, 64 * 1024, 128, 0) },\n'
src = src[:m.start()] + entry + src[m.start():]
open(path, 'w').write(src)
print('patched:', path)
PY

log "build (this takes a while)"
if ! make -j"$(nproc)" 2>&1 | tee "$OUT/build.log"; then
	echo "FATAL: build failed, last errors:" >&2
	tail -n 80 "$OUT/build.log" >&2
	exit 1
fi

log "collect artifacts"
BIN="bin/targets/ar71xx/tiny"
ls -l "$BIN" || true

for f in "$BIN"/*tl-mr3220-v2*squashfs-sysupgrade.bin "$BIN"/*tl-mr3220-v2*squashfs-factory.bin; do
	[ -e "$f" ] || continue
	base="$(basename "$f")"
	cp -f "$f" "$OUT/${base}"
done

SYS="$OUT/openwrt-ar71xx-tiny-tl-mr3220-v2-squashfs-sysupgrade.bin"
[ -e "$SYS" ] || { echo "FATAL: sysupgrade image missing" >&2; exit 1; }

python3 "$REPO_DIR/scripts/verify.py" "$SYS"
md5sum "$OUT"/*.bin | tee "$OUT/md5sums.txt"
{
	echo "branch=$BRANCH"
	echo "device=$DEVICE"
	echo "kernel=$(cat .version 2>/dev/null || true)"
	echo "revision=$(cat include/version.mk 2>/dev/null | grep -E 'REVISION|VERSION_NUMBER' || true)"
} > "$OUT/build-info.txt"
grep -E '^CONFIG_PACKAGE_' .config | sed 's/^CONFIG_PACKAGE_//; s/=y$//' > "$OUT/packages-built.txt" || true

log "done"
ls -l "$OUT"
