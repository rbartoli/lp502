# lp502

Check, and optionally neutralise, the firmware on the **Bauhn / Maginon LP-502**, the mini projector sold by Aldi (£29.99 in the UK). Everything runs over a USB cable, so the projector never has to join your network.

- **`check-lp502.sh`** reports what the firmware ships. It only reads.
- **`patch-lp502.sh`, `clean-lp502.sh` and the module** root the projector with Magisk, then switch off the parts you don't want.
- **`restore-lp502.sh`** writes your own stock partitions back.
- **`ioc/`** lists the domains, packages and file hashes, for a DNS blocklist or for checking another device.

No firmware is hosted here. The scripts read, patch and restore the partitions of your own unit.

## Do you need it?

- **You only use HDMI:** no. Leave Wi-Fi off and use it as a display.
- **You want its apps and Wi-Fi:** run the check first, then decide. After neutralising, still keep it on a guest network.
- **You have another projector with the same chip:** the check runs on any Android device with `adb`. The scripts that change something refuse any other device or build unless you override them.

## What the check finds

On the stock unit I tested (build `Projector_aw_202607301825`, Android 14, although its About page says 13) it prints 15 flags. After the clean and the module, 5 are left.

| Finding | Why it matters | After the module |
|---|---|---|
| `/system/bin/qw`, a renamed `su` daemon started as root at boot | A root service nobody told you about | Hidden, not running |
| `runin.sh`, the factory burn-in script, still started at boot | Factory tooling on a retail unit, and it takes settings from shared storage | Hidden, not running |
| `com.chiptrip.assist`, a system app with an enabled accessibility service and permission to install apps and wipe the device | It logged the apps I opened | Disabled |
| `com.android.fungo`, a preinstalled app store signed "CHIHI" | It can download code from its server and run it. The security firm Synthient [lists this app](https://synthient.com/blog/chihi-long-live-the-installer) in its report on the Chihi malware | Disabled |
| `com.fotas.wanapp`, a system app with `ppmovie.cc`, `vivosoc.cc` and `xyzpov.cc` hard-coded | It contains the same loader, and it can also install apps without asking | Disabled |
| `com.adups.fota`, the Adups updater | In 2016, Adups software on other makers' phones was [found sending user data to China](https://www.ftc.gov/business-guidance/blog/2018/04/lesson-blu-make-right-privacy-security-calls-when-working-service-providers) | Disabled |
| `com.chiptrip.clearmemory`, `com.android.toofifi`, `com.toofifi.miracast` | Preinstalled apps with telemetry or log-upload addresses in them | Disabled |
| A root process, `tvserver`, listening on tcp/1234 on every interface | A debug console whose password is hard-coded in the firmware | **Still running**. The firewall drops it, not yet tested from outside |
| `/vendor/bin/dbgserver` | A debug service, switched off by one property | **Still there**, its switch still off |
| SELinux permissive | Android's main containment is off | **Unchanged** |
| Bootloader unlocked | It doesn't stop a modified system from booting | **Unchanged** |
| `/dev/block/mmcblk0` writable by everyone | With SELinux permissive, any app may be able to rewrite the firmware | **Unchanged** |

The firmware carries the brand name `ADT-3`, which is also on the device list HUMAN Security published for the BADBOX 2.0 botnet. That is a matching name, not evidence that a unit is infected. The `com.hotack.*` proxy malware known from similar projectors was not on mine.

**These are capabilities, not proof of spying.** My unit has never been on a network, so I have not seen it send anything.

### Not every LP-502 runs this firmware

In October 2026 the security firm SySS published [five advisories on the LP-502](https://www.syss.de/en/pentest-blog/vulnerabilities-in-maginon-hd-led-projector-lp-502). They describe theirs as running Android 13, with a build from December 2025. At boot it tried to download a script over plain FTP and ran it as root if there was one, and it could also run scripts from a USB stick. They reported no reply from the manufacturer.

I searched a full dump of my newer unit for common FTP commands and for the USB folder and script names in those advisories, and found no script that uses them. That was a plain-text search, so it doesn't rule out a changed or packed version. The module was not built for those holes. Go by the build (**Android TV OS build** on the About page, or `build:` in the check), not by the Android version: my unit's own About page says 13, but its system is Android 14. If your build is a different one, keep it off the network. By default, the scripts here refuse to modify it.

## Connect over USB

You need a **USB-A to USB-A cable** and `adb` (Android platform-tools). Such cables are outside the USB standard, because both ends can supply power. It worked on my computer; use one at your own risk.

On the projector:

1. Skip Wi-Fi during setup.
2. Open the full Android settings. From the original home screen that is **Settings** → **Other** → **App Settings**. In the list of apps, pick the first **Settings** (`com.android.tv.settings`) and press **Open**. Take care on the way: **Factory reset** is next to App Settings.
3. Go to **Device Preferences** → **About** and press **Android TV OS build** seven times, then open **Developer options**.
4. Turn on **USB debugging** and **USB0 device mode**. The second one makes the USB port act as a device.
5. Disconnect every other Android device, wireless ones too, so that every command reaches the projector.
6. Connect the cable to the computer and accept "Allow USB debugging?" on the projector.

On Linux, let your user reach the device. You must be in the `plugdev` group (`id -nG` lists yours):

```sh
echo 'SUBSYSTEM=="usb", ATTR{idVendor}=="1f3a", MODE="0660", GROUP="plugdev"' \
  | sudo tee /etc/udev/rules.d/51-allwinner-adb.rules
sudo udevadm control --reload-rules && sudo udevadm trigger --subsystem-match=usb
adb kill-server && adb start-server
```

On Windows, use WSL2 and pass the device through with [usbipd-win](https://github.com/dorssel/usbipd-win). In PowerShell, with your own bus ID in place of `9-3`:

```powershell
usbipd list                     # the device with VID 1f3a
usbipd bind --busid 9-3         # once, as administrator; add --force if USBPcap is installed
usbipd attach --wsl --busid 9-3 --auto-attach
```

Then add the Linux rule above inside WSL. Keep `--auto-attach` running: the projector drops off WSL at every reboot, and the clean reboots it twice.

## Check

```sh
git clone https://github.com/rbartoli/lp502 && cd lp502
./check-lp502.sh
```

It exits with 0 when there are no flags, 1 when there are some, and 2 when it could not run.

## Neutralise

> [!WARNING]
> This writes two boot partitions. It has worked on one unit, mine. Since then I have added more safety checks to `clean-lp502.sh`. On the projector they have run only up to the first write, with `--prepare`; the rest is tested against a simulated device. If a write goes wrong, the projector may not start again: its second boot slot is empty, so there is nothing to fall back on, and this repo has no tool to recover it. Read [If it doesn't boot](#if-it-doesnt-boot) first.

You also need `python3`, `unzip`, `sha256sum` and `split` (on macOS, from GNU coreutils; I have only run this on Linux), and `Magisk-v31.1.apk` from [Magisk's releases](https://github.com/topjohnwu/Magisk/releases/tag/v31.1).

**1. Patch your own boot image.** This installs the Magisk app, patches a copy of your `init_boot_a` in a temporary folder, and leaves the boot partitions alone. The result must be identical to the image that has booted on my unit, or it stops. Magisk's own "Select and patch a file" doesn't work here, because the projector's file picker breaks it.

```sh
./patch-lp502.sh Magisk-v31.1.apk
```

**2. Check, then write.** `--prepare` runs the checks that come before writing, makes a backup and stops.

```sh
./clean-lp502.sh init_boot_a.patched --prepare
./clean-lp502.sh init_boot_a.patched
```

It writes in two stages, reboots after each, and asks before each one:

1. `vbmeta_a`, with boot verification switched off. This is the smaller write, and it shows whether the bootloader accepts the change.
2. The patched `init_boot_a`. After the reboot it checks that Magisk is running.

It refuses to write if the device isn't on USB, isn't the tested build and partition layout, or doesn't hold the known stock images. Each run saves the stock partitions to a new `lp502-backup-…` folder and prints its name. **Copy that folder somewhere safe.** It contains your projector's serial number, so don't publish it.

**3. Install the module.** Open the Magisk app on the projector. If it asks for additional setup, accept and let it reboot. Then go to **Superuser**, press **+** and allow **Shell**, and run:

```sh
(cd module && python3 -m zipfile -c ../lp502-module.zip module.prop customize.sh service.sh) &&
adb push lp502-module.zip /data/local/tmp/ &&
adb shell "/debug_ramdisk/su -c '/debug_ramdisk/magisk --install-module /data/local/tmp/lp502-module.zip'" &&
adb reboot
```

**4. Check again, and take root back.** Run `./check-lp502.sh` a minute after the reboot. It should print the module's log, say that the firewall re-check is running, and show 5 flags. Without the log, the module isn't running, whatever the count. Either way, turn **Shell** off in Magisk's Superuser tab, or anyone with a cable and an approved computer has root.

At every boot, the module hides `qw`, `runin.sh` and `preinstall` (which reinstalls the vendor's apps), drops tcp/1234 from the network, disables the seven apps in the table, and removes the accessibility service. It doesn't modify `/system`. The port rule goes in during startup and is checked every 30 seconds, so the port can be open for a moment.

### What it doesn't do

- **It isn't clean firmware.** The kernel and the vendor's other code are unaudited.
- **It doesn't survive a factory reset.** The module, and the fact that the apps are disabled, are stored in `/data`, so you would have to set up Magisk and install the module again. I haven't tried it.
- **It doesn't fix SELinux.** The setting is in the bootloader's environment, and a bad write there can stop the projector from starting.
- **It hasn't been tested from outside.** The firewall rule is in place on the unit. I haven't yet scanned the port from another machine or captured the traffic.

So keep it on a guest network, and block the domains in `ioc/ioc-domains.txt`, with their subdomains, in Pi-hole or your router.

## Undo

1. Remove the module in the Magisk app and reboot.
2. Turn the apps back on. On my unit the accessibility service was on again after the next reboot:
   ```sh
   for p in com.chiptrip.assist com.chiptrip.clearmemory com.adups.fota \
            com.fotas.wanapp com.android.fungo com.android.toofifi \
            com.toofifi.miracast; do
     adb shell pm enable "$p" || break
   done
   ```
3. Write the stock partitions back, using the folder name `clean-lp502.sh` printed, then uninstall the Magisk app:
   ```sh
   ./restore-lp502.sh lp502-backup-20261227-030956-c8IV && adb uninstall com.topjohnwu.magisk
   ```
4. Delete the module's old log, or the check reports it as out of date:
   ```sh
   adb shell rm /data/local/tmp/lp502-module.log
   ```

The restore checks the backup's hashes and that it came from the same unit, then compares both partitions with stock after a reboot. I ran the whole undo on my projector on 27/12/2026: it started normally, both partitions matched stock, and the check, which did not look for `com.android.fungo` yet, found the same 14 things as before I rooted it.

## If it doesn't boot

If the projector stays on its logo, `adb` is gone. The way in I have verified is FEL, the chip's USB recovery mode: with the power off and the cable connected, hold the reset pinhole, press the power button once, and keep holding for about five seconds.

On my unit I have read partitions over FEL and written a single block. I have not restored a full partition that way. It is also slow: 256 blocks, the size of `vbmeta_a`, took 223 seconds to read and verify, and `init_boot_a` is 64 times larger.

Don't use `fel_mmc.py restore` from the visorcraft toolkit for this. It writes the bootloader environment, not these two partitions.

## Indicators

- **`ioc/ioc-domains.txt`**: hosts found in the projector's own apps, plus the BADBOX servers published by HUMAN Security.
- **`ioc/ioc-packages.txt`**: package names, marked with whether they were on this unit.
- **`ioc/ioc-hashes.txt`**: SHA-256 of the binaries, the vendor apps and the certificate that signs them.

## Related work

- [SySS](https://www.syss.de/en/pentest-blog/vulnerabilities-in-maginon-hd-led-projector-lp-502): the five advisories on an earlier LP-502 build
- [probonopd/china-android-tv-deshittify](https://github.com/probonopd/china-android-tv-deshittify): the same board, with a backup and root over USB, and the tcp/1234 finding
- [visorcraft/root-debloat-hy450-max-h713-toolkit](https://github.com/visorcraft/root-debloat-hy450-max-h713-toolkit): `fel_mmc.py`, which reads and writes the eMMC over FEL
- [maximilian-sh/hy350max-badbox-removal](https://github.com/maximilian-sh/hy350max-badbox-removal) and [battleof3/magcubic-h726-cleanup](https://github.com/battleof3/magcubic-h726-cleanup): clean-ups for projectors with the same chip
- [Kavan00/Android-Projector-C2-Malware](https://github.com/Kavan00/Android-Projector-C2-Malware) and [giovannirapa.com](https://giovannirapa.com/en/blog/hy300-proiettore/): what a similar projector, the HY300, sends when it is online
- [HUMAN Security on BADBOX 2.0](https://www.humansecurity.com/satori-threat-intelligence-disruption-badbox-2-0/) and the [FBI notice](https://www.fbi.gov/investigate/cyber/alerts/2025/home-internet-connected-devices-facilitate-criminal-activity) on infected home devices

## Help

If you have an LP-502, open an issue with the output of `./check-lp502.sh`. It leaves out the serial number, but read it through before you post it. Units with a different build are the most useful.

## Licence

[MIT](LICENSE). Not affiliated with Aldi, Bauhn, Maginon or ChipTrip.
