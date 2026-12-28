#!/system/bin/sh
# service.sh: Magisk runs this as root at every boot (late_start service stage).
#
# customize.sh masked qw, runin.sh and preinstall, so init can no longer run
# them; this script stops init retrying, drops tcp/1234 (the debug console in
# tvserver) for every interface but loopback, disables the phone-home packages
# and removes the ChipTrip accessibility service. It records what it did in
# $STATUS and publishes a copy at $LOG, which the adb shell can read. A line
# with STILL or FAILED is a step that did not take; "done" ends the boot steps.
#
# Undo: remove the module in the Magisk app and reboot. Package states persist:
# bring each back with `adb shell pm enable <package>`.

MODDIR=${0%/*}
STATUS=$MODDIR/status.log              # root-only
LOG=/data/local/tmp/lp502-module.log   # published copy, readable by the adb shell
PORT=1234
CHAIN=lp502
RECHECK_SECONDS=30
STOP_WAIT_SECONDS=10
PACKAGES="com.chiptrip.assist com.chiptrip.clearmemory com.adups.fota com.fotas.wanapp com.android.fungo com.android.toofifi com.toofifi.miracast"
A11Y_PKG=com.chiptrip.assist

# The adb shell can write /data/local/tmp, so never write through $LOG: copy to
# a temp file in the module folder and rename it over $LOG. A rename replaces a
# planted symlink instead of following it.
publish() {
  tmp=$(mktemp "$MODDIR/status.XXXXXX") || return
  cp "$STATUS" "$tmp" && chmod 644 "$tmp" && mv -f "$tmp" "$LOG" || rm -f "${tmp:?}"
}
log() { echo "$(date '+%d/%m/%Y %H:%M:%S') $*" >> "$STATUS"; publish; }
: > "$STATUS"
log "lp502_neutralise $(grep '^version=' "$MODDIR/module.prop" | cut -d= -f2) started, boot_id=$(cat /proc/sys/kernel/random/boot_id)"

for f in /system/bin/qw /system/bin/runin.sh /system/bin/preinstall; do
  if [ -e "$f" ]; then log "mask: $f is STILL VISIBLE"; else log "mask: $f hidden"; fi
done

# A service that started before Magisk mounted the masks is still running: stop
# kills it and keeps init from restarting it.
for svc in qw runin_test preinstall; do
  before=$(/system/bin/getprop "init.svc.$svc")
  /system/bin/stop "$svc" 2>/dev/null
  i=0
  while :; do
    st=$(/system/bin/getprop "init.svc.$svc")
    case "$st" in running|restarting|stopping) ;; *) break ;; esac
    [ "$i" -ge "$STOP_WAIT_SECONDS" ] && break
    sleep 1; i=$((i + 1))
  done
  case "$st" in
    running|restarting|stopping) log "service $svc: STILL $st" ;;
    *) log "service $svc: ${st:-not defined} (was ${before:-not defined})" ;;
  esac
done
if /system/bin/pidof qw >/dev/null; then log "process qw: STILL RUNNING"; else log "process qw: not running"; fi

# The drop rule sits in its own chain, and the jump to it must be the first rule
# in INPUT, so no earlier rule can accept the port first.
fw_once() {
  for ipt in iptables ip6tables; do
    I=/system/bin/$ipt
    $I -w -N "$CHAIN" 2>/dev/null
    if ! $I -w -C "$CHAIN" -p tcp --dport "$PORT" ! -i lo -j DROP 2>/dev/null \
       && ! $I -w -A "$CHAIN" -p tcp --dport "$PORT" ! -i lo -j DROP; then
      log "$ipt: FAILED to add the drop rule for tcp/$PORT"; continue
    fi
    [ "$($I -w -S INPUT 2>/dev/null | sed -n 2p)" = "-A INPUT -j $CHAIN" ] && continue
    while $I -w -D INPUT -j "$CHAIN" 2>/dev/null; do :; done
    if $I -w -I INPUT 1 -j "$CHAIN"; then
      log "$ipt: tcp/$PORT dropped on every interface but loopback (first rule in INPUT)"
    else
      log "$ipt: FAILED to put the drop rule first in INPUT"
    fi
  done
}
( while :; do fw_once; sleep "$RECHECK_SECONDS"; done ) &
log "firewall: re-checked every ${RECHECK_SECONDS} s by pid $!"

resetprop -w sys.boot_completed 0

for pkg in $PACKAGES; do
  /system/bin/pm disable-user --user 0 "$pkg" >/dev/null 2>&1
done
all=$(/system/bin/pm list packages --user 0)
off=$(/system/bin/pm list packages -d --user 0)
if [ -z "$all" ]; then
  log "packages: FAILED to list packages"
else
  for pkg in $PACKAGES; do
    if ! printf '%s\n' "$all" | grep -Fqx "package:$pkg"; then log "package $pkg: not installed"
    elif printf '%s\n' "$off" | grep -Fqx "package:$pkg"; then log "package $pkg: disabled"
    else log "package $pkg: STILL ENABLED"; fi
  done
fi

a11y=$(/system/bin/settings get secure enabled_accessibility_services)
case "$a11y" in
  "") log "accessibility: FAILED to read the enabled services" ;;
  *"$A11Y_PKG/"*)
    kept=$(printf '%s' "$a11y" | tr ':' '\n' | awk -v p="$A11Y_PKG/" 'index($0, p) != 1' | tr '\n' ':' | sed 's/:$//')
    if [ -n "$kept" ]; then
      /system/bin/settings put secure enabled_accessibility_services "$kept"
    else
      /system/bin/settings delete secure enabled_accessibility_services >/dev/null
    fi
    case "$(/system/bin/settings get secure enabled_accessibility_services)" in
      *"$A11Y_PKG/"*) log "accessibility: $A11Y_PKG STILL ENABLED" ;;
      *) log "accessibility: $A11Y_PKG removed from the enabled services" ;;
    esac ;;
  *) log "accessibility: $A11Y_PKG not enabled" ;;
esac
log "done"
