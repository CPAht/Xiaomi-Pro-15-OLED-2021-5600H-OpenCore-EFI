# EFI — 小米笔记本 Pro 15 OLED 2021 · Ryzen 5 5600H · macOS Sequoia 15.8.3

OpenCore boot EFI for the **Xiaomi Notebook Pro 15 OLED 2021** (TM2107 / Timi A35S), AMD Ryzen 5 5600H (Renoir / Zen3), Radeon Renoir `0x1638`, 3456×2160 OLED panel.

**指纹现在是真的「触控 ID」了** — FPC 1022 (`10a5:9200`) 通过 [NativeTouchID](https://github.com/lzhoang2801/NativeTouchID) 的 kext + 我们自研的 `fpc1022` 传感器后端，在**系统设置里原生录入**、**锁屏解锁**、**睡眠唤醒后解锁**全部真机跑通，不再需要 PAM 模块或辅助功能注入的假方案 → [`06_Fingerprint_FPC/`](06_Fingerprint_FPC/)。

> **⚠️ 免责声明：** 本仓库仅为参考 EFI。SMBIOS 的 SystemSerialNumber / MLB / SystemUUID / ROM **已清空（或置零）**，使用前请自行用 GenSMBIOS 为本机生成一套合法 SMBIOS（机型 MacBookPro16,2），**不要复用**仓库里任何序列号 / UUID / ROM。

## 机器信息

| 项目 | 详情 |
|---|---|
| 笔记本 | 小米笔记本 Pro 15 OLED 2021，TM2107 / Timi A35S |
| CPU | AMD Ryzen 5 5600H（Renoir，Zen3，6C/12T） |
| iGPU | AMD Radeon Renoir Graphics `0x1638`，DCN 2.1，VRAM 2GB，Metal 3 |
| 屏幕 | eDP OLED 3456×2160@60，10 bpc |
| 内存 / 硬盘 | 16GB / NVMe IM N4PA 1TB |
| 指纹 | FPC 1022 `10a5:9200`，112×88 @508dpi，TLS1.2-PSK → **原生 Touch ID**（见下文） |
| 环境光 | AMD SFH MP2 `1022:15e4`（ALS，MP2C） |
| Wi‑Fi / 蓝牙 | Intel AX210（Wi‑Fi 6E）+ Intel BT |
| 摄像头 | XiaoMi Webcam（UVC，可用） |
| SMBIOS | MacBookPro16,2（序列号已清空） |
| 引导 / 系统 | OpenCore **1.0.9** · macOS **15.8.3（24H241）** · Darwin 24.6.0 · SIP 全关（`csr-active-config = ef 0f 00 00`） |

## 硬件 → 功能 → 驱动

| 硬件 | 已实现功能 | Kext / SSDT / config |
|---|---|---|
| **CPU** R5 5600H | CPU 电源管理、SMC 温度/频率、`plugin-type=1` | SMCProcessorAMD 1.0.4 · SSDT-PLUG-ALT · X86PlatformPlugin |
| CPU | AMD 型号伪装、核心/拓扑补丁、MCE 上报关闭 | RestrictEvents 1.1.7 · CPUID / commpage 补丁 · AppleMCEReporterDisabler 1.2 |
| **iGPU** Renoir `0x1638` | 图形加速、Metal 3、内屏 framebuffer | **TurboAPU 0.7.5**（`io.github.weachy.TurboAPU`，REL-075-2026-12-30）· Lilu 1.7.3 |
| iGPU | 内屏 EDID override | DeviceProperties `AAPL00,override-no-connect` @ `PciRoot(0x1)/Pci(0x8,0x1)/Pci(0x0,0x0)` |
| **OLED 屏** | 亮度滑块、Fn 亮度键、AUX nits 背光通路 | TurboAPU AUX nits · SSDT-PNLF · BrightnessKeys 1.0.4 · boot-arg `-NRedOLED` |
| **环境光 ALS** `1022:15e4` | 照度采样（实测 10→11 lux 动态变化）、SMC `ALV0` 通路 | AMDSFHLightSensor 1.0.0（`com_amdsfh_als`）· AMDSFHALSPlugin 1.0.0（→ VirtualSMC）· **SSDT-ALS0（ACPI0008，`_CID = smc-als`）** |
| **音频** Family 17h HD Audio | 扬声器、耳机口、数字麦克风 | AppleALC 1.9.9 · `layout-id = 13` @ `PciRoot(0x1)/Pci(0x8,0x1)/Pci(0x0,0x6)` |
| **Wi‑Fi** Intel AX210 | 无线网络（itlwm） | AirportItlwm-Sequoia 2.4.0 |
| **蓝牙** Intel AX210 | 蓝牙键鼠/音频 + 唤醒恢复 | IntelBluetoothFirmware 2.5.0 · IntelBTPatcher 2.5.3 · BlueToolFixup 2.7.6（lshbluesky fork） |
| **键盘** PS/2 | 内置键盘、Fn 组合键 | VoodooPS2Controller 2.3.8 + VoodooPS2Keyboard |
| **触摸板** I2C | 指针、手势、按键、压感 | VoodooI2C 2.9.1 · VoodooGPIO 1.1 · VoodooI2CHID 1.0 · **VoodooInput 1.1.7（必须放在 Kexts 顶层）** |
| **电池** EC | 电量、充电状态、SMC 电池键 | VirtualSMC 1.3.9 · SMCBatteryManager 1.3.9 |
| **USB** | 端口映射、USB 供电属性 | USBMap 1.1 · SSDT-USBX |
| EC / SMBus | EC、SBUS 电源资源 | SSDT-EC · SSDT-MCHC-SBUS |
| 睡眠/唤醒 | 唤醒源白名单（开盖 / 电源键）、AMD 唤醒黑屏修复 | SSDT-GPRW（+`.dsl`）· GPRW→XPRW rename · SSDT-XTSWAK · SSDT-EXT3-WSC · SSDT-XOSI · `darkwake=0` |
| SMU 直通 | ryzenadj / zenmaster 类 SMU 访问 | DirectHW 1.4 |
| SMC 完整性 | SMC 标识伪装 | ForgedInvariant 1.6.0 |
| **指纹** FPC 1022 | **原生 Touch ID**：设置页录入、锁屏解锁、唤醒后解锁 | NativeTouchID 1.0.1（kext）+ `ntidd` 用户态守护 + `fpc1022` 传感器后端 |
| 引导层 | OpenCore、NVRAM 重置入口、Shell | OpenCore.efi · OpenRuntime.efi · ResetNvramEntry.efi · OpenShell.efi |

## 实现情况总表（2027-01-02 实测）

| 能力 | 状态 | 说明 |
|---|---|---|
| iGPU 加速 / Metal 3 | ✅ | TurboAPU 0.7.5 |
| OLED 亮度滑块 + Fn 亮度键 | ✅ | AUX nits 通路，`-NRedOLED` + SSDT-PNLF |
| **指纹 → 原生 Touch ID 录入** | ✅ | 系统设置 →「触控 ID 与密码」→ 添加指纹，原生动画/分阶段提示，6 次采样通过 |
| **指纹 → 锁屏解锁** | ✅ | `match: uid=501 score=0.758`，无需 PAM / 无需注入密码 |
| **指纹 → 睡眠唤醒后解锁** | ✅ | 唤醒后 `fpc1022 reinitialized` → `match score=0.710`，biometrickitd `TouchID state:3 - Active` |
| 音频：扬声器 / 耳机 / 麦克风 | ✅ | AppleALC，`layout-id=13`；默认输入 `AMD Digital Microphone` |
| Wi‑Fi（itlwm） | ✅ | AirportItlwm-Sequoia 2.4.0 |
| 蓝牙 + 唤醒恢复 | ✅ | Intel Bluetooth 三件套（lshbluesky fork） |
| 键盘 / I2C 触摸板 | ✅ | VoodooPS2 2.3.8 + VoodooI2C 2.9.1 + VoodooInput 1.1.7 |
| 电池 / SMC 键 | ✅ | VirtualSMC + SMCBatteryManager |
| **HID 传感器服务（温度/电压/电流）** | 🟡 | 新 kext `AMDHIDSensors`：CPU 温度（AMD SMN THM 寄存器）、电池电压/电流/温度，按 Apple `0xFF00/5`、`0xFF08/2·3` 的用法页发布成原生 `IOHIDEventService`，第三方 app 可直读；**已注入 EFI，待重启验证**。见 `docs/HID传感器与背光标定-实现说明.md` |
| **内屏背光标定（nits 元数据）** | 🟡 | 同一 kext 给 `AppleBacklightDisplay` 补 `backlight-calibration-parameters` / `backlight-marketing-table` / `Lmin|Lmid|LmaxProduct`（2/200/400 nits，16.16），**不接管亮度**；待重启验证 |
| **自动亮度（真实 ALR 曲线）** | ✅ | 从本机 Windows 注册表解出厂商曲线 `0 lux→20%`、`101→50%`、`201→80%`、`901→100%`，配 `CRI=3000 ms / CS=50%` 步进；`tools/alrbright/` 读 `Ampersand,Lux` 后经 **IOKit `IODisplaySetFloatParameter`** 调亮度（实测 DisplayServices 路径会被 AppleBacklight probe/restore 在 6 秒内拉回启动值，已弃用）。**已启用常驻**（LaunchAgent，手调亮度自动让位 30 分钟）。见 `docs/Windows电源驱动与系统报告-对照本机落地清单.md` |
| S3 睡眠、开盖唤醒 | ✅ | SSDT-GPRW 白名单 + SSDT-EXT3-WSC |
| 摄像头 | ✅ | XiaoMi Webcam（UVC 免驱） |
| 环境光照度传感器 | ✅ | 硬件读数真实变化（10→11 lux），SMC `ALV0` 通路已建 |
| 自动亮度（系统「自动调节亮度」） | 🟡 | 需要 ACPI0008 设备 + SMC `ALV0` 同时在线；`SSDT-ALS0` 已于 2027-01-02 补回 EFI，**待重启验证** |
| 原生原彩显示（True Tone） | 🟡 | 链路已逆向清楚：不需要伪造 `DisplayServices` 能力位，只要 ALS 以 `IOHIDEventService`（0xFF00/4）+ `crgb=1` + XYZ/CCT 事件上报。kext `AMDSFHALSHID` 已构建（`kexts/AMDSFHALSHID/`），**待上机加载验证**；详见 `docs/原彩逆向-一加平板2Pro项目分析与本机复用方案.md` |
| **软件 CCT 通道 / 白点跟随环境色温** | 🟡 | 已实现并跑通：摄像头估 CCT（重复性 ±25K）→ CoreGraphics 逐通道 gamma 白点平移，工具 `tools/alscct`；它同时充任原生原彩链路的「色温源」（写入 kext 的 `hw.alscct`） |
| 开机 / 重启后首次登录取指纹 | ❌ | macOS 键盘解锁走 keybag/AKS，第三方指纹无解锁权限；**已放弃该项** |
| GUI 管理员密码框填指纹 | ❌ | 密码在 PAM 之前就被收集，第三方无法拦截 |
| **VCN 硬件编解码** | ✅ | 实测 VCN 2.2 真在跑（`VCN0Dec` 计数器 5–18/轮）：H.264 硬解比软解快 24–34%；HEVC 硬解**比软解慢 13–20%**但省一半 CPU；硬编 1080p 200fps / 4K HEVC 38fps。4K60 HEVC 上不去（35–43fps）。见 `docs/VCN硬件编解码能力实测.md` |
| HDMI 音频 / 外接显示 | ✅ | 用户实机确认：外接显示 + HDMI 音频均正常 |

图例：✅ 已验证 · 🟡 有条件可用 / 待验证 · ❌ 不可用 · ❓ 未测。

## 还没实现的硬件（明确清单）

1. **原生 True Tone（原彩显示）** — 结论已修正：`DisplayServices` 白名单不是障碍，CoreBrightness 只认「ALS HID 事件里带颜色」。本机 SFH 仅给 lux，色温由 `tools/alscct`（摄像头）提供，两者合成后经 kext `AMDSFHALSHID`（用法页 0xFF00/4 + `crgb=1` + XYZ 事件 + CCT 字段）上报。kext 已能编译/打包/签名，**尚未 `kmutil load` 实机验证**；Intel + `MacBookPro16,2` 是否同样吃 `crgb` 是唯一待验证点。详见 `docs/原彩逆向-一加平板2Pro项目分析与本机复用方案.md`。
2. **开机首次登录用指纹** — macOS 在登录窗之前就要解密 keybag，第三方传感器没有这条通路；用户已明确不做。
3. **GUI 管理员授权框（SecurityAgent）自动填指纹** — 密码在 PAM 之前收集，只能走 `sudo` 侧。
4. **4K60 HEVC 流畅播放** — VCN2 硬解 35fps、软解 43fps，都喂不满 60fps；这是 Renoir + 当前驱动的上限，不是可开关项。详见 `docs/VCN硬件编解码能力实测.md`。
6. 读卡器等其他外设 — 本机无明显缺失项，未做专项验证。

## 指纹：原生 Touch ID（FPC 1022）

### 架构

```
系统设置 / SecurityAgent / loginwindow
        │  (Apple 私有 BiometricKit 协议)
biometrickitd  ──►  NativeTouchID.kext (com.lzhoang2801.NativeTouchID 1.0.1)
                            │  IOKit user client + Unix socket /var/run/ntid.sock
                    ntidd  (launchd: com.lzhoang2801.ntidd)
                            │  INTIDSensorDriver 接口
                    fpc1022 传感器后端 (daemon/sensors/fpc1022)
                            │  USB 10a5:9200 · TLS1.2-PSK（主机做 TLS 服务端）
                        FPC 1022 传感器 (112×88, 5.6×4.4 mm)
```

- kext 一行不改，全部机型差异都在用户态后端：`daemon/sensors/fpc1022/` 实现 `INTIDSensorDriver`，`daemon/matcher/fpc/` 自带相关性匹配器，并在 `ntid_sensor_registry.cpp::registerBuiltInDrivers()` 注册。
- 关键技术点（我们踩过的坑）：**匹配成功后不得自行 `disarm()`**（违反布防契约会让录入卡在「继续调整，获取指纹边缘」）；`extend-enroll` 必须回传合并后的 `updatedBlob`。
- 提速手段：常驻布防 standby、轮询 250ms → 25ms、`kFingerUpTimeoutMs` 1500 → 400、arm profile `45/45/45`、匹配早退出（`earlyExitScore = max(threshold+0.20, 0.62)`），匹配时延由 ~224ms 降到局部扫描即可命中。

### 安装 / 更新

```bash
# 1) kext 已在 EFI 里（Kernel → Add 第 2 项，Comment: V1.0.1-FPC1022）
#    /Volumes/EFI/EFI/OC/Kexts/NativeTouchID.kext

# 2) 用户态（每次编译后）
cd <NativeTouchID 源码>
xcodebuild -project NativeTouchID.xcodeproj -target ntidd -configuration Release build
sudo cp build/Release/ntidd /usr/local/libexec/ntidd
sudo cp build/Release/ntidctl /usr/local/bin/ntidctl

# 3) 守护进程（launchd）
sudo launchctl bootout system/com.lzhoang2801.ntidd 2>/dev/null
sudo launchctl bootstrap system /Library/LaunchDaemons/com.lzhoang2801.ntidd.plist
sudo ntidctl status
```

- 守护进程：`/Library/LaunchDaemons/com.lzhoang2801.ntidd.plist`（`RunAtLoad=1`、`--sensor auto --verbose`、日志 `/var/log/ntidd.log`）
- 模板库：`/var/db/NativeTouchID/`（root 0700，`NFP1` 格式，含 zone 位图与多份模板）
- 排查：`sudo ntidctl status` 看 `mode/op`（`mode=0 op=0` 而核心仍持 op ＝ 驱动误解除布防）

### 实测日志（摘）

```
enroll: sample 6/6 quality=0.86 coverage=1.00
match: uid=501 score=0.758 slot=0 zones=0x1ff zfrac=0.98
fpc1022 reinitialized                      # 睡眠唤醒
match: uid=501 score=0.710 slot=2
biometrickitd  TouchID state:3 - Active
```

### 与上游的关系

- 基础工程：[lzhoang2801/NativeTouchID](https://github.com/lzhoang2801/NativeTouchID)
- 上游讨论：[hackintosh-user/hack-touchid #31](https://github.com/hackintosh-user/hack-touchid/issues/31#issuecomment-8182990497) — 我们在此反馈了 FPC1022 后端的实测进展（TLS session 测试未跑，因为本机已用自研后端全链路跑通）。
- Windows 驱动逆向（`011.26.1.40`，OFilm/FPC）结论：`fpc_disum.dll` 有 24 条命令 / 11 个事件，我们只用了 8 条；因命令 ID 只能从 dispatch 反推、盲发有落进 `CMD_FUSE_DEVICE` 造成**不可逆熔丝**的风险，未做盲发；已落地的优化是坏点清洗、分块归一化、覆盖率/zone/方向场评分。详见 `docs/FPC1022-Windows驱动逆向与优化.md`。

## 环境光 / 自动亮度 / 原彩

| 环节 | 现状 |
|---|---|
| 硬件 | AMD SFH MP2 `1022:15e4`（`compatible = pci1d72,2031 / pci1022,15e4 / MP2C`） |
| 驱动 | `AMDSFHLightSensor.kext`（`IOClass com_amdsfh_als`，`IOPCIPrimaryMatch 0x15E41022`，`IOProbeScore 9000`）→ 真机 `com_amdsfh_als` 节点 active |
| 读数 | 节点属性 `Ampersand,Lux` 实测 **10 → 11 lux** 动态变化（00:56 室内暗光） |
| 上报 | `AMDSFHALSPlugin.kext` 经 `VirtualSMCAPI::addKey` 提交 `ALV0 / ALV1 / ALI0 / ALI1 / ALRV` 到 VirtualSMC |
| ACPI | `SSDT-ALS0.aml`：`Device ALS0 { _HID = ACPI0008, _CID = "smc-als", _ALI, _ALR, _STA }` |
| 症状 | 系统设置 → 显示器 **没有「自动调节亮度」复选框**（截图见 `docs/`） |
| 根因 | macOS 从 10.15 起要求系统里存在 ACPI0008 环境光设备才会启用自动亮度；**`SSDT-ALS0.aml` 在后续某次 EFI 维护中丢失，config 里的 `ACPI → Add` 条目也一起没了** |
| 处理 | 2027-01-02 已把 `SSDT-ALS0.aml` 放回 `EFI/OC/ACPI/` 并在 `ACPI → Add` 第 0 项启用（改前备份 `config.plist.bak-als-*`） |
| 待验证 | 重启后看「显示器」页是否出现「自动调节亮度」；再遮住屏幕下方传感器观察亮度是否跟随 |

原彩（True Tone）的可做性与推荐方案见 `docs/ALS-自动亮度与TrueTone调研.md`。

**CCT（色温）通道的硬件穷尽分析 + 已落地实现**见 [`docs/CCT色温通道-硬件穷尽分析与实现.md`](docs/CCT色温通道-硬件穷尽分析与实现.md)：SFH 只有 `0x10514 & 0x7FFF` 一个 lux 值（反汇编证据），ACPI 命名空间无环境光设备，唯一带 RGB 的器件是 UVC 摄像头；原型 `tools/alscct` 已完成 传感器→CCT→白点 三层闭环（`read` / `apply --cct` / `auto` / `reset`）。

## Boot-args

```
-FIPeriodic itlwm_he=1 -btlfxallowanyaddr -btlfxboardid -NRedOLED darkwake=0
```

## Kext 清单与上游

| Kext | 版本 | 上游 | 备注 |
|---|---|---|---|
| Lilu | 1.7.3 | [acidanthera/Lilu](https://github.com/acidanthera/Lilu) | |
| VirtualSMC | 1.3.9 | [acidanthera/VirtualSMC](https://github.com/acidanthera/VirtualSMC) | |
| SMCBatteryManager | 1.3.9 | 同上 | |
| SMCProcessorAMD | 1.0.4 | [lorys89/SMCProcessorAMD](https://github.com/lorys89/SMCProcessorAMD) | |
| **TurboAPU** | 0.7.5 | 社区构建（bundle id `io.github.weachy.TurboAPU`，`VersionInfo REL-075-2026-12-30`） | 替代 NootedRed，提供 AUX nits 背光 |
| AppleALC | 1.9.9 | [acidanthera/AppleALC](https://github.com/acidanthera/AppleALC) | |
| RestrictEvents | 1.1.7 | [acidanthera/RestrictEvents](https://github.com/acidanthera/RestrictEvents) | |
| BrightnessKeys | 1.0.4 | [acidanthera/BrightnessKeys](https://github.com/acidanthera/BrightnessKeys) | |
| BlueToolFixup | 2.7.6 | [lshbluesky](https://github.com/lshbluesky) fork | |
| IntelBluetoothFirmware / IntelBTPatcher | 2.5.0 / 2.5.3 | [lshbluesky](https://github.com/lshbluesky) fork | 修复唤醒后蓝牙 |
| AirportItlwm (Sequoia) | 2.4.0 | [zxystd/itlwm](https://github.com/zxystd/itlwm) | 匹配表沿用本机完整 IOPCIMatch |
| ForgedInvariant | 1.6.0 | [ChefKissInc/ForgedInvariant](https://github.com/ChefKissInc/ForgedInvariant) | |
| VoodooI2C / VoodooGPIO / VoodooI2CHID | 2.9.1 / 1.1 / 1.0 | [alexandred/VoodooI2C](https://github.com/alexandred/VoodooI2C) | |
| VoodooInput | 1.1.7 | 同上（取自 `VoodooI2C.kext/Contents/PlugIns/`） | **必须置于 Kexts 顶层并单独加入 Kernel → Add** |
| VoodooPS2Controller | 2.3.8 | [acidanthera/VoodooPS2](https://github.com/acidanthera/VoodooPS2) | |
| AppleMCEReporterDisabler | 1.2 | 社区（XLNC） | |
| USBMap | 1.1 | [USBToolBox/kext](https://github.com/USBToolBox/kext) | |
| DirectHW | 1.4 | [dcook/DirectHW](https://github.com/dcook/DirectHW) | SMU 直通 |
| **AMDSFHLightSensor / AMDSFHALSPlugin** | 1.0.0 | 本机自建（无公开上游） | SFH MP2 ALS → SMC |
| **NativeTouchID** | 1.0.1 | [lzhoang2801/NativeTouchID](https://github.com/lzhoang2801/NativeTouchID) | FPC1022 后端为本机自建 |

> 本 EFI 不含 WhateverGreen / NVMeFix / HibernationFixup / FeatureUnlock / NootedRed（已被 TurboAPU 取代）。

## ACPI SSDT

`SSDT-ALS0`（ACPI0008 环境光设备）· `SSDT-EC` · `SSDT-GPRW`（+`.dsl`）· `SSDT-MCHC-SBUS` · `SSDT-PLUG-ALT` · `SSDT-PNLF`（+`.dsl`）· `SSDT-PTSWAK` · `SSDT-EXT3-WSC` · `SSDT-USBX` · `SSDT-XOSI`（需配合 `_OSI → XOSI` 改名）

## Drivers / Tools

- Drivers：`OpenRuntime.efi`、`ResetNvramEntry.efi`
- Tools：`OpenShell.efi`

## 使用前

1. 用 GenSMBIOS 生成自己的 MacBookPro16,2 SMBIOS，填 `PlatformInfo → Generic`。
2. 检查 `config.plist`：PCI 路径、USBMap、`layout-id`、kext 顺序都是本机专用。
3. 不要复用本仓库中的任何序列号 / UUID / ROM。
4. 指纹部分需要额外的用户态组件（`ntidd` / `ntidctl` / 模板库），见 `06_Fingerprint_FPC/`。

## 相关文档

- [`06_Fingerprint_FPC/README.md`](06_Fingerprint_FPC/README.md) — 触控 ID（NativeTouchID + FPC1022）部署与排错
- [`docs/FPC1022-NativeTouchID-部署说明.md`](docs/FPC1022-NativeTouchID-部署说明.md) — 部署/回滚全流程
- [`docs/FPC1022-Windows驱动逆向与优化.md`](docs/FPC1022-Windows驱动逆向与优化.md) — Windows 驱动逆向与匹配算法优化
- [`docs/ALS-自动亮度与TrueTone调研.md`](docs/ALS-自动亮度与TrueTone调研.md) — 自动亮度根因、原彩可行性、可选项目
- [`docs/CCT色温通道-硬件穷尽分析与实现.md`](docs/CCT色温通道-硬件穷尽分析与实现.md) — 全硬件穷尽分析、CCT 三条路线对比、GitHub 同类项目、`tools/alscct` 原型与实测
- [`tools/alscct/`](tools/alscct/) — CCT 通道原型源码（`alscct.m`，无第三方依赖）
- [`docs/VCN硬件编解码能力实测.md`](docs/VCN硬件编解码能力实测.md) — VCN 硬解/硬编矩阵、`VCN0Dec` 计数器证据、可复现命令
- [`tools/vcntest/`](tools/vcntest/) — VideoToolbox/VCN 测试台（`vcntest.m` + `vcnpoll.py`）
- [`docs/原彩逆向-一加平板2Pro项目分析与本机复用方案.md`](docs/原彩逆向-一加平板2Pro项目分析与本机复用方案.md) — 一加平板原彩链路全逆向（用法页/`crgb`/XYZ/CCT 常量/色温换算）、可复用件盘点、本机三层方案
- [`kexts/AMDSFHALSHID/`](kexts/AMDSFHALSHID/) — 原生 ALS 事件服务 kext（源码 + `build.sh` + 安装/卸载脚本）
- [`docs/HID传感器与背光标定-实现说明.md`](docs/HID传感器与背光标定-实现说明.md) — HID 传感器服务协议（用法页/事件/读数换算）、AMD SMN 温度来源、CoreBrightness 背光标定、验证与回滚
- [`kexts/AMDHIDSensors/`](kexts/AMDHIDSensors/) — HID 传感器 + 背光标定 kext（源码 + `build.sh` + 装卸脚本）
- [`docs/Windows电源驱动与系统报告-对照本机落地清单.md`](docs/Windows电源驱动与系统报告-对照本机落地清单.md) — Windows 侧 ALR 亮度曲线/强制 S3 注册表与 AIDA+ACPI 全量报告的逐项对照：哪些本机已有、哪些不必移植、哪些是新料
- [`tools/alrbright/`](tools/alrbright/) — 自动亮度：`alrset`（DisplayServices 亮度读写）+ `alrbright.sh`（ALS lux → ALR 曲线 → 渐进调光）+ 可选 LaunchAgent

## 变更记录

- **2027-01-02（自动亮度已启用）**：`tools/alrbright` 改用 IOKit 亮度通路并装上 LaunchAgent 常驻；实测 lux 43 → 33% 亮度稳定跟随，手动调亮度会暂停 30 分钟/光线变化 ±25% 后恢复。

- **2027-01-02（Windows 材料对照 / 自动亮度曲线）**：解出 `电源驱动` 里 `ALRPoints.reg` 的厂商自适应亮度曲线（0/101/201/901 lux → 20/50/80/100%）与节奏参数（CRI 3000 ms、CS 50%），新增 `tools/alrbright`——`alrset` 经 DisplayServices 读写内屏亮度、`alrbright.sh` 按曲线渐进跟随，实测读 `0.8401`、写 1:1 生效、`lux=42 → 32.5%`；默认只算不改。同时核对 `xm系统报告`：SSDT/ACPI 补丁与 EFI 等价覆盖（无需补）、夜间省电指南已落地 90%（FeatureFlags 已于 11-25 生效、pmset 已优化、内核已有 Disable RTC wake scheduling），实际唤醒源是 USB 2.4G 接收器的 HID 活动；面板确认 `SAMSUNG ATNA56XG04-0`，背光标定 nits 假设成立。
- **2027-01-02（HID 传感器 / 背光标定）**：新增 `kexts/AMDHIDSensors`——移植一加项目 `Sm8750HidSensor.h` 的发布模式（读数走注册表属性、服务按需读），把 CPU 温度（AMD SMN `0x00059800`，经主桥 0xB8/0xBC）、电池电压/电流/温度发布为原生 HID 传感器服务（`0xFF00/5`、`0xFF08/2`、`0xFF08/3`）；并按 `Sm8750BacklightProperties.h` 的 `publishCalibration` 给内屏补 2/200/400 nits 标定元数据（不接管亮度）。已注入 EFI，待重启验证。
- **2027-01-02（原彩逆向）**：逆向 `yzddmr6/onepluspad-2pro-macos`，锁定原生原彩的真实链路——`IOHIDEventService`（用法页 0xFF00 / 用法 4）+ `setProperty("crgb", 1, 32)` + `kIOHIDEventColorSpaceXYZ` 的 XYZ 事件 + `base|10` 色温字段，CoreBrightness 不再需要 `DisplayServices` 能力位；Krystek 1985 色温→XYZ 公式一并复用。产出 `kexts/AMDSFHALSHID`（可编译、可打包、ad-hoc 签名，`_kmod_info` 与系统现成 kext 逐字节对齐），待实机加载验证。
- **2027-01-02（VCN）**：新增 `tools/vcntest` 测试台，用 `HWChannel VCN0Dec/EncLLQ | Commands` 计数器实证 VCN 2.2 在干活：H.264 硬解 ×1.30–1.34、HEVC 硬解 ×0.80–0.87（省 CPU 但更慢）、硬编 1080p 200fps、4K HEVC 38fps。
- **2027-01-02（CCT）**：新增 `tools/alscct` 原型：摄像头灰世界 → McCamy CCT（实测重复性 ±25K）→ `CGSetDisplayTransferByTable` 逐通道白点增益（写入/回读均验证）；SFH 只有 lux、ACPI 无 ALS 设备、摄像头为唯一 RGB 器件的证据链落成文档。
- **2027-01-02**：EFI 全量刷新为本机当前状态；补回丢失的 `SSDT-ALS0.aml` 并在 `ACPI → Add` 启用；Touch ID（NativeTouchID 1.0.1 + FPC1022 后端）已在真机跑通录入/锁屏/唤醒，文档整章重写；新增 FP C1022 Windows 驱动逆向、ALS/原彩调研文档；TurboAPU 0.7.5 记录（旧文档里的 NootedRed/FeatureUnlock 已移除）。
- **2027-01-01**：修复触摸板（`VoodooInput.kext` 补到 Kexts 顶层并加入 `Kernel → Add`）。
- 更早：指纹旧用户态方案（`fpccap/fpcd/pam_fpc/FpcUnlock.app`），已废弃，见 `06_Fingerprint_FPC/README.md` 的「历史方案」一节。
