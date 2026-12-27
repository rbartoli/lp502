# lp502-common.sh: sourced by patch-, clean- and restore-lp502.sh, not run on its own.
#
# Why the whole-disk node: on the LP-502 the partition nodes for init_boot_a
# (mmcblk0p9) and vbmeta_a (mmcblk0p13) are brw------- root, so the adb shell
# cannot open them. The whole-disk node /dev/block/mmcblk0 is brw-rw-rw-, so
# every read and write goes through it at the partition's offset, and the offset
# is first checked against the unit's live partition table.
#
# Device-side success is read from the command's output (an OK marker), never
# from adb's exit status, which older adb versions do not pass through. A hash
# only counts if it is 64 hex digits, so two failed hash commands never match.
#
# The caller sets SERIAL and defines adbx() (adb pinned to it) before using these.

DISK=/dev/block/mmcblk0
BS=4096   # bytes per dd block
SPB=8     # 512-byte sectors per dd block
HARDWARE=sun50iw15p1
# LP-502 layout, in 512-byte sectors, and the stock images of build
# Projector_aw_202607301825 (read from the unit on 26/11/2026).
INIT_BOOT_START=599040; INIT_BOOT_SECTORS=16384
VBMETA_START=4858880;   VBMETA_SECTORS=256
INIT_BOOT_SIZE=$((INIT_BOOT_SECTORS * 512))
VBMETA_SIZE=$((VBMETA_SECTORS * 512))
STOCK_INIT_BOOT_SHA=0e8f76dc2674678595bc6ef7c95a308a110bc6603bf5527b65858c4f09145e63
STOCK_VBMETA_SHA=68d12eaf245a153d1e753e851e75452bb09aa603ae00a59ae9ea2bbc53a13545
# What patch-lp502.sh makes from that init_boot_a with Magisk v31.1: the exact image
# that has booted on an LP-502 (27/12/2026).
TESTED_PATCHED_SHA=8b7098f600379286c4c6a203843f2e2abc7fef4a319db41d93824615ce465baa
MODEL=LP-502
BUILD=Projector_aw_202607301825
ANDROID=14
OK_MARK=LP502_OK
BOOT_WAIT_TRIES=60   # polls, 5 s apart, for the unit to come back after a reboot

fail() { echo "REFUSED: $*" >&2; exit 1; }
is_sha() { case "$1" in *[!0-9a-f]*|"") return 1 ;; esac; [ "${#1}" -eq 64 ]; }
# same_sha A B: both are real hashes and they are equal.
same_sha() { is_sha "$1" && [ "$1" = "$2" ]; }
host_sha() { sha256sum "$1" 2>/dev/null | awk '{print $1}'; }

sh_() { adbx shell "$1"; }
# sh_ok CMD: true only if CMD ran on the device and succeeded.
sh_ok() { sh_ "$1 && echo $OK_MARK" | tr -d '\r' | grep -qx "$OK_MARK"; }
prop() { sh_ "getprop $1" | tr -d '\r'; }
sha_file() { sh_ "sha256sum $1" | awk '{print $1}' | tr -d '\r'; }

# push_file SRC DEST: copy SRC to DEST on the device in pieces of 64,000 bytes,
# joined there. One large adb push hangs when the unit is attached to WSL through
# usbipd-win: uploads of 500 KB or more stall (dorssel/usbipd-win#1005). Callers
# check DEST's hash afterwards.
push_file() {
  _pw=$(mktemp -d) || return 1
  _pd="$2.parts"
  if split -b 64000 -a 4 "$1" "$_pw/c." && sh_ok "rm -rf $_pd && mkdir $_pd"; then
    for _c in "$_pw"/c.*; do
      adbx push "$_c" "$_pd/${_c##*/}" >/dev/null 2>&1 || { _c=; break; }
    done
  else
    _c=
  fi
  rm -rf "${_pw:?}"
  [ -n "$_c" ] && sh_ok "cat $_pd/c.* > $2 && rm -rf $_pd" && return 0
  sh_ "rm -rf $_pd" >/dev/null 2>&1
  return 1
}

# authorised_serials: one per line, adb's "device" state only.
authorised_serials() { adb devices | awk 'NR>1 && $2=="device" {print $1}'; }
# require_usb: the pinned device must be attached over USB, not a network transport.
require_usb() {
  path=$(adbx get-devpath 2>/dev/null | tr -d '\r')
  case "$path" in usb:*) ;; *) fail "$SERIAL is not a USB device (adb device path '$path'); this script is USB only" ;; esac
}

# require_tested_build: this model and firmware build, before anything on the unit changes.
require_tested_build() {
  [ "$(prop ro.hardware)" = "$HARDWARE" ] || fail "ro.hardware is not $HARDWARE (LP-502)"
  found="$(prop ro.product.model), $(prop ro.build.display.id), Android $(prop ro.build.version.release)"
  [ "$found" = "$MODEL, $BUILD, Android $ANDROID" ] && return 0
  [ "${LP502_ALLOW_UNKNOWN_BUILD:-}" = 1 ] \
    || fail "not the tested LP-502 build ($BUILD, Android $ANDROID): this unit is $found"
  echo "  WARNING: untested build ($found); going on because LP502_ALLOW_UNKNOWN_BUILD=1"
}

# check_part NAME START SECTORS: by-name/NAME must be a partition of mmcblk0 that
# starts at START and holds SECTORS sectors, and the adb shell must be able to
# read and write the whole-disk node.
check_part() {
  node=$(sh_ "readlink /dev/block/by-name/$1" | tr -d '\r')
  case "$node" in /dev/block/mmcblk0p[0-9]*) ;; *) fail "$1 resolves to '$node', not a partition of mmcblk0" ;; esac
  p=${node#/dev/block/}
  start=$(sh_ "cat /sys/class/block/$p/start" | tr -d '\r')
  size=$(sh_ "cat /sys/class/block/$p/size" | tr -d '\r')
  [ "$start" = "$2" ] && [ "$size" = "$3" ] \
    || fail "$1 ($p) is at sector '$start' with '$size' sectors; expected $2 and $3 (LP-502 layout)"
  sh_ok "[ -r $DISK ] && [ -w $DISK ]" || fail "the adb shell cannot read and write $DISK on this unit"
}

# check_identity FINGERPRINT: same build, slot _a, the LP-502 layout.
check_identity() {
  [ "$(prop ro.hardware)" = "$HARDWARE" ] || fail "ro.hardware is not $HARDWARE"
  [ "$(prop ro.build.fingerprint)" = "$1" ] || fail "the build fingerprint changed (expected $1)"
  [ "$(prop ro.boot.slot_suffix)" = "_a" ] || fail "the active slot is not _a"
  check_part init_boot_a "$INIT_BOOT_START" "$INIT_BOOT_SECTORS"
  check_part vbmeta_a "$VBMETA_START" "$VBMETA_SECTORS"
}

# Partition START/SECTORS as a range of the whole disk.
read_part() { adbx exec-out "dd if=$DISK bs=$BS skip=$(($1 / SPB)) count=$(($2 / SPB)) 2>/dev/null"; }
sha_part() { sh_ "dd if=$DISK bs=$BS skip=$(($1 / SPB)) count=$(($2 / SPB)) 2>/dev/null | sha256sum" | awk '{print $1}' | tr -d '\r'; }

# put_part LABEL STAGED SHA START SECTORS: check the staged copy on the device,
# write it over the partition's range, flush, and check the range's hash.
put_part() {
  same_sha "$(sha_file "$2")" "$3" || fail "staged $1 does not match its hash: $1 not written"
  sh_ok "dd if=$2 of=$DISK bs=$BS seek=$(($4 / SPB)) count=$(($5 / SPB)) conv=notrunc,fsync" || return 1
  sh_ok sync || return 1
  same_sha "$(sha_part "$4" "$5")" "$3"
}

# boot_id: the id of this boot, or nothing when the unit does not answer with one
# (an adb error message must not pass for a new boot).
boot_id() {
  sh_ 'cat /proc/sys/kernel/random/boot_id' 2>/dev/null | tr -d '\r' \
    | grep -Ex '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}'
}
# reboot_and_wait: reboot the pinned unit and wait for it to come back in a new
# boot with boot completed. The kernel's page cache is then cold, so hashes read
# the eMMC.
reboot_and_wait() {
  old=$(boot_id)
  [ -n "$old" ] || return 1
  adbx reboot || return 1
  i=0
  while [ "$i" -lt "$BOOT_WAIT_TRIES" ]; do
    sleep 5; i=$((i + 1))
    id=$(boot_id)
    [ -n "$id" ] && [ "$id" != "$old" ] || continue
    [ "$(prop sys.boot_completed 2>/dev/null)" = 1 ] && return 0
  done
  return 1
}
