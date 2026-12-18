#!/usr/bin/env python3
# Inserts the P104-100 PCIe Gen2 keeper into NVIDIA kernel-open nv-pci.c.
# Usage: python3 patch_p104.py /path/to/kernel/nvidia/nv-pci.c
import re,sys
p=sys.argv[1]; s=open(p).read()
keeper = (
"/* --- P104-100 PCIe Gen2 keeper (local patch) --- */\n"
"static struct {\n"
"    struct pci_dev *dev;\n"
"    void __iomem *bar0;\n"
"    struct delayed_work work;\n"
"    bool active;\n"
"} nv_p104;\n\n"
"static void nv_p104_apply(void)\n"
"{\n"
"    void __iomem *b = nv_p104.bar0;\n"
"    struct pci_dev *dev = nv_p104.dev;\n"
"    struct pci_dev *br;\n"
"    u32 v; u16 w;\n"
"    if (!b || !dev) return;\n"
"    v = readl(b+0x8872C); writel((v & ~0xFu) | 0x6u, b+0x8872C);\n"
"    v = readl(b+0x2241C); writel(v | 0x81u, b+0x2241C);\n"
"    v = readl(b+0x8841C); writel(v & ~0x6000u, b+0x8841C);\n"
"    v = readl(b+0x8C2C0); writel(v & ~0x4u, b+0x8C2C0);\n"
"    v = readl(b+0x8C300); writel(v & ~0x10u, b+0x8C300);\n"
"    v = readl(b+0x8C040); writel((v & ~0xC0000u) | 0x40000u, b+0x8C040);\n"
"    v = readl(b+0x8C1C0); writel((v & ~0xF0000u) | 0x20000u, b+0x8C1C0);\n"
"    v = readl(b+0x88610); writel((v | 0x1u) & ~0x1000u, b+0x88610);\n"
"    pcie_capability_read_word(dev, PCI_EXP_LNKCTL2, &w);\n"
"    pcie_capability_write_word(dev, PCI_EXP_LNKCTL2, (w & ~0xFu) | 0x2u);\n"
"    br = dev->bus ? dev->bus->self : NULL;\n"
"    if (br) {\n"
"        pcie_capability_read_word(br, PCI_EXP_LNKCTL2, &w);\n"
"        pcie_capability_write_word(br, PCI_EXP_LNKCTL2, (w & ~0xFu) | 0x2u);\n"
"        pcie_capability_read_word(br, PCI_EXP_LNKCTL, &w);\n"
"        pcie_capability_write_word(br, PCI_EXP_LNKCTL, w | PCI_EXP_LNKCTL_RL);\n"
"    }\n"
"}\n\n"
"static void nv_p104_work(struct work_struct *ws)\n"
"{\n"
"    u16 sta = 0;\n"
"    if (!nv_p104.active || !nv_p104.dev) return;\n"
"    pcie_capability_read_word(nv_p104.dev, PCI_EXP_LNKSTA, &sta);\n"
"    if ((sta & PCI_EXP_LNKSTA_CLS) == 1)\n"
"        nv_p104_apply();\n"
"    if (nv_p104.active)\n"
"        schedule_delayed_work(&nv_p104.work, HZ/5);\n"
"}\n\n"
"static void nv_p104_start(struct pci_dev *pci_dev, nv_state_t *nv)\n"
"{\n"
"    if (pci_dev->vendor != 0x10de || pci_dev->device != 0x1b87) return;\n"
"    if (nv_p104.active) return;\n"
"    nv_p104.bar0 = ioremap(nv->regs->cpu_address, 0x90000);\n"
'    if (!nv_p104.bar0) { nv_printf(NV_DBG_ERRORS, "NVRM: P104 ioremap failed\\n"); return; }\n'
"    nv_p104.dev = pci_dev;\n"
"    nv_p104.active = true;\n"
"    INIT_DELAYED_WORK(&nv_p104.work, nv_p104_work);\n"
"    nv_p104_apply();\n"
"    schedule_delayed_work(&nv_p104.work, HZ/5);\n"
'    nv_printf(NV_DBG_ERRORS, "NVRM: P104-100 Gen2 keeper armed\\n");\n'
"}\n\n"
"static void nv_p104_stop(struct pci_dev *pci_dev)\n"
"{\n"
"    if (nv_p104.dev != pci_dev) return;\n"
"    nv_p104.active = false;\n"
"    cancel_delayed_work_sync(&nv_p104.work);\n"
"    if (nv_p104.bar0) iounmap(nv_p104.bar0);\n"
"    nv_p104.bar0 = NULL; nv_p104.dev = NULL;\n"
"}\n"
"/* --- end P104 keeper --- */\n\n"
)
anchor="/* find nvidia devices and set initial state */\nstatic int\nnv_pci_probe"
assert s.count(anchor)==1
s=s.replace(anchor, keeper+anchor)
a2="    pci_set_master(pci_dev);\n"
s=s.replace(a2, a2+"\n    nv_p104_start(pci_dev, nv);\n", 1)
m=re.search(r"nv_pci_remove\(struct pci_dev \*pci_dev\)\s*\{\s*\n", s)
s=s[:m.end()]+"    nv_p104_stop(pci_dev);\n"+s[m.end():]
open(p,"w").write(s); print("patched",p)
