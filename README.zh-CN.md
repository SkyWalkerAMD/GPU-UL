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
| `gpu-ul.ps1 oneclick` | **智能一键状态机** —— 自动识别当前阶段（`InitConfig` → `SyncAndDeploy` → `RebootToUnlock` → `UnlockNow` → `AlreadyUnlocked`，并对范围外架构启用 `ReadOnlyScanOnly`） | 写 NVRAM 或重启前强确认；Pascal（`GP10x`）/ Hopper / Blackwell 绝不提示部署 UEFI 解锁介质或重启 |
| `gpu-ul.ps1 shortcut` | 在桌面一键创建/卸载双快捷方式（`GPU-UL Console.lnk` + 自动提权 `GPU-UL One-Click Reboot Unlock.lnk`） | 一键重启快捷方式先展示命中的固件 GUID 并二次确认，绝不改永久默认启动项 |
| `gpu-ul.ps1 setup` | 交互式首次配置向导（自动探测非 `C:` 工作盘、FAT32 解锁盘符、NVIDIA GPU DeviceID 与已有 Route A 证书） | 仅写入被 `.gitignore` 忽略的 `config.local.json` |
| `gpu-ul.ps1 sync` | 拉取上游 `nv-uefi-unlocker` 与 `ssdiag`（支持 `-Tag`、`-Channel prerelease\|stable`） | SemVer 版本比较、每次全新拉取 `SHA256SUMS.*`、双层 SHA-256 强校验，按需缓存 `v67-ga102-aon42.bin` |
| `gpu-ul.ps1 scan` | 运行只读 `ssdiag` 扫描并解析 `GPC×TPC` 矩阵（`[REC]`/`[OFF]`/`[DEF]`、OVR SM/CUDA 上限、Secure Boot / HVCI / SDEV） | 纯只读操作，零 GPU 寄存器写入 |
| `gpu-ul.ps1 build` | 非交互调用上游 `make-usbroot.ps1`（支持 `-Family`、`-Ga102Payload default\|aon-all`、`-AutoRunSeconds`、`-DisableQuadro`） | 完整保留 `v2.3.0-rc8` `tx.ini` 非托管配置（含裸键与可重复键），清理陈旧托管键且不混用格式 |
| `gpu-ul.ps1 sign` | 在本机 `Cert:\CurrentUser\My` 创建或复用 RSA-3072 代码签名证书，签署 `BOOTX64.EFI` 并导出 `NVUU-SB.cer` | 纯 PowerShell/.NET 独立计算 PE32/PE32+ Authenticode SHA-256 并用 `SignedCms` 验签；私钥绝不写入 FAT32 介质 |
| `gpu-ul.ps1 deploy` | 将暂存的 `usbroot\` 部署至 FAT32 U 盘或本机内置 `NVUNLOCK` 分区 | 遇到含 `EFI\Microsoft\Boot\bootmgfw.efi` 的系统 ESP 硬拒绝；自动备份旧版 EFI、清理已废弃标记并逐文件 SHA-256 核验 |
| `gpu-ul.ps1 upgrade` | **一键升级闭环**：`sync` → `build` → `sign` → `deploy` | 自动复用已写入主板 `db` 的 Route A 证书 —— **上游发新版时无需再进 BIOS 导证书** |
| `gpu-ul.ps1 audit` | 按 4 大架构族（`ad102` / `ga102` / `tu10x` / `tu11x`）审计 `<目标盘>\loader.log` 新鲜度与关键门禁并归档日志 | 限定作用域的致命模式检测：立即拦截 30 秒 `CONFIRM` 超时、`STOP` 与真正中止，且免疫 rc8 非致命 `ACPI-WIDEN` / `REBAR-*` / `ACPI-PATCH` 拒绝提示 |
| `gpu-ul.ps1 unlock` | 全自动执行 Windows 侧 Ada OVR 开核（`ssdiag --ovr-race --sync-wpr`）+ 开核后只读回读 + 独立 CUDA 全 SM 核验 + 可选开始菜单空白修复 | 写前只读预检 `RECONFIG_PLM=0xffffffff`；内置单次引导防重试锁（`ovr-boot-lock-<bootId>.json`），同一次启动绝不重复触发 OVR |
| `gpu-ul.ps1 verify` | 零 Python 独立 `nvcuda.dll` 核验（`MULTIPROCESSOR_COUNT`、PTX `%nsmid`、100% 不同 `%smid` 调度覆盖、百万级线程 INT32 + FP32 FMA 算力校验） | 普通用户权限即可运行，无需管理员权限 |
| `gpu-ul.ps1 auto-task` | 可选（默认不启用）Windows 登录计划任务（`install` / `remove` / `status`），实现 UEFI 解锁后登录桌面自动完成 OVR 开核 | 常规开机（`RECONFIG_PLM` 关闭或无本次 `loader.log`）1 秒内零写入静默退出 |
| `gpu-ul.ps1 reboot-to-unlock` | 可选（默认干跑）一次性 UEFI `BootNext` 重启引导（`bcdedit /set {fwbootmgr} bootsequence`） | 默认仅干跑预览（需显式加 `-Apply` 才写 NVRAM）；绝不修改永久默认 `BootOrder` |
| `gpu-ul.ps1 partition-guide` | 只读扫描本地 GPT 磁盘未分配空间并给出创建 512 MB `NVUNLOCK` FAT32 分区的示例命令 | 绝不自动创建、压缩或格式化任何磁盘分区 |

### `v2.3.0-rc8` 与 `ssdiag 0.9.16` 适配亮点（`v0.2.8`）

- **完整保留 `v2.3.0-rc8` `tx.ini` 配置**：重建或修改 UEFI 倒计时时，仅清理陈旧的 GPU-UL 托管键，原样保留全部用户配置 —— 包括 `rebar_route = auto|config`、`rebar_realloc = auto`、`acpi_widen`、`devid_swap`、`ecc`、`msix`、`rebar_cap`、`sriov`、可重复多行键及无 `=` 裸键。
- **Ampere GA102 42-Write AON 显式开关（`-Ga102Payload aon-all`）**：默认保持 `"ga102Payload": "default"`（标准 1-write GA102 载荷）；传入 `-Ga102Payload aon-all`（或在 `config.local.json` 设置 `"ga102Payload": "aon-all"`）可显式启用上游 42-write AON 黄金载荷（`v67-ga102-aon42.bin`，`sync` 阶段自动拉取并做 SHA-256 校验）。
- **4 架构族 `loader.log` 审计与 `ReadOnlyScanOnly` 护栏**：`audit` 全面覆盖 `ad102`、`ga102`（1-write 与 42-write AON）、`tu10x`、`tu11x`，并免疫 rc8 非致命拒绝日志（`ACPI-WIDEN: REFUSED` / `REBAR-ROUTE-AUTO: ... refused` / `REBAR-PLACE: REFUSED` / `ACPI-PATCH: INI-REFUSED`）。Pascal（`GP10x`）及其他范围外架构（Hopper / Blackwell）自动进入 **`ReadOnlyScanOnly`** 只读模式，仅允许只读扫描与 CUDA 验收，绝不提示部署 UEFI 解锁介质或重启。
- **配置向导新增 `Pinned Release Tag`（锁定发布标签）**：留空即自动追踪上游最新 Release，填入标签（如 `v2.3.0-rc8`）即可锁定特定版本。

---

## 快速上手（一键图形面板 或 PowerShell 5.1 / 7.x 命令行）

### 方式一：一键图形控制台（免敲命令，完整说明）

#### 1. 三种一键启动入口
| 入口 | 权限方式 | 作用说明 |
| --- | --- | --- |
| **`GPU-UL.cmd`**（仓库根目录） | 普通权限（按需自动 UAC） | 无参数双击直接打开 Windows 原生图形控制台；带参数运行（如 `GPU-UL.cmd oneclick`）则直接透传给 `gpu-ul.ps1`。 |
| **`GPU-UL Console.lnk`**（桌面） | 普通权限（按需自动 UAC） | 通过面板「生成桌面快捷方式」或 `.\gpu-ul.ps1 shortcut` 创建。打开可视化主控台，查看状态和 CUDA 验收无需弹 UAC。 |
| **`GPU-UL One-Click Reboot Unlock.lnk`**（桌面） | 自动 UAC 提权（`SLDF_RUNAS_USER`） | 日常一键重启解锁专属入口：弹一次 UAC → 自动检查并确保 `GPU-UL-AutoUnlock` 开机任务已启用 → 展示命中的 FAT32 固件 GUID → 二次确认 `[Y/N]` → 写入一次性 UEFI `BootNext`（绝不改动永久默认 `BootOrder`）并 5 秒后重启。 |

#### 2. 绿色主按钮「一键智能执行」状态机明细
左上第一个大绿色按钮（对应 CLI `gpu-ul.ps1 oneclick`）会实时采样本机配置、GPU 架构族、目标 FAT32 盘、`loader.log` 门禁及当前 CUDA SM 数，固定以 **`一键智能执行 (<动作>)`** 展示并自动执行当前最安全合理的下一步：

| 自动识别阶段 | 绿色按钮文案 | 点击后自动执行的具体内容 |
| --- | --- | --- |
| `ReadOnlyScanOnly` | **`一键智能执行 (只读扫描)`** | 检测到范围外架构（Pascal `GP10x` / Hopper / Blackwell）→ 仅允许只读诊断扫描与 CUDA 核验，**绝不提示部署 UEFI 解锁介质或重启**。 |
| `InitConfig` | **`一键智能执行 (配置向导)`** | 检测到缺少 `config.local.json` 或目标 FAT32 盘符 → 打开首次配置向导（自动探测非 `C:` 盘、可用非 ESP FAT32 卷、NVIDIA GPU Device ID 与已有 Route A 证书）并保存本机配置。 |
| `SyncAndDeploy` | **`一键智能执行 (同步部署)`** | 尚未同步上游或目标盘缺少已签名 `BOOTX64.EFI` → 一键顺序执行 `sync`（双层 SHA-256 强校验）→ `build` → `sign`（RSA-3072 Route A 签名 + 独立 `SignedCms` 验签）→ `deploy`（ESP 硬拒 + 备份旧版 + 逐文件 SHA-256 核验）。 |
| `RebootToUnlock` | **`一键智能执行 (重启解锁)`** | 当前为常规开机且已签名解锁介质就绪 → 弹窗确认 → 自动确保 `GPU-UL-AutoUnlock` 计划任务已启用（仅 Ada 需要）→ 设置一次性 UEFI `BootNext` 并 5 秒后重启进入解锁介质。 |
| `UnlockNow` | **`一键智能执行 (OS开核)`** | Ada 显卡检测到本次引导的 `loader.log` 门禁全绿但 SM 尚未扩展 → 自动 UAC 提权顺序执行 `audit` → Ada OVR `unlock`（写前只读检查 `RECONFIG_PLM` + 单次引导防重试锁）→ 独立 CUDA 全 SM 验收 → 自动恢复开始菜单。 |
| `AlreadyUnlocked` | **`一键智能执行 (CUDA验收)`** | 本次开机已处于满血解锁状态（含 Turing / Ampere 纯 UEFI 解锁）→ 无需管理员权限，直接运行零 Python `nvcuda.dll` 全 SM 算力复核（输出 `%nsmid`、100% 不同 `%smid` 调度覆盖及 0 错误）。 |

#### 3. 图形控制台全部按钮功能速查
- **面板布局（v0.2.9）**：控制台**自动跟随 Windows 深色 / 浅色应用主题**（每 3 秒复查一次，标题栏同步变深），从上到下依次为：
  - **顶部栏**：品牌、彩色**阶段徽标**、当前主题、**`Switch to EN` / `切换中文`** 与 **`刷新状态`**。
  - **5 步流程进度条**：`配置 → 部署介质 → 重启解锁 → OS 开核 → CUDA 验收`（Turing 显示为 `UEFI 开核`）；已完成步骤变绿并打勾，当前步骤高亮。
  - **实时状态总览**：显卡与 CUDA、上游版本 / `ssdiag`、解锁介质与签名、`loader.log`、开机自动开核任务、推荐下一步各占一行，每行带 **绿 / 黄 / 红状态灯**；长路径自动缩略为 `...`，鼠标悬停显示全文。
  - **SM / TPC 核心矩阵**：读取 `<workRoot>\logs` 下最新的 `scan` / `ovr-post` 日志，按 GPC × TPC 画格子（绿 = 已启用、黄 = 熔断关闭、橙 = 可恢复 `[REC]`、红 = 受保护缺陷 `[DEF]`），左侧标注 `T0..Tn` 行号、非启用格内直接写出切口类型，并显示芯片汇总（如 `AD103 39/40 TPC = 78/80 SM`）以及数据来自**本次开机**还是旧数据。**鼠标悬停**任意格子可查看 `GPCx.TPCy`、该状态的含义与每个 TPC 的 SM 数；**单击**格子即可把 `GPCx.TPCy [状态]` 复制到剪贴板；右上角 **`扫描核心`** 会提权执行 `scan` 刷新。
  - **实时 GPU 监控**：后台线程每 2 秒调用 `nvidia-smi`，显示核心温度、板卡功耗 / 功耗墙、核心与显存频率、显存占用、GPU 负载、风扇转速，每项都带彩色进度条与**最近 60 秒趋势迷你曲线**（自动缩放纵轴，小幅波动也看得清）。任意任务执行期间，以及 Ada OVR 竞态标记文件 `<workRoot>\logs\ovr-race.inprogress` 存在时，**监控自动暂停**，绝不干扰开核时序。
- **全程不卡界面**：状态刷新（含快速 CUDA 探测）在后台 runspace 执行；UAC 提权任务的输出改为**实时流式**显示在日志框，不再等任务结束前冻结窗口。
- **顶部栏**：**`Switch to EN` / `切换中文`**（实时双语切换）· **`刷新状态`**（后台重新采集显卡 / CUDA SM / 上游版本 / 签名介质 / `loader.log` / 自动任务状态 / 核心矩阵）。
- **主操作栏**：
  - **`一键智能执行 (<动作>)`**（绿色）：按上述状态机执行当前推荐步骤。
  - **`一键重启解锁`**（蓝色）：跳过状态判断，二次确认后确保开机自动开核任务已启用，写一次性 `BootNext` 并在 5 秒后重启。
  - **`一键同步升级`**（紫色）：一键完成 `sync → build → sign → deploy`，自动复用已导入 BIOS `db` 的自签证书（升级无需再进 BIOS）。
  - **`CUDA 算力验收`**（青色）：免管理员运行零 Python `nvcuda.dll` 百万线程全 SM 算力校验。
  - **`停止任务`**（红色）：后台有任务执行时亮起，随时一键中止长耗时下载或子进程并立刻恢复界面按钮。
- **辅助工具栏**：
  - **`首次配置向导`**：可视化编辑工作目录、目标 FAT32 盘符、GPU Device ID、预期解锁 SM 数、BootNext 关键词与 **`Pinned Release Tag`（锁定发布标签）**（留空即自动追踪上游最新 Release，或填入如 `v2.3.0-rc8` 固定版本），并实时列出已探测到的可用 FAT32 卷。
  - **`磁盘分区向导`**：只读扫描本地 GPT 磁盘未分配空间，在日志框输出创建 512 MB FAT32 `NVUNLOCK` 分区的 1 行管理员命令（绝不自动动分区）。
  - **`启用 / 关闭开机自动开核`**：一键注册或卸载 `GPU-UL-AutoUnlock` 登录计划任务（常规开机零写入静默退出）。
  - **`生成桌面快捷方式`**：一键在桌面创建 `GPU-UL Console.lnk` 与 `GPU-UL One-Click Reboot Unlock.lnk`。
  - **`UEFI 倒计时`（`0 秒 / 3 秒 / 5 秒`）+ `应用重签`**：一键切换 UEFI `PHASE: CONFIRM` 手动按回车（`0 秒`，推荐）或倒计时自动确认（`3 秒 / 5 秒`），并自动重新 `build → sign → deploy` 写入目标盘。
- **日志面板**：按级别着色（红 = `[ERR]` / `FAIL`，黄 = `WARNING` / `NOT_UNLOCKED`，绿 = `PASS` / `OK`，蓝 = 执行命令），右上角提供 **`复制日志`**、**`导出日志`**（UTF-8 `.txt`，默认保存到 `<workRoot>\logs`）、**`清空日志`** 与 **`收起 / 展开日志`**。日志上方的圆点分隔条可上下拖动调整高度；收起后只保留标题栏，空间让给上方仪表盘卡片，一旦有任务启动会自动展开。

#### 4. 首次与日常一键完整闭环
1. **首次配置与部署**：双击 `GPU-UL.cmd` → 点击 **「首次配置向导」**（若本机尚无 FAT32 盘，先插 FAT32 U 盘或点击 **「磁盘分区向导」** 建 512 MB `NVUNLOCK` 分区）→ 点击绿色 **「一键智能执行 (同步部署)」** → 首次将 `<目标盘>\NVUU-SB.cer` 追加导入主板 BIOS Secure Boot `db`（仅需一次）→ 点击 **「生成桌面快捷方式」**。
2. **日常开机解锁**：双击桌面 **`GPU-UL One-Click Reboot Unlock.lnk`** → 按 `Y` 确认重启 → 在 UEFI 黑屏按一次 `Enter`（若设为 `3 秒` 倒计时则全程免按键）→ 进 Windows 桌面约 8 秒后 `GPU-UL-AutoUnlock` 自动完成开核与 CUDA 验收。
3. **上游发新版升级**：打开 `GPU-UL Console.lnk` → 点击紫色 **「一键同步升级」** 即可完成更新与重签部署，无需再进 BIOS。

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
  "ga102Payload": "default",
  "releaseChannel": "prerelease",
  "pinnedTag": "",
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
