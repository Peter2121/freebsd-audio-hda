#!/bin/sh
#
# hda-marker.sh - does the CX8070 keep its register state across a reboot,
# a power-off, or a boot through another OS?   (test T11, hypotheses H1/H2)
#
# FreeBSD never touches the converter format of DAC 0x11 and of the digital
# converter 0x20 (both unused; hdaa.c writes SET_CONV_FMT only for DACs of an
# open channel).  Their power-on default is 0x0031.  "set" writes the harmless
# value 0x0811 (96 kHz, 16 bit, 2 ch) into both.  After the next boot "check"
# tells whether anything reset the codec in between:
#
#   0x0811  -> PRESENT : the codec was NOT reset (neither by FreeBSD's link
#                        reset at shutdown/attach, nor by BIOS POST, nor by
#                        power-off).  Any bad state can survive the same way.
#   0x0031  -> RESET   : the codec went back to power-on defaults.
#   other   -> someone (Windows/Linux driver) reprogrammed the converter.
#
# It also prints the Conexant vendor registers 2 and b of nid 0x1c, which the
# Linux driver sets to 0x010 / 0xe10 (FreeBSD leaves 0x0b0 / 0x000), so a
# boot coming from Linux leaves a fingerprint if the state survives.
#
# Usage (as root):
#   hda-marker.sh set      # before shutdown -r now / shutdown -p now / Windows
#   hda-marker.sh check    # right after the next FreeBSD boot
#   hda-marker.sh clear    # put the defaults (0x0031) back
#
# Results are appended to <project>/marker-log.txt.
#
set -u

TOP=$(cd "$(dirname "$0")/../.." && pwd)
HDAVERB="$TOP/tools/hdaverb/cli/hdaverb"
KMOD="$TOP/tools/hdaverb/kmod/hdaverb.ko"
LOG="$TOP/marker-log.txt"
CAD=0
MARK=0x11		# param byte of verb 0x208 -> format 0x0811
MARKFMT=$((0x0811))
DEFFMT=$((0x0031))
NIDS="0x11 0x20"

[ -c /dev/hdaverb ] || kldload "$KMOD" || exit 1

rd() {	# nid verb param -> numeric value
	r=$("$HDAVERB" -c "$CAD" "$1" "$2" "$3") || { echo -1; return; }
	echo $((r))
}

hex() { printf '0x%04x' "$1"; }

header() {
	echo "=== $(date '+%Y-%m-%d %H:%M:%S') hda-marker $1"
	echo "  booted: $(sysctl -n kern.boottime | sed 's/.*} //')"
	echo "  last:   $(last -n 4 reboot shutdown 2>/dev/null | head -4 | tr -s ' ' | tr '\n' ';')"
}

state() {
	afg=$(rd 0x01 0xf05 0)
	printf '  AFG power raw 0x%08x (set D%d act D%d%s)\n' "$afg" \
	    $((afg & 0xf)) $(((afg >> 4) & 0xf)) \
	    "$( [ $(((afg >> 10) & 1)) -eq 1 ] && echo ' SETTINGS-RESET')"
	echo "  EAPD 0x16=$(hex "$(rd 0x16 0xf0c 0)") 0x17=$(hex "$(rd 0x17 0xf0c 0)")" \
	     "  beep 0x12=$(hex "$(rd 0x12 0xf0a 0)")" \
	     "  DAC0x10 fmt=$(hex "$(rd 0x10 0xa00 0)")"
	# Conexant coefficient registers on nid 0x1c (Get Processing Coefficient,
	# register index in payload bits 15:12).  Reference values:
	#   reg  power-on   Linux   Windows OverrideVerbs
	#   1    0x042      -       0x062  (merge mode PortC/D mic)
	#   2    0x0b0      0x010   -
	#   b    0x000      0xe10   (0x800 seen after Windows, 2026-12-15)
	#   f    0x0d3 (T0) -       0x0f3  (faster combo detection)
	echo "  vendor 0x1c coefficient registers:"
	for spec in 1:0x042:-:0x062 2:0x0b0:0x010:- b:0x000:0xe10:0x800 f:0x0d3:-:0x0f3; do
		oifs=$IFS; IFS=:; set -- $spec; IFS=$oifs
		reg=$1 def=$2 lin=$3 win=$4
		val=$(( $(rd 0x1c "0xc${reg}0" 0) & 0xfff ))
		w="CHANGED (unknown writer)"
		[ "$val" -eq $((def)) ] && w="default/FreeBSD"
		[ "$lin" != - ] && [ "$val" -eq $((lin)) ] && w="LINUX value"
		[ "$win" != - ] && [ "$val" -eq $((win)) ] && w="WINDOWS value"
		printf '    reg%s=0x%03x  %-24s (default %s, Linux %s, Windows %s)\n' \
		    "$reg" "$val" "$w" "$def" "$lin" "$win"
	done
	printf '  vendor 0x1b (HW EQ) get-format read: 0x%08x\n' "$(rd 0x1b 0xa00 0)"
}

case "${1:-}" in
set)
	{
	header set
	ok=1
	for n in $NIDS; do
		"$HDAVERB" -c "$CAD" "$n" 0x208 "$MARK" >/dev/null
		v=$(rd "$n" 0xa00 0)
		echo "  nid $n format now $(hex "$v")"
		[ "$v" -eq "$MARKFMT" ] || ok=0
	done
	state
	if [ $ok -eq 1 ]; then
		echo "  MARKER SET. Now reboot/power off, then run: hda-marker.sh check"
	else
		echo "  WARNING: the codec did not keep the value; marker test unusable"
	fi
	} 2>&1 | tee -a "$LOG"
	;;
check)
	{
	header check
	np=0; nr=0; no=0
	for n in $NIDS; do
		v=$(rd "$n" 0xa00 0)
		if [ "$v" -eq "$MARKFMT" ]; then w=PRESENT; np=$((np + 1))
		elif [ "$v" -eq "$DEFFMT" ]; then w=RESET; nr=$((nr + 1))
		else w=OTHER; no=$((no + 1)); fi
		echo "  nid $n format $(hex "$v") -> $w"
	done
	state
	# A reset or power loss clears ALL markers; one surviving marker
	# proves there was no reset.  A converter showing 0x0031 next to a
	# surviving marker was rewritten by a driver (0x0031 = 48 kHz/24 bit
	# is also a normal stream format), not reset.
	if [ $np -gt 0 ] && [ $((nr + no)) -eq 0 ]; then
		echo "  RESULT: SURVIVED - all markers kept, codec not reset"
	elif [ $np -gt 0 ]; then
		echo "  RESULT: MIXED - $np marker(s) kept => no power loss/reset (FG reset: see T11e);" \
		     "$((nr + no)) converter(s) reprogrammed by a driver"
	elif [ $nr -gt 0 ] && [ $no -eq 0 ]; then
		echo "  RESULT: RESET - all converters back at power-on default 0x0031"
	else
		echo "  RESULT: REPROGRAMMED - no marker left, values are not the" \
		     "default (another driver wrote them; reset unknown)"
	fi
	echo "  (add this result to boot-log.csv)"
	} 2>&1 | tee -a "$LOG"
	;;
clear)
	{
	header clear
	for n in $NIDS; do
		"$HDAVERB" -c "$CAD" "$n" 0x200 0x31 >/dev/null
		echo "  nid $n format now $(hex "$(rd "$n" 0xa00 0)")"
	done
	} 2>&1 | tee -a "$LOG"
	;;
*)
	echo "usage: $0 set|check|clear" >&2
	exit 2
	;;
esac
