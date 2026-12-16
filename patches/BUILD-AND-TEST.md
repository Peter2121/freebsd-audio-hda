# PR 275332 patch: build and test instructions

Patch: `patches/pr275332-cx8070-quiesce-pwrcycle.diff`. It changes
`sys/dev/sound/pci/hda/{hdac.h,hdacc.c,hdaa.c}` and is active only for
the Conexant CX8070 (14f1:1f86) and Synaptics SN6140 (14f1:1f87). Every
other codec behaves exactly as before.

Status: it compiles with `-Werror` as the `snd_hda` module against
`/usr/src` (releng/15.1, commit `bb03631fe3b7`, 15.1-RELEASE-p7 sources),
and it applies cleanly with `patch -p1` and `git apply`. The first version
was booted and passed P0–P3 on 2026-12-16; the current version adds the
reconfig jack fix and passed P4 the same day (`ANALYSIS.md` section 9).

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

**Updating from an earlier version of the patch.** Put the three files back
to the original sources first, then apply the new version:

```sh
cd /usr/src
doas git checkout -- sys/dev/sound/pci/hda
doas git status --short sys/dev/sound            # must print nothing
doas patch -p1 < $PRJ/patches/pr275332-cx8070-quiesce-pwrcycle.diff
doas find sys/dev/sound/pci/hda -name '*.orig' -delete
```

Then rebuild (step 2). The object tree is already clean from the first
build, so skip the `rm -rf`: the incremental build only recompiles the
changed files and takes a few minutes.

## 2. Build the kernel

This takes roughly 45–90 minutes on the i7-10510U (8 threads). The kernel
and all its modules are built in `/usr/obj`.

**Build with a clean environment.** With `doas`'s `keepenv`, variables from
your shell profile reach the build. `CFLAGS=-I/usr/local/include` or
`CPATH=/usr/local/include` (also `LDFLAGS`, `LIBRARY_PATH`) make kernel
modules pick up userland headers from packages. For example,
`/usr/local/include/linux/types.h` from `v4l_compat` shadows the LinuxKPI
header and the `bnxt` modules fail with `fatal error: 'stdint.h' file not
found`. `env -i` avoids this.

**Start from a clean object tree.** Since FreeBSD 12, `buildkernel` is
incremental by default (`WITHOUT_CLEAN`). Objects and `.depend` files from
an older build in `/usr/obj` are reused even when they belong to a much
older source tree. On this laptop, leftovers from a 2022 build made the
`zfs` module compile the old `sys/cddl/.../lz4.c`, and linking failed with
`ld: error: duplicate symbol: lz4_init` (and `lz4_fini`). `/usr/obj` holds
only build output, so it is safe to delete:

```sh
doas rm -rf /usr/obj/usr/src/amd64.amd64
```

Then build:

```sh
cd /usr/src
doas env -i PATH=/sbin:/bin:/usr/sbin:/usr/bin HOME=/root TERM=$TERM \
    make -j8 buildkernel KERNCONF=GENERIC 2>&1 | tee /tmp/buildkernel.log | tail -5
```

It ends with `--- Kernel build for GENERIC completed on ...`. If it
fails, keep `/tmp/buildkernel.log` (note that `/tmp` is wiped on reboot;
copy it to `$PRJ` if needed).

## 3. Install it into a separate directory

```sh
doas env -i PATH=/sbin:/bin:/usr/sbin:/usr/bin HOME=/root \
    make installkernel KERNCONF=GENERIC KODIR=/boot/kernel.pr275332
ls /boot/kernel.pr275332/kernel /boot/kernel.pr275332/snd_*.ko | head -3
```

`/boot/kernel` (the current kernel) and `/boot/kernel.old` are unchanged.
When `/boot/kernel.pr275332` already exists (a rebuild), installkernel
first renames it to `/boot/kernel.pr275332.old`.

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
  `hdaa0: Power cycling the codec: AFG was D0, D3 for 300 ms`. If the
  old kernel shut down through `rc.shutdown.local` (the userland
  quiesce), the codec is already in D3 and the line is
  `Codec power state at power-up: 0x00000233, no D3 phase` instead;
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
echo 'hw.snd.verbose="4"' | doas tee -a /boot/loader.conf
grep -E '^(kernel|hw\.snd\.verbose)=' /boot/loader.conf   # both lines
```

`sysrc` only accepts names that are valid shell variable names. It
refuses dotted loader tunables like `hw.snd.verbose` ("name contains
characters not allowed in shell"), so that line is appended with
`tee -a`.

## 5. Tests

Remove the userland workaround first, so that only the kernel does the
work, and keep the watcher:

```sh
doas mv /etc/rc.shutdown.local /etc/rc.shutdown.local.disabled
```

Log every run in `boot-log.csv`, or tell Claude the results; the logs are
`/var/log/hda-watch.log`, `dmesg`, and `snapshots/`.

**Headphone check after every boot and resume.** Make it the first jack
action of the boot: start
`doas sh $PRJ/tools/scripts/hda-jack.sh watch`, play music on the speakers,
plug the headphones in (sound moves to them), unplug (sound comes back to
the speakers). If, with nothing plugged in, the watch still shows
`HP16=IN`, do not touch the jack and run
`doas sh $PRJ/tools/scripts/hda-jack.sh probe stuck` and then
`doas sh $PRJ/tools/scripts/hda-jack.sh try` (see `ANALYSIS.md` 9.2).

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
2. Make FreeBSD ignore the power button, otherwise a press starts a
   normal shutdown (and the kernel quiesce runs). This lasts until the
   next boot:
   ```sh
   sync
   doas sysctl hw.acpi.power_button_state=NONE
   ```
3. **Hold the power button** (4–10 s) until the laptop switches off
   (forced off in hardware: no shutdown code at all, the codec stays live).
4. While off, plug in HDMI, Ethernet and the hub.
5. Power on.

Expected:

* a squeal at power-on is still possible (nothing ran before power-off),
  but **no squeal during the boot**;
* during the boot: `Power cycling the codec: AFG was D0, D3 for 300 ms`;
* after login the **speakers work** (no silent state), the watcher shows
  `spk17ctl=40 c1c3=12`, and it stays that way. Before the patch this
  case ended silent with `spk17ctl=0 c1c3=13`.

If P2 still ends silent, try a longer hold for the next boot only:
`doas nextboot -k kernel.pr275332 -e hint.hdaa.0.pwrcycle_ms=1000`
(the recover script that fixed it used 1 s), and as a runtime recovery
`doas sysctl dev.hdaa.0.reconfig=1`.

Alternative if the forced off is not possible: boot the stock kernel once
(`doas nextboot -k kernel`, `rc.shutdown.local` still disabled), then a
normal `shutdown -p`, cables plugged in while off, power on. The stock
kernel leaves the codec live like a crash, and the next boot (patched
kernel, `kernel=` in loader.conf) must recover it.

### P3: suspend/resume (sanity) — once

`doas acpiconf -s 3`, wake up with the power button, then play sound and do
the headphone check.

Expected: `Codec power state at power-up: 0x00000233, no D3 phase` on
resume (the stock `hdaa_suspend()` already puts the codec in D3, and it
keeps that through S3), sound and headphone switching OK.

### P4: reconfig with headphones plugged in (reconfig jack fix) — once

1. Play music, plug the headphones in: sound in the headphones only.
2. Keep them plugged in, stop the music, and run
   `doas sysctl dev.hdaa.0.reconfig=1` (it prints `0 -> 0`, that is normal).
3. Play music again.

Expected: sound in the headphones only, not from the speakers;
`dmesg | tail -40 | grep -i 'redirect\|power cycling'` shows
`Power cycling the codec: ...` followed by `Redirect output to: headphones`;
`/var/log/hda-watch.log` ends with `spk17ctl=0 ... hp16ctl=c0`. Then unplug:
the sound goes back to the speakers. Before this fix, the speakers stayed
on after such a reconfig.

## 6. Going back to the stock kernel

```sh
doas sysrc -f /boot/loader.conf -x kernel                 # if you set them in step 4
doas sed -i '' '/^hw\.snd\.verbose=/d' /boot/loader.conf  # (sysrc cannot remove it)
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
  runtime recovery, and forgets the cached jack state so that the
  headphone redirection is applied again (CX8070/SN6140 only).
