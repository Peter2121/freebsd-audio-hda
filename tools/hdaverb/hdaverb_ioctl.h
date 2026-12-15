/*
 * hdaverb - raw HDA verb access for FreeBSD snd_hda (diagnostic tool).
 * Shared ioctl definitions between the kernel module and the CLI.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */
#ifndef _HDAVERB_IOCTL_H_
#define _HDAVERB_IOCTL_H_

#include <sys/types.h>
#include <sys/ioccom.h>

#define HDAVERB_DEVNAME		"hdaverb"
#define HDAVERB_INVALID		0xffffffffU	/* = HDA_INVALID (timeout) */

/* Send one verb to codec 'cad' on hdac<unit>. 'verb' is the 28-bit
 * nid/verb/payload part; the kernel inserts the codec address. */
struct hdaverb_cmd {
	int		unit;
	int		cad;
	uint32_t	verb;
	uint32_t	resp;
};

/* Read-only access to the HDA controller MMIO (BAR0). */
struct hdaverb_reg {
	int		unit;
	uint32_t	offset;
	int		width;		/* 1, 2 or 4 */
	uint32_t	value;
};

/* Which codec addresses have a child device on hdac<unit>. */
struct hdaverb_info {
	int		unit;
	uint32_t	codec_mask;	/* bit N = codec at address N */
	uint32_t	attached_mask;	/* bit N = hdacc driver attached */
	uint64_t	bar0;		/* physical address of BAR0 */
};

#define HDAVERB_IOC_CMD		_IOWR('H', 1, struct hdaverb_cmd)
#define HDAVERB_IOC_REG		_IOWR('H', 2, struct hdaverb_reg)
#define HDAVERB_IOC_INFO	_IOWR('H', 3, struct hdaverb_info)

#define HDAVERB_MMIO_SIZE	0x4000

#endif /* _HDAVERB_IOCTL_H_ */
