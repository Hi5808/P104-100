# P104-100 — complete capability map

Full dissection of the P104-100 as installed in the UP Xtreme i11 retro box.
Everything below marked **measured** was read off this card; everything marked
**untested** is explicitly not yet verified, so it can be told apart at a glance.

Silicon: Pascal GP104, PCI `10de:1b87` rev a1, VBIOS 86.04.7A.00.19,
part 1B87-100-A1, driver 580.196.07 / CUDA 13.0, compute capability 6.1.

---

## 1. What the card CAN do

### 1.1 General compute — the card's real strength (measured)

| Capability | Figure | Note |
|---|---|---|
| CUDA cores | 1920 (15 SM × 128) | GTX-1070-class |
| FP32 | **6.01 TFLOPS** | **cuBLAS SGEMM**, ~82% of 7.3 theoretical |
| FP32 (hand PTX) | 4.27 TFLOPS | microbenchmark floor, superseded by cuBLAS |
| **FP16** | **0.11 TFLOPS** | **measured** — exactly the 1/64 Pascal rate. Useless. |
| **FP64** | **0.216 TFLOPS** | measured; device reports fp32:fp64 = 1:32 |
| INT8 (DP4A) | **17.1 TOPS** | measured, ~59% of ~29 theoretical |
| Memory bandwidth | **~288 GB/s** | D2D counting read+write traffic: **~90% of 320 theoretical** |
| Usable VRAM | **7936 MiB** | of 8109 MiB reported |
| VRAM | 8 GB GDDR5X, 256-bit, 2 MB L2 | fits 7B-class INT8/INT4 models |
| Clocks at full boost | 1911 MHz core / 5005 MHz mem | verified P0 state |
| Copy engines | 2 DMA | overlap H2D/D2H with compute |
| Async compute queues | 8 | |

**cuBLAS confirmed the earlier figures were a floor, not a ceiling** (probe run
2026-12-17, `nvcc -arch=sm_61`, CUDA 12.6.3):

```
SGEMM N=2048   5.87 TFLOPS      HGEMM N=4096  0.11 TFLOPS   DGEMM N=2048  0.212 TFLOPS
SGEMM N=4096   6.01 TFLOPS      HGEMM N=8192  0.11 TFLOPS   DGEMM N=4096  0.216 TFLOPS
SGEMM N=8192   5.85 TFLOPS
```

FP32 rose from 4.27 to **6.01 TFLOPS** (+41%) — the hand-written PTX really was
leaving ~40% on the table. Memory bandwidth likewise: the D2D copy moves the
buffer twice (one read + one write), so the honest DRAM figure is **~288 GB/s,
about 90% of the 320 GB/s theoretical** — the memory subsystem is healthy, not
the ~56% the one-way reading suggested.

**FP16 is now measured, not merely spec'd: 0.11 TFLOPS**, which is 7.3/64 to
three digits — an exact match for the 1/64 Pascal rate, and **53× slower than
FP32**. Never run half precision on this card. FP64 lands at 1/32 as the device
attribute advertises.

Peak during the GEMM probe: 123.8 W, 1911 MHz, **34 °C**.

Device feature bits (verified): `ECC=0`, `unifiedAddressing=1`, `managedMem=1`,
**`concurrentManagedAccess=1`** (so managed-memory oversubscription past 8 GB is
available), `computePreemption=1`, `cooperativeLaunch=1`, `concurrentKernels=1`,
`hostRegister=1`, `globalL1=1`, 2 copy engines, `maxBlocksPerSM=32`,
`maxThreadsPerBlock=1024`, 48 KiB shared/block and 96 KiB shared/SM, 2 MiB L2.
Also GPUDirect-RDMA.

### PCIe transfer bandwidth — and a direction asymmetry

Measured over the Gen2 x4 link (16/64/256 MiB, 20 iterations):

| Direction | Bandwidth |
|---|---|
| H2D pinned | 1.42 GB/s |
| **D2H pinned** | **1.71 GB/s** |
| H2D pageable | 1.41 GB/s |

Two things worth noting. **Device-to-host is ~20% faster than host-to-device**,
consistently across sizes. And **pinning buys nothing on H2D** (1.42 vs 1.41),
which is unusual — normally pinned transfers win decisively. Both are likely
artefacts of the Thunderbolt tunnel rather than the GPU. Small transfers warm up
slowly (16 MiB H2D pinned measured only 0.93 GB/s).

### 1.2 Graphics (measured)

- **Vulkan 1.4.312**: queue families = 16× graphics+compute+transfer,
  2× transfer-only (DMA), 8× compute-only.
- **OpenGL**: works via render offload (glxgears 126 fps).
- **Render offload** (reverse PRIME) to the Intel iGPU's display: works.

### 1.3 Power / thermal (measured)

Default limit 180 W, adjustable **90–217 W**. Idle 38 °C, thermal slowdown
93 °C, shutdown 96 °C, fan functional. Under a 100%-util compute load it draws
only ~72 W, and under a stalled game load ~51 W.

---

## 2. What the card CANNOT do — fused off in silicon

These are not driver or configuration problems. They are dead at the hardware
level and no software can recover them.

| Feature | Status | Evidence |
|---|---|---|
| **Display outputs** | **DEAD** | "Display Attached: No"; no connectors |
| **NVENC** (H.264/HEVC encode) | **DEAD** | `NvEncOpenEncodeSessionEx` = 2, UNSUPPORTED_DEVICE |
| **NVDEC** (hardware decode) | **DEAD** | NVDECs=0; supported=0 for *every* codec — H264, HEVC, VP9, AV1, MPEG, JPEG |
| **Vulkan Video** | absent | Pascal predates the extension |
| **FP16** | useless | 1/64 rate on Pascal — not a bug, the architecture |
| **NvFBC** | **untested**, likely gated | lib present but X11-only; image is Wayland-only (no Xorg binary at all), and it is historically Quadro-locked |
| **MIG / partitioning** | absent | Pascal has no MIG |

**Consequence:** this card can never be a video transcode box, a Jellyfin/Plex
decode accelerator, a streaming host, or a display adapter. Rule those out
permanently.

---

## 3. The one real bottleneck: the link

| Property | Value |
|---|---|
| Native link | Gen1 x4 (endpoint `LnkCap`: Speed 2.5GT/s, **Width x4**) |
| With the keeper | **Gen2 x4**, ~1.4–1.7 GB/s |
| BAR1 aperture | **256 MB** only, no Resizable BAR |
| Topology here | `03:00.0`, behind a Thunderbolt 3 switch; every link in the chain is x4 |

Gen3 is clamped by the endpoint; x16 is physically impossible (see README).
The narrow link plus the tiny BAR1 window is what stalls frame copy-back.

**This is why the card is compute-first:** compute loads upload once and churn
for a long time, so a narrow link barely matters. Presenting frames crosses the
link *every frame*, so it matters enormously.

---

## 4. Gaming: the rule that follows from the hardware

- **Native Vulkan / OpenGL / native-Linux / light-2D → smooth.** DOOM
  2016/Eternal/Dark Ages, Wolfenstein II, RDR2 (Vulkan), BG3 (Vulkan renderer),
  No Man's Sky, CS2/Dota2/TF2/Portal/L4D2, and **every emulator** —
  Dolphin, PCSX2, Duckstation, PPSSPP, Flycast, RetroArch.
- **DXVK/VKD3D D3D11/D3D12 at high FPS → reverse-PRIME bound, ~13 fps.**
  MK11 measured at 13 fps / 74 ms with the GPU at 98% util but only 52 W —
  shader cores pegged but idle, stalling on the cross-GPU present.
- Per title: if the game offers a native Vulkan/OpenGL renderer, selecting it
  moves it from the bad column to the good one.
- Anti-cheat titles (Apex, Naraka) won't launch at all — that is EAC on Linux,
  nothing to do with this GPU.

---

## 5. Maximizing utilization

The card is **idle almost all the time** — the box is a console, and even when
gaming it only ever uses the render path. The compute silicon is the asset
going to waste.

**Best second life, in order of value:**

1. **INT8/INT4 LLM inference node.** 17.1 TOPS and 8 GB VRAM fit a 7B-class
   quantized model. This is the single highest-value use of otherwise-idle
   silicon, and it is nearly link-insensitive.
2. **General CUDA compute** — batch jobs, vision inference, anything that
   uploads once and computes for a while.
3. **OpenGL / native-Vulkan game offload** — already working, keep it.
4. Mining, if ever wanted (what the card was built for).

**Required first step:** there is no `nvcc`/cuBLAS/cuDNN on the Bazzite image —
the benchmarks above had to be run through the driver API with hand-written
sm_61 PTX. Either layer `cuda-toolkit` via rpm-ostree, or run workloads in a
CUDA container. Until then the card is stuck at microbenchmark throughput.

**Hard safety rule (learned the hard way):** never run CUDA on the P104 while a
game is live on it. The collision froze MK11 and wedged Big Picture into a
black-screen "ABORT GAME" state recoverable only by reboot. Compute and gaming
must be mutually exclusive — gate them.

**Also:** Steam's `fossilize_replay` re-runs shader pre-compile on the P104 at
~84% util / 48 W after every reboot or driver change. Kill `fossilize_rep`
before any benchmark, or it silently steals the card.

---

## 5b. Inference benchmark — MEASURED 2026-12-17

Qwen2.5-7B-Instruct **Q4_K_M** (4.36 GiB, 7.62 B params) via llama.cpp built for
`sm_61`, run in a CUDA 12.6 container against the host driver (580.196.07).
No `rpm-ostree` layering — the pinned keeper driver is untouched.

| Test | P104-100 (`-ngl 99`) | CPU only (`-ngl 0`) | Speedup |
|---|---|---|---|
| Token generation (tg128) | **38.22 ± 0.08 t/s** | 6.27 ± 0.19 t/s | **6.1×** |
| Prompt processing (pp512) | **691.71 ± 2.88 t/s** | 144.44 ± 0.07 t/s | 4.8× |

**The 6.1× generation speedup tracks the ~5.2× memory-bandwidth ratio over the
iGPU/system DDR, not the ~2.6× FLOPS ratio** — confirming token generation is
bandwidth-bound, which is exactly the workload this card is still good at.

**The Gen2 x4 link barely matters here.** Weights live in VRAM and are read by
the GPU's own 178 GB/s bus; the PCIe link only carries prompt tokens and logits.
That is the whole reason a fused, link-starved mining card is still a strong
inference node while being a poor DXVK gaming card.

38 t/s on a 7B is comfortably faster than reading speed — this is a genuinely
usable local-LLM node, not a curiosity.

### 12B Q4 also fits — 23.6 t/s (2026-12-17)

Mistral-Nemo-Instruct-2407 **Q4_K_M** (6.96 GiB, 12.25 B params), full offload:

| | 7B Q4 | **12B Q4** | CPU (12B) |
|---|---|---|---|
| tg128 | 38.22 t/s | **23.56 ± 0.02 t/s** | 4.00 t/s |
| pp512 | 691.7 t/s | **406.20 ± 2.29 t/s** | 84.9 t/s |

Peak VRAM **7263 MiB of 8109**, peak power 182 W, 5.9x faster than CPU.

**Scaling confirms the bandwidth bound a third time:** 38.22 -> 23.56 t/s is
0.62x throughput for 1.61x the parameters — almost exactly inverse (1/1.61 =
0.62). Generation rate tracks bytes-per-token against the 178 GB/s bus.

**Practical VRAM wall:** 12B Q4_K_M leaves only ~846 MiB headroom, so a true 13B
at Q4_K_M (~7.87 GiB) will not fit with compute buffers. **~12B is the ceiling
at Q4** on this card.

### GOTCHA: llama.cpp fused RMS-norm crashes on Pascal

A >=12B model on sm_61 dies with:

```
CUDA error: too many resources requested for launch
  ggml_cuda_op_rms_norm_fused  <-  ggml_cuda_try_fuse
```

This is **not** OOM — the weights load fine (7263/8109 MiB) and it is not flash
attention either (FA works on Pascal and is slightly *faster*: 23.56 vs 22.16).
The fused RMS-norm kernel's launch config scales with `n_embd` and exceeds
sm_61 limits: Nemo's 5120 fails, Qwen2.5-7B's 3584 passes.

**Fix: `GGML_CUDA_DISABLE_FUSION=1`** — avoids the crash entirely. (No fused-path
baseline exists on the same model, so the cost of disabling fusion is unmeasured
here; the 23.56 t/s figure above is *with* fusion disabled.)

Upstream does not guard the fusion path for Pascal, so any P40 / P100 / 1080 Ti
/ P104 user running a large-`n_embd` model hits this, and the error message
invites misreading it as a VRAM limit.

Tracked upstream as **ggml-org/llama.cpp#34949** (filed 2026-12-16 against a
GP102 / P102-100). Our GP104 data was added there: it reproduces from a
from-source CUDA 12.6 build (ruling out LM Studio packaging and the CUDA 11
runtime), and Mistral-Nemo — plain dense attention at `hidden_size = 5120` —
isolates hidden_size as sufficient, separating it from the Gated DeltaNet
confound in the original report.

### Power limit is a dead lever (tested 2026-12-17)

Raising the limit from the 180 W default to the **217 W maximum** changed
nothing:

| | 180 W | 217 W |
|---|---|---|
| tg128 | 38.22 ± 0.08 t/s | 38.25 ± 0.05 t/s |
| pp512 | 691.71 ± 2.88 t/s | 691.74 ± 2.79 t/s |

Telemetry sampled *during* the run explains why — the card is **clock-limited,
not power-limited**:

```
avg_power=142.8W  PEAK=183.6W  avg_sm=1911MHz  avg_mem=5005MHz
max_temp=38C      throttle reasons: (none)
```

It sits pinned at its **top boost bin** (1911 MHz) the whole time, and
`SUPPORTED_CLOCKS` offers no higher graphics bin and only a **single** memory
clock (5005 MHz). Extra watts have nowhere to go. Thermals are irrelevant here
(38 °C against a 93 °C slowdown point).

Note this also corrects the earlier "full boost at 72 W" figure, which came from
a non-saturating PTX microbenchmark: real inference draws ~143 W average and
peaks at ~184 W, already brushing the stock cap.

Since generation is bandwidth-bound, the only remaining lever would be a
*memory* overclock — but `nvidia-smi` exposes one memory clock so `-ac` cannot
raise it, and coolbits/`nvidia-settings` is X11-only on this Wayland-only image.
**38 t/s is a silicon-bin ceiling, not a tuning problem.**

### Measured defaults — use these (`inference/p104-llm.sh`)

Context-depth sweep (7B, f16 KV) and the KV-quantization result:

| Depth | tg128 f16 | tg128 q8_0 |
|---|---|---|
| 0 | 38.23 t/s | — |
| 2k | 35.07 | — |
| 8k | 28.42 | — |
| 16k | 22.49 | — |
| 32k | 15.69 | **19.67** |
| 64k | (would not fit) | **13.69** (q4_0) |

Prefill degrades far harder than generation: pp512 goes 671 -> 378 @ 8k ->
**161.68 @ 32k** (24%). Long-context *prompt ingestion* is this card's weak
spot, not its token output.

**`q8_0` KV is 25% FASTER than f16 at depth, not slower.** On a bandwidth-bound
card, quantized KV cuts the bytes read per token, so it wins on speed *and*
memory — not the usual trade. `q4_0` reaches **65536** depth at 13.69 t/s, still
beating f16 at half that depth.

Prefill batch saturates at 512 (599 / 624 / 624 t/s for `-b` 128 / 512 / 2048).

Peak VRAM across the whole sweep was only **6409 MiB of 8109** — even 64k with
quantized KV never approached the wall.

So the standing configuration is **`-fa 1 -ctk q8_0 -ctv q8_0 -b 512 -ngl 99`**
with `GGML_CUDA_DISABLE_FUSION=1`, which is what `inference/p104-llm.sh` sets.

### Batching is a 6-8x lever (measured 2026-12-17)

`llama-batched-bench`, 512-token prompts + 128-token generations, q8_0 KV:

**7B Q4_K_M**

| Concurrent | Gen t/s | Total t/s |
|---|---|---|
| 1 | 37.20 | 152.45 |
| 2 | 69.82 | 249.56 |
| 4 | 93.17 | 304.19 |
| 8 | 108.16 | 334.02 |
| 16 | 227.26 | 484.25 |
| **32** | **307.65** | **544.89** |

**12B Q4_K_M** (fits only with quantized KV — see below)

| Concurrent | Gen t/s | Total t/s |
|---|---|---|
| 1 | 22.50 | 91.47 |
| 2 | 42.49 | 149.34 |
| 4 | 61.04 | 189.87 |
| 8 | 73.14 | 211.87 |

**This changes what the card is.** As a single-user chat device it is a 38 t/s
box; as a multi-client server it is a **~300-550 t/s box**. Scaling is near
linear to 16 concurrent, then knees — 16->32 bought only 1.35x for 2x the
sequences. Prefill is already saturated at batch 1 and stays flat (~675-700 t/s
on 7B, ~400 t/s on 12B) regardless of concurrency.

**q8_0 KV is load-bearing, not an optimisation.** The 12B concurrency run with
f16 KV died with `cudaMalloc failed: out of memory` allocating 1280 MiB. With
q8_0 KV the same run completes at **7827 MiB of 7936 usable** — about 100 MiB of
headroom. Quantized KV is the difference between a working 12B server and no
12B server at all on this card.

### 27B: not viable in any configuration (tested 2026-12-17)

gemma-2-27b-it Q4_K_M (15.50 GiB, 27.23 B) against 7936 MiB usable — ~2x
oversubscribed. Three approaches, q8_0 KV throughout:

| Config | pp128 | **tg32** |
|---|---|---|
| **Unified memory `-ngl 99`** | 5.43 t/s | **0.04 t/s** |
| Partial offload `-ngl 12` | 13.62 | 2.20 |
| **Partial offload `-ngl 18`** | **16.34** | **2.55** |
| Partial offload `-ngl 24` | — | **OOM** (8395 MiB alloc failed) |
| CPU only `-ngl 0` | 10.82 | 1.63 |

**Managed-memory oversubscription is real but worthless here: 0.04 t/s = 25
seconds per token**, i.e. **41x slower than not using the GPU at all** and 64x
slower than partial offload. No crash, no OOM — `concurrentManagedAccess=1` does
what it claims; the performance is simply unusable.

The arithmetic is unforgiving: one token touches all 15.5 GiB of weights, and at
the measured 1.42 GB/s H2D that is ~11 s/token *before* page-fault granularity
and the 256 MiB BAR1 aperture. Oversubscription converts a bandwidth-bound
workload into a PCIe-bound one, and the PCIe is this card's single worst
attribute.

**Partial offload is the right approach and still insufficient**: the best case
(`-ngl 18`) beats CPU-only by just 1.56x, because 30 of 46 layers still stream
from system RAM every token.

**Conclusion: the practical ceiling is 12B**, where the whole working set is
resident and the ~288 GB/s on-card bandwidth does the work instead of the
1.42 GB/s link. This card is excellent exactly while the working set fits in
8 GB and falls off a cliff the moment it does not.

> **Correction / addendum (2026-12-18, from external work):** "not viable" is
> specific to a **Q4_K_M** 27B, which does not fit in 8 GB. It is *not* a limit
> on the parameter count. A **27B ternary model** (~1.6 bit/weight) fits entirely
> in VRAM and runs well — exactly what the §5c INT8/DP4A result predicts, since
> ternary matmul maps onto the card's fastest path (`dp4a`). The external project
> `mambiux/p104-coding-agent-inference` reports a ternary 27B (Bonsai 2, PTQ1_0)
> on a P104-100 at **~29 t/s single-token decode and ~42 t/s with a native MTP
> draft head** (their figures, unverified by us; they note a KL-divergence caveat
> and a host compiler-reliability issue), using custom sm_61 ternary + DP4A +
> flash-attention kernels and a 48k 4-bit KV cache, all in 8 GB at `-pl 128`.
> So the honest rule is: **it is the 8 GB working-set limit that matters, not the
> parameter count** — fit the model in VRAM (by low-bit quantization) and a 27B
> is viable; stream it over PCIe and any model dies. This also qualifies our
> speculative-decoding loss (§5b): a *generic external* draft model loses, but a
> model with a *built-in* MTP draft head is reported to win.

### vs the host iGPU (Iris Xe 80EU, Vulkan/Mesa) — tested 2026-12-17

| 7B Q4_K_M | Prefill | **Generation** |
|---|---|---|
| **P104-100 (CUDA)** | 691.7 t/s | **38.22 t/s** |
| CPU (i5-1145GRE) | 144.4 t/s | **6.27 t/s** |
| **iGPU (Vulkan)** | 66.78 t/s | **5.26 t/s** |
| iGPU, q8_0 KV | 63.19 | 5.23 |
| iGPU, 12B q8_0 KV | 38.52 | 3.15 |

**The iGPU loses to the CPU** at both generation (5.26 vs 6.27) and prefill
(66.78 vs 144.4). They share the same DDR bandwidth and the CPU's AVX-512 path
exploits it better than 80 EUs do — so "offload to the iGPU" is a non-starter on
this host. If the working set will not fit the P104, use the CPU, not the iGPU.

**P104 is 7.3x the iGPU at generation**, close to the ~8.5x bandwidth ratio
(~288 vs ~34 GB/s) — a fourth independent confirmation of the bandwidth model.

**Feature advantages do not compensate for bandwidth.** Vulkan reports the iGPU
as `fp16: 1  uma: 1  rebar: 1  int dot: 1  matrix cores: none` — working half
precision, unified memory (no copies at all), and resizable BAR. The P104 has
*none* of these (FP16 at 1/64, 256 MiB BAR1, isolated behind PCIe). The fused
mining card still wins by 7x.

**`q8_0` KV is P104-specific, not universal.** On the iGPU it is 5.23 vs 5.26 —
no gain, marginally negative, as dequantization cost offsets the bandwidth
saving on a weak UMA device. The default in `inference/p104-llm.sh` is correct
*for this card* and should not be copied blindly elsewhere.

The 12B runs on the iGPU with no 8 GB wall (system RAM) but at 3.15 t/s it is
academic.

### CUDA vs Vulkan on the P104 (tested 2026-12-17)

| Model | Backend | Prefill | Generation | Workaround needed |
|---|---|---|---|---|
| 7B | CUDA | **691.71** | 38.22 | fusion off (not required <12B) |
| 7B | **Vulkan** | 279.58 | **42.94** | **none** |
| 12B | CUDA | **406.20** | **23.56** | `GGML_CUDA_DISABLE_FUSION=1` |
| 12B | Vulkan | 158.85 | 22.35 | **none** |

**Neither backend wins outright.** CUDA's prefill is 2.5x Vulkan's at every size
(cuBLAS doing big GEMMs is untouchable). Vulkan's generation beats CUDA on the
7B by 12.3% — but **that advantage reverses at 12B** (22.35 vs 23.56, -5%), so
it is model-dependent, not a general Pascal property.

**Vulkan needs no workaround for the fusion crash.** The 12B runs clean on
Vulkan with no env var, independently confirming the upstream observation in
ggml-org/llama.cpp#34949. That is a robustness argument for Vulkan on Pascal
even where CUDA is marginally faster.

Picking a backend: generation-dominated work (chat, agent loops) on 7B-class
models favours Vulkan; prompt-dominated work (RAG ingestion, document
processing) and anything 12B favours CUDA. `q8_0` KV is also CUDA-specific — on
Vulkan it is slightly negative at zero depth (41.94 vs 42.94).

#### Getting the NVIDIA Vulkan ICD working (three silent traps)

Running the Vulkan backend on the P104 **inside a container was never made to
work**; it runs on the host. llama.cpp reports `backend: CPU` and falls back
silently rather than erroring, so every failure looks like a slow success —
**always check the `backend` and `dev` columns, not just the throughput.**

1. The ICD is named `nvidia_icd.x86_64.json`, not `nvidia_icd.json`.
2. Its `library_path` is **absolute** (`/usr/lib64/libGLX_nvidia.so.0`), which
   `LD_LIBRARY_PATH` cannot redirect — the file must be rewritten to point at
   wherever the library is staged.
3. Driver 580 splits shader compilation into **`libnvidia-gpucomp.so`**, which
   `libGLX_nvidia` needs; without it the ICD loads but never initialises.

Even with all three fixed the container still enumerated no Vulkan device. The
working route is to run the container-built binary **on the host**, where the
driver's own ICD is already registered:

```
cd /var/lib/p104-ai/llama.cpp
LD_LIBRARY_PATH=$PWD/build-vk/bin ./build-vk/bin/llama-bench -dev Vulkan1 ...
```

`-dev Vulkan1` matters: device 0 is the Intel iGPU. Pinned on the host the iGPU
gives 4.16 t/s versus 5.26 in the container, because KWin is concurrently using
it for the desktop — the contended figure, worth knowing but not the clean one.

### Other workloads: transcription and diffusion (tested 2026-12-17)

Both verified to have actually used the GPU by sampling VRAM/power during the
run — llama.cpp and friends fall back to CPU silently, so a plausible-looking
number proves nothing on its own.

**whisper.cpp** (CUDA, sm_61; verified 955 MiB / 129.9 W / 85-88% util)

| Model | Encode, 30 s window | Real-time factor | Bench total |
|---|---|---|---|
| base.en | **31.15 ms** | **~963x** | 1125.63 ms |
| small.en | **106.22 ms** | **~282x** | 2249.34 ms |

The real-time factors are **encoder-only**, derived from encode time against
whisper-bench's 30 s window. The "total time" figure includes synthetic decode
loops (256 decode + 320 batched + 4096 prompt runs) and is *not* a transcription
rate. Encoder throughput is excellent: 30 s of audio encoded in 31 ms at 130 W.

**stable-diffusion.cpp**, SD 1.5, 512x512, 20 steps, euler_a
(verified 3281 MiB / avg 121.8 W / peak 153.7 W)

| Precision | Sampling | Per step | VAE decode | Wall |
|---|---|---|---|---|
| FP32 | 15.11 s | 0.756 s | 1.25 s | **17.71 s** |
| q8_0 | 13.94 s | 0.697 s | 1.25 s | **16.22 s** |

~0.6 Wh per image. Roughly 10x slower than current hardware, but fine for
unattended batch generation, and only 3281 MiB peak — room for higher
resolutions or batching.

**This is where the FP16 finding becomes practical.** Diffusion is normally run
in half precision; at 0.11 TFLOPS that path is unusable here, so SD must run
FP32 — and FP32 at 6.01 TFLOPS is perfectly serviceable. The operational rule is
**never let a framework select FP16 on this card**: it would be ~50x slower, not
faster. sd-cli's own auto-probe also enabled flash attention
(`normal 1.618 ms, flash 1.256 ms`), matching the llama.cpp result that FA works
on Pascal.

### Power and efficiency (measured, all workloads)

| Workload | Avg | Peak | Peak VRAM |
|---|---|---|---|
| Idle | — | **4.21 W** | 0 MiB |
| cuBLAS GEMM probe | — | 123.8 W | 123 MiB |
| Stable Diffusion | 121.8 W | 153.7 W | 3281 MiB |
| whisper base/small.en | 107.4 W* | 129.9 W | 955 MiB |
| llama 7B sweep | 149.9 W | 192.5 W | 6409 MiB |
| 7B parallel (<=32) | 157.5 W | 186.1 W | 6851 MiB |
| 12B parallel q8_0 | 162.1 W | 190.8 W | 7827 MiB |
| **27B oversubscribed** | **48.9 W** | 75.9 W | 8107 MiB |

\* 3 samples only (short run); the 27B row has 313 samples, the 12B row 60.

**The 27B row is physical corroboration of the bandwidth thesis.** While
"running" it averaged **48.9 W — about a third of its loaded draw** — because it
was stalled on PCIe rather than computing. That is the same fingerprint as MK11
sitting at 98% utilisation and 52 W. Two unrelated workloads, one signature of a
starved GPU, visible in watts rather than throughput.

Approximate efficiency (cross-run averages, single-stream figure taken from
inside the batch sweep rather than isolated):

| Config | tok/s | ~W | tok/J |
|---|---|---|---|
| 7B single stream | 38.22 | ~150 | ~0.25 |
| **7B @ 32 concurrent** | 307.65 | ~158 | **~1.95** |
| 12B single stream | 23.56 | ~162 | ~0.15 |
| 12B @ 8 concurrent | 73.14 | ~162 | ~0.45 |

**Batching improves energy efficiency ~7.6x** — power barely moves while
throughput multiplies. Clock and power-limit tuning do nothing (see below);
batching is the only lever that matters.

### Why a mining card is good at this

Ethash and token generation are the same workload shape: read a large working
set from VRAM as fast as the bus allows, send almost nothing across PCIe, don't
care about latency, and get judged on throughput per joule. The P104's design —
fast GDDR5X on a 256-bit bus, 8 GB sized for a DAG, four PCIe lanes because
nothing needs to cross them, no display engine, no video engines — is a
specification for batched inference written before anyone wanted one. **The
silicon NVIDIA stripped is precisely the silicon inference never touches.**

The failures are symmetric: the 27B collapses the moment the working set leaves
VRAM and traffic moves onto PCIe; a game stalls because it ships a finished frame
across that link every 16 ms. Both violate the mining assumption and both get
punished identically.

**One distinction matters, though:** mining is parallel *everywhere* — every
nonce is independent. Inference is parallel *across requests* but strictly serial
*within* one, since token N+1 depends on token N. Batching does not make
inference mining-like; it **reconstructs** mining-like parallelism by aggregating
independent users. So the 6-8x lever is real but conditional — one user chatting
gets 38 t/s and leaves the card ~87% idle. **These are serving cards, not
workstation cards.**

### Speculative decoding does not help here (tested 2026-12-17)

Speculative decoding is the textbook fix for the single-user idle problem: run a
tiny draft model, let the big model verify a batch of its guesses in one pass,
and turn serial decode into batched verify. On this card it **loses** — every
setting is slower than plain decode. Draft model Qwen2.5-0.5B-Q4, target
Qwen2.5-7B-Q4, `-fa 1`, q8_0 KV, 256 tokens of dense technical prose:

| `--spec-draft-n-max` | acceptance | drafted → accepted | tg t/s | vs 36.12 baseline |
|---:|---:|---:|---:|---:|
| 16 | 15.6% | 1200 → 187 | 21.45 | 0.59× |
| 8  | 21.9% |  744 → 163 | 26.23 | 0.73× |
| 4  | 34.2% |  436 → 149 | 30.38 | 0.84× |

(Baseline single-stream tg256 = **36.12 ± 0.01 t/s**, CUDA/q8_0-KV/fa.)

Lower `n-max` hurts less because acceptance climbs when you draft shorter runs,
but the best case is still 16% below baseline. The reason is the same bandwidth
wall: the draft model streams its own weights on top of every 7B verify, and at
these acceptance rates you re-stream the 7B weights almost as often as plain
decode anyway. Speculative decoding's "batch" is a *guess* that is mostly
discarded, so it never converts into the real throughput that aggregating
independent users does. **The single-user weakness is not fixable with
speculation on this card — only with genuine concurrent demand.** (Flag note:
recent llama.cpp renamed `--draft-max`/`--draft-min` to `--spec-draft-n-max`/
`--spec-draft-n-min`; the old names now abort before the GPU is touched.)

### Thermal soak: 30 minutes, no drift (tested 2026-12-17)

203 back-to-back `pp512`/`tg128` iterations, continuous 5 s telemetry:

- tg128: n=203, avg **35.99 t/s**, min 35.80, max 36.11 — spread 0.31 t/s (<1%).
- pp512: n=203, avg **661.85 t/s**, min 657.56, max 672.05.
- Temperature plateaus at **55 °C** (48→54→55 across 5-min buckets), far under
  the 93 °C slowdown point. Clocks pinned 1898–1911 MHz the entire run.
- Throttle reasons `0x0` under load throughout; power alternates ~165 W (bench)
  and ~49 W (between iterations). Peak 191 W, peak VRAM 4605 MiB.
- **PCIe link held Gen2 (5 GT/s) in every loaded sample.** The 2.5 GT/s rows in
  the trace are the idle gaps between iterations (throttle reason `0x4` =
  `GpuIdle`, the card parking the link to save power) — the keeper re-asserts
  Gen2 the instant a context is active, which is exactly the designed behaviour.

No throttling, no thermal ceiling, no link regression across half an hour of
continuous duty. The card is comfortable as a persistent serving node.

### hashcat: it is still a mining card (tested 2026-12-17)

Device enumerated as `NVIDIA P104-100, 8023/8109 MB, 15 MCU`:

| mode | hash | rate |
|---|---|---:|
| 0 | MD5 | **17 649 MH/s** |
| 1400 | SHA-256 | **2 558.7 MH/s** |
| 1700 | SHA-512 | **836.4 MH/s** |
| 22000 | WPA2 (PBKDF2-HMAC-SHA1) | **362.1 kH/s** |

GTX-1070-class brute-force throughput, unchanged by the stripped silicon — these
kernels never touch display or video engines either. The same lesson as
inference: whatever reads VRAM and ships nothing over PCIe runs at full card
speed; this is the workload family the hardware was built for.


## 5c. Four more frontiers (tested 2026-12-18)

Four workloads that each either close an open claim or give the card a job that
isn't LLM serving. All measured on the same box, same driver.

### INT8 / DP4A is the card's *best* compute mode — not a Pascal wall

We had flagged INT8/TensorRT as "might hit a Pascal support wall." It does not.
GP104 (sm_61) has the `__dp4a` instruction, and `cublasGemmEx` with int8 inputs
and int32 accumulate uses it:

| precision | GEMM rate (N=8192) |
|---|---|
| FP32 (SGEMM) | 6.01 TFLOPS |
| FP16 (HGEMM) | 0.11 TFLOPS |
| **INT8 (DP4A)** | **25.86 TOPS** |

(int8: 20.0 / 21.6 / 25.86 TOPS at N = 2048 / 4096 / 8192.)

INT8 is **~4.3× the FP32 rate and ~235× the FP16 rate** — above the card's own
17-TOPS spec-sheet figure. This flips the precision story: the card is not bad at
low precision, it is bad at FP16 *specifically* (no native half-rate path on
GP104). Anything that routes through DP4A int8 — compute-bound quantized
inference, int8 CNN backbones, prompt-processing GEMMs — runs in the card's
fastest mode. llama.cpp's Q4 token-gen does *not* use this path (it is
bandwidth-bound and dequantizes), which is why that workload sees none of it.

### Power floor: 90 W is the efficiency sweet spot for 24/7 duty

Earlier we only tested power *up* (217 ≡ 180 W, clock-limited). Sweeping *down*
(7B-Q4 tg128, single stream) shows efficiency rising monotonically toward the
90 W floor:

| PL (W) | tg t/s | avg W | tok/J |
|---:|---:|---:|---:|
| 90  | 31.39 | 89.7  | **0.350** |
| 110 | 33.64 | 108.9 | 0.309 |
| 130 | 34.95 | 128.4 | 0.272 |
| 150 | 35.62 | 148.1 | 0.241 |
| 180 | 37.05 | 164.8 | 0.225 |
| 217 | 36.93 | 165.5 | 0.223 |

At the 90 W floor the card keeps **85% of peak throughput for 54% of the power**
— **57% better tok/J** than the 180 W default. For an always-on serving node,
cap it at 90 W. (217 ≡ 180 again: the card never draws past ~165 W even when
allowed more — it is clock-limited at the top bin, not power-limited.)

### Vision: a compute-bound workload it handles well (ResNet-50, PyTorch 2.5.1)

PyTorch 2.5.1+cu121 ships sm_61 cubins, so Pascal runs the stock wheel with **no
"no kernel image" wall**. ResNet-50 inference:

| precision / batch | img/s |
|---|---:|
| fp16 bs=1 | 136.6 |
| fp16 bs=8 | 294.9 |
| fp16 bs=32 | 348.7 |
| **fp32 bs=32** | **448.4** |

Two familiar tells: **fp32 beats fp16** (same no-fast-FP16 fact as HGEMM), and
batching scales throughput 2.6× from bs=1 to bs=32 (the batching lever is
universal, not an LLM quirk). Convolution is compute-bound, not bandwidth-bound,
so unlike large-model token-gen it does not hit the PCIe/VRAM wall — a clean
GTX-1070-class vision inference node.

### Blender: a headless Cycles GPU render node

BMW27 benchmark scene, Blender 4.2.3, Cycles on CUDA, 1080p, background render:

- **52.5 s** per frame (51.7 s render + 0.75 s save), **100% GPU util**,
  avg 108.8 W / peak 124.8 W, peak VRAM only **777 MiB**.
- The driver also exposes an OptiX device, but GP104 has no RT cores, so CUDA is
  the correct and only fast path.

GTX-1070-class render time, trivial VRAM footprint, fully compute-bound — the
card makes a perfectly good always-on Cycles render node, which is exactly the
"stripped silicon inference/compute never touches" argument applied to graphics
*rendering* (not real-time display, which is fused off).


### Reproducing

Everything lives in `/var/lib/p104-ai` on the box (model, build tree, logs);
driver: `/usr/local/bin/p104-ai-resume2.sh`.

Two build landmines, both real time-wasters:

1. **CUDA 13 dropped Pascal.** The toolkit must be pinned to **12.x** or nothing
   targets `sm_61` at all, even though the driver reports CUDA 13.0.
2. **The devel image ships `libcuda` only as a stub named `libcuda.so`**, while
   `libggml-cuda.so` depends on the SONAME **`libcuda.so.1`**, which is absent
   from the stub directory. Adding the stub path fixes `-lcuda` but *not* the
   transitive dependency. Link against the real host
   `libcuda.so.580.196.07` with `-L` plus `-Wl,-rpath-link` — runtime needs the
   host library regardless, since it must match the running kernel module.

## 6. Open questions — not yet measured

Answered since first draft: INT8/DP4A compute (25.86 TOPS — see 5c, *not* a
Pascal wall); the downward power/efficiency curve (90 W sweet spot — 5c);
compute-bound vision (ResNet-50 — 5c); and GPU rendering (Blender Cycles — 5c).
SGEMM peak is now measured at 6.01 TFLOPS (1.1.x), superseding the old 4.27
microbenchmark figure.

Still open:

- cuDNN convolution peak in isolation (the ResNet-50 number is end-to-end, not a
  bare conv microbenchmark).
- Whether compute and render offload can safely share the card concurrently
  (currently assumed no — see the safety rule; deliberately not tested, it has
  wedged the box before).
- NvFBC, which would need `xorg-x11-server-Xorg` layered to test at all.
- Memory/core overclock headroom (GDDR5X, stock 5005 MHz).
