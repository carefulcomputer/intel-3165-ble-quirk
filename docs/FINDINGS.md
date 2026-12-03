# Findings

All numbers come from `btmon` captures and test scripts on one machine: Ubuntu 26.04, kernel 7.0.0-44-generic, BlueZ 5.85, Intel Wireless 3165 (8087:0a2a), two units of the same BLE device (Silicon Labs radio, vendor GATT service 0xfd56). A "packet" below is one 27 byte LE data packet as seen on the adapter. The tests ran without root except where noted.

## 1. What triggers the stall

Without any scan, every session stalled. The stall came after a number of received packets that did not depend on pace or idle time:

| Test (no scan) | Stalled at |
|---|---|
| One connection, small requests 1.5 s apart | 173 packets |
| One connection, requests back to back | 117 |
| Link idle for 45 s, then requests | 107 (idle itself was harmless) |
| Two short connections | 77 + 41 packets in total |
| Two short connections with 10 s of scanning between them | 77 + 21 |
| Advertising during the read | 87 |

The count carried over from one connection to the next. Only a reset of the adapter (BlueZ power off and on, or a driver reload) restored it. The first 6 to 9 connection events that carried a full burst of 10 packets were enough. Bursts of 9 or fewer did not seem to count: one read got through 275 single packets and five bursts of 9, and died on the sixth burst of 10.

During a stall the radio still hears the device (the RSSI of the handle kept changing, -67 to -69 dBm) and the controller still completes every packet the host sends. A scan started during the stall did not bring data back.

## 2. What a scan does

| Stimulus during the read | Result |
|---|---|
| LE scan only (BlueZ discovery, transport le) | passed 2 of 2 |
| Classic inquiry only (transport bredr) | passed 2 of 2 |
| Passive LE scan 100% of the time | passed 2 of 2 |
| Passive LE scan 90%, 75%, 50%, 33%, 10% of the time | stalled (at 412, 149, 179, 159, 101 packets) |
| Adapter made discoverable, HCI command traffic only, an idle second connection, USB power control on | stalled |

In every protected read, each connection event carried exactly one packet (421 of 421, 445 of 445). In stalled reads the device sent bursts of up to 10 packets in one event.

## 3. What did not help

Asking for a shorter connection event length in the LE Connection Update (values 1/1, 2/2 and 0/4). The adapter accepted and completed the update and the bursts stayed at 10 packets.

## 4. What did help: the connection interval

Sending the host's own LE Connection Update with an interval of 6 x 1.25 ms = 7.5 ms, a few seconds after the connection:

| Interval | Result |
|---|---|
| 7.5 ms | passed in all 4 single reads, then 10 connections x 3 full reads = 30 of 30, 12,840 packets, no reset between |
| 8.75, 10, 11.25, 12.5, 15, 30, 50 ms | all stalled (at 97, 91, 107, 107, about 100, 111, 121 packets) |

From 10 ms upward the burst size was capped at exactly 10 packets. Why 7.5 ms works is not proven. The likely reason is that a 10 packet burst no longer fits in the shorter interval, but the timestamps cannot show that at this speed.

## 5. The kernel patch

The patch makes the host send 7.5 ms on every LE connection update while a module parameter is on. With the patched module loaded and the switch on, no scan and no extra command:

- 10 connections x 3 full reads: 30 of 30 passed, 12,833 packets, 1.0 to 1.3 s per full read (8 to 9 s with a scan).
- The kernel log showed `asked min 12 max 12, using 6` for each connection.
- Two connections held at once for 737 s (about 12 minutes): 5 full reads and 29 keepalives per connection, 0 stalls.

## 6. Adapter facts (from its own start-up commands in the captures)

- LE Read Buffer Size: data packet length 27, 7 data packets.
- LE features: only encryption. No data length extension.
- HCI/LMP version 4.2, firmware patch 32, "Legacy ROM 2.5 revision 1.0 build 3 week 17 2014".

## 7. Scanning stuck after a refused scan disable

Seen twice in one day on the same machine (kernel log, repeating every 10 s): `Opcode 0x200c failed: -16`, `Unable to disable scanning: -16`, `stop background scanning failed: -16`. Opcode 0x200c is LE Set Scan Enable and -16 is HCI status 0x0c, Command Disallowed. Afterwards BlueZ answers every Start Discovery with Busy or InProgress, and only a driver reload clears it.

- The kernel sets its scan flag when an enable succeeds and clears it only when a disable succeeds. A disable that fails leaves the flag set, and the kernel only sends a disable while the flag is set.
- This adapter answers a disable with Command Disallowed when it is already not scanning (measured with raw commands). So once the adapter and the flag disagree, the disagreement is permanent.
- Reproduced on purpose with a test module that leaves the flag set after one successful disable. The `-16` loop started about 11 seconds later, matching the real events.
- Fast scan restarts are not the trigger: 11,627 restart cycles in 25 minutes (about 1.4 days at the normal rate of one every 10.75 s) produced no mismatch.
- With `le_scan_disable_ok` on, the same test logged `Ignoring error of LE Set Scan Enable (disable) command` and no loop followed.

Not found: what first makes the adapter stop scanning, or the kernel miss the completion, in normal use.

## Open questions

- Why the adapter loses a buffer on a full burst (firmware, not visible from outside).
- Whether other devices are affected, and how they react to a forced 7.5 ms interval.
- Whether longer holds than 12 minutes stay healthy.
- What first desynchronises the adapter and the kernel scan flag (section 7).
