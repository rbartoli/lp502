#!/bin/sh
# clean-lp502.sh — reversible rooting of a Bauhn/Maginon LP-502 over USB ADB,
# the first step of neutralising it (the Magisk module in module/ is the second).
#
# What it does (all over USB, never on a network):
#   1. Checks the patched image you supply (see README): the full init_boot_a
#      size, an Android boot header v4 with no kernel and a ramdisk, and the
#      exact image that has booted on an LP-502 (LP502_ALLOW_UNTESTED_IMAGE=1 accepts
#      another, which nothing here can tell will boot).
#   2. Pre-flight: one USB device (or LP502_SERIAL), the tested model and build,
#      verifiedbootstate orange with flash.locked=0, slot _a, and the live
#      partition table matching the LP-502 layout in lp502-common.sh.
#   3. Backs up init_boot_a and vbmeta_a to a new ./lp502-backup-<date>-XXXX/ with
#      the device's identity. Both must match the known stock images (set
#      LP502_ALLOW_UNKNOWN_BUILD=1 for another build) and vbmeta_a's flags
#      must be 0. restore-lp502.sh uses this set.
#   4. Stage 1: writes vbmeta_a with its flags field (big-endian u32 at offset
#      120) set to 3, reboots, and checks the unit boots with it. This answers
#      whether the bootloader accepts disabled verification, with the smallest
#      change to undo (256 sectors).
#   5. Stage 2: writes the patched init_boot_a, reboots, checks the eMMC holds
#      both images and that Magisk's daemon is running.
#   Writes go through the whole-disk node at each partition's offset (see
#   lp502-common.sh for why); each one is hashed on the device after the write
#   and again after the reboot, when the hash reads the eMMC, not the cache.
#   6. Optionally (-d) disables the vendor packages with pm disable-user.
#
# What it does NOT do: touch /system, root the device beyond the Magisk
# init_boot patch, host any firmware image. SELinux stays permissive (set in
# the U-Boot env; rewriting env without a valid CRC bricks this platform).
#
# Usage:  ./clean-lp502.sh <patched-init_boot_a-file> [-d] [--prepare] [--yes]
#   --prepare  run every check and make the backup, then stop: nothing is written.
#   Without --yes it asks before stage 1 and again before stage 2.
# Exit 0 on success, 1 on any refusal/failure, 2 on setup error.

set -u
. "$(dirname "$0")/lp502-common.sh"

VBMETA_FLAGS_OFF=120     # AVB header: flags, big-endian u32

PATCHED=""; DEBLOAT=0; YES=0; PREPARE=0
for a in "$@"; do
  case "$a" in
    -d) DEBLOAT=1 ;;
    --yes) YES=1 ;;
    --prepare) PREPARE=1 ;;
    -*) echo "unknown option: $a" >&2; exit 2 ;;
    *) [ -z "$PATCHED" ] || { echo "give one patched image, not several" >&2; exit 2; }; PATCHED="$a" ;;
  esac
done
[ -n "$PATCHED" ] || { echo "usage: $0 <patched-init_boot_a-file> [-d] [--prepare] [--yes]" >&2; exit 2; }
[ -f "$PATCHED" ] || { echo "no such file: $PATCHED" >&2; exit 2; }
command -v adb >/dev/null 2>&1 || { echo "adb not found (Android platform-tools)." >&2; exit 2; }
command -v sha256sum >/dev/null 2>&1 || { echo "sha256sum not found on the host." >&2; exit 2; }
command -v python3 >/dev/null 2>&1 || { echo "python3 not found on the host." >&2; exit 2; }

echo "== Patched image =="
python3 -I - "$PATCHED" "$INIT_BOOT_SIZE" <<'EOF' || fail "patched image rejected"
import struct, sys
path, size = sys.argv[1], int(sys.argv[2])
b = open(path, "rb").read()
PAGE, HEADER = 4096, 1584   # boot header v4: page size and header size
if len(b) != size:
    sys.exit(f"{len(b)} bytes; Magisk keeps the partition size ({size}): patch the full init_boot_a dump")
if b[:8] != b"ANDROID!":
    sys.exit("no ANDROID! boot magic")
kernel, ramdisk, _, header = struct.unpack_from("<4I", b, 8)
version = struct.unpack_from("<I", b, 40)[0]
if version != 4:
    sys.exit(f"boot header version {version}, expected 4 (init_boot)")
if kernel != 0:
    sys.exit("carries a kernel; init_boot holds only a ramdisk")
if header != HEADER or not 0 < ramdisk <= size - PAGE:
    sys.exit(f"header size {header} or ramdisk size {ramdisk} out of range")
print(f"  header v4, ramdisk {ramdisk} bytes, AVB footer {'present' if b[-64:-60] == b'AVBf' else 'absent'}")
EOF
exp_i=$(host_sha "$PATCHED")
is_sha "$exp_i" || fail "cannot hash $PATCHED"
[ "$exp_i" != "$STOCK_INIT_BOOT_SHA" ] || fail "this is the stock init_boot_a, not a Magisk-patched one"
if [ "$exp_i" = "$TESTED_PATCHED_SHA" ]; then
  echo "  the image this repo was tested with"
elif [ "${LP502_ALLOW_UNTESTED_IMAGE:-}" = 1 ]; then
  echo "  WARNING: not the tested image, so it may not boot; going on because LP502_ALLOW_UNTESTED_IMAGE=1"
else
  fail "not the patched image this repo was tested with: make it with patch-lp502.sh and Magisk v31.1. To write it anyway: LP502_ALLOW_UNTESTED_IMAGE=1"
fi

# Pin one USB device for every later command, so a swap cannot redirect the writes.
devices=$(authorised_serials)
if [ -n "${LP502_SERIAL:-}" ]; then
  SERIAL="$LP502_SERIAL"
  printf '%s\n' "$devices" | grep -Fqx -- "$SERIAL" || fail "LP502_SERIAL=$SERIAL is not an authorised device"
else
  count=$(printf '%s\n' "$devices" | awk 'NF' | wc -l)
  [ "$count" -eq 1 ] || fail "need exactly one authorised device (found $count); set LP502_SERIAL"
  SERIAL="$devices"
fi
adbx() { adb -s "$SERIAL" "$@" </dev/null; }   # adb forwards stdin: keep it for the prompts
require_usb

echo "== Pre-flight =="
hw=$(prop ro.hardware); model=$(prop ro.product.model); fp=$(prop ro.build.fingerprint)
echo "  serial=$SERIAL model=$model hardware=$hw"
require_tested_build
[ -n "$fp" ] || fail "cannot read the build fingerprint"
vb=$(prop ro.boot.verifiedbootstate); locked=$(prop ro.boot.flash.locked); state=$(prop ro.boot.vbmeta.device_state)
echo "  verifiedbootstate=$vb flash.locked=$locked vbmeta.device_state=$state"
[ "$vb" = "orange" ] && [ "$locked" = "0" ] || fail "bootloader is not unlocked (vb=$vb locked=$locked): vbmeta flags=3 would not boot"
[ "$state" = "locked" ] && echo "  note: vbmeta.device_state says locked while flash.locked=0; stage 1 tests what the bootloader accepts"
check_identity "$fp"
echo "  slot _a, partition table matches the LP-502 layout"

BACKUP=$(mktemp -d "lp502-backup-$(date +%Y%m%d-%H%M%S)-XXXX") || fail "cannot create a backup directory here"
echo "== Backup (stock, the undo set) =="
read_part "$INIT_BOOT_START" "$INIT_BOOT_SECTORS" > "$BACKUP/init_boot_a.stock" || fail "cannot write the init_boot_a backup"
read_part "$VBMETA_START" "$VBMETA_SECTORS" > "$BACKUP/vbmeta_a.stock" || fail "cannot write the vbmeta_a backup"
sz_i=$(wc -c < "$BACKUP/init_boot_a.stock"); sz_v=$(wc -c < "$BACKUP/vbmeta_a.stock")
[ "$sz_i" -eq "$INIT_BOOT_SIZE" ] || fail "init_boot_a backup is $sz_i bytes, expected $INIT_BOOT_SIZE: nothing written"
[ "$sz_v" -eq "$VBMETA_SIZE" ]   || fail "vbmeta_a backup is $sz_v bytes, expected $VBMETA_SIZE: nothing written"
stock_i=$(host_sha "$BACKUP/init_boot_a.stock"); stock_v=$(host_sha "$BACKUP/vbmeta_a.stock")
same_sha "$stock_i" "$(sha_part "$INIT_BOOT_START" "$INIT_BOOT_SECTORS")" || fail "init_boot_a backup does not match the device's own hash: nothing written"
same_sha "$stock_v" "$(sha_part "$VBMETA_START" "$VBMETA_SECTORS")"       || fail "vbmeta_a backup does not match the device's own hash: nothing written"
if [ "$stock_i" = "$STOCK_INIT_BOOT_SHA" ] && [ "$stock_v" = "$STOCK_VBMETA_SHA" ]; then
  echo "  both partitions match the known stock LP-502 images"
elif [ "${LP502_ALLOW_UNKNOWN_BUILD:-}" = 1 ]; then
  echo "  WARNING: not the known stock images; going on because LP502_ALLOW_UNKNOWN_BUILD=1"
else
  fail "init_boot_a/vbmeta_a are not the known stock LP-502 images (already modified, or another build): nothing written. Another build: LP502_ALLOW_UNKNOWN_BUILD=1"
fi
[ "$exp_i" != "$stock_i" ] || fail "the patched image is identical to this unit's init_boot_a: nothing to write"
printf 'serial=%s\nmodel=%s\nhardware=%s\nfingerprint=%s\n' "$SERIAL" "$model" "$hw" "$fp" > "$BACKUP/device.txt" \
  || fail "cannot write $BACKUP/device.txt"
( cd "$BACKUP" && sha256sum init_boot_a.stock vbmeta_a.stock device.txt > SHA256SUMS.txt ) || fail "cannot write manifest"

echo "== Prepare images (host-side) =="
cp "$PATCHED" "$BACKUP/init_boot_a.expected" || fail "cannot copy the patched image"
cp "$BACKUP/vbmeta_a.stock" "$BACKUP/vbmeta_a.expected" || fail "cannot copy vbmeta"
python3 -I - "$BACKUP/vbmeta_a.expected" "$VBMETA_FLAGS_OFF" <<'EOF' || fail "vbmeta patch failed"
import struct, sys
path, off = sys.argv[1], int(sys.argv[2])
b = bytearray(open(path, "rb").read())
if len(b) < off + 4 or b[0:4] != b"AVB0":
    sys.exit("not an AVB vbmeta image")
major = struct.unpack_from(">I", b, 4)[0]
if major != 1:
    sys.exit(f"unexpected AVB major version {major}")
old = struct.unpack_from(">I", b, off)[0]
if old != 0:
    sys.exit(f"vbmeta flags are already {old:#x}, not stock 0: restore first")
struct.pack_into(">I", b, off, 3)   # HASHTREE_DISABLED | VERIFICATION_DISABLED
open(path, "wb").write(bytes(b))
print(f"  vbmeta flags u32@{off}: 0 -> 3")
EOF
exp_v=$(host_sha "$BACKUP/vbmeta_a.expected")
same_sha "$exp_i" "$(host_sha "$BACKUP/init_boot_a.expected")" || fail "the copied patched image does not match"
is_sha "$exp_v" || fail "cannot hash the patched vbmeta"
( cd "$BACKUP" && sha256sum init_boot_a.expected vbmeta_a.expected >> SHA256SUMS.txt ) || fail "cannot extend manifest"
sync

if [ "$PREPARE" -eq 1 ]; then
  echo "Prepared: every check passed and the backup is in $BACKUP/. Nothing was written (--prepare)."
  exit 0
fi

echo "== Confirm =="
echo "About to write to $SERIAL over USB, through $DISK, in two stages with a reboot after each:"
echo "  1. vbmeta_a    (sector $VBMETA_START) <- $BACKUP/vbmeta_a.expected    (sha256 $(printf '%.16s' "$exp_v")...)"
echo "  2. init_boot_a (sector $INIT_BOOT_START) <- $BACKUP/init_boot_a.expected (sha256 $(printf '%.16s' "$exp_i")...)"
echo "Stock originals are in $BACKUP/ and restorable with restore-lp502.sh while adb works."
if [ "$YES" -ne 1 ]; then
  printf 'Type "yes" to write: '
  read -r ans
  [ "$ans" = "yes" ] || fail "not confirmed"
fi
printf '%s\n' "$(authorised_serials)" | grep -Fqx -- "$SERIAL" || fail "$SERIAL is no longer connected"
check_identity "$fp"

stage_i="/data/local/tmp/lp502-init_boot_a.$$"
stage_v="/data/local/tmp/lp502-vbmeta_a.$$"
push_file "$BACKUP/vbmeta_a.expected"    "$stage_v" >/dev/null || fail "push of vbmeta_a failed: nothing written"

echo "== Stage 1: vbmeta_a with verification disabled =="
put_part vbmeta_a "$stage_v" "$exp_v" "$VBMETA_START" "$VBMETA_SECTORS" \
  || fail "write of vbmeta_a failed or does not match; init_boot_a is untouched. Restore with restore-lp502.sh $BACKUP"
echo "  vbmeta_a written and matches; rebooting with stock init_boot_a..."
reboot_and_wait || fail "the unit has not come back over adb after the vbmeta-only change. Look at the screen. On the boot logo: the bootloader refuses the modified vbmeta_a, and vbmeta_a.stock goes back over FEL (see README). At the home screen: adb or the USB attach was lost; re-attach, then run restore-lp502.sh $BACKUP or re-check by hand"
printf '%s\n' "$(authorised_serials)" | grep -Fqx -- "$SERIAL" || fail "$SERIAL did not come back"
check_identity "$fp"
same_sha "$(sha_part "$VBMETA_START" "$VBMETA_SECTORS")" "$exp_v" || fail "after the reboot vbmeta_a on the eMMC does not match; restore with restore-lp502.sh $BACKUP"
same_sha "$(sha_part "$INIT_BOOT_START" "$INIT_BOOT_SECTORS")" "$stock_i" || fail "after the reboot init_boot_a is not stock; restore with restore-lp502.sh $BACKUP"
sh_ "rm -f ${stage_v:?}"
echo "  the unit booted with the modified vbmeta_a (flags 3) and the stock init_boot_a"
if [ "$YES" -ne 1 ]; then
  printf 'Stage 1 done. Type "yes" to write the patched init_boot_a (stage 2): '
  read -r ans
  [ "$ans" = "yes" ] || fail "stage 2 not confirmed: the unit has the modified vbmeta_a and the stock init_boot_a. Undo with restore-lp502.sh $BACKUP"
fi
push_file "$BACKUP/init_boot_a.expected" "$stage_i" >/dev/null || fail "push of init_boot_a failed: init_boot_a is untouched; the unit has the modified vbmeta_a. Undo with restore-lp502.sh $BACKUP"
# The prompt and the push take time: check the unit again right before the write.
require_usb
check_identity "$fp"
same_sha "$(sha_part "$VBMETA_START" "$VBMETA_SECTORS")" "$exp_v" && same_sha "$(sha_part "$INIT_BOOT_START" "$INIT_BOOT_SECTORS")" "$stock_i" \
  || fail "the unit changed since stage 1: init_boot_a not written. Undo with restore-lp502.sh $BACKUP"

echo "== Stage 2: Magisk-patched init_boot_a =="
put_part init_boot_a "$stage_i" "$exp_i" "$INIT_BOOT_START" "$INIT_BOOT_SECTORS" \
  || fail "write of init_boot_a failed or does not match; restore with restore-lp502.sh $BACKUP"
sh_ "rm -f ${stage_i:?}"
read_part "$INIT_BOOT_START" "$INIT_BOOT_SECTORS" > "$BACKUP/init_boot_a.readback"
read_part "$VBMETA_START" "$VBMETA_SECTORS" > "$BACKUP/vbmeta_a.readback"
cmp -s "$BACKUP/init_boot_a.expected" "$BACKUP/init_boot_a.readback" || fail "init_boot_a host read-back differs; restore with restore-lp502.sh $BACKUP"
cmp -s "$BACKUP/vbmeta_a.expected"    "$BACKUP/vbmeta_a.readback"    || fail "vbmeta_a host read-back differs; restore with restore-lp502.sh $BACKUP"
echo "  init_boot_a written and matches on the device and over the wire; rebooting..."
reboot_and_wait || fail "the unit has not come back over adb with the patched init_boot_a. Look at the screen. On the boot logo: init_boot_a.stock goes back over FEL (see README). At the home screen: adb or the USB attach was lost; re-attach, then run restore-lp502.sh $BACKUP or re-check by hand"
printf '%s\n' "$(authorised_serials)" | grep -Fqx -- "$SERIAL" || fail "$SERIAL did not come back"
check_identity "$fp"
same_sha "$(sha_part "$INIT_BOOT_START" "$INIT_BOOT_SECTORS")" "$exp_i" || fail "after the reboot init_boot_a on the eMMC does not match; restore with restore-lp502.sh $BACKUP"
same_sha "$(sha_part "$VBMETA_START" "$VBMETA_SECTORS")" "$exp_v"       || fail "after the reboot vbmeta_a on the eMMC does not match; restore with restore-lp502.sh $BACKUP"
echo "  the eMMC holds both images after the reboot"
sh_ok "pidof magiskd >/dev/null" || fail "the images are on the eMMC but magiskd is not running: Magisk did not start. Restore with restore-lp502.sh $BACKUP"
echo "  magiskd is running"

if [ "$DEBLOAT" -eq 1 ]; then
  left=0
  echo "== Disable vendor packages (reversible with pm enable) =="
  for p in com.chiptrip.assist com.chiptrip.clearmemory com.adups.fota com.fotas.wanapp \
           com.android.fungo com.android.toofifi com.toofifi.miracast; do
    if sh_ok "pm disable-user --user 0 $p >/dev/null 2>&1"; then echo "  disabled: $p"; else echo "  NOT disabled: $p"; left=1; fi
  done
  [ "$left" -eq 0 ] || fail "rooted, but not every package was disabled (above); the stock images are in $BACKUP/"
fi

echo "Done. Rooted with Magisk; the stock images are in $BACKUP/."
echo "Next: install the module (README), then run ./check-lp502.sh. Undo: ./restore-lp502.sh $BACKUP"
exit 0
