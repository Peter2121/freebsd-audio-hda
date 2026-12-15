#!/bin/sh
#
# linux-hda-capture.sh - collect the Linux reference state of the CX8070 and a
# full verb trace of the Linux driver init (bind) and remove (unbind) paths.
# Run as root on the Artix live system (Ventoy), ideally from a text console
# with no PipeWire/PulseAudio running (they keep /dev/snd/* open).
#
# Usage:  sh linux-hda-capture.sh [/path/to/output-dir]
#         e.g. sh linux-hda-capture.sh /run/media/<user>/Ventoy/hda-linux
#
# Output: a directory with codec dumps, sysfs data and
#   verbs-bind-cad0.txt   -> replay on FreeBSD with tools/scripts/hda-replay.sh
#
set -u
PCI=0000:00:1f.3
OUT=${1:-./linux-hda-$(date +%Y%m%d-%H%M%S)}
mkdir -p "$OUT" || exit 1
[ "$(id -u)" -eq 0 ] || { echo "run as root" >&2; exit 1; }

run() { echo "\$ $*"; "$@" 2>&1; echo; }

{
run uname -a
run cat /proc/cmdline
run lspci -nnk -s 00:1f.3
run lspci -nnk -s 00:02.0
run cat /proc/asound/cards
run grep -rH . /sys/module/snd_hda_intel/parameters/
run grep -H . /sys/bus/pci/devices/$PCI/power/control \
	/sys/bus/pci/devices/$PCI/power/runtime_status \
	/sys/bus/pci/devices/$PCI/power_state
} > "$OUT/system.txt" 2>&1

dmesg > "$OUT/dmesg.txt" 2>&1

for f in /proc/asound/card*/codec#*; do
	[ -e "$f" ] && cp "$f" "$OUT/$(echo "$f" | sed 's|/proc/asound/||; s|[/#]|_|g').txt"
done
for d in /sys/class/sound/hwC*D*; do
	[ -d "$d" ] || continue
	n=$(basename "$d")
	for f in vendor_id subsystem_id revision_id chip_name init_pin_configs \
	    driver_pin_configs user_pin_configs init_verbs hints \
	    power_on_acct power_off_acct; do
		[ -r "$d/$f" ] && { echo "== $f"; cat "$d/$f"; }
	done > "$OUT/sysfs-$n.txt" 2>&1
done
command -v amixer >/dev/null && amixer -c 0 contents > "$OUT/amixer-contents.txt" 2>&1
command -v alsa-info.sh >/dev/null && \
	alsa-info.sh --no-upload --output "$OUT/alsa-info.txt" >/dev/null 2>&1

# ---- verb trace of unbind (remove) and bind (probe/init) ----
T=/sys/kernel/tracing
[ -d $T/events/hda ] || T=/sys/kernel/debug/tracing
if [ ! -d $T/events/hda ]; then
	mount -t tracefs nodev /sys/kernel/tracing 2>/dev/null
	T=/sys/kernel/tracing
fi
if [ -d $T/events/hda ] && [ -e /sys/bus/pci/drivers/snd_hda_intel/$PCI ]; then
	echo "Users of /dev/snd (must be none for unbind):"
	fuser -v /dev/snd/* 2>&1
	printf "Continue with unbind/bind trace? [y/N] "; read a
	if [ "$a" = y ]; then
		echo 65536 > $T/buffer_size_kb
		echo > $T/trace
		echo 1 > $T/events/hda/enable
		echo 1 > $T/tracing_on
		echo $PCI > /sys/bus/pci/drivers/snd_hda_intel/unbind
		sleep 2
		cat $T/trace > "$OUT/trace-unbind.txt"
		echo > $T/trace
		echo $PCI > /sys/bus/pci/drivers/snd_hda_intel/bind
		sleep 10	# probe + codec init + possible runtime autosuspend
		cat $T/trace > "$OUT/trace-bind.txt"
		echo 0 > $T/events/hda/enable
		for p in bind unbind; do
			grep 'hda_send_cmd' "$OUT/trace-$p.txt" | \
			    sed -n 's/.*val=\(0x[0-9a-fA-F]*\).*/\1/p' > "$OUT/verbs-$p-all.txt"
			# keep codec address 0 only (bits 31:28 == 0 -> 0x0.......)
			grep -i '^0x0' "$OUT/verbs-$p-all.txt" > "$OUT/verbs-$p-cad0.txt"
		done
		wc -l "$OUT"/verbs-*.txt
		# state after re-init
		for f in /proc/asound/card*/codec#*; do
			[ -e "$f" ] && cp "$f" "$OUT/after-rebind-$(echo "$f" | sed 's|/proc/asound/||; s|[/#]|_|g').txt"
		done
	fi
else
	echo "hda tracepoints not available (CONFIG_TRACING?) - trace skipped" | tee "$OUT/trace-skipped.txt"
fi

echo
echo "Optional speaker test (unplug headphones):"
echo "  speaker-test -D plughw:0,0 -c 2 -t sine -f 440 -l 1"
echo "Output in: $OUT  - copy it to the FreeBSD project folder."
