# intel-3165-ble-quirk

Workaround for Bluetooth Low Energy (BLE) receive stalls on the **Intel Wireless 3165** (Bluetooth USB ID **8087:0a2a**) under Linux and BlueZ.

It is a small, switchable kernel patch, and a ready-made module with its checksum is included for Ubuntu kernel 7.0.0-44-generic (see Install). Without it, the adapter stops delivering received data from Bluetooth Low Energy devices that send bursts of notifications, and only a reset brings it back. With the workaround on, the same reads ran 30 of 30 times in a row with no stall.

This is a test-grade workaround for one person's setup. It is not an upstream kernel patch, and it has only been tried with the hardware listed below.

## Affected hardware

This was found and tested on exactly this adapter. Check yours against it:

- **Adapter:** Intel Wireless 3165 (Wi-Fi side PCI ID `8086:3165`, rev 91), a combined Wi-Fi and Bluetooth card.
- **Bluetooth USB ID:** `8087:0a2a`. `lsusb` shows `Bus 001 Device 003: ID 8087:0a2a Intel Corp. Bluetooth wireless interface`.
- **Driver:** `btusb` with the in-kernel Intel support. Bluetooth 4.2 (HCI and LMP version 4.2), manufacturer Intel Corp.
- **Kernel log at start-up:**
  ```
  Bluetooth: hci0: Legacy ROM 2.5 revision 1.0 build 3 week 17 2014
  Bluetooth: hci0: Intel Bluetooth firmware file: intel/ibt-hw-37.8.10-fw-1.10.3.11.e.bseq
  Bluetooth: hci0: Intel BT fw patch 0x32 completed & activated
  ```
- **Firmware package:** linux-firmware 20260319.git217ca6e4.1ubuntu (the Wi-Fi side of this card loads `7265D-29.ucode`).
- **Only LE features reported by the controller:** encryption. There is no LE data length extension, so every received data packet is at most 27 bytes. The controller reports 7 LE data buffers.

The same USB ID shows up in public kernel bug reports from other laptops (see the links at the end). Only the Wireless 3165 above was tested. Other cards that use `8087:0a2a` may or may not behave the same way.

## What you will see

If you land here from a search, these are the symptoms that match:

- A BLE device connects, the handshake and a few small requests work, and then a larger read (a few kilobytes of notifications) hangs forever.
- GATT notifications stop arriving while the link stays connected. There is no disconnect and no supervision timeout.
- The ATT write response never arrives. BlueZ gives up after 30 seconds ("Unlikely Error") and a client such as `bleak` reports a timeout.
- Nothing is logged by the kernel or `bluetoothd`. `hciconfig` shows 0 errors.
- Afterwards no data arrives from any other BLE device either, until you run `sudo modprobe -r btusb && sudo modprobe btusb` (a BlueZ power off and on only clears short stalls).
- It does not happen while a scan runs continuously, which is why it can look random.
- In one long session the kernel logged `Bluetooth: hci0: Opcode 0x200c failed: -16`, `Unable to disable scanning: -16` and `stop background scanning failed: -16` just before a stall.
- A phone reads the same device without trouble, so the device itself is not at fault.

## The problem

With this adapter on Ubuntu 26.04 (kernel 7.0.0-44, BlueZ 5.85), a connection to a BLE device works for the handshake and a few small requests. A larger transfer then stops dead after about 90 to 170 received radio packets. The link stays up, nothing is logged, and the adapter then delivers no data from any device until it is reset (a driver reload, or a BlueZ power off and on for short stalls).

It was found while reading two units of the same BLE medical device from Home Assistant. A continuous scan during the read avoids the stall, but a scan is awkward to keep running next to a normal application.

## What is going on (as far as I could see from outside the chip)

Captures with `btmon` show that when the stall happens, the device has just filled whole connection events with 10 data packets back to back. After 6 to 9 such full bursts the adapter delivers nothing more. The adapter itself reports 7 LE data buffers, which fits, although I cannot see inside the firmware to prove it.

A full-time scan (LE or classic inquiry) works because it shares the radio and cuts every connection event down to one packet, so no burst ever fills up. Scans that run less than all the time, advertising, discoverable mode, USB power settings and asking for shorter connection events did not help. Shortening the connection interval to 7.5 ms did, probably because a 10 packet burst no longer fits. The full evidence is in [docs/FINDINGS.md](docs/FINDINGS.md).

## What the patch does

It adds one module parameter, `le_force_7_5ms`, to the kernel's `bluetooth` module (file `net/bluetooth/hci_conn.c`). It is off by default and then changes nothing. When it is on, every LE connection update that the host sends asks for 7.5 ms instead of what the device asked for. The patch is in [patch/le-force-7_5ms.diff](patch/le-force-7_5ms.diff).

It also adds a second parameter, `le_scan_disable_ok` (file `net/bluetooth/hci_event.c`), also off by default. This adapter sometimes stops scanning without the kernel noticing. The kernel still believes a scan is running, tries to switch it off, and the adapter answers "Command Disallowed" because it is not scanning. The kernel treats that answer as a failure, so its scan flag never clears, every later attempt fails the same way (`Opcode 0x200c failed: -16`, `Unable to disable scanning: -16`, every 10 seconds) and scanning in applications fails until the driver is reloaded. With `le_scan_disable_ok` on, an answer of "Command Disallowed" to a scan disable counts as success, because the scan is off, which is what was asked. The kernel already does the same for Inquiry Cancel. The log line is `Ignoring error of LE Set Scan Enable (disable) command`. See [docs/FINDINGS.md](docs/FINDINGS.md) section 7.

Only the one module is replaced. The stock file is never touched. The replacement goes into `/lib/modules/<kernel>/updates/`, which the module loader prefers.

## What was tested

- Hardware: Intel Wireless 3165 (8087:0a2a), "Legacy ROM 2.5 revision 1.0 build 3 week 17 2014", firmware patch file `ibt-hw-37.8.10-fw-1.10.3.11.e.bseq`.
- Software: Ubuntu 26.04, kernel 7.0.0-44-generic, BlueZ 5.85.
- Devices: two units of the same BLE device (Silicon Labs radio, vendor GATT service 0xfd56). Nothing else.
- With the switch on and no scan: 10 connections of 3 full reads each, 30 of 30 passed, 12,833 packets, no adapter reset in between, 1.0 to 1.3 seconds per read.
- Two connections held open at the same time for 12 minutes with no scan: no stall.
- Scan disable fix: a test build that leaves the kernel scan flag set on purpose reproduced the `-16` loop (about 11 seconds after one swallowed scan disable). With `le_scan_disable_ok` on, the same test logged `Ignoring error of LE Set Scan Enable (disable) command` and no loop followed. What first makes the adapter stop scanning in normal use was not found.

## What was not tested

- Other BLE devices. Forcing 7.5 ms on a device that wanted a slow, battery saving interval will make that device use more power.
- Three or more connections at once. Shorter intervals leave less airtime per connection.
- Classic Bluetooth devices (audio, keyboards). The patch only touches LE connection updates, so they should be unaffected, but this was not tried.
- Any other kernel, adapter or firmware.
- Holds longer than 12 minutes.

## Install

There are two ways. Use option A if your machine matches the prebuilt module exactly, otherwise use option B.

### Option A: install the prebuilt module (no Docker, no compiler)

The repository ships a ready module in [`prebuilt/7.0.0-44-generic/`](prebuilt/7.0.0-44-generic/), with its SHA-256 in `SHA256` and the build details in `BUILD-INFO.txt`.

**It only works if all of these are true:**

- **Kernel:** Ubuntu with the stock kernel `7.0.0-44-generic`, Ubuntu package version `7.0.0-44.44`. Check with `uname -r` and `dpkg-query -W -f='${Version}\n' linux-image-$(uname -r)`. A kernel module only loads on the exact kernel it was built for, so it will not work on any other kernel, not even a newer build of the same 7.0.0 series.
- **Architecture:** 64-bit x86 (`uname -m` prints `x86_64`).
- **Secure Boot is off:** check with `mokutil --sb-state`. The module is not signed, so the kernel refuses to load it while Secure Boot is on.
- **Hardware:** the Intel Wireless 3165 described above.
- **Root** for the install.

Check that it fits (no root needed), then install:

```bash
git clone https://github.com/carefulcomputer/intel-3165-ble-quirk && cd intel-3165-ble-quirk
scripts/intel3165-quirk verify-prebuilt                  # says exactly why it does not fit, if it does not
( cd prebuilt/7.0.0-44-generic && sha256sum -c SHA256 )  # the checksum on its own
sudo scripts/intel3165-quirk setup --prebuilt --live
```

`setup --prebuilt` runs the same fit check first and refuses to continue if anything differs. Everything after that is the same as for a self-built module (see "Safety checks" below).

**What the binary is.** It was built by this repository's own build script from Ubuntu's `linux-source-7.0.0` version `7.0.0-44.44` plus [patch/le-force-7_5ms.diff](patch/le-force-7_5ms.diff), inside an `ubuntu:resolute` container with gcc 15.2.0. Running `QUIRK_BUILD=docker scripts/intel3165-quirk build` on a matching machine produces a file with the same SHA-256. A native build gives the same code, with the same size and `srcversion`, and differs only in the 20 byte build ID note (it is derived from the build directory path), so its checksum is different. That is expected. The corresponding source under the GPL is that Ubuntu source package (`apt-get download linux-source-7.0.0=7.0.0-44.44`) with the patch applied.

**A word of caution.** A kernel module runs with full privileges. The checksum only proves the file is the one published here, not that it is safe. If you do not want to run a binary from a stranger, use option B and compare the SHA-256 you get with the one in `SHA256`.

### Option B: build it yourself

This works for any Ubuntu kernel whose source package is published. You need:

- Ubuntu with its own kernel (the build needs the matching `linux-source` package and `linux-headers`). Other distributions would need changes to the build step.
- A way to compile. Either install the build tools on the machine (`sudo apt install gcc make dwarves patch binutils zstd kmod python3 libelf1t64`, about 150 MB) or have Docker. The tool builds natively when the tools are present and otherwise falls back to a throwaway `ubuntu:resolute` container, so the host needs no compiler in that case. Force one with `QUIRK_BUILD=native` or `QUIRK_BUILD=docker`.
- Network access for the build (it downloads the kernel source package, and the Docker path also installs a toolchain inside the container).
- Root for installing.

```bash
git clone https://github.com/carefulcomputer/intel-3165-ble-quirk && cd intel-3165-ble-quirk
sudo scripts/intel3165-quirk setup --live
```

`setup` copies the tool to `/usr/local/lib/intel-3165-ble-quirk/`, installs a hook that rebuilds the module after kernel upgrades, builds the module for the running kernel, checks it, installs it and turns the switch on through `/etc/modprobe.d/intel-3165-ble-quirk.conf`. With `--live` it then reloads the Bluetooth modules so you do not need a reboot. `bluetooth.service` stops for a few seconds while that happens.

### Check the result

```bash
scripts/intel3165-quirk status
cat /sys/module/bluetooth/parameters/le_force_7_5ms     # prints Y
cat /sys/module/bluetooth/parameters/le_scan_disable_ok # prints Y
journalctl -k | grep "quirk conn update"                # one line per connection update
```

## Safety checks built into the build

The build refuses to produce a module unless all of these hold, and says which one failed:

- The patch applies to the exact kernel source with no fuzz.
- The kernel source package version equals the installed kernel image version.
- The built module has the same `vermagic` as the stock module.
- All exported symbol checksums are identical to the stock module.
- The module imports no symbol or checksum that the stock module does not.

`install` additionally checks the SHA-256 of the module, checks that the module loader would really pick the installed copy, and undoes the install if it would not. `live` checks that the adapter powers back on with the new module and that the switch is on, and restores the stock module by itself if any step fails.

## Kernel upgrades

A module built for one kernel does not load on another, so the prebuilt module in `prebuilt/` stops applying after a kernel update. When Ubuntu installs the headers for a new kernel, the hook in `/etc/kernel/header_postinst.d/` starts a background build and install for that kernel and writes to `/var/log/intel-3165-ble-quirk.log`. The hook never fails the package installation. The hook builds from source, so it needs the build tools or Docker even if you first installed the prebuilt module. If the build cannot finish (for example the source package is not published yet), the stock module runs on the new kernel and the log says why. Run `sudo intel3165-quirk build <kernel>` and `sudo intel3165-quirk install <kernel>` by hand to retry.

After such a kernel upgrade, check `intel3165-quirk status`. Until the module is rebuilt, the stall problem is back.

## Remove it

```bash
sudo scripts/intel3165-quirk remove
```

This deletes the installed module copies, the switch config and the hook. Reboot (or reload `btusb` and `bluetooth`) to run the stock module again. The kernel stays marked as tainted until the next reboot because an out of tree module was loaded.

## If something goes wrong at boot

The `bluetooth` module is not in the initramfs, so a bad module cannot stop the machine from booting. If Bluetooth misbehaves after a reboot, remove the installed copy and reload the module list:

```bash
sudo rm /lib/modules/$(uname -r)/updates/bluetooth.ko && sudo depmod -a
```

Or add `modprobe.blacklist=bluetooth` to the kernel command line for one boot.

## Status upstream

Nothing has been accepted upstream. The finding was written up for the linux-bluetooth list. A proper upstream version would apply only to this adapter and would need a device quirk flag, instead of a blanket switch.

## Links

- Public reports that show this USB ID (support and initialisation issues, not this stall): [Launchpad bug 1329184](https://bugs.launchpad.net/bugs/1329184) and [kernel bugzilla 194101](https://bugzilla.kernel.org/show_bug.cgi?id=194101).

## License

The patch is a change to the Linux kernel and is licensed GPL-2.0-only, like the kernel. See [LICENSE](LICENSE).
