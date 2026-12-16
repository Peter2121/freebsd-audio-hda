#!/bin/sh
#
# hda-jack.sh - CX8070 headphone/headset jack detection probe (cad 0 only).
#
# Problem seen 2026-12-16 (patched kernel): after a headphone unplug the HP
# pin 0x16 and the headset-mic pin 0x19 kept reporting "presence"
# (GET_PIN_SENSE bit 31) through several plug/unplug cycles, so FreeBSD never
# redirected the sound back to the speakers.  In that state the Conexant
# register 0x1c/b read 0x800, which Linux decodes as "CTIA headset present".
#
# Linux (sound/hda/codecs/conexant.c, 14f1:1f86 "CX11880" and 14f1:1f87
# "SN6140") manages the combo jack; FreeBSD does not:
#   init   : 0x1c reg b = 0xe10 (DFET OFF voltage -0.8 V, micbias trim 2.0K),
#            0x19 pin ctl = 0x24 if present, else 0x20
#   unplug : 0x19 pin ctl = 0x20
#   plug   : wait for 0x1c reg a bit 0x080 ("headset type detect done"),
#            type from reg b (0x800 CTIA, 0x400 OMTP, none = headphones),
#            0x19 pin ctl = 0x24
#
# Usage (as root):
#   hda-jack.sh probe [label]  one-shot dump of the jack-related state, then a
#                              re-measure (SET_PIN_SENSE 0x709) and a re-read
#   hda-jack.sh watch [s]      print presence of 0x16/0x19 and 0x1c regs a/b
#                              every s seconds (default 0.5), one line per
#                              change; Ctrl-C to stop
#   hda-jack.sh try            ONLY in the stuck state (nothing plugged but
#                              presence=IN): apply the Linux actions one at a
#                              time and stop at the first one that releases
#                              the latch
#
# probe and watch only read (probe also sends SET_PIN_SENSE, which just asks
# the codec to measure again).  try WRITES 0x1c reg b and 0x19 pin ctl; see
# the end of its output for how to put the FreeBSD values back.
# Output is also appended to jack-log.txt in the project directory.
#
set -u
TOP=$(cd "$(dirname "$0")/../.." && pwd)
HDAVERB="$TOP/tools/hdaverb/cli/hdaverb"
KMOD="$TOP/tools/hdaverb/kmod/hdaverb.ko"
LOG="$TOP/jack-log.txt"

if [ "$(id -u)" -ne 0 ]; then
	echo "run as root: doas sh $0 $*" >&2
	exit 1
fi
[ -c /dev/hdaverb ] || kldload "$KMOD" || exit 1

g() { "$HDAVERB" -c 0 "$1" "$2" "$3" 2>/dev/null; }

# presence bit (31) of a GET_PIN_SENSE response -> "IN" / "out"
pres() {
	case "$1" in
	0x[89abcdefABCDEF]???????) echo IN ;;
	0x*)                       echo out ;;
	*)                         echo "?($1)" ;;
	esac
}

# Linux decoding of 0x1c reg b (bits 0xc00) and reg a (bit 0x080)
regb_type() {
	v=$(( ${1:-0} ))
	if [ $((v & 0x800)) -ne 0 ]; then echo CTIA
	elif [ $((v & 0x400)) -ne 0 ]; then echo OMTP
	else echo none
	fi
}
rega_done() {
	v=$(( ${1:-0} ))
	if [ $((v & 0x080)) -ne 0 ]; then echo done; else echo "-"; fi
}

out() { echo "$*" | tee -a "$LOG"; }

# one-line jack state
state() {
	s16=$(g 0x16 0xf09 0); s19=$(g 0x19 0xf09 0)
	ra=$(g 0x1c 0xca0 0);  rb=$(g 0x1c 0xcb0 0)
	echo "HP16=$(pres "$s16") MIC19=$(pres "$s19")" \
	     "regA=$ra($(rega_done "$ra")) regB=$rb($(regb_type "$rb"))" \
	     "pin19=$(g 0x19 0xf07 0)"
}

released() {
	[ "$(pres "$(g 0x16 0xf09 0)")" = out ] &&
	[ "$(pres "$(g 0x19 0xf09 0)")" = out ]
}

probe() {
	out "=== $(date '+%Y-%m-%d %H:%M:%S') hda-jack probe ${1:-}"
	out "AFG power (0x01 F05)            : $(g 0x01 0xf05 0)"
	for n in 0x16 0x19; do
		case $n in 0x16) what="HP jack     " ;; 0x19) what="headset mic " ;; esac
		s=$(g $n 0xf09 0)
		out "$n $what sense   (F09) : $s  presence=$(pres "$s")"
		out "$n $what power   (F05) : $(g $n 0xf05 0)"
		out "$n $what pin ctl (F07) : $(g $n 0xf07 0)"
		out "$n $what unsol   (F08) : $(g $n 0xf08 0)"
		out "$n $what config  (F1C) : $(g $n 0xf1c 0)"
	done
	for r in 2 3 4 a b; do
		v=$(g 0x1c 0xc${r}0 0)
		case $r in
		a) note="  (bit 0x080 = headset type detect done: $(rega_done "$v"))" ;;
		b) note="  (Linux type decode: $(regb_type "$v"))" ;;
		*) note="" ;;
		esac
		out "0x1c coef reg $r (C${r}0)          : $v$note"
	done
	out "--- re-measure: SET_PIN_SENSE (0x709) to 0x16 and 0x19, wait 1 s"
	g 0x16 0x709 0 >/dev/null
	g 0x19 0x709 0 >/dev/null
	sleep 1
	for n in 0x16 0x19; do
		s=$(g $n 0xf09 0)
		out "$n sense after re-measure     : $s  presence=$(pres "$s")"
	done
}

watch() {
	int=${1:-0.5}
	out "=== $(date '+%Y-%m-%d %H:%M:%S') hda-jack watch (every $int s, Ctrl-C to stop)"
	prev=""
	while :; do
		cur=$(state)
		if [ "$cur" != "$prev" ]; then
			out "$(date '+%H:%M:%S') CHANGE  $cur"
			prev=$cur
		fi
		sleep "$int"
	done
}

# step LABEL NID VERB PARAM : write, wait 1 s, show state, stop if released
step() {
	out "--- step $1: $2 $3 $4"
	g "$2" "$3" "$4" >/dev/null
	sleep 1
	out "    $(state)"
	if released; then
		out ">>> RELEASED after step $1"
		finish
		exit 0
	fi
}

finish() {
	out "Original values: 0x1c reg b = $orig_b, 0x19 pin ctl = $orig_p19"
	out "FreeBSD never writes these.  To put the pin back as FreeBSD leaves it:"
	out "  doas $HDAVERB -c 0 0x19 0x707 $orig_p19"
	out "(reg b: the Linux value 0xe10 is harmless; a power-off without AC"
	out " restores the codec defaults.)"
}

try() {
	out "=== $(date '+%Y-%m-%d %H:%M:%S') hda-jack try"
	orig_b=$(g 0x1c 0xcb0 0)
	orig_p19=$(g 0x19 0xf07 0)
	out "    start: $(state)"
	if released; then
		out "Not stuck (both pins report 'out'): nothing to do."
		exit 0
	fi
	out "Make sure NOTHING is plugged into the jack."
	step a-regb-e10   0x1c 0x3b0 0xe10
	step b-pin19-20   0x19 0x707 0x20
	step c1-pin19-24  0x19 0x707 0x24
	step c2-pin19-20  0x19 0x707 0x20
	out "--- re-measure: SET_PIN_SENSE (0x709) to 0x16 and 0x19"
	g 0x16 0x709 0 >/dev/null
	g 0x19 0x709 0 >/dev/null
	sleep 1
	out "    $(state)"
	if released; then
		out ">>> RELEASED after the final re-measure"
	else
		out ">>> STILL STUCK after all steps"
	fi
	finish
}

cmd=${1:-probe}
[ $# -gt 0 ] && shift
case "$cmd" in
probe) probe "${1:-}" ;;
watch) watch "${1:-}" ;;
try)   try ;;
*)     echo "usage: $0 probe [label] | watch [interval_s] | try" >&2; exit 1 ;;
esac
