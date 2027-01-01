// SPDX-License-Identifier: GPL-2.0
/*
 * Watchdog driver for the Intel CE53xx watchdog (PCI 8086:094A).
 *
 * Port of the ASUSTOR GPL drop (asgpl/ADM3.0.0, linux-3.4.26
 * drivers/watchdog/intelce_wdt.c - original kept in reference-3.4-fork/)
 * to the modern watchdog_core API.
 *
 * Hardware model: BAR0 MMIO registers - RELOAD(+0x14, timer count in
 * 62.5 MHz ticks), CTRL(+0x18, bit2=enable, bit0=reset-enable),
 * KEY(+0x1c, unlock with 0x482e before every register write) and
 * STATUS(+0x20, write 0x18 clears). Timeout range is 1..68 seconds.
 */
#include <linux/module.h>
#include <linux/pci.h>
#include <linux/io.h>
#include <linux/watchdog.h>

#define INTELCE_WDT_VERSION		"0.2"

#define PCI_DEVICE_ID_INTELCE_WDT	0x094A
#define INTELCE_WDT_CLK_FREQ		62500000	/* Hz */

#define INTELCE_WDT_RELOAD		0x14
#define INTELCE_WDT_CTRL		0x18
#define INTELCE_WDT_KEY			0x1c
#define INTELCE_WDT_STATUS		0x20

#define INTELCE_WTCON_ENABLE		(0x01 << 2)
#define INTELCE_WTCON_RSTEN		(0x01 << 0)
#define INTELCE_WDT_UNLOCK		0x482e

#define INTELCE_WDT_MAX_TIMEOUT		68
#define INTELCE_WDT_MIN_TIMEOUT		1
#define INTELCE_WDT_DEF_TIMEOUT		30

struct intelce_wdt {
	void __iomem		*regs;
	spinlock_t		lock;
	struct watchdog_device	wdd;
};

static void intelce_wdt_unlock(struct intelce_wdt *wdt)
{
	writel(INTELCE_WDT_UNLOCK, wdt->regs + INTELCE_WDT_KEY);
}

static unsigned int intelce_wdt_count(unsigned int seconds)
{
	return seconds * INTELCE_WDT_CLK_FREQ;
}

static int intelce_wdt_start(struct watchdog_device *wdd)
{
	struct intelce_wdt *wdt = watchdog_get_drvdata(wdd);
	u32 ctrl;

	spin_lock(&wdt->lock);
	intelce_wdt_unlock(wdt);
	writel(wdd->timeout * INTELCE_WDT_CLK_FREQ, wdt->regs + INTELCE_WDT_RELOAD);
	ctrl = readl(wdt->regs + INTELCE_WDT_CTRL);
	ctrl |= INTELCE_WTCON_ENABLE | INTELCE_WTCON_RSTEN;
	writel(ctrl, wdt->regs + INTELCE_WDT_CTRL);
	spin_unlock(&wdt->lock);
	return 0;
}

static int intelce_wdt_stop(struct watchdog_device *wdd)
{
	struct intelce_wdt *wdt = watchdog_get_drvdata(wdd);
	u32 ctrl;

	spin_lock(&wdt->lock);
	intelce_wdt_unlock(wdt);
	ctrl = readl(wdt->regs + INTELCE_WDT_CTRL);
	ctrl &= ~(INTELCE_WTCON_ENABLE | INTELCE_WTCON_RSTEN);
	writel(ctrl, wdt->regs + INTELCE_WDT_CTRL);
	spin_unlock(&wdt->lock);
	return 0;
}

static int intelce_wdt_ping(struct watchdog_device *wdd)
{
	struct intelce_wdt *wdt = watchdog_get_drvdata(wdd);

	spin_lock(&wdt->lock);
	intelce_wdt_unlock(wdt);
	writel(wdd->timeout * INTELCE_WDT_CLK_FREQ, wdt->regs + INTELCE_WDT_RELOAD);
	spin_unlock(&wdt->lock);
	return 0;
}

static int intelce_wdt_set_timeout(struct watchdog_device *wdd, unsigned int t)
{
	struct intelce_wdt *wdt = watchdog_get_drvdata(wdd);

	spin_lock(&wdt->lock);
	intelce_wdt_unlock(wdt);
	writel(intelce_wdt_count(t), wdt->regs + INTELCE_WDT_RELOAD);
	spin_unlock(&wdt->lock);
	wdd->timeout = t;
	return 0;
}

static unsigned int intelce_wdt_get_timeleft(struct watchdog_device *wdd)
{
	struct intelce_wdt *wdt = watchdog_get_drvdata(wdd);

	return readl(wdt->regs + INTELCE_WDT_RELOAD) / INTELCE_WDT_CLK_FREQ;
}

static const struct watchdog_info intelce_wdt_info = {
	.options = WDIOF_SETTIMEOUT | WDIOF_KEEPALIVEPING | WDIOF_MAGICCLOSE,
	.identity = "Intel CE watchdog",
};

static const struct watchdog_ops intelce_wdt_ops = {
	.owner = THIS_MODULE,
	.start = intelce_wdt_start,
	.stop = intelce_wdt_stop,
	.ping = intelce_wdt_ping,
	.set_timeout = intelce_wdt_set_timeout,
	.get_timeleft = intelce_wdt_get_timeleft,
};

static int intelce_wdt_probe(struct pci_dev *pdev,
			     const struct pci_device_id *ent)
{
	struct intelce_wdt *wdt;
	int ret;

	wdt = devm_kzalloc(&pdev->dev, sizeof(*wdt), GFP_KERNEL);
	if (!wdt)
		return -ENOMEM;

	ret = pcim_enable_device(pdev);
	if (ret)
		return ret;

	ret = pcim_iomap_regions(pdev, BIT(0), "intelce_wdt");
	if (ret)
		return ret;
	wdt->regs = pcim_iomap_table(pdev)[0];
	if (!wdt->regs)
		return -ENOMEM;

	/* init: unlock, disable watchdog, clear the reset status flag */
	intelce_wdt_unlock(wdt);
	writel(0, wdt->regs + INTELCE_WDT_CTRL);
	writel(0x18, wdt->regs + INTELCE_WDT_STATUS);

	spin_lock_init(&wdt->lock);
	wdt->wdd.info = &intelce_wdt_info;
	wdt->wdd.ops = &intelce_wdt_ops;
	wdt->wdd.parent = &pdev->dev;
	wdt->wdd.min_timeout = INTELCE_WDT_MIN_TIMEOUT;
	wdt->wdd.max_timeout = INTELCE_WDT_MAX_TIMEOUT;
	wdt->wdd.timeout = INTELCE_WDT_DEF_TIMEOUT;

	watchdog_init_timeout(&wdt->wdd, 0, &pdev->dev);
	watchdog_set_drvdata(&wdt->wdd, wdt);
	watchdog_stop_on_reboot(&wdt->wdd);

	ret = watchdog_register_device(&wdt->wdd);
	if (ret)
		return ret;

	dev_info(&pdev->dev, "Intel CE watchdog registered (heartbeat=%us, 62.5MHz clock)\n",
		 wdt->wdd.timeout);
	return 0;
}

static void intelce_wdt_remove(struct pci_dev *pdev)
{
	struct intelce_wdt *wdt = pci_get_drvdata(pdev);

	watchdog_unregister_device(&wdt->wdd);
}

static const struct pci_device_id intelce_wdt_pci_ids[] = {
	{ PCI_DEVICE(PCI_VENDOR_ID_INTEL, PCI_DEVICE_ID_INTELCE_WDT) },
#ifdef CE_QEMU_TEST
	/* Offline-bind test entry: binds to QEMU's -device i82559er (MMIO
	 * BAR0, e1000-family model). Test builds only. */
	{ PCI_DEVICE(PCI_VENDOR_ID_INTEL, 0x1209) },
#endif
	{ }
};
MODULE_DEVICE_TABLE(pci, intelce_wdt_pci_ids);

static struct pci_driver intelce_wdt_driver = {
	.name		= "intelce_wdt",
	.id_table	= intelce_wdt_pci_ids,
	.probe		= intelce_wdt_probe,
	.remove		= intelce_wdt_remove,
};

module_pci_driver(intelce_wdt_driver);

MODULE_DESCRIPTION("Watchdog driver for the Intel CE53xx watchdog");
MODULE_AUTHOR("Intel Corporation (GPL drop, ported for the AS-202TE revival)");
MODULE_LICENSE("GPL v2");
