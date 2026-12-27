#!/bin/sh
# patch-lp502.sh: make the Magisk-patched init_boot_a that clean-lp502.sh writes,
# from your own unit, over USB ADB. It does not touch the boot partitions.
#
# Why not the Magisk app's "Select and patch a file": the LP-502's vendor file
# picker hands the app a plain path, so the app cannot open the image. This runs
# the same patcher the app runs (boot_patch.sh and magiskboot from the APK, with
# the flags app_functions.sh works out on the unit) in a temporary folder.
#
# What it does:
#   1. Checks the APK is Magisk v31.1, the version tested on this unit
#      (LP502_ALLOW_OTHER_MAGISK=1 accepts another).
#   2. Reads init_boot_a, or takes the stock image you give.
#   3. Installs the Magisk app if the unit does not have it.
#   4. Patches a copy on the unit and pulls it to ./init_boot_a.patched.
#
# Usage:  ./patch-lp502.sh <Magisk-v31.1.apk> [stock-init_boot_a-file]
# LP502_SERIAL picks the unit when several devices are connected.
# Exit 0 on success, 1 on refusal/failure, 2 on setup error.

set -u
. "$(dirname "$0")/lp502-common.sh"

MAGISK_SHA=89cefac0a318afa39fb3880c45c87b036c05bc1ebf02a7a715b7f8d7c26ac6e7   # Magisk-v31.1.apk
MAGISK_PKG=com.topjohnwu.magisk
OUT=init_boot_a.patched
DIR=/data/local/tmp/lp502-magisk
APK_DEST=/data/local/tmp/lp502-magisk.apk

APK="${1:-}"; IMG="${2:-}"
[ -n "$APK" ] && [ $# -le 2 ] || { echo "usage: $0 <Magisk-v31.1.apk> [stock-init_boot_a-file]" >&2; exit 2; }
[ -f "$APK" ] || { echo "no such file: $APK" >&2; exit 2; }
[ -z "$IMG" ] || [ -f "$IMG" ] || { echo "no such file: $IMG" >&2; exit 2; }
for t in adb sha256sum unzip split; do
  command -v "$t" >/dev/null 2>&1 || { echo "$t not found on the host." >&2; exit 2; }
done
[ ! -e "$OUT" ] || fail "$OUT already exists here: move it away first"
if [ "$(host_sha "$APK")" != "$MAGISK_SHA" ]; then
  [ "${LP502_ALLOW_OTHER_MAGISK:-}" = 1 ] || fail "$APK is not Magisk-v31.1.apk from Magisk's GitHub releases (sha256 differs). Another version: LP502_ALLOW_OTHER_MAGISK=1"
  echo "WARNING: not the tested Magisk v31.1; going on because LP502_ALLOW_OTHER_MAGISK=1"
fi

devices=$(authorised_serials)
if [ -n "${LP502_SERIAL:-}" ]; then
  SERIAL="$LP502_SERIAL"
  printf '%s\n' "$devices" | grep -Fqx -- "$SERIAL" || fail "LP502_SERIAL=$SERIAL is not an authorised device"
else
  count=$(printf '%s\n' "$devices" | awk 'NF' | wc -l)
  [ "$count" -eq 1 ] || fail "need exactly one authorised device (found $count); set LP502_SERIAL"
  SERIAL="$devices"
fi
adbx() { adb -s "$SERIAL" "$@" </dev/null; }
require_usb
require_tested_build
check_part init_boot_a "$INIT_BOOT_START" "$INIT_BOOT_SECTORS"
abi=$(prop ro.product.cpu.abi)
[ -n "$abi" ] || fail "cannot read the unit's ABI"

work=$(mktemp -d) || fail "cannot create a temporary folder"
trap 'rm -rf "${work:?}"' EXIT
trap 'exit 1' HUP INT TERM

echo "== Stock init_boot_a =="
if [ -n "$IMG" ]; then
  cp "$IMG" "$work/init_boot_a.img" || fail "cannot copy $IMG"
else
  read_part "$INIT_BOOT_START" "$INIT_BOOT_SECTORS" > "$work/init_boot_a.img" || fail "cannot read init_boot_a"
  same_sha "$(host_sha "$work/init_boot_a.img")" "$(sha_part "$INIT_BOOT_START" "$INIT_BOOT_SECTORS")" \
    || fail "the copy of init_boot_a does not match the unit's own hash"
fi
if [ "$(host_sha "$work/init_boot_a.img")" = "$STOCK_INIT_BOOT_SHA" ]; then
  echo "  matches the known stock LP-502 image"
elif [ "${LP502_ALLOW_UNKNOWN_BUILD:-}" = 1 ]; then
  echo "  WARNING: not the known stock image; going on because LP502_ALLOW_UNKNOWN_BUILD=1"
else
  fail "init_boot_a is not the known stock LP-502 image (already patched, or another build). Another build: LP502_ALLOW_UNKNOWN_BUILD=1"
fi

echo "== Magisk app =="
if sh_ok "pm list packages $MAGISK_PKG | grep -qx package:$MAGISK_PKG"; then
  echo "  already installed"
else
  push_file "$APK" "$APK_DEST" || fail "push of the APK failed"
  same_sha "$(sha_file "$APK_DEST")" "$(host_sha "$APK")" || fail "the APK on the unit does not match"
  sh_ok "pm install $APK_DEST >/dev/null" || fail "pm install failed"
  sh_ "rm -f $APK_DEST"
  echo "  installed"
fi

echo "== Patch, in $DIR on the unit =="
mkdir "$work/apk" "$work/push" || fail "cannot create folders in $work"
unzip -q "$APK" 'assets/*.sh' "lib/$abi/*" -d "$work/apk" || fail "the APK has no Magisk files for $abi"
cp "$work"/apk/assets/*.sh "$work/push/" || fail "cannot copy Magisk's scripts"
for f in "$work/apk/lib/$abi"/lib*.so; do b=${f##*/lib}; cp "$f" "$work/push/${b%.so}" || fail "cannot copy $b"; done
mv "$work/init_boot_a.img" "$work/push/"
# The flags go on boot_patch.sh's command line, as the app passes them: set only
# as shell variables they never reach it, and it falls back to its own defaults.
cat > "$work/push/lp502-run.sh" <<'RUN'
cd "$(dirname "$0")" || exit 1
chmod 755 busybox magisk*
if [ -z "${FIRST_STAGE:-}" ]; then
  export FIRST_STAGE=1 ASH_STANDALONE=1
  exec ./busybox sh "$0" "$@"
fi
. ./app_functions.sh
mount_partitions
get_flags
echo "- Flags: KEEPVERITY=$KEEPVERITY KEEPFORCEENCRYPT=$KEEPFORCEENCRYPT PATCHVBMETAFLAG=$PATCHVBMETAFLAG RECOVERYMODE=$RECOVERYMODE LEGACYSAR=$LEGACYSAR"
KEEPFORCEENCRYPT=$KEEPFORCEENCRYPT KEEPVERITY=$KEEPVERITY PATCHVBMETAFLAG=$PATCHVBMETAFLAG \
  RECOVERYMODE=$RECOVERYMODE LEGACYSAR=$LEGACYSAR sh boot_patch.sh ./init_boot_a.img && [ -f new-boot.img ]
RUN
sh_ok "rm -rf $DIR && mkdir $DIR" || fail "cannot create $DIR on the unit"
for f in "$work"/push/*; do
  push_file "$f" "$DIR/${f##*/}" || fail "push of ${f##*/} failed"
  same_sha "$(sha_file "$DIR/${f##*/}")" "$(host_sha "$f")" || fail "${f##*/} differs on the unit"
done
sh_ "sh $DIR/lp502-run.sh 2>&1 && echo $OK_MARK" | tr -d '\r' > "$work/patch.log"
grep -E '^(- |! )' "$work/patch.log" | sed 's/^/  /'
grep -qx "$OK_MARK" "$work/patch.log" || { cat "$work/patch.log" >&2; sh_ "rm -rf $DIR"; fail "Magisk's patcher failed (its output is above)"; }
want=$(sha_file "$DIR/new-boot.img")
adbx pull "$DIR/new-boot.img" "$work/$OUT" >/dev/null 2>&1
sh_ "rm -rf $DIR"
same_sha "$(host_sha "$work/$OUT")" "$want" || fail "the patched image did not copy back intact"
[ "$want" != "$STOCK_INIT_BOOT_SHA" ] || fail "the patched image is identical to stock"
[ "$(wc -c < "$work/$OUT")" -eq "$INIT_BOOT_SIZE" ] || fail "the patched image is not $INIT_BOOT_SIZE bytes"
if [ "$want" = "$TESTED_PATCHED_SHA" ]; then
  echo "  the same image that has booted on an LP-502"
elif [ "${LP502_ALLOW_UNKNOWN_BUILD:-}" = 1 ] || [ "${LP502_ALLOW_OTHER_MAGISK:-}" = 1 ]; then
  echo "  WARNING: not the tested image, so it may not boot"
else
  fail "the result is not the image this repo was tested with: $OUT not written"
fi
cp "$work/$OUT" "$OUT" || fail "cannot write $OUT"
echo "Done: ./$OUT. The boot partitions were not touched."
echo "Next: ./clean-lp502.sh $OUT"
