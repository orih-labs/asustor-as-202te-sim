// SPDX-License-Identifier: GPL-2.0
/*
 * GPIO driver for the Intel CE53xx public GPIO controller (PCI 8086:2e67).
 *
 * Port of the ASUSTOR GPL drop (asgpl/ADM3.0.0, linux-3.4.26
 * drivers/gpio/{intelce-gpio,ce4100-gpio,ce5300-gpio}.c - originals kept in
 * reference-3.4-fork/) to the modern gpiolib API, reduced to the CE5300
 * banks and stripped of IRQ/power-management support: this driver exists
 * for the AS-202TE LEDs (via the GPIO map extracted from asleddrv.ko) and
 * the board buttons (GPIO 11/13/14, polled by gpio-keys-polled).
 *
 * Hardware model (CE5300): BAR0 holds four 0x20-strided banks of 32 GPIOs;
 * each bank has OUT(0x00), OUT_EN(0x04, 1=output), INPUT(0x08) and a
 * global MUX_CTL(0x1c) for alternate-function selection.
 *
 * Upstream: Intel Corporation, 2010/2012 (GPL-2.0 in the ASUSTOR drop).
 */
#include <linux/module.h>
#include <linux/pci.h>
#include <linux/gpio/driver.h>
#include <linux/io.h>
#include <linux/spinlock.h>

#define PCI_DEVICE_ID_INTEL_CE_GPIO	0x2e67

#define CE5300_PUB_GPIOS_PER_BANK	32
#define CE5300_PUB_GPIO_BANKS		4

/* per-bank register offsets (bank stride 0x20) */
#define GPIO_OUT			0x00
#define GPIO_OUT_EN			0x04
#define GPIO_INPUT			0x08

struct intelce_gpio_bank {
	void __iomem		*regs;
	spinlock_t		lock;
	struct gpio_chip	gc;
};

static int intelce_gpio_get(struct gpio_chip *gc, unsigned offset)
{
	struct intelce_gpio_bank *bank = gpiochip_get_data(gc);

	return (readl(bank->regs + GPIO_INPUT) >> offset) & 0x1;
}

static int intelce_gpio_set(struct gpio_chip *gc, unsigned offset, int value)
{
	struct intelce_gpio_bank *bank = gpiochip_get_data(gc);
	unsigned long flags;
	u32 reg;

	spin_lock_irqsave(&bank->lock, flags);
	reg = readl(bank->regs + GPIO_OUT);
	if (value)
		reg |= BIT(offset);
	else
		reg &= ~BIT(offset);
	writel(reg, bank->regs + GPIO_OUT);
	spin_unlock_irqrestore(&bank->lock, flags);
	return 0;
}

static int intelce_gpio_direction_input(struct gpio_chip *gc, unsigned offset)
{
	struct intelce_gpio_bank *bank = gpiochip_get_data(gc);
	unsigned long flags;
	u32 reg;

	spin_lock_irqsave(&bank->lock, flags);
	reg = readl(bank->regs + GPIO_OUT_EN);
	reg &= ~BIT(offset);			/* OUT_EN: 1 = output */
	writel(reg, bank->regs + GPIO_OUT_EN);
	spin_unlock_irqrestore(&bank->lock, flags);
	return 0;
}

static int intelce_gpio_direction_output(struct gpio_chip *gc, unsigned offset,
					 int value)
{
	struct intelce_gpio_bank *bank = gpiochip_get_data(gc);
	unsigned long flags;
	u32 reg;

	spin_lock_irqsave(&bank->lock, flags);
	reg = readl(bank->regs + GPIO_OUT);
	if (value)
		reg |= BIT(offset);
	else
		reg &= ~BIT(offset);
	writel(reg, bank->regs + GPIO_OUT);

	reg = readl(bank->regs + GPIO_OUT_EN);
	reg |= BIT(offset);
	writel(reg, bank->regs + GPIO_OUT_EN);
	spin_unlock_irqrestore(&bank->lock, flags);
	return 0;
}

static int intelce_gpio_probe(struct pci_dev *pdev,
			      const struct pci_device_id *ent)
{
	struct intelce_gpio_bank *banks;
	void __iomem *regs;
	int i, ret;

	ret = pcim_enable_device(pdev);
	if (ret)
		return ret;

	ret = pcim_iomap_regions(pdev, BIT(0), "intelce_gpio");
	if (ret)
		return ret;
	regs = pcim_iomap_table(pdev)[0];
	if (!regs)
		return -ENOMEM;

	banks = devm_kcalloc(&pdev->dev, CE5300_PUB_GPIO_BANKS,
			     sizeof(*banks), GFP_KERNEL);
	if (!banks)
		return -ENOMEM;

	for (i = 0; i < CE5300_PUB_GPIO_BANKS; i++) {
		struct intelce_gpio_bank *bank = &banks[i];
		struct gpio_chip *gc = &bank->gc;

		bank->regs = regs + 0x20 * i;
		spin_lock_init(&bank->lock);

		gc->label = devm_kasprintf(&pdev->dev, GFP_KERNEL,
					   "intelce_gpio_bank%d", i);
		if (!gc->label)
			return -ENOMEM;
		gc->owner = THIS_MODULE;
		gc->parent = &pdev->dev;
		gc->ngpio = CE5300_PUB_GPIOS_PER_BANK;
		gc->base = -1;			/* dynamic base */
		gc->get = intelce_gpio_get;
		gc->set = intelce_gpio_set;
		gc->direction_input = intelce_gpio_direction_input;
		gc->direction_output = intelce_gpio_direction_output;
		gc->can_sleep = false;

		ret = gpiochip_add_data(gc, bank);
		if (ret) {
			dev_err(&pdev->dev, "gpio bank %d registration failed\n", i);
			goto err_remove;
		}
	}

	pci_set_drvdata(pdev, banks);
	dev_info(&pdev->dev, "CE5300 GPIO controller: %d banks x %d gpios\n",
		 CE5300_PUB_GPIO_BANKS, CE5300_PUB_GPIOS_PER_BANK);
	return 0;

err_remove:
	while (--i >= 0)
		gpiochip_remove(&banks[i].gc);
	return ret;
}

static void intelce_gpio_remove(struct pci_dev *pdev)
{
	struct intelce_gpio_bank *banks = pci_get_drvdata(pdev);
	int i;

	for (i = 0; i < CE5300_PUB_GPIO_BANKS; i++)
		gpiochip_remove(&banks[i].gc);
}

static const struct pci_device_id intelce_gpio_pci_ids[] = {
	{ PCI_DEVICE(PCI_VENDOR_ID_INTEL, PCI_DEVICE_ID_INTEL_CE_GPIO) },
#ifdef CE_QEMU_TEST
	/* Offline-bind test entry: binds to QEMU's -device e1000 (MMIO
	 * BAR0) so the probe/register path is exercised without the CE53xx
	 * hardware. Test builds only - production builds do not carry this
	 * entry. */
	{ PCI_DEVICE(PCI_VENDOR_ID_INTEL, 0x100e) },
#endif
	{ }
};
MODULE_DEVICE_TABLE(pci, intelce_gpio_pci_ids);

static struct pci_driver intelce_gpio_driver = {
	.name		= "intelce_gpio",
	.id_table	= intelce_gpio_pci_ids,
	.probe		= intelce_gpio_probe,
	.remove		= intelce_gpio_remove,
};

module_pci_driver(intelce_gpio_driver);

MODULE_DESCRIPTION("GPIO driver for the Intel CE53xx public GPIO controller");
MODULE_AUTHOR("Intel Corporation (GPL drop, ported for the AS-202TE revival)");
MODULE_LICENSE("GPL v2");
