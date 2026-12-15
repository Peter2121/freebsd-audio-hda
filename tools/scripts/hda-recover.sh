#!/bin/sh
#
# hda-recover.sh - interactive escalation test for hypothesis H2:
# "once the CX8070 is in the bad state, FreeBSD's init never clears it because
#  FreeBSD never power-cycles (D3->D0) or resets the codec; Windows does".
#
# Run as root WHILE THE PROBLEM IS PRESENT (squeal and/or silent speakers),
# headphones UNPLUGGED, no program using /dev/dsp* (reconfig needs that).
# After each step a 2 s 440 Hz tone is played on pcm0 and you are asked what
# you heard.  Answers + codec dumps go to snapshots/<ts>-recover/.
#
set -u

TOP=$(cd "$(dirname "$0")/../.." && pwd)
HDAVERB="$TOP/tools/hdaverb/cli/hdaverb"
KMOD="$TOP/tools/hdaverb/kmod/hdaverb.ko"
DIR="$TOP/snapshots/$(date +%Y%m%d-%H%M%S)-recover"
CAD=0
DSP=/dev/dsp0

[ "$(id -u)" -eq 0 ] || { echo "run as root" >&2; exit 1; }
[ -c /dev/hdaverb ] || kldload "$KMOD" || exit 1
mkdir -p "$DIR"
LOG="$DIR/answers.txt"
TONE="$DIR/tone-s16le-48k-stereo.raw"
# 2 s, 440 Hz, S16LE stereo 48 kHz = FreeBSD 15 default /dev/dsp format
python3 -I -c "import math,struct,sys; sys.stdout.buffer.write(b''.join(struct.pack('<hh',int(12000*math.sin(2*math.pi*440*i/48000)),int(12000*math.sin(2*math.pi*440*i/48000))) for i in range(96000)))" > "$TONE"

v() { "$HDAVERB" -c "$CAD" "$@" >/dev/null; }

all_widgets_power() {	# $1 = 0 (D0) or 3 (D3)
	v 0x01 0x705 "$1"
	sleep 0.2
	n=$((0x10))
	while [ $n -le $((0x21)) ]; do
		v $n 0x705 "$1"
		n=$((n + 1))
	done
	sleep 0.2
}

reconfig() {
	if ! sysctl dev.hdaa.0.reconfig=1 >/dev/null 2>&1; then
		echo "  !! reconfig failed (pcm0 busy?) - close audio programs and retry"
	fi
	sleep 1
}

ask() {	# $1 = step name
	"$HDAVERB" -c "$CAD" -d -V > "$DIR/$1.codec.txt" 2>&1
	echo "  playing test tone on $DSP ..."
	dd if="$TONE" of="$DSP" bs=19200 2>/dev/null
	printf "  [%s] squeal now? (y/n/changed): " "$1"; read sq
	printf "  [%s] tone heard on speakers? (y/n/distorted): " "$1"; read tn
	echo "$1: squeal=$sq tone=$tn" >> "$LOG"
	case "$tn" in y|Y) echo ">>> speakers OK after step '$1'"; return 0;; esac
	return 1
}

step() {	# $1 = name, $2 = description
	echo
	echo "=== STEP $1: $2"
	printf "  press Enter to apply (s = skip, q = quit) "; read a
	case "$a" in q) exit 0;; s) echo "$1: skipped" >> "$LOG"; return 1;; esac
	return 0
}

echo "results -> $DIR"
cat /dev/sndstat > "$DIR/sndstat.txt"
"$HDAVERB" -C > "$DIR/controller.txt" 2>&1

echo "=== STEP 0: baseline (nothing changed)"
echo "  beep generator (nid 0x12, verb 0xf0a): $("$HDAVERB" -c "$CAD" 0x12 0xf0a 0)" | tee -a "$LOG"
echo "  beep amp       (nid 0x12, out L):     $("$HDAVERB" -c "$CAD" 0x12 0xb00 0xa000)" | tee -a "$LOG"
mixer -f /dev/mixer0 speaker | tee -a "$LOG"
ask 0-baseline && exit 0

# --- beep path (H8): cheap, non-destructive, try first ---
if step 0a-beepgen "stop the codec beep generator (nid 0x12 verb 0x70a = 0)"; then
	v 0x12 0x70a 0
	ask 0a-beepgen && exit 0
fi
if step 0b-beepmute "mute OSS 'speaker' (= beep widget 0x12 amp): mixer speaker.mute=1"; then
	mixer -f /dev/mixer0 speaker.mute=1
	ask 0b-beepmute
	echo "  (beep path stays muted for the following steps)"
fi

if step 1-eapd "EAPD off 300 ms then on (pins 0x16, 0x17)"; then
	v 0x16 0x70c 0; v 0x17 0x70c 0; sleep 0.3
	v 0x17 0x70c 2; v 0x16 0x70c 2; sleep 0.3
	ask 1-eapd && exit 0
fi

if step 2-pinctl "speaker pin 0x17 control off/on + DAC re-unmute via reconfig"; then
	v 0x17 0x707 0; sleep 0.3; reconfig
	ask 2-pinctl && exit 0
fi

if step 3-d3d0 "AFG + all widgets D3 (1 s) -> D0, then FreeBSD reconfig (re-commit)"; then
	all_widgets_power 3; sleep 1; all_widgets_power 0; reconfig
	ask 3-d3d0 && exit 0
fi

if step 4-fgreset "single Function Group reset (verb 0x7ff) -> D0 -> reconfig"; then
	v 0x01 0x7ff 0; sleep 0.5; all_widgets_power 0; reconfig
	ask 4-fgreset && exit 0
fi

if step 5-dblreset "DOUBLE Function Group reset (resets pin defaults too) -> D0 -> reconfig"; then
	v 0x01 0x7ff 0; v 0x01 0x7ff 0; sleep 0.5; all_widgets_power 0; reconfig
	ask 5-dblreset && exit 0
fi

if step 6-s3 "ACPI S3 suspend/resume (acpiconf -s 3); press power button to resume"; then
	acpiconf -s 3
	sleep 5
	ask 6-s3 && exit 0
fi

echo
echo "Nothing helped.  Please keep $DIR for analysis."
