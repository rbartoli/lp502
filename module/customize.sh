# customize.sh: sourced by Magisk's module installer (BusyBox ash). Do not call exit.
#
# Masks three files in /system. Magisk hides each one at boot (it mounts over
# /system/bin); the system partition itself is not modified, and removing the
# module brings them back.
#   /system/bin/qw          the factory root (su) daemon, started as root at boot
#   /system/bin/runin.sh    the factory burn-in script, run as root at boot
#   /system/bin/preinstall  reinstalls the /system/preinstall apps at boot

hw=$(getprop ro.hardware)
[ "$hw" = sun50iw15p1 ] || abort "! ro.hardware is '$hw', not sun50iw15p1: this module is for the Bauhn/Maginon LP-502 only"
unit="$(getprop ro.product.model), $(getprop ro.build.display.id), Android $(getprop ro.build.version.release)"
[ "$unit" = "LP-502, Projector_aw_202607301825, Android 14" ] || abort "! this unit is '$unit': the module is tested on LP-502 build Projector_aw_202607301825, Android 14, only"

REMOVE="
/system/bin/qw
/system/bin/runin.sh
/system/bin/preinstall
"
ui_print "- Reboot, then read /data/local/tmp/lp502-module.log or run check-lp502.sh"
