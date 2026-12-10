#!/usr/bin/env bash
# EXPERIMENTAL route 2: ath79 / Linux 5.15 port of TL-MR3220 v2 with 8 MiB flash.
# Not needed for the safe rebuild (build.sh). Use only after the 18.06/19.07 image
# has been validated on the device.
set -euo pipefail

BRANCH="${BRANCH:-v23.05.5}"
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="${WORK:-$REPO_DIR/openwrt-ath79}"
OUT="${OUT:-$REPO_DIR/out-ath79}"
DEVICE="tplink_tl-mr3220-v2-8m"

log() { printf '\n\033[1;32m==> %s\033[0m\n' "$*"; }

rm -rf "$WORK"; mkdir -p "$OUT"
git clone --depth 1 -b "$BRANCH" https://github.com/openwrt/openwrt.git "$WORK"
cd "$WORK"

log "install DTS + device definition"
cp "$REPO_DIR/dts/ar9330_tplink_tl-mr3220-v2.dts" target/linux/ath79/dts/
cat >> target/linux/ath79/image/tiny-tp-link.mk <<'EOF'

define Device/tplink_tl-mr3220-v2-8m
  $(Device/tplink-8mlzma)
  SOC := ar9330
  DEVICE_MODEL := TL-MR3220
  DEVICE_VARIANT := v2 (8M)
  DEVICE_PACKAGES := kmod-usb-chipidea2 kmod-usb-ledtrig-usbport
  TPLINK_HWID := 0x32200002
  IMAGE_SIZE := 7872k
  SUPPORTED_DEVICES += tl-mr3220-v2
endef
TARGET_DEVICES += tplink_tl-mr3220-v2-8m
EOF

mkdir -p files
cp -a "$REPO_DIR/files/." files/
chmod 0755 files/etc/uci-defaults/* files/usr/bin/* 2>/dev/null || true

log "feeds"
./scripts/feeds update -a
./scripts/feeds install -a

log "config"
: > .config
{
	echo 'CONFIG_TARGET_ath79=y'
	echo 'CONFIG_TARGET_ath79_tiny=y'
	echo "CONFIG_TARGET_ath79_tiny_DEVICE_${DEVICE}=y"
	echo "CONFIG_TARGET_DEVICE_ath79_tiny_DEVICE_${DEVICE}=y"
	echo 'CONFIG_DEVEL=y'
	echo 'CONFIG_IMAGEOPT=y'
} >> .config
grep -v '^\s*#' "$REPO_DIR/configs/packages-2305.txt" | grep -v '^\s*$' |
	while read -r pkg; do echo "CONFIG_PACKAGE_${pkg}=y"; done >> .config
make defconfig

log "build"
if ! make -j"$(nproc)" 2>&1 | tee "$OUT/build.log"; then
	tail -n 80 "$OUT/build.log" >&2; exit 1
fi

cp -f bin/targets/ath79/tiny/*tl-mr3220-v2-8m*sysupgrade.bin "$OUT"/ 2>/dev/null || true
SYS=$(ls "$OUT"/*sysupgrade.bin | head -n1)
python3 "$REPO_DIR/scripts/verify.py" "$SYS" || exit 1
md5sum "$OUT"/*.bin | tee "$OUT/md5sums.txt"
