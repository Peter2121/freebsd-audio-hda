# PR 275332 patch: build and test instructions

Patch: `patches/pr275332-cx8070-quiesce-pwrcycle.diff`. It changes
`sys/dev/sound/pci/hda/{hdac.h,hdacc.c,hdaa.c}` and is active only for
the Conexant CX8070 (14f1:1f86) and Synaptics SN6140 (14f1:1f87). Every
other codec behaves exactly as before.

Status: it compiles with `-Werror` as the `snd_hda` module against
`/usr/src` (releng/15.1, commit `bb03631fe3b7`, 15.1-RELEASE-p7 sources),
and it applies cleanly with `patch -p1` and `git apply`. It has **not been
booted yet**.

`snd_hda` is compiled into the GENERIC kernel, so the patched driver can
only be tested by building a kernel. The steps below install the test
kernel into a **separate directory** (`/boot/kernel.pr275332`) and boot it
**once** with `nextboot`. `/boot/kernel` is not touched, so a plain
power cycle always goes back to your current kernel.

All commands are run from a terminal. `doas` asks for your password.

---

## 0. Before you start

```sh
# where the project is
PRJ=/usr/home/peter/Programming/freebsd-audio-hda

# a boot environment as an extra safety net (optional, ZFS root)
doas bectl create pre-pr275332
```

The sources are 15.1-RELEASE-p7 while the running system is p1. A newer
kernel on an older userland within the same release branch is fine.
Packaged kernel modules (drm-kmod `i915kms`) keep working because the
kernel ABI is stable inside 15.1.

## 1. Apply the patch to /usr/src

```sh
cd /usr/src
doas git status --short sys/dev/sound            # must print nothing (clean tree)
doas patch -p1 --dry-run < $PRJ/patches/pr275332-cx8070-quiesce-pwrcycle.diff
doas patch -p1 < $PRJ/patches/pr275332-cx8070-quiesce-pwrcycle.diff
doas git diff --stat                             # 3 files changed
```

The dry run must report every hunk as "succeeded". Remove any `*.orig`
files that patch(1) may leave behind:
`doas find sys/dev/sound/pci/hda -name '*.orig' -delete`.

## 2. Build the kernel

This takes roughly 45–90 minutes on the i7-10510U (8 threads). The kernel
and all its modules are built in `/usr/obj`.

```sh
cd /usr/src
doas make -j8 buildkernel KERNCONF=GENERIC 2>&1 | tee /tmp/buildkernel.log | tail -5
```

It ends with `--- Kernel build for GENERIC completed on ...`. If it
fails, keep `/tmp/buildkernel.log` (note that `/tmp` is wiped on reboot;
copy it to `$PRJ` if needed).

## 3. Install it into a separate directory

```sh
doas make installkernel KERNCONF=GENERIC KODIR=/boot/kernel.pr275332
ls /boot/kernel.pr275332/kernel /boot/kernel.pr275332/snd_*.ko | head -3
```

`/boot/kernel` (the current kernel) and `/boot/kernel.old` are unchanged.

## 4. Boot the test kernel once

```sh
doas nextboot -k kernel.pr275332 -e hw.snd.verbose=4
doas shutdown -r now
```

`nextboot` applies to the next boot only. If anything goes wrong (panic,
no display, etc.), switch the laptop off and on again and it boots the
normal kernel. `hw.snd.verbose=4` makes the HDA driver print the new
messages.

After the reboot:

```sh
uname -v                                   # build date = today, ".../GENERIC"
dmesg | grep -i 'cx8070\|power cycling\|power state at power-up\|did not reach'
```

Expected:

* `hdacc0: <Conexant CX8070 HDA CODEC> at cad 0 on hdac0` (new name), and
* on this first boot, because the old kernel left the codec in D0:
  `hdaa0: Power cycling the codec: AFG was D0, D3 for 300 ms`;
* no `did not reach power state` lines.

Check that speakers and headphones work. Then check that the runtime
recovery works too:

```sh
doas sysctl dev.hdaa.0.reconfig=1          # now includes the D3->D0 cycle
#   play something: sound must still be OK
```

To make the test kernel the default for the following tests (still
reversible):

```sh
doas sysrc -f /boot/loader.conf kernel="kernel.pr275332"
doas sysrc -f /boot/loader.conf hw.snd.verbose=4
```

## 5. Tests

Remove the userland workaround first, so that only the kernel does the
work, and keep the watcher:

```sh
doas mv /etc/rc.shutdown.local /etc/rc.shutdown.local.disabled
```

Log every run in `boot-log.csv`, or tell Claude the results; the logs are
`/var/log/hda-watch.log`, `dmesg`, and `snapshots/`.

### P1: clean shutdown on AC (F1, the shutdown quiesce) — 3 runs

Same routine as T18:

1. Unplug HDMI, Ethernet and the hub while running. AC stays connected.
2. Play a sound on the speakers.
3. Shut down. Any method should work now: `shutdown -p now`,
   `poweroff`, or the desktop menu. The kernel does the quiesce, so
   `rc.shutdown` is no longer needed.
4. While the laptop is off, plug in HDMI (monitor on), Ethernet and the
   hub.
5. Power on.

Expected:

* **no squeal at power-on**, no squeal during the boot, and the speakers
  work;
* in `dmesg`: `Codec power state at power-up: 0x...33, no D3 phase`
  (or `0x...233`). This shows that the codec was in D3, so the kernel
  shutdown hook ran and the codec kept that state while off on AC;
* `/var/log/hda-watch.log` first line of the boot: `spk17ctl=40`,
  `c1c3=12` (fault flag clear).

### P2: no clean shutdown (F2, the power cycle at boot) — 1–2 runs

This simulates a crash or a forced power-off, where no shutdown code runs:

1. Running with speakers OK, AC connected.
2. **Hold the power button about 5 s** until the laptop switches off
   (forced off: no shutdown at all, the codec stays live).
3. While off, plug in HDMI, Ethernet and the hub.
4. Power on.

Expected:

* a squeal at power-on is still possible (nothing ran before power-off);
* during the boot: `Power cycling the codec: AFG was D0, D3 for 300 ms`;
* after login the **speakers work** (no silent state), the watcher shows
  `spk17ctl=40 c1c3=12`, and it stays that way. Before the patch this
  case ended silent with `spk17ctl=0 c1c3=13`.

If P2 still ends silent, try a longer hold for the next boot only:
`doas nextboot -k kernel.pr275332 -e hint.hdaa.0.pwrcycle_ms=1000`
(the recover script that fixed it used 1 s), and as a runtime recovery
`doas sysctl dev.hdaa.0.reconfig=1`.

### P3: suspend/resume (sanity) — once

`doas acpiconf -s 3`, wake up with the power button, then play sound.

## 6. Going back to the stock kernel

```sh
doas sysrc -f /boot/loader.conf -x kernel hw.snd.verbose  # if you set them in step 4
doas nextboot -D                                          # cancel a pending nextboot
doas shutdown -r now                                      # boots /boot/kernel again
# optional cleanup:
doas rm -rf /boot/kernel.pr275332
cd /usr/src && doas patch -R -p1 < $PRJ/patches/pr275332-cx8070-quiesce-pwrcycle.diff
#   or: doas git -C /usr/src checkout -- sys/dev/sound/pci/hda
# and, if you stopped testing, the userland workaround back:
doas mv /etc/rc.shutdown.local.disabled /etc/rc.shutdown.local
```

Note: `freebsd-update` only updates `/boot/kernel`. While the test kernel
is the default (`kernel=` in loader.conf), security updates to the kernel
do not reach it. Rebuild it from updated sources, or go back to the stock
kernel.

## What the patch does (short)

* `hdacc`: passes `device_shutdown` down to its function groups. Before
  the patch the shutdown call stopped at hdacc, so hdaa never ran any code
  at reboot or power-off.
* `hdaa_shutdown()` (CX8070/SN6140 only): stop streams, mute DACs, EAPD
  off, output pins off, all nodes and the AFG to D3. This is what
  `hda-quiesce.sh` did, and what Linux (`cx_auto_shutdown` plus the codec
  shutdown) and Windows do.
* `hdaa_powerup()` (CX8070/SN6140 only, at attach, resume and reconfig):
  if the AFG is not in D3, put everything in D3, hold
  `hint.hdaa.N.pwrcycle_ms` (default 300 ms; 0 disables the D3 phase),
  then D0, polling PS-Act until the codec confirms the state (Linux
  `hda_set_power_state()`).
* `sysctl dev.hdaa.N.reconfig=1` now includes the power cycle, as a
  runtime recovery.
