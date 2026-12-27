#!/bin/sh
# restore-lp502.sh — write the STOCK init_boot_a/vbmeta_a back from a
# clean-lp502.sh backup directory, over USB ADB, and prove it by hashing the
# partitions on the device before and after a reboot. Undoes clean-lp502.sh.
#
# init_boot_a goes back first: stock init_boot_a with the modified vbmeta_a is
# the state clean-lp502.sh's stage 1 boots, so stopping between the two writes
# leaves a combination that has booted. Stopping during a write leaves that
# partition half-written: run restore again. Writes go through the whole-disk
# node at each partition's offset, like clean-lp502.sh (see lp502-common.sh).
#
# Refuses a backup taken from a different unit (serial and build fingerprint
# are recorded in the backup's device.txt and covered by its manifest).
#
# Usage:  ./restore-lp502.sh <backup-dir> [--yes]
# Exit 0 on success, 1 on refusal/failure, 2 on setup error.

set -u
. "$(dirname "$0")/lp502-common.sh"

BACKUP=""; YES=0
for a in "$@"; do
  case "$a" in
    --yes) YES=1 ;;
    -*) echo "unknown option: $a" >&2; exit 2 ;;
    *) [ -z "$BACKUP" ] || fail "give one backup directory, not several"; BACKUP="$a" ;;
  esac
done
[ -n "$BACKUP" ] || { echo "usage: $0 <backup-dir> [--yes]" >&2; exit 2; }
for f in init_boot_a.stock vbmeta_a.stock SHA256SUMS.txt device.txt; do
  [ -f "$BACKUP/$f" ] || { echo "$BACKUP does not look like a clean-lp502.sh backup (no $f)" >&2; exit 2; }
done
command -v adb >/dev/null 2>&1 || { echo "adb not found." >&2; exit 2; }
command -v sha256sum >/dev/null 2>&1 || { echo "sha256sum not found on the host." >&2; exit 2; }

echo "== Verify backup =="
[ "$(wc -c < "$BACKUP/init_boot_a.stock")" -eq "$INIT_BOOT_SIZE" ] || fail "init_boot_a.stock has the wrong size"
[ "$(wc -c < "$BACKUP/vbmeta_a.stock")" -eq "$VBMETA_SIZE" ]       || fail "vbmeta_a.stock has the wrong size"
for f in init_boot_a.stock vbmeta_a.stock device.txt; do
  want=$(awk -v f="$f" '$2==f {print $1}' "$BACKUP/SHA256SUMS.txt")
  same_sha "$want" "$(host_sha "$BACKUP/$f")" || fail "$f does not match its entry in SHA256SUMS.txt"
done
sha_i=$(host_sha "$BACKUP/init_boot_a.stock")
sha_v=$(host_sha "$BACKUP/vbmeta_a.stock")
if [ "$sha_i" = "$STOCK_INIT_BOOT_SHA" ] && [ "$sha_v" = "$STOCK_VBMETA_SHA" ]; then
  echo "  backup hashes OK, and they are the known stock LP-502 images: $BACKUP"
elif [ "${LP502_ALLOW_UNKNOWN_BUILD:-}" = 1 ]; then
  echo "  backup hashes OK, but they are not the known stock LP-502 images (LP502_ALLOW_UNKNOWN_BUILD=1): $BACKUP"
else
  fail "the backup is not the known stock LP-502 images: nothing written. Another build: LP502_ALLOW_UNKNOWN_BUILD=1"
fi

b_serial=$(awk -F= '$1=="serial" {print substr($0, 8)}' "$BACKUP/device.txt")
b_fp=$(awk -F= '$1=="fingerprint" {print substr($0, 13)}' "$BACKUP/device.txt")
[ -n "$b_serial" ] && [ -n "$b_fp" ] || fail "device.txt has no serial or fingerprint"

SERIAL="${LP502_SERIAL:-$b_serial}"
[ "$SERIAL" = "$b_serial" ] || fail "LP502_SERIAL=$SERIAL is not the unit this backup came from ($b_serial)"
printf '%s\n' "$(authorised_serials)" | grep -Fqx -- "$SERIAL" || fail "device $SERIAL (the unit the backup came from) is not connected"
adbx() { adb -s "$SERIAL" "$@" </dev/null; }   # adb forwards stdin: keep it for the prompts
require_usb
require_tested_build
check_identity "$b_fp"

back=$(mktemp -d) || fail "cannot create a temporary folder: nothing written"
trap 'rm -rf "${back:?}"' EXIT
trap 'exit 1' HUP INT TERM

echo "== Confirm =="
echo "About to write STOCK init_boot_a, then vbmeta_a, back to $SERIAL over USB, through $DISK."
if [ "$YES" -ne 1 ]; then
  printf 'Type "yes" to write: '
  read -r ans
  [ "$ans" = "yes" ] || fail "not confirmed"
fi
printf '%s\n' "$(authorised_serials)" | grep -Fqx -- "$SERIAL" || fail "$SERIAL is no longer connected"
check_identity "$b_fp"

stage_i="/data/local/tmp/lp502-init_boot_a.$$"
stage_v="/data/local/tmp/lp502-vbmeta_a.$$"
push_file "$BACKUP/init_boot_a.stock" "$stage_i" >/dev/null || fail "push of init_boot_a failed: nothing written"
push_file "$BACKUP/vbmeta_a.stock"    "$stage_v" >/dev/null || fail "push of vbmeta_a failed: nothing written"
put_part init_boot_a "$stage_i" "$sha_i" "$INIT_BOOT_START" "$INIT_BOOT_SECTORS" || fail "write of init_boot_a failed or does not match stock; vbmeta_a untouched"
put_part vbmeta_a "$stage_v" "$sha_v" "$VBMETA_START" "$VBMETA_SECTORS"           || fail "write of vbmeta_a failed or does not match stock; init_boot_a is stock"
sh_ "rm -f ${stage_i:?} ${stage_v:?}"
read_part "$INIT_BOOT_START" "$INIT_BOOT_SECTORS" > "$back/init_boot_a"
read_part "$VBMETA_START" "$VBMETA_SECTORS" > "$back/vbmeta_a"
cmp -s "$BACKUP/init_boot_a.stock" "$back/init_boot_a" || fail "init_boot_a host read-back differs from stock"
cmp -s "$BACKUP/vbmeta_a.stock"    "$back/vbmeta_a"    || fail "vbmeta_a host read-back differs from stock"
echo "  device hash and host read-back match stock for both partitions; rebooting..."

reboot_and_wait || fail "the unit has not come back over adb; if it stays on the boot logo the undo needs FEL (see README)"
printf '%s\n' "$(authorised_serials)" | grep -Fqx -- "$SERIAL" || fail "$SERIAL did not come back"
check_identity "$b_fp"
same_sha "$(sha_part "$INIT_BOOT_START" "$INIT_BOOT_SECTORS")" "$sha_i" || fail "after the reboot init_boot_a on the eMMC does not match stock"
same_sha "$(sha_part "$VBMETA_START" "$VBMETA_SECTORS")" "$sha_v"       || fail "after the reboot vbmeta_a on the eMMC does not match stock"
echo "Done. Stock init_boot_a and vbmeta_a restored; the unit booted and the eMMC holds the stock images."
exit 0
