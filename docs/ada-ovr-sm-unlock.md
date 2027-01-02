# Ada (RTX 40-Series) OVR SM Unlock & CUDA Verification

## 1. Hardware Floorsweep Formula

On Ada Lovelace (AD102 / AD103 / AD104 / AD106 / AD107), each GPC's effective TPC disable status follows:

$$\text{STATUS\_OPT\_TPC\_GPC} = \text{OPT\_TPC\_GPC\_DISABLE} \;\mid\; (\text{OPT\_TPC\_GPC\_RECONFIG} \ \& \ \neg\text{GPC\_OVR}) \;\mid\; \text{CTRL\_OPT\_TPC\_GPC}$$

Each disabled TPC cell reported by `ssdiag` falls into one of three categories:

| Matrix Tag | Register Meaning | Recoverable on Ada via OVR? |
| --- | --- | --- |
| **`[REC]`** | `OPT=0`, `RECONF=1`, `CTRL=0`, `DEFECTIVE=0`, `DISABLE_CP=0` | **Yes** — setting `GPC_OVR` (`0x820a40 + 4*g`) cancels `RECONF`, recovering +1 TPC (+2 SM, +256 CUDA cores, +8 TMUs) |
| **`[OFF]`** | `OPT=1`, `RECONF=0` | **No** — `OPT` is OR'd outside `~OVR`, and Ada hardware locks `DISABLE_SW_OVR_STAT (0x820084)=1` and `SECURE_FUSE_RESENSE_DIS (0x821058)=1` |
| **`[DEF]`** | `DEFECTIVE=1` or `DISABLE_CP=1` | **No (Protected Defect)** — silicon defect; forcing these on causes CUDA illegal-address errors or driver crashes |

> Example on AD103 RTX 4080 (`10de:2704`, stock 38/40 TPC = 76/80 SM):
> - Cards with **1 `[REC]` + 1 `[OFF]`** (e.g., `GPC0.TPC0=[OFF]`, `GPC1.TPC0=[REC]`) unlock to **39/40 TPC = 78/80 SM (9,984 CUDA cores / 312 TMUs)**.
> - Cards with **2 `[REC]`** (`GPC0.TPC0=[REC]`, `GPC1.TPC0=[REC]`) unlock to **40/40 TPC = 80/80 SM (10,240 CUDA cores / 320 TMUs)**.
> - Cards with **0 `[REC]`** cannot unlock extra SMs via OVR, though Tensor speed-selector (`SS0`/`SS1`) and Quadro overrides still apply.

## 2. Why Two Stages (UEFI + Windows OVR Sandwich) Are Required

1. **UEFI Stage (`v2.3.0-rc6+` 3-Gate Golden)**:
   - Cold `RECONFIG_PLM (0x008200d8)` is `0xffffff8f` (PL3 heavy-secure protected). Host Windows PL0 cannot write `GPC_OVR` directly.
   - `nv-uefi-unlocker` `v2.3.0-rc6+` (including `v2.3.0-rc8` paired with `ssdiag 0.9.16`) uses the default AD102 3-gate payload (`v67-ad102-four-plm.bin`, SHA-256 `4964b490...`) to open `FEAT_PLM (0x823804)`, `XVE_PLM (0x088ff4)`, and `RECONFIG_PLM (0x8200d8)` to `0xffffffff`, unlock Tensor speed selectors (`SS0=0x88888888`, `SS1=0x8`) and Quadro override (`0x823808=0x03900888`), and hand off to Windows with **`GPC_OVR = 0`** (stock topology so signed `SEC2 AHESASC` does not fail with `MBOX0=0x9F` / Code 43).
2. **Windows OS Stage (`ssdiag --ovr-race --sync-wpr`)**:
   - Disables the live GPU at stock `OVR=0` via `pnputil /disable-device`.
   - **Phase 1 (Arm)**: Writes `GPC_OVR = RECONF`, verifies `STATUS` clears.
   - **Phase 2 (Drop)**: Triggers `pnputil /enable-device`, watches `WPR_ALLOW_WRITE (0x1fa818)` for `T_gsp` (`0x08000800`), drops `GPC_OVR = 0` at `T_gsp + 90 ms` so `AHESASC` sees stock topology.
   - **Phase 3 (Restore)**: Detects `WPR1` lock (`0x08000880`), restores `GPC_OVR = RECONF` at `+1 ms` so `OBJGRMGR`/`OBJGR` initializes FECS/GPCCS with the expanded SM count.
   - **`ssdiag 0.9.16` GSP-RM Sync Advisory**: Standard Windows WDDM runs continue to use `--sync-wpr` (`0x1fa818`). For GSP-RM driver stacks where `WPR_ALLOW_WRITE` sync behavior differs, `ssdiag 0.9.16` documents `--sync-offset 0x1fa814` as an upstream advisory option (use manually only when diagnosing GSP-RM sync timing).

## 3. Independent CUDA Multi-SM Verification (`lib/CudaVerify.ps1`)

Register readback and GPU-Z display values alone do not prove the unlocked SM silicon executes cleanly. `gpu-ul.ps1 verify` (also invoked automatically at step 4 of `unlock`) uses zero-dependency C# P/Invoke against `nvcuda.dll` to:

1. Read `CU_DEVICE_ATTRIBUTE_MULTIPROCESSOR_COUNT` from the live CUDA driver.
2. Compile and launch a PTX kernel (`sm_75` / `sm_80` / `sm_86` / `sm_89` / `sm_90`) with `SM * 64` blocks × 256 threads (>1.2M threads on 78 SMs).
3. Record `%nsmid` and every block's `%smid`, requiring **100% distinct SM scheduling coverage** (`distinct(%smid) == MULTIPROCESSOR_COUNT == %nsmid`).
4. Run 1,024 iterations of deterministic INT32 addition and FP32 FMA (`fma.rn.f32`) per thread, asserting **0 mismatches**.

## 4. Volatility & Sleep Boundaries

- All PLM, SS, Quadro, and OVR state lives in volatile BAR0 registers: **a cold power-off reverts 100% to stock**.
- **Post-`RACE-OK` S3 / Re-Init Caution**: Even after a clean `RACE-OK` and passing CUDA verification, avoid Windows S3 sleep, S4 hibernate, or live GPU driver re-initialization (such as manual `pnputil` disable/enable cycles or full GPU reset/TDR). Resume or re-init re-runs GSP/SEC2 initialization against reset or mismatched `GPC_OVR` / fuse latches without the UEFI/OVR sandwich, risking Code 43 or topology errors until a full cold power-off.
- Always check power limits and hotspot temperatures before sustained full-load benchmarks.
