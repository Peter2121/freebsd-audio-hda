#!/bin/sh
#
# hda-replay.sh - replay a verb list (Linux capture from
# tools/linux/linux-hda-capture.sh, or Windows HWEQVerbs from
# tools/windows/windows-hweq-verbs.txt) on FreeBSD.
# TEST: "the other OS sends something at init that FreeBSD does not".
#
# Input format: one 32-bit HDA command per line, hex (0x...); '#' comments.
# The codec address bits (31:28) select the cad; only cad matching -c
# (default 0) are replayed.  GET verbs are replayed too (harmless).
# 0xffffffff is a DELAY marker (Conexant verb tables): sleep -d seconds.
#
# Usage (as root): hda-replay.sh [-c cad] [-d delay_s] [-n] verbs.txt
#   -d  delay for each 0xffffffff line (default 0.05)
#   -n  dry run
# Output is also appended to <project>/replay-log.txt; a summary line counts
# commands, delays and responses other than 0x00000000.
#
set -u
TOP=$(cd "$(dirname "$0")/../.." && pwd)
HDAVERB="$TOP/tools/hdaverb/cli/hdaverb"
KMOD="$TOP/tools/hdaverb/kmod/hdaverb.ko"
LOG="$TOP/replay-log.txt"
CAD=0; DRY=0; DELAY=0.05
while getopts c:d:n o; do
	case $o in c) CAD=$OPTARG;; d) DELAY=$OPTARG;; n) DRY=1;; *) exit 2;; esac
done
shift $((OPTIND - 1))
[ $# -eq 1 ] || { echo "usage: $0 [-c cad] [-d delay_s] [-n] verbs.txt" >&2; exit 2; }
[ $DRY -eq 1 ] || [ -c /dev/hdaverb ] || kldload "$KMOD" || exit 1

{
echo "=== $(date '+%Y-%m-%d %H:%M:%S') hda-replay $1 cad=$CAD delay=$DELAY dry=$DRY"
sed -e 's/#.*//' "$1" | {
	n=0; d=0; nz=0
	while read -r w; do
		[ -n "$w" ] || continue
		if [ $((w)) -eq $((0xffffffff)) ]; then
			d=$((d + 1))
			if [ $DRY -eq 1 ]; then echo "would sleep $DELAY"
			else echo "sleep $DELAY"; sleep "$DELAY"; fi
			continue
		fi
		c=$(( (w >> 28) & 0xf ))
		[ "$c" -eq "$CAD" ] || continue
		raw=$(printf '0x%07x' $(( w & 0x0fffffff )))
		n=$((n + 1))
		if [ $DRY -eq 1 ]; then
			echo "would send cad=$c $raw"
		else
			r=$("$HDAVERB" -c "$c" -x "$raw")
			echo "cad=$c $raw -> $r"
			[ "$((r))" -eq 0 ] || nz=$((nz + 1))
		fi
	done
	echo "summary: $n commands, $d delays, $nz non-zero responses"
}
} 2>&1 | tee -a "$LOG"
