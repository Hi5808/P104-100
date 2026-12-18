#!/usr/bin/bash
# P104-100 Gen2 keeper: ensure the PATCHED nvidia module is the one bound to the
# GPU, so nv_pci_probe() -> nv_p104_start() arms the in-driver Gen2 keeper.
#
# Safe to run at boot (cold-plug) AND from udev when the eGPU appears
# (hot-plug). Exits 0 whenever there is nothing to do, so systemd never
# latches a failed state on a box that boots without the eGPU attached.
set -u

OURS=47568A9C933021ADAFDB3D6
KO=/var/lib/p104/nvidia.ko
DEV=10de:1b87
log() { echo "p104-gen2: $*"; }

# 1. No P104 on the bus? Nothing to arm. Not an error: the eGPU is just unplugged.
if ! /usr/sbin/lspci -nn -d "$DEV" 2>/dev/null | grep -q .; then
  log "no $DEV present, nothing to do"
  exit 0
fi

# 2. Already running our module? The in-driver keeper is live; leave it alone.
cur=$(cat /sys/module/nvidia/srcversion 2>/dev/null || true)
if [ "$cur" = "$OURS" ]; then
  log "patched module already bound ($cur)"
  exit 0
fi
log "stock module bound (${cur:-none}), swapping in keeper build"

[ -f "$KO" ] || { log "ERROR: $KO missing"; exit 0; }

# 3. Drop the stock stack. Two obstacles, in order:
#    (a) on hot-plug udev may still be binding the GPU, holding a brief refcount;
#    (b) KWin opens the P104 render node (/dev/dri/renderD129) for PRIME offload
#        and pins nvidia_drm for as long as the session lives. Unbinding the GPU
#        at PCI level makes that node disappear, KWin lets go, refcnt -> 0, and
#        we avoid restarting the user's graphical session.
BDF=$(/usr/sbin/lspci -D -nn -d "$DEV" | awk '{print $1}' | head -1)
UNBOUND=0

unload() {
  for i in 1 2 3 4 5; do
    /usr/sbin/modprobe -r nvidia_drm nvidia_modeset nvidia_uvm nvidia 2>/dev/null
    [ -z "$(cat /sys/module/nvidia/srcversion 2>/dev/null || true)" ] && return 0
    sleep 1
  done
  return 1
}

if ! unload; then
  log "stock nvidia held (compositor has the render node); unbinding $BDF"
  if [ -n "$BDF" ] && [ -e "/sys/bus/pci/drivers/nvidia/$BDF" ]; then
    echo "$BDF" > /sys/bus/pci/drivers/nvidia/unbind 2>/dev/null && UNBOUND=1
    sleep 2
  fi
  if ! unload; then
    log "ERROR: could not unload stock nvidia; restoring"
    [ "$UNBOUND" = 1 ] && echo "$BDF" > /sys/bus/pci/drivers/nvidia/bind 2>/dev/null
    exit 0
  fi
fi

# 4. Insert ours. Probe runs here with the device present -> keeper arms.
if ! /usr/sbin/insmod "$KO" \
      NVreg_PreserveVideoMemoryAllocations=1 \
      NVreg_TemporaryFilePath=/var/tmp; then
  log "ERROR: insmod of keeper build failed; restoring stock"
  /usr/sbin/modprobe nvidia
  [ "$UNBOUND" = 1 ] && [ ! -e "/sys/bus/pci/drivers/nvidia/$BDF" ] && \
    echo "$BDF" > /sys/bus/pci/drivers/nvidia/bind 2>/dev/null
  exit 0
fi
/usr/sbin/modprobe nvidia_uvm
/usr/sbin/modprobe nvidia_modeset
/usr/sbin/modprobe nvidia_drm

# 5. Report the negotiated link so the journal records whether Gen2 took.
sleep 1
sta=$(/usr/sbin/lspci -vv -s "$BDF" 2>/dev/null | grep -m1 "LnkSta:" | tr -s ' \t' ' ')
log "armed;$BDF $sta"
exit 0
