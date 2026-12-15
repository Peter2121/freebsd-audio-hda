#!/bin/sh
#
# hda-snapshot.sh - capture the complete HDA state (driver view + live codec
# registers + controller registers) into one text file, for good/bad diffs.
#
# Usage (as root):  hda-snapshot.sh LABEL
#   LABEL examples: good-after-windows, bad-squeal-hdmi, raw-hdaa-disabled
#
# Requires hdaverb.ko + hdaverb (tools/hdaverb).  Loads the module if needed.
#
set -u

TOP=$(cd "$(dirname "$0")/../.." && pwd)
HDAVERB="$TOP/tools/hdaverb/cli/hdaverb"
KMOD="$TOP/tools/hdaverb/kmod/hdaverb.ko"
OUTDIR="$TOP/snapshots"
LABEL=${1:-unlabeled}
TS=$(date +%Y%m%d-%H%M%S)
OUT="$OUTDIR/$TS-$LABEL.txt"

if [ "$(id -u)" -ne 0 ]; then
	echo "must be run as root" >&2
	exit 1
fi
mkdir -p "$OUTDIR"
if [ ! -c /dev/hdaverb ]; then
	kldload "$KMOD" || { echo "cannot load $KMOD" >&2; exit 1; }
fi

sec() { printf '\n===== %s =====\n' "$*"; }

{
	sec "meta"
	echo "label: $LABEL"
	date
	uname -a
	uptime
	kenv smbios.system.version smbios.bios.version 2>/dev/null
	echo "Answer for the record (edit file afterwards if needed):"
	echo "  previous OS before this boot: ?   HDMI connected at boot: ?"
	echo "  squeal: ?   speaker sound: ?   headphone sound: ?"

	sec "boot history (last 5)"
	last -n 5 reboot shutdown 2>/dev/null

	sec "dmesg (hda/pcm/drm related)"
	dmesg -a | grep -E 'hdac|hdaa|hdacc|pcm[0-9]|drm|i915|Unexpected|timeout' | head -400
	echo "timeouts total: $(dmesg -a | grep -c 'timeout on address')"
	dmesg -a | grep 'timeout on address' | sed -E 's/.*address ([0-9]+).*/cad \1/' | sort | uniq -c

	sec "/dev/sndstat"
	cat /dev/sndstat 2>&1

	sec "mixer -a"
	mixer -a 2>&1

	sec "sysctl hw.snd"
	sysctl hw.snd 2>&1

	sec "sysctl dev.hdac dev.hdacc dev.hdaa dev.pcm"
	sysctl dev.hdac dev.hdacc dev.hdaa dev.pcm 2>&1

	sec "PCI config of HDA controller (pci0:0:31:3) 0x00-0xff"
	pciconf -r pci0:0:31:3 0x00:0xfc 2>&1
	echo "CGCTL(0x48)=$(pciconf -r pci0:0:31:3 0x48 2>&1)  TCSEL(0x44)=$(pciconf -r -b pci0:0:31:3 0x44 2>&1)"
	echo "PM CSR (power state, cap at 0x50 typ.):"
	pciconf -lc pci0:0:31:3 2>&1

	sec "HDA controller registers (hdaverb -C)"
	"$HDAVERB" -C 2>&1

	sec "codec list"
	"$HDAVERB" -l 2>&1

	sec "codec 0 (Conexant CX8070) live dump incl. vendor regs"
	"$HDAVERB" -c 0 -d -V 2>&1

	sec "codec 0 hardware-EQ registers on nid 0x1b (hda-eqdump.sh, read-only)"
	sh "$TOP/tools/scripts/hda-eqdump.sh" "snapshot $TS-$LABEL" 2>&1

	sec "codec 2 (Intel HDMI) live dump"
	# cheap probe first: a powered-off display codec costs ~100 ms/verb
	if [ "$("$HDAVERB" -c 2 0 0xf00 0 2>/dev/null)" = "0xffffffff" ]; then
		echo "codec 2 does not respond (display audio power well off?)"
	else
		"$HDAVERB" -c 2 -d 2>&1
	fi

	sec "sound clients (who has /dev/dsp* open) and PulseAudio view"
	fstat /dev/dsp* 2>&1 | head -40
	SNAPUSER=${SNAP_USER:-$(logname 2>/dev/null)}
	if [ -n "$SNAPUSER" ] && [ "$SNAPUSER" != root ]; then
		uid=$(id -u "$SNAPUSER")
		for rd in "/var/run/xdg/$SNAPUSER" "/var/run/user/$uid" "/tmp/runtime-$SNAPUSER"; do
			[ -d "$rd" ] || continue
			su -m "$SNAPUSER" -c "XDG_RUNTIME_DIR=$rd pactl info; XDG_RUNTIME_DIR=$rd pactl list short sinks" 2>&1 && break
		done
	fi

	sec "acpi_ibm"
	sysctl dev.acpi_ibm 2>&1 | head -40

	sec "loader / hints"
	kenv | grep -E '^hint\.(hdac|hdaa|pcm)' 2>&1
} > "$OUT" 2>&1

echo "snapshot written: $OUT"
