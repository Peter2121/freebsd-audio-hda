/*
 * hdaverb.ko - raw HDA verb access for FreeBSD snd_hda (diagnostic tool).
 *
 * Creates /dev/hdaverb (root only).  Commands are sent through the regular
 * snd_hda path (HDAC_CODEC_COMMAND on the hdac device, under the hdac mutex),
 * so they are serialized with the driver's own CORB/RIRB traffic.
 *
 * Controller registers can only be READ (BAR0 mapped temporarily).
 *
 * WARNING: sending verbs changes codec state behind the snd_hda driver's
 * back.  This is intended for diagnosis only.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include <sys/param.h>
#include <sys/systm.h>
#include <sys/kernel.h>
#include <sys/module.h>
#include <sys/bus.h>
#include <sys/conf.h>
#include <sys/lock.h>
#include <sys/mutex.h>
#include <sys/malloc.h>
#include <sys/priv.h>
#include <sys/proc.h>

#include <vm/vm.h>
#include <vm/pmap.h>

#include <dev/pci/pcireg.h>
#include <dev/pci/pcivar.h>

#include "hdac_if.h"
#include "../hdaverb_ioctl.h"

static struct cdev *hdaverb_cdev;

static int
hdaverb_find_hdac(int unit, device_t *hdacp)
{
	devclass_t dc;
	device_t hdac;

	dc = devclass_find("hdac");
	if (dc == NULL)
		return (ENXIO);
	hdac = devclass_get_device(dc, unit);
	if (hdac == NULL || !device_is_attached(hdac))
		return (ENXIO);
	*hdacp = hdac;
	return (0);
}

static int
hdaverb_find_codec(device_t hdac, int cad, device_t *childp)
{
	device_t *kids;
	int i, n, error;

	if (device_get_children(hdac, &kids, &n) != 0)
		return (ENXIO);
	error = ENXIO;
	for (i = 0; i < n; i++) {
		if ((intptr_t)device_get_ivars(kids[i]) == cad) {
			*childp = kids[i];
			error = 0;
			break;
		}
	}
	free(kids, M_TEMP);
	return (error);
}

static uint64_t
hdaverb_bar0(device_t hdac)
{
	uint64_t bar;

	bar = pci_read_config(hdac, PCIR_BAR(0), 4);
	if ((bar & PCIM_BAR_MEM_TYPE) == PCIM_BAR_MEM_64)
		bar |= (uint64_t)pci_read_config(hdac, PCIR_BAR(1), 4) << 32;
	return (bar & ~(uint64_t)0xf);
}

static int
hdaverb_do_cmd(struct hdaverb_cmd *c)
{
	device_t hdac, child;
	struct mtx *mtx;
	int error;

	if (c->cad < 0 || c->cad > 15)
		return (EINVAL);
	bus_topo_lock();
	error = hdaverb_find_hdac(c->unit, &hdac);
	if (error == 0)
		error = hdaverb_find_codec(hdac, c->cad, &child);
	if (error == 0) {
		mtx = HDAC_GET_MTX(hdac, child);
		mtx_lock(mtx);
		c->resp = HDAC_CODEC_COMMAND(hdac, child,
		    c->verb & 0x0fffffffU);
		mtx_unlock(mtx);
	}
	bus_topo_unlock();
	return (error);
}

static int
hdaverb_do_reg(struct hdaverb_reg *r)
{
	device_t hdac;
	uint64_t bar;
	volatile uint8_t *va;
	int error;

	if (r->width != 1 && r->width != 2 && r->width != 4)
		return (EINVAL);
	if (r->offset >= HDAVERB_MMIO_SIZE ||
	    r->offset + r->width > HDAVERB_MMIO_SIZE ||
	    (r->offset % r->width) != 0)
		return (EINVAL);
	bus_topo_lock();
	error = hdaverb_find_hdac(r->unit, &hdac);
	if (error == 0) {
		bar = hdaverb_bar0(hdac);
		if (bar == 0) {
			error = ENXIO;
		} else {
			va = pmap_mapdev(bar, HDAVERB_MMIO_SIZE);
			switch (r->width) {
			case 1:
				r->value = *(volatile uint8_t *)(va + r->offset);
				break;
			case 2:
				r->value = *(volatile uint16_t *)(va + r->offset);
				break;
			default:
				r->value = *(volatile uint32_t *)(va + r->offset);
				break;
			}
			pmap_unmapdev((void *)(uintptr_t)va, HDAVERB_MMIO_SIZE);
		}
	}
	bus_topo_unlock();
	return (error);
}

static int
hdaverb_do_info(struct hdaverb_info *inf)
{
	device_t hdac, *kids;
	intptr_t cad;
	int i, n, error;

	bus_topo_lock();
	error = hdaverb_find_hdac(inf->unit, &hdac);
	if (error == 0 && device_get_children(hdac, &kids, &n) == 0) {
		inf->codec_mask = 0;
		inf->attached_mask = 0;
		for (i = 0; i < n; i++) {
			cad = (intptr_t)device_get_ivars(kids[i]);
			if (cad < 0 || cad > 15)
				continue;
			inf->codec_mask |= 1U << cad;
			if (device_is_attached(kids[i]))
				inf->attached_mask |= 1U << cad;
		}
		free(kids, M_TEMP);
		inf->bar0 = hdaverb_bar0(hdac);
	} else if (error == 0)
		error = ENXIO;
	bus_topo_unlock();
	return (error);
}

static int
hdaverb_ioctl(struct cdev *dev __unused, u_long cmd, caddr_t data,
    int fflag __unused, struct thread *td)
{
	int error;

	error = priv_check(td, PRIV_DRIVER);
	if (error != 0)
		return (error);
	switch (cmd) {
	case HDAVERB_IOC_CMD:
		return (hdaverb_do_cmd((struct hdaverb_cmd *)data));
	case HDAVERB_IOC_REG:
		return (hdaverb_do_reg((struct hdaverb_reg *)data));
	case HDAVERB_IOC_INFO:
		return (hdaverb_do_info((struct hdaverb_info *)data));
	default:
		return (ENOTTY);
	}
}

static struct cdevsw hdaverb_cdevsw = {
	.d_version =	D_VERSION,
	.d_name =	HDAVERB_DEVNAME,
	.d_ioctl =	hdaverb_ioctl,
};

static int
hdaverb_modevent(module_t mod __unused, int type, void *arg __unused)
{

	switch (type) {
	case MOD_LOAD:
		hdaverb_cdev = make_dev(&hdaverb_cdevsw, 0, UID_ROOT,
		    GID_WHEEL, 0600, HDAVERB_DEVNAME);
		return (0);
	case MOD_UNLOAD:
		if (hdaverb_cdev != NULL)
			destroy_dev(hdaverb_cdev);
		return (0);
	default:
		return (EOPNOTSUPP);
	}
}

DEV_MODULE(hdaverb, hdaverb_modevent, NULL);
MODULE_VERSION(hdaverb, 1);
MODULE_DEPEND(hdaverb, snd_hda, 1, 1, 1);
