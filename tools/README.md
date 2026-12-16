# Test tools for PR 275332

All FreeBSD tools need root. Nothing is installed system-wide.

## hdaverb – raw HDA verbs on FreeBSD (like Linux `hda-verb`)

```sh
cd tools/hdaverb/kmod && make          # -> hdaverb.ko   (already built)
cd tools/hdaverb/cli  && make          # -> hdaverb      (already built)
kldload tools/hdaverb/kmod/hdaverb.ko   # creates /dev/hdaverb (root only)

H=tools/hdaverb/cli/hdaverb
$H -l                          # codecs on hdac0 and whether they respond
$H -c 0 -d                     # live dump of the CX8070 (reads hardware, not driver cache)
$H -c 0 -d -V                  # + Conexant vendor-register scan of nid 0x1c (read-only)
$H -C                          # controller registers incl. Intel multi-link LCTL
$H -c 0 0x01 0xf05 0           # AFG power state (0x00000000 = D0/D0)
$H -c 0 0x12 0xf0a 0           # beep generator divider
$H -c 0 0x17 GET_EAPD_BTLENABLE 0
kldunload hdaverb
```

Commands go through snd_hda's own path (`HDAC_CODEC_COMMAND` under the hdac
mutex), so they are serialized with the driver. Controller registers are
read-only. **SET verbs change the codec behind the driver's back.**
`sysctl dev.hdaa.0.reconfig=1` (with no program holding `/dev/dsp0`)
re-commits FreeBSD's configuration.

## scripts/

| Script | Purpose |
|---|---|
| `hda-snapshot.sh LABEL` | Everything into `snapshots/<ts>-LABEL.txt` (dmesg, sysctl, mixer, PulseAudio, PCI cfg, controller regs, live codec dumps). Take one in each good and bad state, then `diff` them |
| `hda-recover.sh` | Interactive escalation in the **bad** state: beep generator off → beep mute → EAPD cycle → pin cycle → D3/D0 → function-group reset → double reset → S3. Plays a tone after each step and records your answers |
| `hda-quiesce.sh` | Puts the codec where Linux/Windows leave it before reboot (beep off, DACs muted, EAPD off, pins off, D3) |
| `rc.shutdown.local.example` | Runs `hda-quiesce.sh` automatically at `shutdown -r/-p now` (test T3) |
| `hda-watch.sh [s]` + `rc.d-hdawatch.example` | Read-only poller (cad 0 only): logs every change of AFG power, speaker/HP pin ctl, EAPD, HP sense, DAC amp, beep, 0x1c reg3, EQ 0x19/0x1a to `/var/log/hda-watch.log`; the rc.d example starts it before `kld_list` |
| `hda-eqdump.sh [label]` | Read-only probe of the hardware-EQ register file on vendor widget 0x1b, compared with the values the Windows driver writes (log: `eq-log.txt`) |
| `hda-jack.sh probe\|watch\|try` | Headphone/headset jack detection (pins 0x16/0x19, Conexant regs a/b on 0x1c): one-shot dump plus a re-measure, a live monitor for plug/unplug tests, and `try` (writes) applies the Linux CX8070 headset actions one by one when the detection is stuck (log: `jack-log.txt`) |
| `hda-marker.sh set\|check\|clear` | Persistence test T11: writes a harmless marker into converters FreeBSD never uses, and after the next boot reports whether the codec was reset (log: `marker-log.txt`) |
| `hda-replay.sh` | Replays a Linux verb trace (`verbs-bind-cad0.txt`) on FreeBSD |

## linux/linux-hda-capture.sh

Run as root on the Artix live stick. Collects codec dumps, sysfs and pin
configs, and a tracepoint capture of every verb Linux sends during driver
unbind and bind. Stop PipeWire/PulseAudio first, or use a text console.

## windows/collect-audio-info.ps1

Run in an elevated PowerShell. It is read-only and produces
`Desktop\hda-windows-<ts>.zip`: driver stack, INF files, driver registry keys,
D-state data, Fast Startup setting and recent PnP/Power events.

## ../patches/

| File | Purpose |
|---|---|
| `pr275332-cx8070-quiesce-pwrcycle.diff` | Kernel patch (hdac.h, hdacc.c, hdaa.c), CX8070/SN6140 only |
| `BUILD-AND-TEST.md` | Exact apply / build / install (separate KODIR, nextboot) / test / rollback steps |
| `PR275332-report.txt` | Diagnosis and patch description to post in the PR |
