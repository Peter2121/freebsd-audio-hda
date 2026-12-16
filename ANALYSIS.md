# FreeBSD PR 275332 – Conexant CX8070 (0x14f11f86) on ThinkPad E15 Gen1

Analysis date: 2026-12-15. System: FreeBSD 15.1-RELEASE-p1 (sources 15.1-p7).

## 1. Facts

### 1.1 Hardware (measured on this laptop)

| Item | Value |
|---|---|
| Laptop | Lenovo ThinkPad E15 Gen1, MT 20RD0015FR, BIOS R16ET37W (1.23) |
| HDA controller | Intel Comet Lake-LP cAVS, `8086:02c8`, SSID `17aa:5079`, class 0x040380 (DSP-capable) |
| Codec cad 0 | Conexant/Senary **CX8070**, vendor `0x14f11f86`, codec subsystem `0x17aa507a`. Linux now calls it CX11880. FreeBSD calls it "Conexant (0x1f86)" |
| Codec cad 2 | Intel Kaby Lake iDisp HDMI/DP codec (`8086:280b`) |
| GPU | Comet Lake-U GT2 (`8086:9b41`), `i915kms` (drm-kmod) loaded from `kld_list` |
| Hints | `hint.hdaa.0.gpio_config="0=disable"`, `hint.hdac.0.cad0.nid22.config="as=1 seq=15"` |
| Userland | PulseAudio (`module-oss`) holds `/dev/dsp0` **and** `/dev/dsp1` |

CX8070 widget map (identical in FreeBSD and Linux dumps):
`0x10`/`0x11` DACs, `0x12` beep generator, `0x13`/`0x14` ADCs,
`0x15` vendor mixer (DAC loopback → ADC), `0x16` HP pin (EAPD),
`0x17` speaker pin (EAPD, internal class-D), `0x19` headset mic, `0x1a` digital
internal mic, `0x1c` vendor register widget.

### 1.2 Symptoms (from the PR)

* Speakers silent, or a **squeal**. The squeal can start right after power-on,
  before BIOS init, and lasts until **Windows** initializes the audio.
  Booting FreeBSD directly does not stop it.
* A Windows → FreeBSD reboot gives working sound reliably.
* Strongly HDMI-correlated: with HDMI connected it fails almost every time,
  without HDMI about 90 % of boots are fine.
* With the nid22 hint, headphones work, and in the bad state the speakers only
  click on HP unplug.
* Linux live works (but the Linux used then still did codec D3 runtime-PM).

### 1.3 Observations on the running system (this session, no HDMI)

* **188 `hdac0: Command 0x2... timeout on address 2`.** These are verbs to the
  HDMI codec. They start after `i915kms` loads and then come in bursts at
  runtime (10:25:55, 10:26:17, 10:37:10 ...). The verbs are HDMI channel setup
  (`0x731` DIP data and so on), sent each time PulseAudio opens `/dev/dsp1`.
  i915 has powered the display-audio well down because no HDMI is connected,
  so the codec cannot answer.
* FreeBSD routes HP (0x16) **and** speaker (0x17) to DAC **0x10**, with DAC
  0x11 disabled. Linux routes HP→0x10 and speaker→0x11.
* OSS `speaker` (= beep widget 0x12 amp) = **1.00 (max)**. Linux runs it at
  amp value 0x03.
* `/usr/local/etc/rc.d/mixer.sh` (old-style) fails at boot with
  `mixer: pcm0:mixer:: no such device`. The base `/etc/rc.d/mixer` already
  does this job. This is harmless, only a cleanup item.

### 1.4 Baseline snapshot T0 (`snapshots/20261215-162325-good-noHDMI.txt`)

Good state, no HDMI, uptime 5:58, previous OS not recorded.

* `hdaverb` works: the KLD loads, verbs go through, and the controller
  registers read back.
* **The whole codec idles in D0** with EAPD on (0x16 and 0x17 = 0x02), the
  speaker pin OUT (0x40), the HP pin HP (0x80) and DAC 0x10 unmuted at 0x39
  (−17 dB), while no process holds `/dev/dsp*` (fstat is empty and both
  PulseAudio sinks are IDLE). Unused widgets 0x18–0x21 are in D0 too. This is
  the state that `hdac_shutdown()` freezes with a link reset (H1).
* The beep generator is off (0x00) and the beep amp is unmuted at max (0x07 =
  0 dB). The values to compare in the bad state come from T1.
* Converters that FreeBSD never uses (DAC 0x11, ADC 0x14, digital 0x20) keep
  format **0x0031**, very likely the chip's power-on default. This enables a
  direct persistence test (T11).
* The Conexant vendor registers on nid 0x1c (verb 0xc) read
  `0:400 1:042 2:0b0 4:019 6:018 8:001 c:084 d:007 e:500 f:0d3`. Linux writes
  reg2 = 0x010 and regb = 0xe10 (`cx_fixup_headset_recog`, which carries the
  comment "fix reboot headset type recognize fail issue"), and FreeBSD never
  writes them. This is a fingerprint showing which OS touched the codec last.
* Controller: GCTL = 0x101, STATESTS = 0, CGCTL = 0x007b09ff (MISCBDCGE on),
  and ML link0 LCAP = LCTL = 0. The Linux `intel_init_lctl` path has nothing
  to change here, so **H4 (LCTL) is unlikely**.
* **250 timeouts on cad 2**, 62–63 per burst, four bursts (one per open of
  `/dev/dsp1` by PulseAudio). Each burst holds the hdac mutex for about 6 s,
  which also stalls cad 0 and stream interrupts. PulseAudio's default sink is
  `oss_output.dsp0`, so "no sound" is not caused by a wrong default sink in
  this state. The power well is controlled by
  `compat.linuxkpi.i915_disable_power_well` (currently −1, auto) → T13.

### 1.5 Test results

| Date | Test | Result | Meaning |
|---|---|---|---|
| 2026-12-15 16:41 | T11(a): marker set, then `shutdown -r now` FreeBSD → FreeBSD, no HDMI | **PRESENT**: 0x11 and 0x20 still 0x0811; PS-SettingsReset = 0 | The CX8070 kept its register state through FreeBSD's link reset at shutdown (`hdac.c:1671`), BIOS POST and FreeBSD's link reset at attach (`hdac.c:1289`). FreeBSD never sends a function-group reset (`HDA_CMD_FUNCTION_RESET` is unused), so **nothing in a FreeBSD → FreeBSD cycle resets this codec**. Any bad state carries over. This strongly supports H2 and makes F2 (explicit reset at attach) the primary fix candidate. Still open: power-off (b) and Windows (c). |
| 2026-12-15 16:52 | T11(b): `shutdown -p now`, off for about 5 min, power on, no HDMI | **PRESENT**: still 0x0811 | The CX8070 **stays powered and keeps its registers in S5**. So the state FreeBSD leaves at shutdown (D0, EAPD on, pins enabled, beep amp at max, plus any latched bad state) is already live at the next power-on, before the BIOS and any OS. This matches "squeal right after power-on until Windows initializes the audio". H1 (no quiesce at shutdown) and H2 (no reset at attach) together explain the persistence. Next: T11(c) Windows, T4 (battery drain, expect RESET), T11(e) FG reset, T3. |
| 2026-12-15 19:25 | T11(b2): marker set and verified at 19:17, `shutdown -p now`, **AC unplugged**, off about 8 min, power on on battery | **RESET**: 0x0031 | **Without AC the codec loses power in S5 and comes up at its defaults.** With AC (16:52) it keeps everything. A bad state can therefore only carry over through a warm reboot or a power-off with AC connected. A run at 19:12 (76 min off without AC) also showed RESET but was confounded by an unchecked reboot at 17:17. This replaces T4: power off with AC unplugged is enough to clear the codec. |
| 2026-12-15 19:41 | T11(c): marker set, FreeBSD → Windows (restart, Fast Startup off) → FreeBSD, AC connected | 0x11 = **0x0031**, 0x20 = **0x0811** (kept), vendor 0x1c regb 0x000 → **0x800** | Windows uses DAC 0x11 (as Linux does), and 0x0031 = 48 kHz/24-bit is also a normal Windows stream format, so 0x11 says nothing about a reset. 0x20 survived, yet the driver has `ResetAudioFgOnStart=1`. Either the CX8070's function-group reset does not clear converter formats, or Windows skipped the reset. T11(e) decides this. The codec was not powered off. Windows wrote at least vendor register b. |

### 1.6 Windows driver (T9, `hda-windows-20261215-193758.zip`)

* Stack: Intel Smart Sound Technology (SST, `INTELAUDIO\` bus, DSP mode) plus
  the Conexant/Synaptics `CHDRT64ISST.sys` 9.0.285.40 (`oem45.inf`). The INF
  lists our codec SSID as `17AA507A ;E15(E5A0, R5A0) MUDFLAP` → section
  `HdAud2075x5`. Fast Startup is off.
* `GlobalSettings`: **`ResetAudioFgOnStart=1`** (AFG reset when the driver
  starts), `DcOffsetWorkaround=1`, `ValidateCodecWrites=0`.
* `PowerSettings`: **`IdlePowerState=3`**, idle time 0x1e = 30 s, so Windows
  puts the codec in **D3 after 30 s of silence**. `Settings\ISST\EnableRTD3=1`.
  FreeBSD keeps it in D0 forever.
* `Settings\OEM\EnBIOSPortAMuteCtrl=1`: the BIOS/EC owns a mute on port A.
  This fits the ThinkPad firmware beep path.
* `OverrideVerbs` (written at driver start; headset/combo-jack related):
  `0x01c41062` (0x1c coef reg1 0x042→0x062, "merge mode with PortC D mic"),
  `0x01871C40..0x01871F03` (nid 0x18 config default := 0x03211040, HP jack),
  `0x01C4F0F3` (reg f := 0x0f3, faster combo detection), `0x01C39000`
  (disable tip-ring detection), `0x01C4C084` (reg c := 0x084, combo button
  off). Note that the 4-bit verbs 0x4/0xc on 0x1c are Set/Get *Processing
  Coefficient* with the register index in the top nibble.
* **`ConexantOverride\Conexant\HWEQVerbs`** (from
  `cxapo_17AA507A_Rev003.prop`): **113 writes + 14 delay markers (0xffffffff, each right after a band commit 0x0d4X)**, saved as
  `tools/windows/windows-hweq-verbs.txt`. It powers AFG, DAC 0x10, DAC 0x11
  and speaker pin 0x17 to D0. Then it writes `0x01b2RRVV`, i.e. register
  RR := VV in **vendor widget 0x1b**: reg 0x18 := 0x07 first, then seven
  blocks of 14 values (regs 0x02–0x0d with bank selects 0x0d40–0x0d4e, i.e.
  biquad EQ coefficients), regs 0x10–0x17, the sequence 0x01 := 0x62 and
  0x00 := 0x03 / 0xa3 / 0x43, `0x01c18380`, and finally reg 0x18 := 0x00.
  This is a **speaker-path hardware EQ/DSP** that FreeBSD never programs.

**H10 (new, high): the squeal is the speaker hardware EQ/DSP of the CX8070
running uninitialized or stuck in overflow oscillation.** A fixed-point IIR
biquad with bad coefficients, or one knocked into an overflow limit cycle by
a large transient (a pop, HDMI/ground noise, a DAC glitch), oscillates
indefinitely: a squeal, or silence if it saturates. It only affects the
speaker path, which fits "headphones fine, speakers squeal or are silent".
The state sits in codec registers. It survives FreeBSD reboots and power-off
on AC (T11a/b), and power loss clears it (T11b2). Windows reprograms the
coefficients on every driver start, which is why "after Windows it always
works". Nothing in FreeBSD can clear it. Test: **T14**.

### 1.7 After-Windows snapshot (T12, `snapshots/20261215-200101-after-windows.txt`, diff against T0)

* Windows fingerprint in the 0x1c coefficient registers: **reg3 0x000→0x012,
  rega 0x000→0x080, regb 0x000→0x800**. Linux reads rega/regb (`0xca0`,
  `0xcb0`) in its headset detection, so these may be detection *status*
  rather than configuration.
* The INF `OverrideVerbs` values are **not** present: reg1 = 0x042 (not
  0x062) and regf = 0x0d3 (not 0x0f3). Either the driver did not apply them
  (the HKLM `Control\Conexant\OverrideVerbs` key was not collected), or it
  restored them at shutdown (`RemVerbs` sets reg1 back to 0x042).
* AFG: GPIO4 enabled as input with unsol (enable = unsol = 0x10), AFG unsol
  0x80. Unsol tags assigned on 0x18 (0x02) and 0x19 (0x01), not enabled.
  ADC 0x13 input 1 (nid 0x19) gain 0x47. FreeBSD keeps GPIO4 because of
  `1-4=keep` (gpio_state `4=input(0)`).
* Digital converter 0x20 still holds the marker 0x0811 → no power loss.
* The scans of 0x1b with verbs 0xc/0xd/0xb are unchanged from T0, so those
  verbs do not read the EQ registers. Plain `0x1b 0xa00 0` reads 0x0000000c.
  Next: `hda-eqdump.sh` (read-only GET 0xA with the register index) to find a
  readback path for the EQ state.
* Only 64 cad-2 timeouts (one PulseAudio open of dsp1).

### 1.8 EQ register file on 0x1b is readable (`hda-eqdump.sh`, `eq-log.txt`, 2026-12-15 20:04, after Windows)

GET 0xA with the register index in payload bits 15:8 (`0x1b 0xaRR 0`) reads
the EQ registers. **Regs 0x02–0x0c equal the last coefficient block Windows
wrote** (`ee 3e 23 82 ef 3e d9 7d 1e c2 03`), so the readback is genuine and
the Windows EQ survives into FreeBSD.

| reg | read | Windows last write | note |
|---|---|---|---|
| 00 | 0x0c | 0x43 (seq. 03→a3→43) | command/trigger; reads back status |
| 01 | 0x72 | 0x62 | bit 0x10 extra (status/enable flag?) |
| 0d | 0x40 | 0x46, then 0x4e | band select + commit bits; 0x40 remains |
| 10, 11, 12, 14, 16 | a2, 65, 00, 24, 7b | 35, 32, 1c, 21, 74 | differ: live/status values (DRC/limiter?) or rewritten later |
| 13, 15, 17 | 04, 00, 00 | 04, 00, 00 | match |
| **18** | **0x07** | 0x07 first, **0x00 last** | something set it back to 0x07 (Windows at shutdown/idle-D3?). Key control register (EQ update/bypass?) |
| 0e, 0f, 19–1f | 0 | – | |

20:11 vs 20:12, silent vs. playing on the speakers: **all 32 registers are
identical**. None is a live meter, and the values that differ from Windows'
last writes (0x10/0x11/0x12/0x14/0x16 and 0x18 = 0x07) are static. Either
Windows rewrites them in another code path (shutdown/idle D3, APO/DRC
settings, the HWEQ value names 0–8/10–14 that are missing from the registry),
or for those registers the read index does not map 1:1 to the write index.
The dump is therefore a stable fingerprint for comparing states.


**Power-on defaults** (`snapshots/20261215-201912-poweron-default.txt`, battery
power-off, speakers **and** headphones OK, no audible difference from the
Windows-EQ state):

| reg | power-on | after Windows | meaning |
|---|---|---|---|
| 02–0c | 0x00 | Windows coefficients | coefficient block, cleared at POR |
| 0d | 0x00 | 0x40 | probably **EQ enable** (bit 6) plus band select |
| 18 | 0x00 | 0x07 | Windows leaves 0x07 (set after its sequence, e.g. at shutdown/D3) |
| 10 | 0xa4 | 0xa2 | only bit 1 differs |
| 00, 01, 11, 13, 14, 16 | 0c, 72, 65, 04, 24, 7b | same | defaults; Windows' writes to 0x00/0x01/0x10–0x17 do not read back (status/ID or different read mapping) |

Also back to defaults: 0x1c reg3/rega/regb (0), GPIO4 off, unsol tags off,
0x20 marker gone (0x0031).

**Conclusion:** both known states are good. At power-on the EQ is off
(coefficients 0) and the speakers work. With the Windows EQ loaded and
enabled, the speakers also work. FreeBSD does not need the Windows EQ to
produce sound. H10 is still open for the **bad** state (EQ enabled with
corrupt or overflowed state, or reg 0d/18 in an odd combination). Only a
squeal-state dump can show that. Meanwhile T15 checks what a function-group
reset clears (needed for F2).

**H9 (new): the HDMI correlation may partly be an AC correlation.** Desk use
with an external monitor usually means AC is connected, and AC is the
condition under which the codec state survives power-off. From now on
`boot-log.csv` should record AC-while-off for every boot (column notes).
Test: in the squeal state, `shutdown -p now`, unplug AC, wait 1 min, power on
→ expect no squeal. Also: power-off with HDMI connected but on battery.

## 2. What the other OSes do and FreeBSD does not

### 2.1 Shutdown / reboot (strongest finding)

| | Linux | FreeBSD |
|---|---|---|
| Codec at shutdown | `hda_codec_driver_shutdown()` → `snd_hda_codec_shutdown()` → runtime suspend → `cx_suspend()` = **`cx_auto_shutdown()` (EAPD off)** → `hda_set_power_state(D3)` with depop delay | **nothing**. `hdaa` and `hdacc` have no `device_shutdown` method (`hdaa.c:6855`, `hdacc.c:770`) |
| Controller at shutdown | stop chip, display power off | `hdac_shutdown()` (`hdac.c:1656`) → `hdac_reset(sc, false)`: link held in reset **while the codec is still D0, EAPD on, speaker pin enabled, beep amp at max** |

The Linux source says it explicitly (`sound/hda/codecs/conexant.c`):

```c
static void cx_auto_shutdown(struct hda_codec *codec)
{
	/* Turn the problematic codec into D3 to avoid spurious noises
	   from the internal speaker during (and after) reboot */
	cx_auto_turn_eapd(codec, spec->num_eapds, spec->eapds, false);
}
```

Until commit 327b34f2a97d (2021) Linux also had a `reboot_notify` hook that put
the AFG into D3 and slept 10 ms on reboot. Windows puts the codec into D3 on
idle and on shutdown.

### 2.2 Power cycling / reset at init

* FreeBSD `hdaa_powerup()` (`hdaa.c:5278`) sends AFG D0, waits **100 µs**, then
  sets D0 on every widget. It never reads back `PS-Act`/`PS-Error`/`PS-SettingsReset`
  and never sends a function-group reset. If the codec is already in D0
  (left that way by a previous FreeBSD session), nothing is re-initialized.
* Linux `hda_set_power_state()` retries up to 10× until the actual state
  matches (`snd_hda_sync_power_state`). Its CX/SN driver uses synchronous
  writes, and the sibling SN6140 needs a 1 s wait before D0 after S3. Windows
  and older Linux cycle the codec D3↔D0 at runtime.
* **Linux bug 220210 is the same laptop** (E15, `17aa:5079`, CX8070):
  "wheezes in sound after exiting power saving or during load time". The fix
  (commit c987a390f1b3) disables runtime PM for this machine. So this codec's
  analog section is known to misbehave around power-state transitions.

### 2.3 Beep path

FreeBSD **never programs the beep generator** (`SET_BEEP_GENERATION`, verb 0x70a,
is not used anywhere in `sys/dev/sound/pci/hda`) and runs the beep amp at
maximum. ThinkPad firmware uses beeps through the codec: Linux reverted
"mute speakers at shutdown" (c9363bbb0f68) because it broke the ThinkPad ACPI
beeps. Whatever divider the firmware or a previous OS left in 0x12 persists
under FreeBSD. With divider 0, the codec typically passes the analog PC-beep
input through, so noise on that line reaches the speaker at full gain.

### 2.4 Intel Comet Lake (Skylake-family) controller handling

The FreeBSD entry `{ HDA_INTEL_CMLKLP, "Intel Comet Lake-LP", 0, 0 }` has no
quirks. The Linux `AZX_DRIVER_SKL | AZX_DCAPS_INTEL_SKYLAKE` path does this:

* `hda_intel_init_chip()` toggles `CGCTL.MISCBDCGE` (PCI cfg 0x48) off around
  controller reset. FreeBSD does not.
* It checks or sets the multi-link `LCTL.SCF` link clock (`intel_init_lctl`).
  FreeBSD does not.
* It overrides the display codec wake (`snd_hdac_set_codec_wakeup`) during
  reset, and holds the i915 audio power domain while touching the HDMI codec
  (`snd_hdac_display_power`). FreeBSD has no i915↔HDA component at all.
  i915 therefore switches the iDisp codec off underneath snd_hda, which
  explains the cad 2 timeouts.

### 2.5 Command timeout handling

`hdac_send_command()` (`hdac.c:1034`) busy-waits up to 10000 × 10 µs ≈
**100 ms per verb while holding the hdac mutex**. That mutex also blocks the
interrupt handler, which serves pcm0's DMA interrupts as well. Every PulseAudio
open of the dead `/dev/dsp1` costs about 20 verbs, i.e. roughly 2 s of stalled
HDA controller (glitches on the Conexant too). Linux falls back
polling → MSI off → bus reset → single_cmd, and only talks to the display codec
while the display power is held.

## 3. Hypotheses (ranked)

**H1 – No codec quiesce at shutdown/reboot (likely root of the squeal).**
FreeBSD leaves the CX8070 live (D0, EAPD on, class-D enabled, beep amp at max)
and then freezes the link. The amp then sees no valid clock or data. Any
noise, especially ground-loop or EMI noise coupled in through an HDMI cable to
a mains-powered monitor, is amplified. If the codec is fed from an always-on
rail (common on ThinkPads for jack-wake or firmware beeps), this state even
survives power-off, which matches "squeal right after power-on, before BIOS".
After Windows or Linux the codec is in D3/EAPD off, so there is no squeal.

**H2 – Bad state is never cleared by FreeBSD's init (likely root of "no speaker sound").**
FreeBSD never power-cycles or resets the codec (see 2.2), so a latched
analog or vendor state, for example the class-D in protection or a depop/
power sequencer stuck, survives FreeBSD's whole init. The Windows driver
cycles D3→D0 and runs its own init, which clears it. Bug 220210 shows this
codec is sensitive exactly around D-state transitions.

**H8 – Beep path (alternative or contributing source of the squeal).**
Either a non-zero beep divider left by firmware (a continuous tone that FreeBSD
never stops), or analog PC-beep pass-through of noise at maximum gain. HDMI
noise on that line would explain the HDMI correlation as well.

**H3 – HDMI interaction (trigger/amplifier rather than root cause).**
Two candidate mechanisms:
(a) electrical: a ground loop through the HDMI shield to the monitor;
(b) software: i915 powering the display-audio well, plus snd_hda's 100 ms
lock-held timeouts, plus PulseAudio possibly choosing the HDMI sink as default
when a monitor is present ("no sound" without being a codec problem).
Tests T5/T6 separate (a) from (b).

**H4 – Missing Skylake-family controller init (lower probability).**
`MISCBDCGE`, `LCTL.SCF`, codec wake (2.4). Snapshots compare these registers
between good and bad boots.

**H5 – Routing difference (secondary).**
Both pins on DAC 0x10 versus Linux's 0x10/0x11 split. Senary documents a
hardware coupling between the HP and speaker selectors on the sibling SN6140
(Linux `cxt_fixup_matebook14_sn6140`). This could explain silent speakers in
some states, but not the squeal before boot.

**H7 – Missing CX8070-specific support (not the squeal).**
No codec name, no headset-mic support (nid 25 disabled in FreeBSD), and none
of the Linux vendor verbs to 0x1c (`0x3b0/0xe10` headset detection trims,
`0xca0`/`0xcb0` reads). This affects the headset mic, not the speaker.

## 4. Tests

Tools are in `tools/` (see `tools/README.md`). Log **every** boot in
`boot-log.csv`: previous OS, how it ended, HDMI at shutdown/boot, squeal,
speakers, headphones. The HDMI correlation is statistical, so we need numbers.

| # | Test | Confirms / refutes | Effort |
|---|---|---|---|
| T0 | Baseline snapshot now (good, no HDMI): `tools/scripts/hda-snapshot.sh good-noHDMI` | reference | 1 min |
| T1 | **In squeal state:** `mixer speaker.mute=1`, then `hdaverb -c 0 0x12 0xf0a 0` (read divider) and `hdaverb -c 0 0x12 0x70a 0` | H8: squeal stops → beep path | 1 min |
| T2 | **In bad state:** `hda-snapshot.sh bad-...`, then `hda-recover.sh` (escalation: beep → EAPD → pin → D3/D0 → FG reset → double reset → S3) | H2: the first step that restores sound names the missing operation | 10 min |
| T3 | **Quiesce before shutdown:** install `rc.shutdown.local.example`, then ≥10 FreeBSD→FreeBSD reboots/poweroffs **with HDMI**, using `shutdown -r/-p now` (not `reboot`) | H1: failure rate drops from about 100 % to about 0 % | 1 evening |
| T4 | Power drain: after a bad FreeBSD session, power off, unplug AC, BIOS → *Config → Power → Disable built-in battery*, then power on | H1 (state retention in S5): no squeal after drain → codec kept power and state | 10 min |
| T5 | Raw codec state: at the loader prompt `set hint.hdaa.0.disabled=1`, boot, `hda-snapshot.sh raw-after-<OS>`, then `devctl enable hdaa0`, `hda-snapshot.sh cooked-after-<OS>`. Do this once after Windows and once after a bad FreeBSD session | H1/H2: shows what the codec looks like **before** FreeBSD touches it (PS-Act, EAPD, beep divider, vendor regs, SETTINGS-RESET bit); the diff names the culprit register | 2 boots |
| T6 | HDMI split (each with ≥3 boots): (a) cable in laptop, other end loose; (b) to monitor with **monitor mains unplugged**; (c) monitor on; (d) monitor on but `i915kms` removed from `kld_list`; (e) boot without HDMI, plug it in when FreeBSD is up and sound works | H3a vs H3b: if (a)/(b) already fail → electrical; if only (c) fails and (d) works → i915/software; (e) shows whether plugging alone breaks a running system | 1–2 evenings |
| T7 | In bad state as user: `pactl info; pactl list short sinks` and `cat /dev/sndstat` | H3b: default sink = `oss_output.dsp1` → "no sound" is just routing to HDMI | 1 min |
| T8 | *(Optional – no Linux installed; only if T2 finds no fix)* Linux reference from a live USB: `tools/linux/linux-hda-capture.sh` (codec dump + verb trace of unbind/bind). Then on FreeBSD in bad state `hda-replay.sh verbs-bind-cad0.txt` | H2/H7: if replay fixes it, bisect the verb list | 1 h |
| T9 | Windows: `tools/windows/collect-audio-info.ps1` (driver stack HDAudBus vs Intel SST, Conexant registry/INF settings, D-states) | context for H2/H8 (what Windows programs) | 10 min |
| T10 | Routing: comment out the nid22 hint for a few boots and note speakers/HP behaviour | H5 | 2 boots |
| T11 | **Persistence marker:** `hda-marker.sh set`, then (a) `shutdown -r now` → FreeBSD, (b) `shutdown -p now`, wait 30 s, power on, (c) reboot into Windows and back, (d) *optional:* Linux live and back; each time run `hda-marker.sh check` | H1/H2 directly: PRESENT after (a)/(b) → FreeBSD's link reset and POST do **not** reset the CX8070, so any bad state survives too; RESET after (c) but PRESENT after (a) → Windows does the reset FreeBSD lacks (F2) | 4 boots |
| T12 | Fingerprints: right after a Windows→FreeBSD (and, optionally, a Linux live→FreeBSD) reboot, `hda-snapshot.sh after-windows` (/ `after-linux`); diff the nid 0x1c vendor registers, EAPD, beep and power fields against T0 | H2/H7: shows which registers Windows programs | 2 boots |
| T14 | **In the bad state:** (1) `hdaverb -c 0 0x1b 0xa00 0` and `hda-snapshot.sh bad-...`; (2) `hda-replay.sh tools/windows/windows-hweq-verbs.txt`; (3) play the tone. In the good state, run (1) and the replay once beforehand: no audible change expected | H10: the squeal stops or the speakers come back → the EQ/DSP state is the culprit. The fix would be to program (or reset/bypass) the 0x1b block in hdaa for 14f1:1f86 | 5 min |
| T15 | **FG-reset scope (good state):** `hda-marker.sh set`; `hda-replay.sh tools/windows/windows-hweq-verbs.txt`; `hda-eqdump.sh replayed`; play sound; `hdaverb -c 0 0x01 0x7ff 0`; `hda-marker.sh check`; `hda-eqdump.sh after-fgreset`; if anything survived, send 0x7ff twice in a row and check again; finally `sysctl dev.hdaa.0.reconfig=1` and play sound (reboot if silent) | F2: shows whether an AFG reset clears converter formats, EQ coefficients, 0x1b reg0d/18 and 0x1c regs, i.e. whether a reset at attach would clear any stuck state. Also validates the replay | 10 min |
| T13 | Power well always on: `compat.linuxkpi.i915_disable_power_well="0"` in `/boot/loader.conf` for ≥5 boots **without** HDMI | H3b: cad-2 timeouts disappear; if no-HDMI boots start failing like HDMI boots, the trigger is the display-audio side, not the cable | 5 boots |

Expected decision paths:

* T1 positive → beep path. A fix would initialize the beep generator to 0 and
  set a sane beep amp default; T3 still decides about the shutdown quiesce.
* T3 positive → implement `device_shutdown` in hdacc/hdaa (F1).
* T2 step 3/4/5 positive → add a reset / D3→D0 cycle with PS-Act verification at attach (F2).
* T6(a)/(b) positive → electrical coupling; software can only keep the amp off
  when idle (F1 + an optional idle EAPD-off).

## 5. Proposed fixes (NOT applied – after tests confirm)

* **F1** – `hdacc`: `DEVMETHOD(device_shutdown, bus_generic_shutdown)`.
  `hdaa`: new `hdaa_shutdown()` that stops channels, mutes the beep amp, turns
  EAPD off on all EAPD-capable pins, sets output pin controls to 0, waits a
  depop delay, and sets the AFG and widgets to D3. This mirrors Linux.
  Low risk.
* **F2** – In `hdaa_powerup()`, poll `GET_POWER_STATE` until `PS-Act == D0`
  (with a timeout, as in Linux `snd_hda_sync_power_state`). Optionally, for
  CX8070/SN6140 (or under a quirk), do D3 → D0 or a function-group reset
  before configuring.
* **F3** – Initialize the beep generator (`0x70a` = 0) at attach and resume,
  and pick a non-max default for the beep amp.
* **F4** – `hdac`: after N consecutive timeouts on one codec address, mark it
  dead and fail fast (no 100 ms lock-held waits). Re-probe on STATESTS. Also
  apply the Skylake-family `CGCTL.MISCBDCGE` toggle around `hdac_reset()`.
* **F5** – Add the codec IDs: `0x14f11f86` "CX11880 (CX8070)" and `0x14f11f87`
  "SN6140". Later, add headset support using the Linux 0x1c verbs.

## 6. References

* FreeBSD PR 275332; forum thread 91142.
* Linux `sound/hda/codecs/conexant.c` (`cx_auto_shutdown`, `cx_probe`,
  `cx_fixup_headset_recog`), `sound/hda/controllers/intel.c`
  (`power_save_denylist` 17aa:5079, `hda_intel_init_chip`, `intel_init_lctl`),
  `sound/hda/common/bind.c` (`hda_codec_driver_shutdown`),
  `sound/hda/common/codec.c` (`hda_call_codec_suspend`, `hda_set_power_state`),
  `drivers/gpu/drm/i915/display/intel_audio.c` (codec wake override).
* Linux commits: c987a390f1b3 (E15 PM denylist, bugzilla 220210),
  327b34f2a97d (reboot_notify removal), 4f61c8fe3520 / c9363bbb0f68
  (speaker shut-up at shutdown, reverted because of ThinkPad firmware beeps),
  7aeb25908648 (CX8070/SN6140 headset detect), 7f4c540e0859 (rename to CX11880).
* Intel High Definition Audio Specification rev 1.0a (power state verb
  F05h fields, beep generation, function group reset, link reset).

### 1.9 T15 results (2026-12-15 20:25–20:28, same boot as the power-on defaults)

| EQ 0x1b | power-on | after FreeBSD replay | after single FG reset | Windows final writes |
|---|---|---|---|---|
| 00 | 0c | 03 | 03 | 03→a3→43 |
| 01 | 72 | 62 | 62 | 62 |
| 02–0c | 00 | 00 | 00 | coefficients |
| 0d | 00 | 0e | 0e | …46, 4e |
| 10–17 | a4 65 00 04 24 00 7b 00 | 35 32 1c 04 21 00 74 00 | same | 35 32 1c 04 21 00 74 00 |
| 18 | 00 | 07 | 07 | 07 first, 00 last |
| 19/1a | 00/00 | 01/04 | same | – |

* **A single AFG reset (0x7ff) is NOT a full reset on the CX8070.** It kept
  the converter-format markers, all EQ registers, EAPD (0x02) and D0. It did
  cut the speakers (`sysctl dev.hdaa.0.reconfig=1` restored them), so it
  resets something not covered by marker/eqdump (pin ctl, amps or stream
  tags; to be identified with full snapshots, T15b). This also explains
  T11(c): Windows' `ResetAudioFgOnStart` cannot clear the 0x20 marker.
* The readback maps 1:1 (regs 0x10–0x17 = written values), so after Windows
  those registers were rewritten later (probably at shutdown).
* The plain replay did not load the EQ: coefficients stay 0, reg 00 stays at
  its first write (0x03), and the final `0x1800` did not take. The EQ load
  probably needs the `0xffffffff` delays or a handshake. T14 in its current
  form is not faithful.
* Proposed: T15b (double FG reset with full snapshots before and after) and
  delay support in `hda-replay.sh`.

### 1.10 T15b results (20:56 replay with delays, 20:58 / 21:02 snapshots)

* **The replay with 50 ms delays still does not load the EQ.** The
  coefficients stay 0, reg 00 = 0x03 and reg 18 = 0x07. Only regs 0f/19/1a
  change (status/counters?). The Windows driver uses a protocol we do not see
  in the registry list (unlock, polling, other value names). Since the
  speakers work without the EQ (1.8), this has low priority. T14 is shelved
  until a bad-state dump points at 0x1b.
* **A double AFG reset (0x7ff twice) does reset the standard widget state:**
  * AFG and all widgets → **D3** with **PS-SettingsReset** (0x633/0x433)
  * converter formats → 0x0031 (marker gone), stream tags → 0
  * DAC/ADC amps → 0x4a (0 dB, unmuted), beep amp → **0x03** (−16 dB; this is
    the chip default, which Linux leaves alone; FreeBSD's `speaker`=1.00 sets
    0x07), ADC 0x13 connection select → 0x18, pin 0x1a ctl → 0, unsol off
* **It does NOT touch:** EQ widget 0x1b (regs 00–18 identical), the 0x1c
  coefficient registers (except reg3 0x000 → 0x002), **EAPD (stays 0x02)**,
  and the output pin controls (0x16 = 0xc0, 0x17 = 0x40).
* `sysctl dev.hdaa.0.reconfig=1` cannot recover from this: it re-commits
  pins, amps and EAPD but never calls `hdaa_powerup()`, so the codec stays in
  D3 and is silent. Recovery: AFG + widgets → D0 (0x705 0), then reconfig, or
  reboot.
* Consequences for F2: (1) a single reset is useless on the CX8070. A double
  reset is needed, followed by the D0 transition, verification of PS-Act, and
  the full configure. (2) Even a double reset leaves the vendor blocks
  (0x1b EQ, 0x1c) and EAPD alone, so it can only clear a bad state that
  lives in the standard widget registers. Whether that is enough is decided
  only by the squeal state (T2, step 5 of `hda-recover.sh` = double reset).
* The audio glitch during the `pre-fgreset` snapshot: the snapshot sends
  several hundred verbs and probes cad 2, and each cad-2 timeout holds the
  hdac lock for about 100 ms, delaying stream interrupts. The cad-2 timeout
  count rose from 190 to 316 (two PulseAudio dsp1 bursts) in those 4 minutes.
* Recovery verified at 21:1x: AFG + widgets 0x10–0x21 → D0 (0x705 0), then
  `reconfig` → sound back. So "double reset → D0 → configure" works at
  runtime on the CX8070, which is the F2 sequence. `hda-recover.sh` steps 4/5
  already include the D0 transition.

## 7. First bad state captured (2026-12-15 21:15, "silent", HDMI connected)

Files: `snapshots/20261215-211521-bad-silent.txt` and
`snapshots/20261215-211620-recover/`. Boot at 21:13 after the test session
20:18–21:11. Caution: that session left EQ widget 0x1b half-programmed
(replay leftovers; a FG reset does not clear it), so this reproduction is
not from a clean codec.

* HDMI codec (cad 2) answers, 0 timeouts. PulseAudio's default sink is
  `oss_output.dsp0`, so the problem is **not** HDMI routing (H3b ruled out
  for this case).
* **Speaker pin 0x17: hardware pin ctl = 0x00 (output disabled), while
  FreeBSD's cache (`dev.hdaa.0.nid23`) says 0x40 OUT.** EAPD 0x02, D0, DAC
  0x10 unmuted. HP pin 0x16 ctl 0x80, HP sense 0 (no headphones).
  Beep generator 0, beep amp 0x07. 0x1c reg3 = 0x013 (0x012 when the pin is
  on).
* FreeBSD writes pin ctl only in `hdaa_audio_commit` and in
  `hdaa_hpredir_handler` (`hdaa.c:379`), and **both update the cache**. So
  0x00 was not written by FreeBSD. Either the codec dropped FreeBSD's write
  (FreeBSD never verifies writes), or something else wrote it: the codec's
  own logic, or the BIOS/EC (the Windows INF has `EnBIOSPortAMuteCtrl=1`).
* `hda-recover.sh` answers:
  `0 baseline / 0a beepgen / 0b beepmute / 1 EAPD cycle: silent, no squeal`
  → **2 pin ctl rewrite: pin back to 0x40 → SQUEAL + distorted tone**
  → **3 AFG + widgets D3 → D0 + reconfig: sound OK.**
* The standard-register dumps after step 2 (squeal) and step 3 (OK) are
  **identical** (only the DAC volume moved by one step). So the fault behind
  the squeal is **hidden state that a D3→D0 power transition clears**
  (analog/class-D or DSP internal state, not a readable register).

Interpretation (new main line, H11):

1. "Silent" and "squeal" are the **same fault**: the speaker path is in an
   internal bad state. Silent = the speaker pin output is off; squeal =
   the pin is on.
2. A **power-state transition (D3→D0) clears it.** FreeBSD never makes one:
   it keeps D0 forever and `hdaa_powerup()` only sends D0 to a codec that is
   already in D0 (and never verifies). Windows enters D3 after 30 s idle
   (`IdlePowerState=3`). Linux used to runtime-suspend and still does D3 at
   shutdown. So the other OSes clear it regularly and FreeBSD never does.
3. With AC connected the bad state survives reboot and power-off (T11),
   hence "persists until Windows".

Fix candidates refined:

* **F2-lite (new):** at attach (and resume), cycle AFG + widgets
  D3 → D0, wait for PS-Act = D0 on each (as Linux `hda_set_power_state`
  does), then commit. This is exactly recover step 3. Optionally verify the
  pin-ctl/EAPD writes by reading them back.
* **F1:** EAPD off, pins off, D3 at shutdown, so the next boot starts from a
  power transition anyway.
* **F6 (optional):** idle D3 like Windows/Linux, with care given Linux bug
  220210 (this laptop wheezes on power-save transitions there).

Next tests:

* **T16:** install `hda-watch` from boot to see **when** pin 0x17 loses
  OUT (at attach, at i915 load, on HDMI hotplug, on AC plug, on the first
  PulseAudio open...). Enable `kern.msgbuf_show_timestamp=1` to correlate
  with dmesg.
* **T17:** clean reproduction: battery power-off first (clears the EQ
  leftovers), then the usual HDMI + AC routine with the watcher running.
  In the bad state run recover step 3 only (`hda-recover.sh` and answer y at
  step 3), or try the D3→D0 cycle alone without reconfig to see whether the
  power cycle is sufficient.

### 7.1 Circumstances of the 21:13 bad boot (user, 2026-12-15)

`shutdown -p` **on AC** (AC never removed) from a working session. **While
the laptop was off**, HDMI, Ethernet and a USB hub were plugged in. Then
power on: **a short squeal immediately at power-on** (before the BIOS), and
**another short squeal during the FreeBSD boot**, then silence (the 21:15
state: speaker pin 0x00).

Reading:

* With AC, the codec stays powered in S5 (T11b), and FreeBSD left it in D0,
  EAPD on and speaker pin OUT (no quiesce at shutdown). **The class-D
  speaker amp was live while cables were plugged into the switched-off
  laptop.** Plugging HDMI (monitor on a different mains ground), Ethernet or
  a USB hub causes ground/common-mode transients, and the power-on rail ramp
  follows. A live amp can be pushed into the bad internal state by these.
  This explains the HDMI correlation (H3a electrical, plus H9 AC) and "squeal
  right after power-on before the BIOS".
* Short squeal, then silence: something cut the speaker output after a
  moment, consistent with the speaker pin found at 0x00 behind the driver's
  back. One explanation is a protection reaction (codec or firmware). The
  hidden fault remained (step 2: re-enabling the pin → squeal), and only a
  D3→D0 transition cleared it (step 3).
* FreeBSD's part is therefore twofold: it **leaves the amp live in S5** (no
  F1) and it **never power-cycles the codec at boot** (no F2-lite), so it
  neither prevents nor clears the fault. Windows and Linux do both.

**T18 (decisive A/B, now the main test):** same routine each time:
shutdown on AC → plug HDMI + Ethernet + hub while off → power on.

* B (current behaviour, no quiesce): 2–3 runs to confirm the squeal rate.
* A (with `rc.shutdown.local` → `hda-quiesce.sh`, shut down with
  `shutdown -p now` and check `/var/log/hda-quiesce.log`): 3–5 runs.
  Expectation if F1 is right: **no squeal at power-on** in A. A also gives a
  D3→D0 transition at the next attach, so it covers F2-lite too.
* Optional split: plug only HDMI, only the hub, or only Ethernet, to find
  the trigger.
* Keep `hda-watch` running from boot (T16) to see when pin 0x17 drops.

### 7.2 T18 run B results (2026-12-15 22:15–22:32): reproducible, codec self-protection seen

Clean start (22:15, battery, no cables): `hda-watch` shows spk17ctl=40,
0x1c reg3=0x000, EQ 0x19/0x1a 0, sound OK.

B1 (22:20) and B2 (22:28): `shutdown -p` on AC → HDMI + Ethernet + hub
plugged while off → power on. **Both: short squeal at power-on and a short
squeal during the FreeBSD boot, then silent.** Together with 21:13 this is
**3/3**. HDMI codec answering, 0 timeouts, PulseAudio default `dsp0`.

`/var/log/hda-watch.log` (polled every 1 s, read-only):

```
22:20:39 (rc start)  spk17ctl=0  c1c3=13   <- already off right after hdaa attach, before kld/i915
22:25:06 step 2      spk17ctl=40 c1c3=12   <- recover rewrites the pin
22:25:09             spk17ctl=0  c1c3=13   <- dropped AGAIN 3 s later, nobody wrote it
22:25:23 step 3      afg=233 (D3)
22:25:24             afg=0   (D0)
22:25:25 reconfig    spk17ctl=40 c1c3=12   <- stays; sound OK
```

B2 is identical (re-dropped 2 s after step 2).

Conclusions:

* **The codec (or firmware) shuts the speaker port down by itself** a few
  seconds after it is enabled while the fault is latched, and flags it in
  **0x1c coefficient reg 3 bit 0** (0x013 = port shut down, 0x012 = normal).
  No FreeBSD code runs at that moment, and the driver cache stays 0x40. This
  behaves like a class-D amplifier protection (DC/oscillation/over-current).
* The "short squeal during the FreeBSD boot" is the moment hdaa attach
  enables pin 0x17 + EAPD: the latched amp squeals for about 2 s until the
  protection cuts the port. The squeal at power-on is the same thing with
  the amp left enabled by FreeBSD in S5.
* **Only a D3→D0 power transition clears the latch** (2/2 again). An EAPD
  cycle and pin rewrites do not.
* Diagnostics for a driver fix: reg3 bit 0 (`0x1c`, verb `0xc30`) is a
  readable fault flag. A driver could check it after attach and do the
  D3→D0 cycle only when needed, or always cycle.

Next: T18 run A (quiesce at shutdown).

### 7.3 T18 run A results (22:40–22:50): quiesce at shutdown prevents the fault

`/etc/rc.shutdown.local` → `hda-quiesce.sh`, same routine as run B (AC kept,
HDMI + Ethernet + hub plugged while off). `hda-quiesce.log`: both shutdowns
ended at AFG 0x00000233 (D3 set/actual + ClkStop-OK; 0x233 is correct, the
"expect 0x33" text in the script is too strict). The watcher even logged the
quiesce (`afg=233 spk17ctl=0 spk17eapd=0 hp16ctl=0`).

A1 (22:42) and A2 (22:47): **sound OK, no fault**. The watcher at boot shows
spk17ctl=40 and 0x1c reg3 = 0x012 (fault flag clear), and it stays clean.
Snapshots `20261215-224520-good-B1.txt` and `-224954-good-B1bis.txt`
(labelled B by mistake; they are run A): pin 0x17 = 0x40 in hardware.

**Score: without quiesce 3/3 bad, with quiesce 2/2 good.** The sample is
small but the contrast is sharp. Run A combines prevention (amp off and
codec in D3 while off) with a D3→D0 transition at the next attach (cure).
Whether the squeal at power-on (before the BIOS) is gone separates the two
(user report: "the fix seems to work").

Root cause chain (confirmed):

1. FreeBSD has no `device_shutdown` below hdac: `hdac_shutdown()` calls
   `bus_generic_shutdown()`, but `hdacc` has no `device_shutdown` method, so
   nothing reaches `hdaa`. The codec is left in D0, EAPD on, speaker pin OUT.
2. With AC connected the codec stays powered in S5 (T11b). Plugging cables
   or the power-on ramp latches a fault in the live speaker amp (squeal),
   and the codec's protection then disables the speaker port (pin 0x17 → 0,
   0x1c reg3 bit 0).
3. FreeBSD never makes a D3→D0 transition at attach (`hdaa_powerup()` only
   sends D0, waits 100 µs, and never verifies), and it never idles in D3, so
   the latch survives until Windows (idle D3) or power removal clears it.

Proposed kernel patch (to be written as a diff, not applied):

* **F1:** `hdacc.c`: `DEVMETHOD(device_shutdown, bus_generic_shutdown)`.
  `hdaa.c`: new `hdaa_shutdown()` that stops channels, sets EAPD off on all
  EAPD-capable pins, clears output pin controls, mutes output amps, then puts
  widgets and the AFG in D3 (as `hda-quiesce.sh` does, as Linux
  `cx_auto_shutdown` + `snd_hda_codec_shutdown` do).
* **F2-lite:** `hdaa_powerup()`: if the AFG is already in D0 at attach or
  resume, first go to D3, then D0, and poll PS-Act until it equals the
  requested state (Linux `hda_set_power_state`). Optionally read Conexant
  0x1c reg3 bit 0 after commit and log or repeat the cycle if it is set.
  Generic, or limited to 14f1:1f86/1f87 by quirk.

**User confirmation (2026-12-15):** with `/etc/rc.shutdown.local` active, the
**squeal at power-on (before the BIOS) is gone**; it was present in every run
before. So the quiesce *prevents* the latch: an amp that is off in S5 is not
knocked into the fault by cable plugging or the power-on ramp. F1 is the
primary fix and F2-lite the safety net (it covers other paths: crashes,
`reboot`/`halt` without rc.shutdown, power loss during a session, firmware
beeps, etc.).

## 8. Patch (2026-12-15)

`patches/pr275332-cx8070-quiesce-pwrcycle.diff`, limited to CX8070/SN6140:
`hdacc` passes `device_shutdown` down (`bus_generic_shutdown`), there is a
new `hdaa_shutdown()` (stop streams, mute DACs, EAPD off, output pins off,
nodes + AFG to D3), and `hdaa_powerup()` power cycles D3 → D0 with PS-Act
verification at attach, resume and reconfig
(`hint.hdaa.N.pwrcycle_ms`, default 300). Compile-tested (-Werror,
snd_hda module) and apply-tested (`patch -p1`, `git apply --check`) against
releng/15.1 `bb03631fe3b7`. Booted and tested on 2026-12-16 (section 9).
Revised the same day with a reconfig fix (section 9.3).

* Build/test guide: `patches/BUILD-AND-TEST.md` (separate KODIR
  `/boot/kernel.pr275332` + one-shot `nextboot`; tests P1 clean shutdown on
  AC, P2 forced power-off, P3 suspend/resume).
* Text for the ticket: `patches/PR275332-report.txt`.

## 9. Patched kernel tests (2026-12-16)

Kernel `15.1-RELEASE-p7 ... bb03631fe3b7-dirty` (GENERIC + patch), installed
in `/boot/kernel.pr275332`. Build problems on the way (doas `keepenv`
leaking `CFLAGS`/`CPATH`, stale 2022 objects in `/usr/obj`) are described in
`patches/BUILD-AND-TEST.md`. `hw.snd.verbose=4`. Rows in `boot-log.csv`.

### 9.1 Results

| Test | Conditions | Result |
|---|---|---|
| P0 18:48 | first boot (nextboot); the stock kernel had shut down with `rc.shutdown.local` | `Codec power state at power-up: 0x00000233, no D3 phase`. `reconfig`: `pcm0: detached`, `Power cycling the codec: AFG was D0, D3 for 300 ms`, reattach, sound OK. (`0 -> 0` from the sysctl is normal: the handler always reads 0.) |
| P1 ×3 18:59 / 19:01 / 19:06 | `rc.shutdown.local` **disabled**; shutdown -p on AC; HDMI + hub plugged in while off | 3/3: no squeal, `0x00000233, no D3 phase` at power-up (so the kernel's `hdaa_shutdown()` left the codec in D3 and it kept that through S5), watcher `spk17ctl=40 c1c3=12`. Before the patch this routine was 3/3 bad (section 7.2). |
| P2 19:54 | **forced** power-off (`hw.acpi.power_button_state=NONE` + long press, no shutdown code), HDMI + Ethernet + hub plugged in while off | squeal at power-on (expected: nothing quiesced the codec), **no squeal during boot**, `Power cycling the codec: AFG was D0, D3 for 300 ms`, watcher at +11 s `spk17ctl=40 c1c3=12`, speakers OK. Before the patch this case ended silent with `spk17ctl=0 c1c3=13`. |
| P3 20:01 | `acpiconf -s 3`, resume | `0x00000233, no D3 phase`: the stock `hdaa_suspend()` already puts the AFG in D3 and the codec kept it through S3. Music and headphone switching OK. |

No `did not reach power state` messages and no HDA command timeouts in any
of these boots.

The power-on squeal in P2 cannot be prevented by the OS: it happens before
any code runs, because the previous session left the amplifier live. The
second (boot-time) squeal is gone because the D3 phase clears the fault
before `hdaa_audio_commit()` enables the speaker pin.

### 9.2 Headphone jack detection (separate, rare)

Tool: `tools/scripts/hda-jack.sh probe|watch|try` (log `jack-log.txt`).

* **Once** (P1 run 3, first plug-in of the boot at 19:07:22, unplug about
  19:08 with music playing), the codec kept reporting presence on the HP
  pin 0x16 **and** the headset-mic pin 0x19 (`GET_PIN_SENSE` = 0x80000000)
  with nothing plugged in. Coefficient register 0x1c/b read 0x800
  ("CTIA headset" in Linux's decoding). FreeBSD therefore kept the sound on
  the headphones. The state survived a `reconfig` (with its D3 → D0 power
  cycle) and a re-measure (`SET_PIN_SENSE` 0x709). It cleared only after a
  further plug + unplug + plug that the codec did not see; the next unplug
  was detected again.
* Not reproduced afterwards in more than 20 plug/unplug cycles, with and
  without music, quick and slow, including the first jack action after the
  P2 boot and after the P3 resume.
* Normal sequence seen with `watch` (0x1c register a / b):
  plug: a = 0x03 → (0x43 / 0x63) → 0x83 (bit 0x080 = "headset type detect
  done"), presence IN, b = 0x800 (CTIA) or 0 (plain headphones, seen after
  a slow insertion); unplug: a = 0x80 → 0x00, presence out, b = 0.
  Starting playback briefly sets a = 0x10. 0x16 and 0x19 always change
  together (one combo jack with one detection switch).
* Linux (`sound/hda/codecs/conexant.c`, 14f1:1f86 "CX11880" and 14f1:1f87
  "SN6140") manages the combo jack and FreeBSD does not:
  `cx_fixup_headset_recog()` at every init writes 0x1c reg b = 0xe10
  ("set OFF voltage for DFET from -1.2V to -0.8V, set headset micbias
  register value adjustment trim from 2.2K ohms to 2.0K ohms") and sets the
  0x19 pin ctl to 0x24 / 0x20 depending on presence ("fix reboot headset
  type recognize fail issue"). A jack callback on 0x19
  (`cx_update_headset_mic_vref()`) sets 0x20 on unplug, and on plug waits
  for reg a bit 0x080, reads the type from reg b and sets 0x24. FreeBSD
  leaves 0x19 disabled (pin ctl 0, no unsolicited events) and never writes
  reg b.
* Assessment: a codec-internal detection latch, not caused by the patch as
  far as can be seen (the patch does not touch these registers, and the
  stuck state was not cleared by a power cycle either). The patch does not
  address it. If it comes back, `hda-jack.sh try` applies the Linux actions
  one at a time to find which one releases it. A port of the Linux headset
  handling is a possible follow-up.

### 9.3 Reconfig fix added to the patch

Found while analysing the jack problem: `hdaa_unconfigure()` resets most
widget state but not `w->wclass.pin.connected`. `hdaa_audio_commit()` then
re-enables all output pins, and `hdaa_presence_handler()` returns early when
the presence equals the cached value. So after `sysctl dev.hdaa.N.reconfig=1`
with headphones plugged in, the HP redirection is not re-applied and the
speakers stay on as well. (At 19:08 this accidentally gave the right result:
the stale "present" was ignored and the speakers came back.) The patch now
sets `pin.connected = 2` (unknown, as at attach) in `hdaa_unconfigure()`, for
CX8070/SN6140 only. Compile-tested (-Werror) and apply-tested.

P4 (20:18, rebuilt kernel `#1`): headphones plugged in, then `reconfig`.
dmesg: `Reconfiguration...`, `Power cycling the codec: AFG was D0, D3 for
300 ms`, `Pin sense init...`, **`Redirect output to: headphones`**,
`Reconfiguration done`. The watcher shows `spk17ctl=0 hp16ctl=c0` from the
plug-in (20:18:26) through the reconfig until the unplug (20:19:07), then
`spk17ctl=40`: the sound goes back to the speakers. The 300 ms D3 phase is
too short to appear in the 1 s watcher log.
