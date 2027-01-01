# 自动亮度根因定位 + 原彩（True Tone）可行性调研

> 结论先行：
> 1. **自动亮度不是传感器坏了，也不是 kext 没加载** —— 是 `SSDT-ALS0.aml`（ACPI0008 环境光设备）在某次 EFI 维护中丢失，config 里的 `ACPI → Add` 条目也一起没了，macOS 从 10.15 起要求系统里存在该设备才会启用自动亮度。2027-01-02 已补回并启用，**待重启验证**。
> 2. **原生原彩显示在这台机器上做不到** —— AMD SFH 只提供照度（lux），没有色温（CCT）/色度通道；macOS 的 True Tone 还要求 `DisplayServices` 报告显示端支持。只能做「伪原彩」，推荐方案见第 4 节。

## 1. 现状（2027-01-02 00:45–01:00 实测）

| 环节 | 证据 |
|---|---|
| 硬件 | PCI `1022:15e4`，`compatible = pci1d72,2031 / pci1022,15e4 / pciclass,118000 / MP2C` |
| 驱动 | `com_amdsfh_als`（class `com_amdsfh_als`，`CFBundleIdentifier com.local.AMDSFHLightSensor`，`IOPCIPrimaryMatch 0x15E41022`，`IOProbeScore 9000`）节点 **active**，`IOMatchedAtBoot = Yes` |
| 读数 | 节点属性 `Ampersand,Lux`：连续采样得到 **10 → 11 → 11**（00:56 室内暗光），说明 SFH ALS 在**真实出数**，不是常量占位 |
| 上报 | `AMDSFHALSPlugin.kext`（`com.local.AMDSFHALSPlugin` 1.0.0，依赖 Lilu + VirtualSMC）反汇编可见：`start()` → `findSFH()`（等 `com_amdsfh_als` 服务）→ `VirtualSMCAPI::registerHandler(vsmcHandler)`；`vsmcHandler()` 内 `VirtualSMCAPI::addKey` 提交 `ALV0 / ALV1 / ALI0 / ALI1 / ALRV`（数据 `{lv1` / `{ali1` / `{lkb1` 等，`ALV0Value::readAccess` 从原子变量取 lux） |
| ACPI | `EFI/OC/ACPI/` **缺少 SSDT-ALS0.aml**（git 仓库里仍有该文件，config 里也有对应条目 —— 说明是运行时丢失，不是从未做过） |
| 系统表现 | 系统设置 → 显示器：只有「亮度」「颜色描述文件（Unknown Display）」「高动态范围」，**没有「自动调节亮度」复选框** |

![显示器设置没有自动调节亮度](images/displays-no-auto-brightness.png)

## 2. 为什么缺这一个文件就全废

macOS 10.15 起，背光/自动亮度链路要求系统里存在 **ACPI0008（Ambient Light Sensor）设备**：

- `AppleBacklightExpert` / CoreBrightness 只有在检测到 ACPI0008 设备时才会向用户暴露「自动调节亮度」选项；
- 真正参与运算的光照值来自 **SMC 键 `ALV0`**（真机 MacBook 上由 SMC 直接更新）；
- VirtualSMC 官方插件 `SMCLightSensor.kext` 的作用就是「把 ACPI0008 设备的 `_ALI` 读出来 → 写进 SMC」，所以它必须有 ACPI0008 才能工作（`_CID` 约定为 `smc-als`）。

本机的做法是把第二步换成自己的 `AMDSFHALSPlugin`（数据源是真实 SFH 传感器，而不是 ACPI 常量）。**第一步（ACPI0008 设备）缺失，整条链就断在第一环**，表现就是「连复选框都没有」。

`SSDT-ALS0.aml` 内容（字符串可见）：

```
Device (ALS0) { _HID = ACPI0008, _CID = "smc-als", _STA(按 _OSI "Darwin" 生效), _ALI, _ALR }
```

## 3. 已做的处理与验证步骤

```bash
# 已执行（2027-01-02）
cp SSDT-ALS0.aml /Volumes/EFI/EFI/OC/ACPI/
# config.plist：ACPI → Add 第 0 项 = { Comment: ALS0 fake ambient light sensor (ACPI0008) for auto-brightness, Enabled: true, Path: SSDT-ALS0.aml }
#   改动前备份：/Volumes/EFI/EFI/OC/config.plist.bak-als-YYYYmmdd-HHMMSS
```

重启后按顺序验证：

1. 系统设置 → 显示器：应出现 **「自动调节亮度」** 复选框（有 = ACPI0008 生效）。
2. 勾选它，然后用手指遮住屏幕下方（摄像头附近）的环境光窗口 5–10 秒：
   - 屏幕**变暗** → `ALV0` 真的被 CoreBrightness 消费了，**真·自动亮度成立**；
   - 屏幕**毫无反应** → ACPI 这一环通了，但 SMC `ALV0` 没被消费，需要继续查 `vsmcHandler` 是否被 VirtualSMC 调用（下一步：DEBUG 版 VirtualSMC + `-vsmcdbg`，或用 `smcread -s` 看 `ALV0` 是否存在）。
3. 撤销方式：把 `ACPI → Add` 里 SSDT-ALS0 的 `Enabled` 改回 `false`（或删条目）即可回到现状。

> 备注：本次诊断尝试过自己写 AppleSMC 用户态读取器（80 字节 `SMCKeyData_t`，selector 2，`data8=9` 关键词查询），返回 `0x84`（key not found），连 `OSK0/#KEY` 也读不到，说明该读取器与 VirtualSMC 1.3.9 的 user client ABI 对不上，**不能据此判断 `ALV0` 是否存在**。可靠判据仍然是「复选框 + 遮光实测」。

## 4. 原彩（True Tone）调研结论

### 4.1 原生 True Tone 需要什么

| 条件 | 本机 |
|---|---|
| 显示端经 `DisplayServices` 报告「支持 True Tone」（Apple 机型白名单 + 面板能力） | ❌ OLED eDP 面板不是 Apple 机型，`Unknown Display` |
| 存在**色温/色度**（CCT / chromaticity）环境光传感器 —— True Tone 本质是「按环境光白点做白点补偿」，只有亮度不够 | ❌ AMD SFH MP2 的 ALS 报告只有 lux（`Ampersand,Lux` 单值） |
| CoreBrightness 的 `CBTrueToneClient` 能拿到可用 CCT 范围（`getCCTRange:`） | ❌ 无 CTS 时 `truetone on` 直接返回「hardware unsupported」(exit 1) |

结论：**原生原彩不可能**。任何「让系统里的 True Tone 开关真的变灰/可用」的路子都要伪造 CTS 数据，等于自己写一套假原彩。

### 4.2 GitHub 上可用的现成项目

| 项目 | 作用 | 适配本机 |
|---|---|---|
| [retroplasma · Pseudo True Tone gist](https://gist.github.com/retroplasma/f5cb10977246338fbb2deb650f895e3d) | 用**摄像头**每 2 分钟估一次环境色温，再通过 `CBBlueLightClient` 的 `setStrength:withPeriod:commit:` 改 Night Shift 强度，做出「伪原彩」；有菜单栏 App 生成脚本（`create_pseudo_true_tone_app.sh`） | ✅ 可直接跑（本机 XiaoMi Webcam 可用）；缺点是每 2 分钟占用摄像头（有绿灯提示），需要摄像头/屏幕录制权限 |
| [theodrosyimer/corebright](https://github.com/theodrosyimer/corebright) | 极小的 CLI：`truetone on/off/status`（`CBTrueToneClient`）、`nightshift`（`CBBlueLightClient`） | 🟡 可编可跑，但本机 `truetone` 会返回「hardware unsupported」；`nightshift` 可用，适合当脚本的执行端 |
| [davidnoyes/EZDisplay](https://github.com/davidnoyes/EZDisplay) | 菜单栏 App，含 Night Shift / True Tone 开关、暖度、定时 | 🟡 同上，True Tone 部分在本机不可用，Night Shift 部分可用 |
| [martinrusetski/true-tone-manager](https://github.com/martinrusetski/true-tone-manager) | 按 App 自动开关 True Tone（工作时关、娱乐时开） | ❌ 依赖真实 True Tone 能力 |
| acidanthera/VirtualSMC · `SMCLightSensor.kext` | 官方示例插件：ACPI0008 `_ALI` → SMC `ALV0` | 🟡 本机已有自建 `AMDSFHALSPlugin` 做同一件事，**不要再装 SMCLightSensor**（会重复 addKey 抢 `ALV0`） |

> 注：本机早期那个「假原彩」属于「SSDT-ALS0 + 常量 lux」的组合 —— 只有设备、没有真实数据，所以亮度不会动。这次补回 SSDT-ALS0 的同时，`ALV0` 背后是**真实传感器读数**，性质不一样。

### 4.3 推荐方案

| 方案 | 做法 | 优点 | 缺点 |
|---|---|---|---|
| **A. 真·自动亮度（已修，待验证）** | 本次的 SSDT-ALS0 + SFH `ALV0` | 系统原生、零常驻进程 | 需重启验证；若 `ALV0` 未被消费则要再排 |
| **B. 自研「ALS 伪原彩」（推荐做）** | 常驻小工具：读 `com_amdsfh_als` 的 `Ampersand,Lux`（`ioreg` 属性，免 root、无摄像头），把 lux 映射成 CCT 偏移，再调 `CBBlueLightClient setStrength:` | 用**真实光照**、不占摄像头、无权限弹窗；可做成菜单栏开关 | 仍是启发式：只能区分「暗光偏暖 / 强光偏冷」，分不清白炽灯与暖白 LED |
| C. 现成方案 | 直接用 Pseudo True Tone（摄像头估色温） | 立刻能用，色温判断比 lux 启发式准 | 每 2 分钟开摄像头（绿灯 + 权限），视频/全屏需要额外处理 |

如果要做 B，映射思路（可直接实现）：

```
lux < 10          → strength 0.60（暗光，室内白炽灯假设 ~2700K）
10 ≤ lux < 50     → 0.45
50 ≤ lux < 200    → 0.25
200 ≤ lux < 1000  → 0.10
lux ≥ 1000        → 0.00（白天，不做偏色）
+ 变化速率限幅（每 30 s 最多变 0.05）+ 屏幕最暗/睡眠时暂停
```

## 5. 还没解决的疑点（下一步）

1. `vsmcHandler` 是否真的被 VirtualSMC 调用、`ALV0` 是否真的进了 SMC 键表 —— 需要重启后看复选框是否出现，或用 DEBUG 版 VirtualSMC + `-vsmcdbg` 开日志（当前 release 版 kext 的 `IOLog` 不进 unified log，近 6 小时 `kernel` 日志里一条 `AMDSFHALS` 也没有）。
2. 若复选框出现但亮度不跟随：优先查 `ALV0` 是否被 CoreBrightness 订阅（可用 `log stream --predicate 'subsystem CONTAINS "corebrightness"'` 观察），再考虑给 `ALV0` 加 `{lv1` 通知（VirtualSMC 事件 API）。
3. 颜色描述文件显示 `Unknown Display`：与 OLED EDID override 有关，原彩即便能做也建议先修好 EDID/色彩描述文件。
