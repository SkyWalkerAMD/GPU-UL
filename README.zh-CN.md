# GPU-UL

[![CI](https://github.com/SkyWalkerAMD/GPU-UL/actions/workflows/ci.yml/badge.svg)](https://github.com/SkyWalkerAMD/GPU-UL/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

[English](README.md) | **简体中文**

**面向 [`physicsdolphin/nv-uefi-unlocker`](https://github.com/physicsdolphin/nv-uefi-unlocker) 的 Windows 全流程自动化编排与验收工具集** —— 覆盖上游 Release 双层 SHA-256 同步、Secure Boot Route A 自签名与独立密码学验签、FAT32 U 盘或内置 `NVUNLOCK` 分区安全部署、UEFI `loader.log` 五门禁审计、Ada OVR SM/TPC 开核、零 Python 独立 CUDA 全 SM 算力核验，以及可选的登录自动开核与一次性 `BootNext` 重启引导。

> **上游致谢与开源边界**：所有 GPU 驱动前解锁逻辑、UEFI Loader 载荷与 `ssdiag` 诊断工具均源自 [`physicsdolphin/nv-uefi-unlocker`](https://github.com/physicsdolphin/nv-uefi-unlocker)（GPL-2.0）。本仓库 **不包含任何 NVIDIA 专有固件（`*.bin`）、上游二进制（`*.efi`/`*.exe`/`*.zip`）、私钥/证书（`*.pfx`/`*.cer`/`PK`/`KEK`/`db`/`dbx`）或个人硬件日志** —— 所有上游构件均在运行时直接从官方 GitHub Releases 拉取并通过 `SHA256SUMS` 强校验。

---

## 核心功能与安全门禁

| 命令 | 用途 | 内置安全护栏 |
| --- | --- | --- |
| **`GPU-UL.cmd`** / `gpu-ul.ps1 gui` | **双击打开 Windows 原生图形控制台**（中英文一键切换、实时状态卡片、一键大按钮、非阻塞实时日志、首次向导） | 零外部依赖（基于 Windows 原生 WinForms）；普通权限启动，仅在需要提权时触发 UAC |
| `gpu-ul.ps1 oneclick` | **智能一键状态机** —— 自动识别当前阶段（`InitConfig` → `SyncAndDeploy` → `RebootToUnlock` → `UnlockNow` → `AlreadyUnlocked`） | 写 NVRAM 或重启前强确认；完整复用所有只读预检与防重试锁 |
| `gpu-ul.ps1 shortcut` | 在桌面一键创建/卸载双快捷方式（`GPU-UL Console.lnk` + 自动提权 `GPU-UL One-Click Reboot Unlock.lnk`） | 一键重启快捷方式先展示命中的固件 GUID 并二次确认，绝不改永久默认启动项 |
| `gpu-ul.ps1 setup` | 交互式首次配置向导（自动探测非 `C:` 工作盘、FAT32 解锁盘符、NVIDIA GPU DeviceID 与已有 Route A 证书） | 仅写入被 `.gitignore` 忽略的 `config.local.json` |
| `gpu-ul.ps1 sync` | 拉取上游 `nv-uefi-unlocker` 与 `ssdiag`（支持 `-Tag`、`-Channel prerelease\|stable`） | 外层 `SHA256SUMS.*` + 内层 `SHA256SUMS.txt` 双层强校验 |
| `gpu-ul.ps1 scan` | 运行只读 `ssdiag` 扫描并解析 `GPC×TPC` 矩阵（`[REC]`/`[OFF]`/`[DEF]`、OVR SM/CUDA 上限、Secure Boot / HVCI / SDEV） | 纯只读操作，零 GPU 寄存器写入 |
| `gpu-ul.ps1 build` | 非交互调用上游 `make-usbroot.ps1`（支持 `-Family`、`-AutoRunSeconds`、`-DisableQuadro`） | 规范处理 `tx.ini` 与旧标记文件，避免混用冲突 |
| `gpu-ul.ps1 sign` | 在本机 `Cert:\CurrentUser\My` 创建或复用 RSA-3072 代码签名证书，签署 `BOOTX64.EFI` 并导出 `NVUU-SB.cer` | 纯 PowerShell/.NET 独立计算 PE32/PE32+ Authenticode SHA-256 并用 `SignedCms` 验签；私钥绝不写入 FAT32 介质 |
| `gpu-ul.ps1 deploy` | 将暂存的 `usbroot\` 部署至 FAT32 U 盘或本机内置 `NVUNLOCK` 分区 | 遇到含 `EFI\Microsoft\Boot\bootmgfw.efi` 的系统 ESP 硬拒绝；自动备份旧版 EFI、清理已废弃标记并逐文件 SHA-256 核验 |
| `gpu-ul.ps1 upgrade` | **一键升级闭环**：`sync` → `build` → `sign` → `deploy` | 自动复用已写入主板 `db` 的 Route A 证书 —— **上游发新版时无需再进 BIOS 导证书** |
| `gpu-ul.ps1 audit` | 审计 `<目标盘>\loader.log` 时间戳（对比 `LastBootUpTime`）与全部 5 项 UEFI 门禁（`FEAT_PLM`、`XVE_PLM`、`RECONFIG_PLM`、`MAILBOX0=0x67b00001`、`SS0/SS1`、`CANARY`、`HANDOFF-OUT`）并归档日志 | 立即拦截 30 秒 `CONFIRM` 超时、`STOP`、`REFUSED` 或历史陈旧日志 |
| `gpu-ul.ps1 unlock` | 全自动执行 Windows 侧 Ada OVR 开核（`ssdiag --ovr-race --sync-wpr`）+ 开核后只读回读 + 独立 CUDA 全 SM 核验 + 可选开始菜单空白修复 | 写前只读预检 `RECONFIG_PLM=0xffffffff`；内置单次引导防重试锁（`ovr-boot-lock-<bootId>.json`），同一次启动绝不重复触发 OVR |
| `gpu-ul.ps1 verify` | 零 Python 独立 `nvcuda.dll` 核验（`MULTIPROCESSOR_COUNT`、PTX `%nsmid`、100% 不同 `%smid` 调度覆盖、百万级线程 INT32 + FP32 FMA 算力校验） | 普通用户权限即可运行，无需管理员权限 |
| `gpu-ul.ps1 auto-task` | 可选（默认不启用）Windows 登录计划任务（`install` / `remove` / `status`），实现 UEFI 解锁后登录桌面自动完成 OVR 开核 | 常规开机（`RECONFIG_PLM` 关闭或无本次 `loader.log`）1 秒内零写入静默退出 |
| `gpu-ul.ps1 reboot-to-unlock` | 可选（默认干跑）一次性 UEFI `BootNext` 重启引导（`bcdedit /set {fwbootmgr} bootsequence`） | 默认仅干跑预览（需显式加 `-Apply` 才写 NVRAM）；绝不修改永久默认 `BootOrder` |
| `gpu-ul.ps1 partition-guide` | 只读扫描本地 GPT 磁盘未分配空间并给出创建 512 MB `NVUNLOCK` FAT32 分区的示例命令 | 绝不自动创建、压缩或格式化任何磁盘分区 |

---

## 快速上手（一键图形面板 或 PowerShell 5.1 / 7.x 命令行）

### 方式一：双击一键图形控制台（免敲命令）
1. 在仓库根目录直接 **双击 `GPU-UL.cmd`** 打开 Windows 原生图形界面（右上角支持 **中文 / EN** 实时切换）。
2. 首次使用点击 **「首次配置向导」**（自动探测非 `C:` 盘工作目录、FAT32 解锁盘与显卡 Device ID）→ 点击 **「一键智能执行」** 即可按当前状态自动推进同步/签名/部署、重启解锁或 CUDA 验收。
3. 点击 **「生成桌面快捷方式」**（或运行 `.\gpu-ul.ps1 shortcut`），在桌面生成 **`GPU-UL Console.lnk`** 与 **`GPU-UL One-Click Reboot Unlock.lnk`**，日常一键重启解锁。

### 方式二：命令行全流程（兼容 Windows PowerShell 5.1 与 PowerShell 7.x）

### 1. 创建本机私密配置（不入库）
将 `config.example.json` 复制为已 `.gitignore` 忽略的 `config.local.json`，指定非 `C:` 盘的工作目录与目标 FAT32 盘符：

```powershell
Copy-Item .\config.example.json .\config.local.json
```

`config.local.json` 示例：
```json
{
  "workRoot": "E:\\nv-uefi-unlocker",
  "targetDrive": "Z:",
  "family": "localhost",
  "releaseChannel": "prerelease",
  "targetDeviceId": "2704",
  "expectedUnlockedSMs": 78,
  "certSubject": "NVUU-SB-LOCAL",
  "certThumbprint": "",
  "autoRunSeconds": 0,
  "disableQuadro": false,
  "fixBlankStartMenu": true,
  "bootNextMatchHint": "NVUNLOCK",
  "autoTaskDelaySeconds": 8
}
```

### 2. 同步上游、扫描显卡、构建、签名并部署
```powershell
# 1. 拉取上游最新 Release 并完成双层 SHA-256 校验
.\gpu-ul.ps1 sync

# 2. （管理员）只读扫描显卡，查看 [REC] / [OFF] / [DEF] 切口与理论开核上限
.\gpu-ul.ps1 scan

# 3. 构建载荷、执行 Secure Boot Route A 签名并部署到 FAT32 介质
.\gpu-ul.ps1 build
.\gpu-ul.ps1 sign
.\gpu-ul.ps1 deploy
```

> **首次 Secure Boot Route A 证书注册**：将 `sign` 输出的证书指纹写入 `config.local.json` 的 `certThumbprint`，随后进入主板 BIOS 的 **`Secure Boot → Key Management → Authorized Signatures (db) → Append`** 追加导入 `<目标盘>\NVUU-SB.cer`（先备份原厂 `PK/KEK/db/dbx`，切勿删除或替换微软原厂密钥）。详见 [docs/secure-boot-route-a.md](docs/secure-boot-route-a.md)。

### 3. 引导 UEFI 解锁并在 Windows 完成开核验收
1. 重启 → 按主板一次性启动菜单热键（例如华硕 **`F8`**）→ 选择 FAT32 U 盘或内置 `NVUNLOCK` 所在磁盘 → 在 `PHASE: CONFIRM` 界面按 **空格 / 回车** 确认（也可在配置中设置 `autoRunSeconds` 启用倒计时自动确认）。
2. 回到 Windows 后，在 **管理员 PowerShell** 中执行：
   ```powershell
   .\gpu-ul.ps1 audit
   .\gpu-ul.ps1 unlock
   ```
3. 独立 CUDA 算力核验（普通权限即可）：
   ```powershell
   .\gpu-ul.ps1 verify
   ```

### 4. 后续版本无缝一键升级（无需再进 BIOS）
上游 `nv-uefi-unlocker` 发布新版本后，只需一条命令即可完成同步、构建、复用证书重签与校验部署：
```powershell
.\gpu-ul.ps1 upgrade
```
因为 `sign` 复用已写入主板 `db` 的同一张 `certThumbprint` 证书，重启即可直接被 Secure Boot 放行。

---

## 可选日常自动化（默认关闭，按需开启）

1. **UEFI 阶段倒计时自动确认**：在 `config.local.json` 将 `"autoRunSeconds"` 设为 `5`（或 `3`），运行 `.\gpu-ul.ps1 build; .\gpu-ul.ps1 sign; .\gpu-ul.ps1 deploy`（写入 `tx.ini` 的 `i_know_what_i_am_doing = 5`；倒计时期间按任意键仍可安全中止）。
2. **登录桌面自动完成 OVR 开核**：
   ```powershell
   # 管理员 PowerShell 中安装（卸载使用 -TaskAction remove）
   .\gpu-ul.ps1 auto-task -TaskAction install
   ```
   - 常规重启（未走 UEFI 解锁）：`RECONFIG_PLM` 关闭或 `loader.log` 非本次启动 → 1 秒内零写入静默退出。
   - 解锁重启：自动执行单次 OVR 开核、独立 CUDA 全 SM 核验并写入单次启动锁防止重试。
3. **一次性 UEFI `BootNext` 重启（免按 F8，不改动永久默认启动顺序）**：
   ```powershell
   # 先只读干跑预览匹配的固件项（不改 NVRAM）
   .\gpu-ul.ps1 reboot-to-unlock

   # 确认无误后设置一次性 BootNext 并立即重启
   .\gpu-ul.ps1 reboot-to-unlock -Apply -RebootNow
   ```

---

## 本地测试与门禁验证

项目内置零外部依赖的自检测试集（同时覆盖 Windows PowerShell 5.1 与 PowerShell 7.x）：

```powershell
.\tests\Run-Tests.ps1
# 若本机装有 NVIDIA 显卡，可附加实卡独立 CUDA 多 SM 核验（Check 09）：
.\tests\Run-Tests.ps1 -RunLiveCuda
```

---

## 详细文档

- [架构设计与安全不变量](docs/architecture.md)
- [Secure Boot Route A 与无缝重签](docs/secure-boot-route-a.md)
- [Ada OVR SM 开核与独立 CUDA 核验](docs/ada-ovr-sm-unlock.md)
- [故障排查与冷断电恢复指南](docs/troubleshooting.md)
- [更新日志 (CHANGELOG)](CHANGELOG.md)

## 开源协议

本项目采用 **MIT License**，详见 [LICENSE](LICENSE)。上游 [`physicsdolphin/nv-uefi-unlocker`](https://github.com/physicsdolphin/nv-uefi-unlocker) 沿用其自身的 GPL-2.0 协议。
