// SPDX-License-Identifier: GPL-2.0
/*
 * SPI master driver for the Intel CE53xx serial-flash controller
 * (PCI 8086:08A0, BAR0 = CSR registers, BAR1 = XIP memory window).
 *
 * Port of the ASUSTOR GPL drop (asgpl/ADM3.0.0, linux-3.4.26
 * drivers/spi/ce5xx_spi_flash.c - original kept in reference-3.4-fork/)
 * to the modern spi_master transfer_one_message API.
 *
 * Scope, matching the ASUSTOR production flow (ASUSTOR_PATCH branch):
 * legacy 1-bit SPI mode, 3-byte addressing, CSR (PIO) transfers only -
 * the DMA/memory-window fast path is not implemented. The flash device
 * on chip select 0 is registered as board info for the standard
 * m25p80/spi-nor stack (S25FL129P1, 16 MiB, on the AS-202TE).
 */
#include <linux/module.h>
#include <linux/pci.h>
#include <linux/spi/spi.h>
#include <linux/io.h>

/* flash_platform_data (name string) - small, define it locally to avoid
 * depending on the platform_data header layout across kernel versions. */
struct flash_platform_data {
	char	*name;
};

#define PCI_DEVICE_ID_INTEL_CE_SFLASH	0x08a0
#define CE5300_SFLASH_REV_ID		0x00

/* CSR register offsets (BAR0) */
#define MODE_CONTL_REG			0x00
#define ADDR_SPLIT_REG			0x04
#define DATA_COMMAND_REG		0x0c

/* MODE_CONTL bits */
#define MODE_CONTL_CLK_RATIOR_SHIFT	0
#define MODE_CONTL_BOOT_MODE_DISABLE	~(1u << 4)
#define MODE_CONTL_SPI_UNIT_EN		(1u << 5)
#define MODE_CONTL_SS1_EN		(1u << 6)
#define MODE_CONTL_CMD_WIDTH_EQ_DATA	(0u << 9)
#define MODE_CONTL_SPI_WIDTH_1BIT	(1u << 10)
#define MODE_CONTL_N_ADDR_3BYTES	(3u << 12)
#define MODE_CONTL_N_ADDR_BYTES_MASK	(~(0xfu << 12))
#define MODE_CONTL_CS0_MODE_ENABLE	(1u << 16)
#define MODE_CONTL_CS1_MODE_ENABLE	(1u << 20)
#define MODE_CONTL_CS_TAR_SHIFT		24

/* DATA_COMMAND bits */
#define DCR_CS_HOLD			26
#define DCR_NBYTES			24
#define DCR_NBYTES_MAX			3

#define BITS_OF_BYTES(n)		(8 * (n))

struct ce5xx_sflash {
	void __iomem		*regs;
	struct spi_controller	*ctlr;
	struct spi_device	*flash;
};

/* Program up to 3 bytes: DATA_COMMAND = CS_HOLD | NBYTES | be24(data) */
static u32 ce5xx_unit_write(struct ce5xx_sflash *dev, const u8 *buf, size_t len)
{
	u32 data = 0;
	u8 *p = (u8 *)&data;
	size_t i;

	for (i = 0; i < len; i++)
		p[3 - i] = buf[i];			/* big-endian pack, low 3 bytes */
	writel((0x1u << DCR_CS_HOLD) | (len << DCR_NBYTES) | (data & 0x00ffffff),
	       dev->regs + DATA_COMMAND_REG);
	return len;
}

/* Read up to 3 bytes via CSR */
static u32 ce5xx_unit_read(struct ce5xx_sflash *dev, u8 *buf, size_t len)
{
	u32 read_data;
	u8 *p = (u8 *)&read_data;
	size_t i;

	writel((0x1u << DCR_CS_HOLD) | (len << DCR_NBYTES),
	       dev->regs + DATA_COMMAND_REG);
	read_data = readl(dev->regs + DATA_COMMAND_REG);
	read_data <<= BITS_OF_BYTES(4 - len);
	read_data = be32_to_cpu(read_data);
	for (i = 0; i < len; i++)
		buf[i] = p[3 - i];
	return len;
}

static u32 ce5xx_transmit(struct ce5xx_sflash *dev, const u8 *buf, size_t len)
{
	size_t done = 0;

	while (done < len) {
		size_t chunk = min_t(size_t, len - done, DCR_NBYTES_MAX);

		done += ce5xx_unit_write(dev, buf + done, chunk);
	}
	return done;
}

static u32 ce5xx_receive(struct ce5xx_sflash *dev, u8 *buf, size_t len)
{
	size_t done = 0;

	while (done < len) {
		size_t chunk = min_t(size_t, len - done, DCR_NBYTES_MAX);

		done += ce5xx_unit_read(dev, buf + done, chunk);
	}
	return done;
}

static void ce5xx_turn_off_chip_sel(struct ce5xx_sflash *dev)
{
	writel(0, dev->regs + DATA_COMMAND_REG);
}

static void ce5xx_cs_switch(struct ce5xx_sflash *dev, u8 chip_select)
{
	u32 mode = readl(dev->regs + MODE_CONTL_REG);

	if (chip_select == 0)
		mode |= MODE_CONTL_CS0_MODE_ENABLE;
	else
		mode &= ~MODE_CONTL_CS0_MODE_ENABLE;
	writel(mode, dev->regs + MODE_CONTL_REG);
}

static int ce5xx_transfer_one_message(struct spi_controller *ctlr,
				      struct spi_message *m)
{
	struct ce5xx_sflash *dev = spi_controller_get_devdata(ctlr);
	struct spi_transfer *t;

	ce5xx_turn_off_chip_sel(dev);
	list_for_each_entry(t, &m->transfers, transfer_list) {
		u32 actual = 0;

		ce5xx_cs_switch(dev, spi_get_chipselect(m->spi, 0));
		if (t->tx_buf)
			actual = ce5xx_transmit(dev, t->tx_buf, t->len);
		if (t->rx_buf)
			actual = ce5xx_receive(dev, t->rx_buf, t->len);
		m->actual_length += actual;
	}
	ce5xx_turn_off_chip_sel(dev);
	spi_finalize_current_message(ctlr);
	return 0;
}

/*
 * Default controller mode: clock ratio 1, legacy 1-bit SPI, 3-byte
 * addressing, both chip selects enabled, CS_TAR=4. The SPI IO unit must
 * already be enabled (it is set up by the BIOS/CEFDK before the kernel).
 */
static int ce5xx_setup(struct spi_device *spi)
{
	struct ce5xx_sflash *dev = spi_controller_get_devdata(spi->controller);
	u32 mode;

	mode = readl(dev->regs + MODE_CONTL_REG);
	if (!(mode & MODE_CONTL_SPI_UNIT_EN)) {
		dev_warn(&spi->dev, "SPI IO unit disabled by BIOS - bypassing setup\n");
		return 0;
	}
	mode = (mode >> 3 << 3) | (0x1 << MODE_CONTL_CLK_RATIOR_SHIFT);
	mode &= MODE_CONTL_BOOT_MODE_DISABLE;
	mode |= MODE_CONTL_SS1_EN;
	mode |= MODE_CONTL_CMD_WIDTH_EQ_DATA;
	mode |= MODE_CONTL_SPI_WIDTH_1BIT;
	mode &= MODE_CONTL_N_ADDR_BYTES_MASK;
	mode |= MODE_CONTL_N_ADDR_3BYTES;
	mode |= MODE_CONTL_CS0_MODE_ENABLE | MODE_CONTL_CS1_MODE_ENABLE;
	mode |= 0x4 << MODE_CONTL_CS_TAR_SHIFT;
	writel(mode, dev->regs + MODE_CONTL_REG);
	return 0;
}

static struct flash_platform_data ce5xx_flash_data = {
	.name = "s25fl129p1",
};

static struct spi_board_info ce5xx_flash_devices[] = {
	{
		.modalias = "m25p80",
		.platform_data = &ce5xx_flash_data,
		.chip_select = 0,
		.bus_num = 1,
	},
};

static int ce5xx_sflash_probe(struct pci_dev *pdev,
			      const struct pci_device_id *ent)
{
	struct spi_controller *ctlr;
	struct ce5xx_sflash *dev;
	int ret;

	ret = pcim_enable_device(pdev);
	if (ret)
		return ret;

	ctlr = devm_spi_alloc_host(&pdev->dev, sizeof(*dev));
	if (!ctlr)
		return -ENOMEM;
	dev = spi_controller_get_devdata(ctlr);
	dev->ctlr = ctlr;

	ret = pcim_iomap_regions(pdev, BIT(0), "ce5xx_sflash");
	if (ret)
		return ret;
	dev->regs = pcim_iomap_table(pdev)[0];
	if (!dev->regs)
		return -ENOMEM;
	/* BAR1 (XIP window) reserved but unused in CSR-only mode */
	pci_request_region(pdev, 1, "ce5xx_sflash_mem");

	ctlr->bus_num = 1;			/* matches the flash board info */
	ctlr->num_chipselect = 2;
	ctlr->mode_bits = SPI_MODE_0;
	ctlr->setup = ce5xx_setup;
	ctlr->transfer_one_message = ce5xx_transfer_one_message;

	pci_set_drvdata(pdev, dev);

	ret = spi_register_controller(ctlr);
	if (ret)
		return ret;

	/* spi_register_board_info() is not exported to modules on modern
	 * kernels - instantiate the flash device explicitly instead. */
	dev->flash = spi_new_device(ctlr, &ce5xx_flash_devices[0]);
	if (!dev->flash) {
		dev_err(&pdev->dev, "failed to instantiate the flash device\n");
		spi_unregister_controller(ctlr);
		return -ENODEV;
	}

	dev_info(&pdev->dev, "CE53xx serial-flash controller: csr @%pR, legacy mode\n",
		 &pdev->resource[0]);
	return 0;
}

static void ce5xx_sflash_remove(struct pci_dev *pdev)
{
	struct ce5xx_sflash *dev = pci_get_drvdata(pdev);

	if (dev->flash)
		spi_unregister_device(dev->flash);
	pci_release_region(pdev, 1);
}

static const struct pci_device_id ce5xx_sflash_pci_ids[] = {
	{ PCI_DEVICE(PCI_VENDOR_ID_INTEL, PCI_DEVICE_ID_INTEL_CE_SFLASH) },
#ifdef CE_QEMU_TEST
	/* Offline-bind test entry: binds to QEMU's -device e1000e (MMIO
	 * BAR0). Test builds only. */
	{ PCI_DEVICE(PCI_VENDOR_ID_INTEL, 0x10d3) },
#endif
	{ }
};
MODULE_DEVICE_TABLE(pci, ce5xx_sflash_pci_ids);

static struct pci_driver ce5xx_sflash_driver = {
	.name		= "ce5xx_sflash",
	.id_table	= ce5xx_sflash_pci_ids,
	.probe		= ce5xx_sflash_probe,
	.remove		= ce5xx_sflash_remove,
};

module_pci_driver(ce5xx_sflash_driver);

MODULE_DESCRIPTION("SPI master driver for the Intel CE53xx serial-flash controller");
MODULE_AUTHOR("Intel Corporation (GPL drop, ported for the AS-202TE revival)");
MODULE_LICENSE("GPL v2");
