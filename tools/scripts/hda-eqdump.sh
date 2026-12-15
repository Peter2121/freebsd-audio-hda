#!/bin/sh
#
# hda-eqdump.sh - READ-ONLY probe of the CX8070 hardware-EQ register file on
# vendor widget 0x1b (written by Windows as 0x01b2RRVV = 4-bit verb 0x2,
# payload RR<<8|VV, see tools/windows/windows-hweq-verbs.txt).
#
# It sends only GET verbs: 4-bit verb 0xA (Get Converter Format) with RR in
# payload bits 15:8, hoping the codec uses RR as read index.  GET verbs do
# not change codec state.  The last column shows the value Windows writes
# last into each register (blank = not written by HWEQVerbs).
#
# If the read values follow RR and match the Windows column after a
# Windows boot, the EQ state is readable: compare after-Windows, after a
# battery power-off (power-on defaults) and the squeal state.
#
# Usage (as root): hda-eqdump.sh [label]      -> also appended to eq-log.txt
#
set -u
TOP=$(cd "$(dirname "$0")/../.." && pwd)
HDAVERB="$TOP/tools/hdaverb/cli/hdaverb"
KMOD="$TOP/tools/hdaverb/kmod/hdaverb.ko"
[ -c /dev/hdaverb ] || kldload "$KMOD" || exit 1

# last value written per register by HWEQVerbs (reg:value)
WIN="00:43 01:62 02:ee 03:3e 04:23 05:82 06:ef 07:3e 08:d9 09:7d 0a:1e 0b:c2
0c:03 0d:4e 10:35 11:32 12:1c 13:04 14:21 15:00 16:74 17:00 18:00"

{
echo "=== $(date '+%Y-%m-%d %H:%M:%S') hda-eqdump ${1:-}"
echo "  plain 0x1b 0xa00 0 -> $("$HDAVERB" -c 0 0x1b 0xa00 0)"
r=0
while [ $r -le 31 ]; do
	rr=$(printf '%02x' $r)
	v=$("$HDAVERB" -c 0 0x1b "0xa$rr" 0)
	w=""
	for p in $WIN; do [ "${p%%:*}" = "$rr" ] && w="0x${p#*:}"; done
	printf '  reg %s: %s   win-last %s\n' "$rr" "$v" "$w"
	r=$((r + 1))
done
} 2>&1 | tee -a "$TOP/eq-log.txt"
