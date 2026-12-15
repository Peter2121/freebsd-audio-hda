#!/bin/sh
#
# hda-watch.sh - poll a few CX8070 registers and log every CHANGE with a
# timestamp, to catch WHEN (and next to what event) the speaker pin 0x17 loses
# its OUT bit (bad state 2026-12-15 21:15: HW pin ctl 0x00, driver cache 0x40).
#
# Read-only: GET verbs to cad 0 only (never cad 2, so no timeouts/stalls).
# About 9 verbs per sample.  Log: /var/log/hda-watch.log
#
# Usage (as root):  hda-watch.sh [interval_s]            (default 1)
#   in background:  daemon -f -p /var/run/hdawatch.pid sh hda-watch.sh 1
#   from boot:      see rc.d-hdawatch.example (starts before kld_list/i915)
#
set -u
TOP=$(cd "$(dirname "$0")/../.." && pwd)
HDAVERB="$TOP/tools/hdaverb/cli/hdaverb"
KMOD="$TOP/tools/hdaverb/kmod/hdaverb.ko"
LOG=/var/log/hda-watch.log
INT=${1:-1}

[ -c /dev/hdaverb ] || kldload "$KMOD" || exit 1

g() { "$HDAVERB" -c 0 "$1" "$2" "$3" 2>/dev/null | sed 's/^0x0*\(.\)/\1/' ; }

sample() {
	echo "afg=$(g 0x01 0xf05 0) spk17ctl=$(g 0x17 0xf07 0)" \
	     "spk17eapd=$(g 0x17 0xf0c 0) hp16ctl=$(g 0x16 0xf07 0)" \
	     "hp16sense=$(g 0x16 0xf09 0) dac10=$(g 0x10 0xba0 0)" \
	     "beep=$(g 0x12 0xf0a 0) c1c3=$(g 0x1c 0xc30 0)" \
	     "eq19=$(g 0x1b 0xa19 0) eq1a=$(g 0x1b 0xa1a 0)"
}

# kern.boottime = "{ sec = N, usec = M } date" -> N (seconds since epoch)
BOOT=$(sysctl -n kern.boottime | sed 's/^{ sec = \([0-9]*\),.*/\1/')
prev=""
echo "=== $(date '+%Y-%m-%d %H:%M:%S') hda-watch start (pid $$, interval $INT s)" >> "$LOG"
while :; do
	cur=$(sample)
	if [ "$cur" != "$prev" ]; then
		now=$(date +%s)
		printf '%s +%ss %s\n' "$(date '+%H:%M:%S')" $((now - BOOT)) "$cur" >> "$LOG"
		prev=$cur
	fi
	sleep "$INT"
done
