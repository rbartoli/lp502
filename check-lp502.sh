#!/bin/sh
# check-lp502.sh — read-only audit of a Bauhn/Maginon LP-502 (and siblings on
# ChipTrip / Allwinner H723/H726 "hermes" sun50iw15p1 firmware) over ADB.
#
# It ONLY reads. It never installs, disables, roots, or writes to the device,
# and it never needs the device on a network: connect over USB (see README).
#
# Usage:  ./check-lp502.sh [adb-serial]
# Exit 0 if no flags, 1 if any FLAG lines were printed, 2 on setup error.

set -u
SERIAL="${1:-}"
adbx() { if [ -n "$SERIAL" ]; then adb -s "$SERIAL" "$@"; else adb "$@"; fi; }
sh_()  { adbx shell "$1"; }

flags=0
flag() { printf '  [FLAG] %s\n' "$1"; flags=$((flags+1)); }
ok()   { printf '  [ ok ] %s\n' "$1"; }
note() { printf '  [note] %s\n' "$1"; }

if ! command -v adb >/dev/null 2>&1; then
  echo "adb not found. Install Android platform-tools, then run this again. See README." >&2
  exit 2
fi

devs=$(adb devices | awk 'NR>1 && $2=="device" {print $1}')
if [ -n "$SERIAL" ]; then
  printf '%s\n' "$devs" | grep -Fqx -- "$SERIAL" || { echo "The device you named is not an authorised device over ADB." >&2; exit 2; }
else
  count=$(printf '%s\n' "$devs" | awk 'NF' | wc -l)
  if [ "$count" -ne 1 ]; then
    echo "Need exactly one authorised device over ADB (found $count)." >&2
    echo "Connect the projector by USB and accept the debugging prompt. See README." >&2
    exit 2
  fi
fi
[ -n "$(sh_ 'getprop ro.hardware' | tr -d '\r')" ] || { echo "The device does not answer over ADB." >&2; exit 2; }

# exists PATH: present, absent, or unknown when the device gave no clear answer.
exists() {
  r=$(sh_ "if [ -e $1 ]; then echo present; else echo absent; fi" | tr -d '\r')
  case "$r" in present|absent) echo "$r" ;; *) echo unknown ;; esac
}

echo "== Identity =="
printf '  model:   %s\n' "$(sh_ 'getprop ro.product.model' | tr -d '\r')"
printf '  build:   %s\n' "$(sh_ 'getprop ro.build.display.id' | tr -d '\r')"
printf '  android: %s\n' "$(sh_ 'getprop ro.build.version.release' | tr -d '\r')"
printf '  soc:     %s\n' "$(sh_ 'getprop ro.hardware' | tr -d '\r')"
printf '  vendor:  %s\n' "$(sh_ 'getprop ro.company.name' | tr -d '\r')"

echo "== Factory root su daemon (qw) =="
case "$(exists /system/bin/qw)" in
  present) flag "renamed su daemon present: /system/bin/qw (started as root at boot)" ;;
  absent)  ok "no /system/bin/qw" ;;
  *)       flag "could not check /system/bin/qw" ;;
esac

echo "== Debug service (dbgserver) =="
case "$(exists /vendor/bin/dbgserver)" in
  present)
    state=$(sh_ 'getprop persist.vendor.dbgserver' | tr -d '\r')
    if [ "$state" = "1" ]; then
      flag "dbgserver present AND ENABLED (persist.vendor.dbgserver=1) — running"
    else
      flag "dbgserver present but gated off (persist.vendor.dbgserver='${state:-unset}') — one property from live"
    fi ;;
  absent) ok "no /vendor/bin/dbgserver" ;;
  *)      flag "could not check /vendor/bin/dbgserver" ;;
esac

echo "== Vendor packages =="
pkgs=$(sh_ 'pm list packages' | tr -d '\r' | sed -n 's/^package://p')
off=$(sh_ 'pm list packages -d' | tr -d '\r' | sed -n 's/^package://p')
[ -n "$pkgs" ] || flag "could not list packages: the package checks below are incomplete"
for p in com.chiptrip.assist com.chiptrip.clearmemory com.adups.fota com.fotas.wanapp \
         com.android.fungo com.android.toofifi com.toofifi.miracast; do
  printf '%s\n' "$pkgs" | grep -Fqx -- "$p" || continue
  if printf '%s\n' "$off" | grep -Fqx -- "$p"; then ok "installed but disabled: $p"; else flag "installed and enabled: $p"; fi
done
a11y=$(sh_ 'settings get secure enabled_accessibility_services' | tr -d '\r')
case "$a11y" in
  null) ok "no accessibility service enabled" ;;
  "")   flag "could not read the enabled accessibility services" ;;
  *) flag "accessibility service enabled: $a11y" ;;
esac
hotack=$(printf '%s\n' "$pkgs" | grep '^com\.hotack\.')
if [ -n "$hotack" ]; then
  for p in $hotack; do flag "package name matches proxy malware found on similar projectors: $p"; done
elif [ -n "$pkgs" ]; then
  ok "no com.hotack.* packages (proxy malware found on similar projectors)"
fi

echo "== Factory burn-in script (runin) =="
case "$(exists /system/bin/runin.sh)" in
  present)
    state=$(sh_ 'getprop init.svc.runin_test' | tr -d '\r')
    flag "factory burn-in script left in: /system/bin/runin.sh (init service runin_test: ${state:-not defined})" ;;
  absent) ok "no /system/bin/runin.sh" ;;
  *)      flag "could not check /system/bin/runin.sh" ;;
esac

echo "== SELinux =="
mode=$(sh_ 'getenforce' | tr -d '\r')
if [ "$mode" = "Enforcing" ]; then ok "SELinux Enforcing"; else flag "SELinux $mode"; fi

echo "== Boot verification and storage =="
vb=$(sh_ 'getprop ro.boot.verifiedbootstate' | tr -d '\r')
locked=$(sh_ 'getprop ro.boot.flash.locked' | tr -d '\r')
case "$vb" in
  green|yellow) ok "verified boot: $vb" ;;
  orange) flag "bootloader reports unlocked (verifiedbootstate=orange, flash.locked=${locked:-unset}): it normally does not enforce verification of the boot images" ;;
  *) flag "verified boot state: '${vb:-unset}' (flash.locked=${locked:-unset})" ;;
esac
dstate=$(sh_ 'getprop ro.boot.vbmeta.device_state' | tr -d '\r')
[ "$locked" = 0 ] && [ "$dstate" = locked ] \
  && note "vbmeta.device_state=locked contradicts flash.locked=0: the bootloader reports both"
# First field of ls -l, e.g. brw-rw-rw-: characters 8 and 9 are read and write for "other".
perm=$(sh_ 'ls -lL /dev/block/mmcblk0 2>/dev/null' | awk 'NR==1 {print $1}' | tr -d '\r')
case "$perm" in
  b???????w?) flag "whole eMMC is world-writable (/dev/block/mmcblk0 $perm): any process can rewrite the firmware" ;;
  b??????r??) flag "whole eMMC is world-readable (/dev/block/mmcblk0 $perm): any process can read every partition" ;;
  b*)         ok "/dev/block/mmcblk0 is not world-accessible ($perm)" ;;
  *)          flag "could not read the permissions of /dev/block/mmcblk0" ;;
esac

echo "== Root-owned network listeners =="
# /proc/net/tcp fields: $4 state (0A = LISTEN), $8 uid (0 = root), $2 local addr:port in hex.
# IPv4 addresses are little-endian, so 127.x.y.z ends in 7F.
tcp=$(sh_ 'cat /proc/net/tcp /proc/net/tcp6 2>/dev/null' | tr -d '\r')
# Each of the two tables starts with a local_address header.
[ "$(printf '%s\n' "$tcp" | grep -c local_address)" -ge 2 ] \
  || { tcp=""; flag "could not read /proc/net/tcp and tcp6 in full: listeners not checked"; }
listeners=$(printf '%s\n' "$tcp" | awk '$4=="0A" && $8==0 {print $2}' | sort -u)
dpshell=$(sh_ 'ls /vendor/lib/lib_dp_shell.so /vendor/lib64/lib_dp_shell.so 2>/dev/null' | tr -d '\r')
if [ -n "$listeners" ]; then
  for l in $listeners; do
    addr=${l%:*}
    port=$(printf '%d' "0x${l##*:}")
    who=""
    if [ "$port" -eq 1234 ] && [ -n "$dpshell" ]; then
      who=" (lib_dp_shell.so is present: likely the debug console built into tvserver)"
    fi
    case "$addr" in
      00000000|00000000000000000000000000000000)
        flag "root listener on tcp/$port, bound to all interfaces$who" ;;
      ??????7F|0000000000000000FFFF0000??????7F|00000000000000000000000001000000)
        note "root listener on tcp/$port, loopback only: reachable by apps on the device, not from the network$who" ;;
      *)
        flag "root listener on tcp/$port, bound to one address (hex $addr)$who" ;;
    esac
  done
elif [ -n "$tcp" ]; then
  ok "no root-owned TCP listeners"
fi

echo "== lp502 module (module/ in this repo) =="
# Written by the module at every boot; the adb shell cannot see Magisk's own state.
mlog=$(sh_ 'cat /data/local/tmp/lp502-module.log 2>/dev/null' | tr -d '\r')
if [ -n "$mlog" ]; then
  printf '%s\n' "$mlog" | sed 's/^/  [note] /'
  logged_id=$(printf '%s\n' "$mlog" | sed -n 's/.*boot_id=\([0-9a-f-]*\).*/\1/p' | head -1)
  now_id=$(sh_ 'cat /proc/sys/kernel/random/boot_id' | tr -d '\r')
  fwpid=$(printf '%s\n' "$mlog" | sed -n 's/.*re-checked every [0-9]* s by pid \([0-9]*\)$/\1/p' | tail -1)
  if [ -z "$logged_id" ] || [ "$logged_id" != "$now_id" ]; then
    flag "the module log is not from this boot: the module did not run since the last reboot"
  else
    printf '%s\n' "$mlog" | grep -q ' done$' || flag "the module has not finished this boot's steps (no done line yet)"
    printf '%s\n' "$mlog" | grep -q -E 'STILL|FAILED' && flag "the module reports a step that did not take (lines above)"
    for svc in qw runin_test preinstall; do
      [ "$(sh_ "getprop init.svc.$svc" | tr -d '\r')" = running ] && flag "the $svc service is running although the module is installed"
    done
    for t in iptables ip6tables; do
      printf '%s\n' "$mlog" | grep -q " $t: tcp/1234 dropped" || flag "the module log has no $t rule for tcp/1234"
    done
    if [ -n "$fwpid" ] && [ "$(sh_ "[ -d /proc/$fwpid ] && echo alive" | tr -d '\r')" = alive ]; then
      ok "the module's firewall re-check (pid $fwpid) is running"
    else
      flag "the module's firewall re-check is not running: tcp/1234 may reopen if the rule is lost"
    fi
  fi
  note "the module's drop rule leaves the tcp/1234 listener running: confirm it is closed from a second host"
else
  note "no module log: the module is not installed, or the unit has not booted with it"
fi

echo
if [ "$flags" -eq 0 ]; then
  echo "Result: no flags."
  exit 0
fi
echo "Result: $flags flag(s). Keep the device off your main network; see README for what each one means."
exit 1
