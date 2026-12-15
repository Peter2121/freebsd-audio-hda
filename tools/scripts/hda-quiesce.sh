#!/bin/sh
#
# hda-quiesce.sh - put the Conexant CX8070 into the same state Linux/Windows
# leave it in before reboot/poweroff: speaker path muted, EAPD off, pins off,
# AFG + widgets in D3.  FreeBSD (hdac_shutdown) does NONE of this; it only
# asserts link reset with the codec still in D0 / EAPD on.
#
# TEST for hypothesis H1.  Run right before "shutdown -r now" / "shutdown -p now",
# or install as /etc/rc.shutdown.local (see rc.shutdown.local.example).
# After running it there is no sound until reboot (or until hda-recover.sh).
#
# Usage (as root): hda-quiesce.sh [cad]      (default cad 0)
#
set -u

TOP=$(cd "$(dirname "$0")/../.." && pwd)
HDAVERB="$TOP/tools/hdaverb/cli/hdaverb"
KMOD="$TOP/tools/hdaverb/kmod/hdaverb.ko"
CAD=${1:-0}
LOG=/var/log/hda-quiesce.log

[ -c /dev/hdaverb ] || kldload "$KMOD" || exit 1

v() {	# nid verb param
	r=$("$HDAVERB" -c "$CAD" "$1" "$2" "$3")
	echo "  nid=$1 verb=$2 param=$3 -> $r"
}

{
echo "=== $(date) hda-quiesce cad=$CAD"
echo "before: AFG power $("$HDAVERB" -c "$CAD" 0x01 0xf05 0)" \
     "EAPD16 $("$HDAVERB" -c "$CAD" 0x16 0xf0c 0) EAPD17 $("$HDAVERB" -c "$CAD" 0x17 0xf0c 0)"

# 0. beep path: generator off, beep amp muted (FreeBSD never touches 0x70a)
echo "  beep generator was: $("$HDAVERB" -c "$CAD" 0x12 0xf0a 0)"
v 0x12 0x70a 0x00
v 0x12 0x300 0xb080
# 1. mute both DAC outputs (0x300: out|L|R|mute = 0xb080)
v 0x10 0x300 0xb080
v 0x11 0x300 0xb080
# 2. detach converters from any stream
v 0x10 0x706 0x00
v 0x11 0x706 0x00
# 3. EAPD off on HP and speaker pins (= Linux cx_auto_shutdown)
v 0x16 0x70c 0x00
v 0x17 0x70c 0x00
# 4. pin widget controls off
v 0x17 0x707 0x00
v 0x16 0x707 0x00
sleep 0.1	# depop delay (Linux: 10 ms with EPSS, 100 ms without)
# 5. AFG to D3, then every widget (= Linux hda_set_power_state(D3))
v 0x01 0x705 0x03
n=$((0x10))
while [ $n -le $((0x21)) ]; do
	"$HDAVERB" -c "$CAD" $n 0x705 0x03 >/dev/null
	n=$((n + 1))
done
sleep 0.05
echo "after:  AFG power $("$HDAVERB" -c "$CAD" 0x01 0xf05 0)" \
     "(expect 0x00000033 = set D3 / actual D3)"
} 2>&1 | tee -a "$LOG"
