/*
 * hdaverb - userland front-end for hdaverb.ko (raw HDA verb access).
 *
 * Usage:
 *   hdaverb [-u unit] -l                         list codecs on hdac<unit>
 *   hdaverb [-u unit] [-c cad] NID VERB [PARAM]   send one verb (hda-verb style)
 *   hdaverb [-u unit] [-c cad] -x RAW             send raw 28-bit nid/verb/payload
 *   hdaverb [-u unit] [-c cad] -d [-V]            dump codec live state
 *   hdaverb [-u unit] -C                          dump controller registers
 *   hdaverb [-u unit] -r OFFSET [-w 1|2|4]        read one controller register
 *
 * NID/VERB/PARAM accept C numbers (0x..).  VERB may also be a name (see -h).
 * The command word is built exactly like Linux: (nid << 20) | (verb << 8) | param,
 * so 12-bit verbs take an 8-bit param and 4-bit verbs (written as 0x200,
 * 0x300, 0xa00, 0xb00 ...) take a 16-bit param.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include <sys/types.h>
#include <sys/ioctl.h>

#include <err.h>
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <unistd.h>

#include "../hdaverb_ioctl.h"

static int fd = -1;
static int unit = 0;
static int cad = 0;
static int ntimeouts = 0;

static const struct {
	const char *name;
	unsigned verb;
} verbnames[] = {
	{ "PARAMETERS",		0xf00 },
	{ "GET_CONNECT_SEL",	0xf01 },
	{ "SET_CONNECT_SEL",	0x701 },
	{ "GET_CONNECT_LIST",	0xf02 },
	{ "GET_PROC_STATE",	0xf03 },
	{ "SET_PROC_STATE",	0x703 },
	{ "GET_SDI_SELECT",	0xf04 },
	{ "GET_POWER_STATE",	0xf05 },
	{ "SET_POWER_STATE",	0x705 },
	{ "GET_CONV",		0xf06 },
	{ "SET_CHANNEL_STREAMID", 0x706 },
	{ "GET_PIN_WIDGET_CONTROL", 0xf07 },
	{ "SET_PIN_WIDGET_CONTROL", 0x707 },
	{ "GET_UNSOLICITED_RESPONSE", 0xf08 },
	{ "SET_UNSOLICITED_ENABLE", 0x708 },
	{ "GET_PIN_SENSE",	0xf09 },
	{ "SET_PIN_SENSE",	0x709 },
	{ "GET_BEEP_CONTROL",	0xf0a },
	{ "SET_BEEP_CONTROL",	0x70a },
	{ "GET_EAPD_BTLENABLE",	0xf0c },
	{ "SET_EAPD_BTLENABLE",	0x70c },
	{ "GET_DIGI_CONVERT_1",	0xf0d },
	{ "GET_VOLUME_KNOB_CONTROL", 0xf0f },
	{ "GET_GPIO_DATA",	0xf15 },
	{ "SET_GPIO_DATA",	0x715 },
	{ "GET_GPIO_MASK",	0xf16 },
	{ "SET_GPIO_MASK",	0x716 },
	{ "GET_GPIO_DIRECTION",	0xf17 },
	{ "SET_GPIO_DIRECTION",	0x717 },
	{ "GET_GPIO_WAKE_MASK",	0xf18 },
	{ "GET_GPIO_UNSOLICITED_RSP_MASK", 0xf19 },
	{ "GET_GPIO_STICKY_MASK", 0xf1a },
	{ "GET_CONFIG_DEFAULT",	0xf1c },
	{ "GET_SUBSYSTEM_ID",	0xf20 },
	{ "GET_STRIPE_CONTROL",	0xf24 },
	{ "GET_CVT_CHAN_COUNT",	0xf2d },
	{ "SET_CODEC_RESET",	0x7ff },
	{ "GET_STREAM_FORMAT",	0xa00 },
	{ "SET_STREAM_FORMAT",	0x200 },
	{ "GET_AMP_GAIN_MUTE",	0xb00 },
	{ "SET_AMP_GAIN_MUTE",	0x300 },
	{ "GET_COEF_INDEX",	0xd00 },
	{ "SET_COEF_INDEX",	0x500 },
	{ "GET_PROC_COEF",	0xc00 },
	{ "SET_PROC_COEF",	0x400 },
	{ NULL, 0 }
};

static void
usage(void)
{
	int i;

	fprintf(stderr,
"usage: hdaverb [-u unit] -l\n"
"       hdaverb [-u unit] [-c cad] NID VERB [PARAM]\n"
"       hdaverb [-u unit] [-c cad] -x RAW28\n"
"       hdaverb [-u unit] [-c cad] -d [-V]\n"
"       hdaverb [-u unit] -C\n"
"       hdaverb [-u unit] -r OFFSET [-w 1|2|4]\n"
"verb names:");
	for (i = 0; verbnames[i].name != NULL; i++)
		fprintf(stderr, "%s%s", (i % 4) ? ", " : "\n  ",
		    verbnames[i].name);
	fprintf(stderr, "\n");
	exit(2);
}

static unsigned long
num(const char *s)
{
	char *end;
	unsigned long v;
	int i;

	for (i = 0; verbnames[i].name != NULL; i++)
		if (strcasecmp(s, verbnames[i].name) == 0)
			return (verbnames[i].verb);
	errno = 0;
	v = strtoul(s, &end, 0);
	if (errno != 0 || *end != '\0')
		errx(2, "bad number or verb name: %s", s);
	return (v);
}

static uint32_t
rawcmd(uint32_t verb)
{
	struct hdaverb_cmd c;

	memset(&c, 0, sizeof(c));
	c.unit = unit;
	c.cad = cad;
	c.verb = verb;
	if (ioctl(fd, HDAVERB_IOC_CMD, &c) == -1)
		err(1, "HDAVERB_IOC_CMD");
	if (c.resp == HDAVERB_INVALID)
		ntimeouts++;
	return (c.resp);
}

/* Linux-style command composition. */
static uint32_t
cmd(unsigned nid, unsigned verb, unsigned param)
{
	return (rawcmd(((uint32_t)nid << 20) | ((uint32_t)verb << 8) | param));
}

static uint32_t
param(unsigned nid, unsigned p)
{
	return (cmd(nid, 0xf00, p));
}

static uint32_t
reg(uint32_t off, int width)
{
	struct hdaverb_reg r;

	memset(&r, 0, sizeof(r));
	r.unit = unit;
	r.offset = off;
	r.width = width;
	if (ioctl(fd, HDAVERB_IOC_REG, &r) == -1)
		err(1, "HDAVERB_IOC_REG 0x%x", off);
	return (r.value);
}

static const char *
wtype(unsigned t)
{
	static const char *n[16] = {
		"Audio Output", "Audio Input", "Audio Mixer", "Audio Selector",
		"Pin Complex", "Power Widget", "Volume Knob", "Beep Generator",
		"Reserved8", "Reserved9", "ReservedA", "ReservedB",
		"ReservedC", "ReservedD", "ReservedE", "Vendor Defined"
	};
	return (n[t & 0xf]);
}

static const char *
pstate(unsigned s)
{
	static const char *n[] = { "D0", "D1", "D2", "D3", "D3cold" };
	return (s < 5 ? n[s] : "D?");
}

static void
print_power(unsigned nid)
{
	uint32_t ps = cmd(nid, 0xf05, 0);

	if (ps == HDAVERB_INVALID) {
		printf("  Power: <timeout>\n");
		return;
	}
	printf("  Power: setting=%s actual=%s%s%s%s (raw 0x%08x)\n",
	    pstate(ps & 0xf), pstate((ps >> 4) & 0xf),
	    (ps & (1 << 8)) ? " ERROR" : "",
	    (ps & (1 << 9)) ? " CLKSTOP-OK" : "",
	    (ps & (1 << 10)) ? " SETTINGS-RESET" : "", ps);
}

static void
print_ampcaps(const char *pfx, uint32_t c)
{
	printf("  %s caps: ofs=0x%02x nsteps=0x%02x stepsize=0x%02x mute=%u"
	    " (raw 0x%08x)\n", pfx, c & 0x7f, (c >> 8) & 0x7f,
	    (c >> 16) & 0x7f, (c >> 31) & 1, c);
}

static void
print_amp_vals(unsigned nid, int out, int nidx)
{
	int i;
	uint32_t l, r;

	printf("  %s vals:", out ? "Amp-Out" : "Amp-In");
	for (i = 0; i < nidx; i++) {
		l = cmd(nid, 0xb00, (out ? 0x8000 : 0) | 0x2000 | i);
		r = cmd(nid, 0xb00, (out ? 0x8000 : 0) | i);
		printf(" [0x%02x 0x%02x]", l & 0xff, r & 0xff);
	}
	printf("\n");
}

static int
get_conns(unsigned nid, unsigned *conns, int max)
{
	uint32_t cl, e;
	int len, lng, i, n, per, sh, mask, j;
	unsigned v, prev = 0;

	cl = param(nid, 0x0e);
	len = cl & 0x7f;
	lng = (cl >> 7) & 1;
	per = lng ? 2 : 4;
	sh = lng ? 16 : 8;
	mask = lng ? 0xffff : 0xff;
	n = 0;
	for (i = 0; i < len; i += per) {
		e = cmd(nid, 0xf02, i);
		for (j = 0; j < per && i + j < len; j++) {
			v = (e >> (j * sh)) & mask;
			if (v & (lng ? 0x8000 : 0x80)) {	/* range */
				unsigned k, end = v & (lng ? 0x7fff : 0x7f);
				for (k = prev + 1; k <= end && n < max; k++)
					conns[n++] = k;
			} else if (n < max)
				conns[n++] = v;
			prev = v & (lng ? 0x7fff : 0x7f);
		}
	}
	return (n);
}

static void
dump_vendor_regs(unsigned nid)
{
	unsigned r;

	/*
	 * Conexant/Senary vendor registers.  Linux writes
	 * (0x1c, 0x320, 0x010) and (0x1c, 0x3b0, 0xe10), i.e. 4-bit verb 0x3
	 * with payload 0x2010 / 0xbe10, and reads (0x1c, 0xca0) / (0x1c, 0xcb0),
	 * i.e. 4-bit verb 0xc with payload 0xa000 / 0xb000.  We scan the read
	 * side (4-bit verbs 0xb, 0xc and 0xd) with the register in the top
	 * nibble of the payload.  These are GET verbs; no state is changed.
	 */
	printf("  Vendor regs (verb 0xc, payload R<<12):");
	for (r = 0; r < 16; r++)
		printf("%s%x:%03x", (r % 8) ? " " : "\n    ", r,
		    cmd(nid, 0xc00, r << 12) & 0xfff);
	printf("\n  Vendor regs (verb 0xd, payload R<<12):");
	for (r = 0; r < 16; r++)
		printf("%s%x:%03x", (r % 8) ? " " : "\n    ", r,
		    cmd(nid, 0xd00, r << 12) & 0xfff);
	printf("\n  Vendor regs (verb 0xb, payload R<<12):");
	for (r = 0; r < 16; r++)
		printf("%s%x:%04x", (r % 8) ? " " : "\n    ", r,
		    cmd(nid, 0xb00, r << 12) & 0xffff);
	printf("\n  Raw: 0xca0=0x%08x 0xcb0=0x%08x\n",
	    cmd(nid, 0xca0, 0), cmd(nid, 0xcb0, 0));
}

static void
dump_codec(int vendor_scan)
{
	uint32_t vid, sub, rev, fgcnt, wc, pc, cfg, afg_inamp, afg_outamp;
	unsigned fg, start, cnt, nid, type, i, conns[64];
	int n, sel;

	vid = param(0, 0x00);
	if (vid == HDAVERB_INVALID)
		errx(1, "codec %d does not respond (powered off?)", cad);
	rev = param(0, 0x02);
	fgcnt = param(0, 0x04);
	printf("Codec cad=%d Vendor Id: 0x%08x Revision Id: 0x%08x\n",
	    cad, vid, rev);
	for (fg = (fgcnt >> 16) & 0xff;
	    fg < ((fgcnt >> 16) & 0xff) + (fgcnt & 0xff); fg++) {
		uint32_t t = param(fg, 0x05);
		printf("Function group nid=0x%02x type=0x%02x%s\n", fg,
		    t & 0xff, (t & 0xff) == 1 ? " (AFG)" :
		    (t & 0xff) == 2 ? " (MFG)" : "");
		if ((t & 0xff) != 1)
			continue;
		sub = cmd(fg, 0xf20, 0);
		printf("  Subsystem Id: 0x%08x\n", sub);
		printf("  AFG caps: 0x%08x  PCM: 0x%08x  Formats: 0x%08x"
		    "  PowerStates: 0x%08x\n", param(fg, 0x08), param(fg, 0x0a),
		    param(fg, 0x0b), param(fg, 0x0f));
		afg_inamp = param(fg, 0x0d);
		afg_outamp = param(fg, 0x12);
		print_ampcaps("Default Amp-In", afg_inamp);
		print_ampcaps("Default Amp-Out", afg_outamp);
		print_power(fg);
		printf("  Unsol: 0x%08x\n", cmd(fg, 0xf08, 0));
		{
			uint32_t g = param(fg, 0x11);
			printf("  GPIO: io=%u o=%u i=%u unsol=%u wake=%u"
			    " (raw 0x%08x)\n", g & 0xff, (g >> 8) & 0xff,
			    (g >> 16) & 0xff, (g >> 30) & 1, (g >> 31) & 1, g);
			if (g & 0xff)
				printf("    data=0x%02x enable=0x%02x dir=0x%02x"
				    " wake=0x%02x unsol=0x%02x sticky=0x%02x\n",
				    cmd(fg, 0xf15, 0) & 0xff,
				    cmd(fg, 0xf16, 0) & 0xff,
				    cmd(fg, 0xf17, 0) & 0xff,
				    cmd(fg, 0xf18, 0) & 0xff,
				    cmd(fg, 0xf19, 0) & 0xff,
				    cmd(fg, 0xf1a, 0) & 0xff);
		}
		pc = param(fg, 0x04);
		start = (pc >> 16) & 0xff;
		cnt = pc & 0xff;
		for (nid = start; nid < start + cnt; nid++) {
			wc = param(nid, 0x09);
			type = (wc >> 20) & 0xf;
			printf("Node 0x%02x [%s] wcaps 0x%08x:%s%s%s%s%s%s%s\n",
			    nid, wtype(type), wc,
			    (wc & 1) ? " Stereo" : " Mono",
			    (wc & (1 << 1)) ? " Amp-In" : "",
			    (wc & (1 << 2)) ? " Amp-Out" : "",
			    (wc & (1 << 7)) ? " Unsol" : "",
			    (wc & (1 << 9)) ? " Digital" : "",
			    (wc & (1 << 10)) ? " PwrCtl" : "",
			    (wc & (1 << 11)) ? " LRSwap" : "");
			if (wc & (1 << 1)) {
				uint32_t c = (wc & (1 << 3)) ?
				    param(nid, 0x0d) : afg_inamp;
				print_ampcaps("Amp-In", c);
			}
			n = 0;
			if (wc & (1 << 8))
				n = get_conns(nid, conns, 64);
			if (wc & (1 << 1))
				print_amp_vals(nid, 0,
				    (type == 4 || type == 0 || n == 0) ? 1 : n);
			if (wc & (1 << 2)) {
				uint32_t c = (wc & (1 << 3)) ?
				    param(nid, 0x12) : afg_outamp;
				print_ampcaps("Amp-Out", c);
				print_amp_vals(nid, 1, 1);
			}
			if (type == 0 || type == 1) {
				uint32_t cv = cmd(nid, 0xf06, 0);
				printf("  Converter: stream=%u channel=%u"
				    "  format=0x%04x\n", (cv >> 4) & 0xf,
				    cv & 0xf, cmd(nid, 0xa00, 0) & 0xffff);
				if (wc & (1 << 9))
					printf("  Digital: 0x%08x\n",
					    cmd(nid, 0xf0d, 0));
			}
			if (type == 4) {
				pc = param(nid, 0x0c);
				cfg = cmd(nid, 0xf1c, 0);
				printf("  Pincap 0x%08x:%s%s%s%s%s%s%s\n", pc,
				    (pc & (1 << 4)) ? " OUT" : "",
				    (pc & (1 << 5)) ? " IN" : "",
				    (pc & (1 << 3)) ? " HP" : "",
				    (pc & (1 << 2)) ? " Detect" : "",
				    (pc & (1 << 1)) ? " Trigger" : "",
				    (pc & (1 << 16)) ? " EAPD" : "",
				    (pc & (1 << 6)) ? " Balanced" : "");
				printf("  Pin Default 0x%08x: as=%u seq=%u"
				    " dev=%u conn=%u\n", cfg, (cfg >> 4) & 0xf,
				    cfg & 0xf, (cfg >> 20) & 0xf,
				    (cfg >> 30) & 3);
				printf("  Pin-ctls: 0x%02x\n",
				    cmd(nid, 0xf07, 0) & 0xff);
				printf("  Pin-sense: 0x%08x\n",
				    cmd(nid, 0xf09, 0));
				if (pc & (1 << 16))
					printf("  EAPD: 0x%02x\n",
					    cmd(nid, 0xf0c, 0) & 0xff);
			}
			if (type == 7)
				printf("  Beep: 0x%02x\n",
				    cmd(nid, 0xf0a, 0) & 0xff);
			if (type == 6)
				printf("  Volume knob: 0x%02x\n",
				    cmd(nid, 0xf0f, 0) & 0xff);
			if (wc & (1 << 7))
				printf("  Unsol: 0x%02x\n",
				    cmd(nid, 0xf08, 0) & 0xff);
			if (wc & (1 << 10))
				print_power(nid);
			if (n > 0) {
				sel = (type == 2) ? -1 :
				    (int)(cmd(nid, 0xf01, 0) & 0xff);
				printf("  Connection: %d\n    ", n);
				for (i = 0; i < (unsigned)n; i++)
					printf(" 0x%02x%s", conns[i],
					    (int)i == sel ? "*" : "");
				printf("\n");
			}
			if (vendor_scan && type == 0xf)
				dump_vendor_regs(nid);
		}
	}
	if (ntimeouts)
		printf("WARNING: %d command(s) timed out\n", ntimeouts);
}

static void
dump_controller(void)
{
	struct hdaverb_info inf;
	uint32_t llch, off, id;
	int guard;

	memset(&inf, 0, sizeof(inf));
	inf.unit = unit;
	if (ioctl(fd, HDAVERB_IOC_INFO, &inf) == -1)
		err(1, "HDAVERB_IOC_INFO");
	printf("hdac%d BAR0=0x%jx codecs=0x%04x attached=0x%04x\n", unit,
	    (uintmax_t)inf.bar0, inf.codec_mask, inf.attached_mask);
	printf("GCAP=0x%04x VMIN=0x%02x VMAJ=0x%02x OUTPAY=0x%04x INPAY=0x%04x\n",
	    reg(0x00, 2), reg(0x02, 1), reg(0x03, 1), reg(0x04, 2), reg(0x06, 2));
	printf("GCTL=0x%08x WAKEEN=0x%04x STATESTS=0x%04x GSTS=0x%04x\n",
	    reg(0x08, 4), reg(0x0c, 2), reg(0x0e, 2), reg(0x10, 2));
	printf("LLCH=0x%04x OUTSTRMPAY=0x%04x INSTRMPAY=0x%04x\n",
	    reg(0x14, 2), reg(0x18, 2), reg(0x1a, 2));
	printf("INTCTL=0x%08x INTSTS=0x%08x WALCLK=0x%08x SSYNC=0x%08x\n",
	    reg(0x20, 4), reg(0x24, 4), reg(0x30, 4), reg(0x38, 4));
	printf("CORBWP=0x%04x CORBRP=0x%04x CORBCTL=0x%02x CORBSTS=0x%02x"
	    " CORBSIZE=0x%02x\n", reg(0x48, 2), reg(0x4a, 2), reg(0x4c, 1),
	    reg(0x4d, 1), reg(0x4e, 1));
	printf("RIRBWP=0x%04x RINTCNT=0x%04x RIRBCTL=0x%02x RIRBSTS=0x%02x"
	    " RIRBSIZE=0x%02x\n", reg(0x58, 2), reg(0x5a, 2), reg(0x5c, 1),
	    reg(0x5d, 1), reg(0x5e, 1));
	printf("ICS=0x%04x DPLBASE=0x%08x\n", reg(0x68, 2), reg(0x70, 4));
	/* Intel extended capability chain (PP, GTS, ML, ...) */
	llch = reg(0x14, 2);
	off = llch;
	guard = 0;
	while (off != 0 && off < HDAVERB_MMIO_SIZE && guard++ < 16) {
		uint32_t hdr = reg(off & ~3U, 4);
		id = (hdr >> 16) & 0xfff;
		printf("ExtCap @0x%04x hdr=0x%08x id=0x%03x%s\n", off, hdr, id,
		    id == 0x1 ? " (ML multi-link)" :
		    id == 0x2 ? " (GTS)" : id == 0x3 ? " (PP processing pipe)" :
		    id == 0x4 ? " (SPB)" : id == 0x5 ? " (DRSM)" :
		    id == 0x6 ? " (VS vendor specific)" : "");
		if (id == 0x1) {
			/* ML: MLCD at +4, then per-link LCAP/LCTL/LOSIDV/LSDIID */
			uint32_t mlcd = reg((off + 4) & ~3U, 4);
			int nl = (mlcd & 0xf) + 1, l;
			printf("  MLCD=0x%08x links=%d\n", mlcd, nl);
			for (l = 0; l < nl && l < 4; l++) {
				uint32_t b = off + 0x40 + l * 0x40;
				printf("  link%d LCAP=0x%08x LCTL=0x%08x"
				    " LOSIDV=0x%08x LSDIID=0x%04x\n", l,
				    reg(b, 4), reg(b + 4, 4), reg(b + 8, 4),
				    reg(b + 0xc, 2));
			}
		}
		if (id == 0x3) {
			uint32_t ppctl = reg((off + 4) & ~3U, 4);
			printf("  PPCTL=0x%08x PPSTS=0x%08x\n", ppctl,
			    reg((off + 8) & ~3U, 4));
		}
		off = hdr & 0xffff;
	}
}

int
main(int argc, char **argv)
{
	int ch, list = 0, dump = 0, vscan = 0, ctrl = 0, width = 4;
	int doreg = 0, doraw = 0;
	unsigned long regoff = 0, raw = 0;
	struct hdaverb_info inf;
	uint32_t resp;

	while ((ch = getopt(argc, argv, "u:c:ldVCr:w:x:h")) != -1) {
		switch (ch) {
		case 'u': unit = (int)num(optarg); break;
		case 'c': cad = (int)num(optarg); break;
		case 'l': list = 1; break;
		case 'd': dump = 1; break;
		case 'V': vscan = 1; break;
		case 'C': ctrl = 1; break;
		case 'r': doreg = 1; regoff = num(optarg); break;
		case 'w': width = (int)num(optarg); break;
		case 'x': doraw = 1; raw = num(optarg); break;
		default: usage();
		}
	}
	argc -= optind;
	argv += optind;

	fd = open("/dev/" HDAVERB_DEVNAME, O_RDWR);
	if (fd == -1)
		err(1, "/dev/" HDAVERB_DEVNAME " (is hdaverb.ko loaded? are you root?)");

	if (list) {
		memset(&inf, 0, sizeof(inf));
		inf.unit = unit;
		if (ioctl(fd, HDAVERB_IOC_INFO, &inf) == -1)
			err(1, "HDAVERB_IOC_INFO");
		for (ch = 0; ch < 16; ch++) {
			if (!(inf.codec_mask & (1U << ch)))
				continue;
			cad = ch;
			resp = param(0, 0x00);
			printf("hdac%d cad %d: vendor 0x%08x%s%s\n", unit, ch,
			    resp, (inf.attached_mask & (1U << ch)) ?
			    "" : " (no driver)",
			    resp == HDAVERB_INVALID ? " (NO RESPONSE)" : "");
		}
		return (0);
	}
	if (ctrl) {
		dump_controller();
		return (0);
	}
	if (doreg) {
		printf("0x%0*x\n", width * 2, reg((uint32_t)regoff, width));
		return (0);
	}
	if (dump) {
		dump_codec(vscan);
		return (0);
	}
	if (doraw) {
		resp = rawcmd((uint32_t)raw);
		printf("0x%08x\n", resp);
		return (resp == HDAVERB_INVALID ? 3 : 0);
	}
	if (argc < 2 || argc > 3)
		usage();
	resp = cmd((unsigned)num(argv[0]), (unsigned)num(argv[1]),
	    argc == 3 ? (unsigned)num(argv[2]) : 0);
	printf("0x%08x\n", resp);
	return (resp == HDAVERB_INVALID ? 3 : 0);
}
