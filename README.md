# P104-100 PCIe Gen2 Keeper (Linux, in-driver)

Unlocks and **holds** PCIe **Gen2 x4** on an NVIDIA **P104-100** mining GPU
(`10de:1b87`, Pascal GP104) on Linux, by patching the open NVIDIA kernel shim
so the driver itself re-asserts Gen2 whenever the closed RM core knocks the link
back to Gen1. No userspace daemon, no watchdog service, no sudoers.

Built for a Bazzite (Fedora atomic / rpm-ostree) retro-gaming appliance where a
P104-100 sits on a **Thunderbolt 3** eGPU bridge behind an Intel iGPU.

Measured: **~0.78/0.86 GB/s (Gen1) → ~1.4/1.7 GB/s (Gen2)**, sustained across
CUDA contexts (stock driver collapses back to Gen1 on the 2nd context).

## Why this is needed

The P104-100 boots pinned to Gen1 (`LNKCAP2 = 0x02`). The capability can be
unlocked at runtime via BAR0 register writes, but the **closed RM core rewrites
`0x8C040` (NV_XP_PL_LINK_CONFIG_0) back to Gen1 on every CUDA/graphics context
init**. The `RmForceEnableGen2` registry key alone is inconsistent. The only
reliable fix is to re-apply the unlock after each reset — done here *inside the
kernel module* via a device-gated workqueue, so it is invisible and permanent.

## How it works

`patch/patch_p104.py` inserts a small keeper into `kernel-open/nvidia/nv-pci.c`:

- `nv_p104_start()` — called from `nv_pci_probe()` after `pci_set_master`, only
  for `10de:1b87`. `ioremap`s BAR0, applies the unlock once, starts a workqueue.
- `nv_p104_apply()` — the verified register sequence (BAR0 + PCIe config
  LnkCtl2 TLS=2 on GPU and upstream bridge + bridge retrain).
- `nv_p104_work()` — every 200 ms, if `LnkSta` current speed is Gen1, re-apply.
- `nv_p104_stop()` — called from `nv_pci_remove()`; cancels work, `iounmap`s.

The register sequence (from the ElohimElElyon/p104-unlock-v3 methodology):

| Offset | Op |
|---|---|
| `0x8872C` | low4 = 6 (XVE_FUSE_OVERRIDE / CHANGE_SPEED_WIDTH) |
| `0x2241C` | `\|= 0x81` (NV_PTOP_FS4 live declaration) |
| `0x8841C` | `&= ~0x6000` (PRIV_MISC_1 GEN2_DIS=0) |
| `0x8C2C0` | `&= ~0x4` (PL_CYA_0) |
| `0x8C300` | `&= ~0x10` (PL_CYA_1) |
| `0x8C040` | SPEED[19:18]=1 → legal word `0x20045800` (5.0 GT/s) |
| `0x8C1C0` | LCTRL_2[19:16]=2 (target 5.0 GT/s) |
| `0x88610` | bit0=1, bit12=0 (VSEC_HIERARCHY) |
| cfg LnkCtl2 | TLS=2 on GPU + upstream bridge |
| cfg LnkCtl | Retrain Link (bit5) on bridge |

⚠️ A bad `0x8C040` value **drops the card and can hang the box** (recover: full
AC power-off ~30 s). Only `bit31=1&bit29=0` or `bit31=0&bit29=1` are legal.

## Repo layout

```
patch/patch_p104.py      regenerates the patch from a pristine nv-pci.c
patch/nv-pci.c.patch      the resulting unified diff (reference)
install/swap.sh           module swap (stock -> patched); boot AND hot-plug safe
install/p104-gen2-driver.service   systemd oneshot, ordered Before=cardwired
install/p104-gen2-rearm.service    udev-activated re-arm after eGPU hot-plug
install/99-p104-gen2.rules         udev rule: 10de:1b87 add -> rearm service
install/p104-gen2.conf    modprobe.d NVreg_RegistryDwords (belt-and-suspenders)
steam/P104-Offload/       Steam compat tool: offload to P104 in Desktop Mode only
```

## Build & install (Bazzite / rpm-ostree, Secure Boot OFF)

1. Add karg `iomem=relaxed` (needed to mmap BAR0 with the driver bound on a
   `CONFIG_IO_STRICT_DEVMEM=y` kernel): `rpm-ostree kargs --append=iomem=relaxed`.
2. Extract the akmod source tarball
   (`/usr/share/nvidia-*-kmod-*/*.tar.xz`), apply the patch, build:
   ```
   python3 patch_p104.py kernel/nvidia/nv-pci.c
   cd kernel && make -j"$(nproc)" modules SYSSRC=/lib/modules/$(uname -r)/build
   ```
   (Build in the **foreground** over SSH — logind kills a backgrounded build's
   scope on logout.)
3. Copy the built `nvidia.ko` to `/var/lib/p104/` (writable on ostree),
   `chcon -t modules_object_t` it, and note its `srcversion`.
4. Put `srcversion` into `swap.sh` (`OURS=`), install `swap.sh`,
   `p104-gen2-driver.service` (`systemctl enable`), and `p104-gen2.conf`.
   The module can't go in read-only `/usr/lib/modules`, and `systemd-udev`
   auto-loads the stock module by PCI modalias (ignoring `modprobe.d install`),
   so the service swaps it in at boot **before `cardwired.service`** grabs the GPU.

## Important caveats

- **A driver/kernel update wipes this.** The akmod re-extracts a pristine
  tarball and the built `.ko` is vermagic-locked to one kernel. On this
  appliance the OS is **frozen** (deployment pinned, auto-update timers
  masked/disabled) precisely to keep the driver non-upgradable. After any
  intentional update: re-run the build, re-copy, update `OURS=` in `swap.sh`.
- **Secure Boot must be OFF** (the built `.ko` is unsigned). To re-enable SB you
  must also sign this module.
- Verified only on P104-100 (`10de:1b87`) over a Titan Ridge TB3 bridge.
  Gen3 is **not** reachable on this card (endpoint clamps target to Gen2).

## Link width: x4 is physical, not a lock

Measured on the appliance (2026-12-17) — **x16 is not reachable and no register
unlock can change that.** The endpoint itself advertises four lanes:

```
03:00.0 (P104-100)  LnkCap: Speed 2.5GT/s, Width x4   <- endpoint caps at x4
00:07.0 (TB3 RP)    LnkCap: Width x4
02:01.0 (TB dn port) LnkCap: Speed 8GT/s, Width x4
nvidia-smi          pcie.link.width.max = 4
```

Width is negotiated against the link partner and bounded by physical lanes; the
fuse override in this patch only moves *speed*. Both ends advertise x4, the TB3
fabric tunnels PCIe at x4, and the UP Xtreme i11 has no x16 root port at all
(only the TB3 controller plus two narrow chipset ports). Note the bridges
advertise **Gen3 x4** while the endpoint clamps to Gen2 — the tunnel is not the
speed bottleneck, the mining card is. Getting past x4 requires a different host
board, not a different driver.

## Hot-plug

`nv_p104_start()` arms from `nv_pci_probe()`, so the keeper only arms if **our**
module is the one that binds the GPU. Two distinct failures were hit:

1. **Cold boot with the eGPU unplugged**: the NVIDIA module refuses to load with
   no supported device (`insmod: ... No such device`), the old boot-only
   `swap.sh` returned 1, and the unit latched `failed`. When the eGPU was later
   plugged in, udev's modalias match loaded the **stock** module -> Gen1 x4, at
   roughly half the bandwidth this patch exists to provide.
2. **Swapping with a live session**: KWin holds the P104 render node
   (`/dev/dri/renderD129`) for PRIME offload, pinning `nvidia_drm` (refcnt 1), so
   `modprobe -r` can never succeed while the desktop is up.

The fix, both handled in `swap.sh`:

- Exit 0 when no `10de:1b87` is on the bus, and when the patched module is
  already bound, so the unit is idempotent and never latches a failure.
- When the stock stack is held, **unbind the GPU at PCI level**
  (`/sys/bus/pci/drivers/nvidia/unbind`). The DRM node disappears, KWin releases
  it, refcnt drops to 0, and the swap proceeds **without restarting the user's
  graphical session**. Rebinds stock if anything goes wrong.
- `99-p104-gen2.rules` fires `p104-gen2-rearm.service` on device add, so plugging
  the eGPU in at runtime re-arms Gen2 automatically.

Verified end-to-end: forced the stock module back under a live Plasma session,
triggered a udev add, and the link auto-recovered to the keeper build and
Gen2 in 12 s (`LnkCap2: 2.5-5GT/s`, `LnkSta: 5GT/s`).

## Credits

Register methodology: ElohimElElyon/p104-unlock-v3-ubuntu,
UT8IFG/p104-100-unlock-linux, QuixiAI/nvdriver #168. This project moves that
work into the driver module for a permanent, daemon-free install.

## Why x16 is a dead end (research, 2026-12-17)

Two independent walls, either one sufficient:

**1. The card is wired x4.** GIGABYTE's launch coverage states GP104 silicon
supports PCIe 3.0 x16 but the card carries only x4 wiring behind an x16-*length*
connector; TechPowerUp lists it as PCIe 1.0 x4. Per `kagenouReal/P2UNLOCK`'s
component math, x16 would need **12 more lanes and 24 AC-coupling capacitors**
(0402) added to the PCB. "A physical x16 slot is not necessarily wired for x16."

**2. Width is a PHY strap, with no software entry.** `skbskhud/p104-unlock-v3`
(the source of this patch's register methodology) soldered the AC coupling caps
and ran an exhaustive 117-bit / 12.24M-sample register sweep:

- trained width stayed x4 in every sample; `0x8C080` always `0x0404`
- width registers (e.g. `0x88140`) sit behind a privilege gate -> `0xBADF5040`
- VBIOS analysis: "DevInit never writes width fields"
- verdict: "no software/firmware entry for width on this card; x4 comes from
  PHY/strap/board"
- 2026-11-01 hiatus notice: "physical x16 on the P104 is not achievable at this
  time"

**The circulating "x16 unlock" is a declaration only — no throughput gain.**
Their registers show `LNKCAP 0x00454D02` (declares maxwidth=16) against
`LNKSTA 0x00001042` (negotiated width **4**), with measured bandwidth
1.55/1.67 GB/s = plain Gen2 x4, not the ~6-8 GB/s x16 implies. P2UNLOCK states
it outright: the width commands "do not create physical lanes... This
declaration is not proof of a physical x16 connection."

**Do NOT apply the x16 declaration here.** It makes `LnkCap` report 16 while real
traffic stays x4, corrupting diagnostics for zero benefit.

The lone dissent, `WLE-SAP/p104-100-linux-x16` (Gen2 x16 via a P10xGen2 EFI
shim), publishes no lspci output and no bandwidth numbers — the repo ships no
benchmark — on one self-reported machine, and concedes other driver versions
reset width to x4. Absent a throughput measurement it is indistinguishable from
the same declaration artifact.

**Moot on this appliance regardless:** both x16 reports require the card in a
CPU-attached PEG x16 slot (`0000:00:01.0`), explicitly not a PCH slot. Here the
P104 sits at `03:00.0` behind a TB3 switch with every link in the chain measured
at x4, and the UP Xtreme i11 has no x16 root port at all. Gen2 x4 is the ceiling.

Sources: techpowerup.com/240000 (GIGABYTE P104-100 x4 wiring),
techpowerup.com/gpu-specs/p104-100.c2981, github.com/skbskhud/p104-unlock-v3,
github.com/kagenouReal/P2UNLOCK, github.com/WLE-SAP/p104-100-linux-x16
