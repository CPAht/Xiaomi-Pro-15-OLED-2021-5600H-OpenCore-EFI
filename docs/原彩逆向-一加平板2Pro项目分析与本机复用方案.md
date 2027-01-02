# 原彩逆向笔记：一加平板 2 Pro 的原生原彩链路与本机复刻方案

> 对象：`https://github.com/yzddmr6/onepluspad-2pro-macos`（UnixNu / XNU 移植，一加平板 2 Pro，骁龙 8 Elite，macOS 直接跑在平板硬件上；本地浅克隆 62 MB / 2343 blob，817 个 `drivers/` 下的 .cpp/.h）。
> 目的：搞清它「原生原彩（True Tone）」到底怎么做到的，并找出能搬回本机（小米 Pro 15 OLED 2021 / Ryzen 5 5600H / macOS 15.8.3）的部分。
> 结论时间：2027-01-02。

---

## 一句话结论

**原彩不需要伪造 `DisplayServices` 的「显示器支持原彩」能力位，也不需要改内核——它只要求环境光传感器以 `IOHIDEventService` 的形态上报，并且事件里带颜色（XYZ）与色温（CCT），再加一行注册表属性 `crgb=1` 告诉 CoreBrightness「这条事件有颜色」。**

本机此前做不成，原因也就清楚了：我们只给 VirtualSMC 的 `ALV0`（一个 SMC 数值键），macOS 拿到的是「亮度」，而不是「带颜色的 ALS 事件」，于是 CoreBrightness 既算不出白点，系统设置里也不会给出开关。这与一加项目**自己早期的失败完全同构**（见 CHANGELOG 第 426 行：读不到光的颜色时，「原彩」只会一直偏暖，于是干脆把开关从系统设置里撤掉）。

---

## 一、代码级逆向：链路的三段

### 1) 服务形态：`IOHIDEventService`，用法页 0xFF00 / 用法 4

`drivers/soc/sensors/Sm8750Sensors/Sm8750Sensors.cpp`

| 位置 | 内容 |
| --- | --- |
| 67 行 | `class Sm8750AlsService : public IOHIDEventService` |
| 734–745 行 | `configure()`：建 `IOWorkLoop`，`DeviceUsagePage = 65280`、`DeviceUsage = 4` 组成用法对 `OSArray` |
| 765–766 行 | `getPrimaryUsagePage() { return 65280u; }` / `getPrimaryUsage() { return 4u; }` |
| 771–776 行 | `handleStart()`：`HIDServiceSupport=true`、`Built-In=true`、**`setProperty("crgb", 1, 32)`** |

`65280 = 0xFF00` 是 Apple 的厂商用法页，用法 4 就是环境光传感器。`crgb` 这行是关键开关，源码注释写得非常直白：

```
if (PS_LIGHT_RGB) setProperty("crgb", 1, 32);   // CoreBrightness: the events carry a colour, True Tone is available
```

### 2) 事件内容：XYZ 三通道 + 色温 + 照度

| 位置 | 内容 |
| --- | --- |
| 784 行注释 | `// CoreBrightness takes the colour from the XYZ components, and with a colour the lux from the illuminance rather than the level.` |
| 785–798 行 | `makeEvent()`：没有 kelvin 时只发 `ambientLightSensorEvent(now, lux_)`；**有 kelvin** 时发 `ambientLightSensorEvent(now, lux_, kIOHIDEventColorSpaceXYZ, x, y, z)`，再 `setDoubleValue(kIOHIDEventFieldAmbientLightSensorColorTemperature, kelvin)`、`setDoubleValue(kIOHIDEventFieldAmbientLightSensorIlluminance, lux)` |
| 815–822 行 | `copyEvent()` / `copyMatchingEvent()`：客户端来「要当前事件」时回同一条构造结果 |
| 825–834 行 | `publishAction()`：改完状态后 `dispatchEvent(ev, 0)`，事件真正被推给 HID 事件系统 |

字段常量在项目自带的 IOKit 头里补齐（`drivers/common/hid/IOKit/hid/IOHIDEvent.h:19–22`）：

```c
kIOHIDEventColorSpaceXYZ = 1,
kIOHIDEventFieldAmbientLightSensorColorTemperature = kIOHIDEventTypeAmbientLightSensor << 16 | 10,
kIOHIDEventFieldAmbientLightSensorIlluminance       = kIOHIDEventTypeAmbientLightSensor << 16 | 11,
```

> 本机 SDK（MacKernelSDK 的 `IOHIDEventFieldDefs.h`）里**只有** base|11（illuminance），**没有** base|10（色温）——所以这条路以前从没人做，是因为常量缺一格。

### 3) 色温 → XYZ 的换算

`drivers/soc/sensors/Sm8750Sensors/SensorsColour.h`（全文 24 行）：用 M. Krystek 1985 对普朗克轨迹在 CIE 1960 `u,v` 上的拟合（1000–15000 K），再由 `u,v` 转 XYZ：

```
u(t) = (0.860117757 + 1.54118254e-4 t + 1.28641212e-7 t²) / (1 + 8.42420235e-4 t + 7.08145163e-7 t²)
v(t) = (0.317398726 + 4.22806245e-5 t + 4.20481691e-8 t²) / (1 - 2.89741816e-5 t + 1.61456053e-7 t²)
X = lux · 1.5 · u/v      Y = lux      Z = lux · (4 - u - 10v) / (2v)
```

这套公式我们可以 1:1 复用：输入只有一个色温数值和一个 lux，跟硬件无关。

### 4) 系统侧：白点在 DPU 的线性光管线里算

- `docs/ARCHITECTURE.md:314`：传感器（自动亮度、原彩、自动旋屏）统一走 `IOHIDEventService`，环境光「附上光的颜色供'原彩'使用」。
- `docs/ARCHITECTURE.md:304`：显示走「中性色彩矩阵（PCC），**原彩和夜览的矩阵在各管道的 UCSC 里按线性光计算**」。
- `docs/CAPABILITIES.md:21`：传感器栏明确写「环境光、**色温**、加速度、翻盖」。

也就是说 CoreBrightness 只负责「算白点、下发矩阵」，真正把矩阵施加到画面的是显示控制器。本机的对应环节是 `CGSSetDisplayTransferByMatrix` / gamma 表（我们 `tools/alscct` 已经在用的那条路），系统原生 True Tone 会走同一条下发通道。

### 5) 演进史：三个阶段，正好是本机走过的路

`CHANGELOG.md`：

| 行 | 阶段 | 原文要点 |
| --- | --- | --- |
| 426 | 早期（#592、#593） | 「目前只能从光线传感器读到亮度，读不到光的颜色，'原彩'只会让屏幕一直偏暖，因此系统设置里暂时不再出现这一项」 |
| 376 | 突破（#597，@stmtc233） | 「屏幕的白色随环境光的颜色变化，可在系统设置的'显示器'里开关，默认打开」，因为「找到能给出色温的传感器」 |
| 207 / 312 | 精修（#797、#900） | 原彩/夜览**在线性光下计算**，避免偏色、无色带、无红色拖影 |

这一段是最有价值的证据：**开关能不能出现，取决于事件里有没有颜色**；开关出现之后，剩下的都是「矩阵算得对不对」的画质问题。

---

## 二、本机复刻方案（三层，已落地代码）

我们缺的从来不是「硬件 CCT 通道」的物理器件，而是「把已有数据包装成 Apple 认的形态」。三层拼起来就够：

| 层 | 本机现状 | 方案 |
| --- | --- | --- |
| 数据层 | SFH 只有融合 lux：`ioreg -rc com_amdsfh_als` → `"Ampersand,Lux" = 16`（`rd32(0x10514) & 0x7FFF`，500 ms tick，反汇编见 `docs/CCT色温通道-硬件穷尽分析与实现.md`） | 照度直接用 SFH；色温用 `tools/alscct`（摄像头估 CCT，实测重复性 ±25 K） |
| 呈现层 | 无任何 ALS HID 服务（`ACPI0008` 都没有） | 新增 kext `AMDSFHALSHID`：类结构照搬 `Sm8750AlsService`，用法页 0xFF00/4 + `crgb=1` + XYZ 事件 + CCT/illuminance 字段 |
| 控制层 | `tools/alscct` 自己算 gamma 白点 | kext 注册 `hw.alscct`（可写 sysctl），用户态守护把估到的色温写进去；kext 每 500 ms 读一次并补进事件 |

### 已交付的代码

```
kexts/AMDSFHALSHID/
├── src/AMDSFHALSHID.cpp       # IOHIDEventService 子类，~230 行
├── src/kmod_info.c            # 手工 kmod_info（不走 Xcode kext target）
├── Info.plist                 # 个性匹配 IOResources；OSBundleLibraries 含 IOHIDFamily
├── build.sh                   # clang + MacKernelSDK 一键构建
├── 安装原彩ALS服务.command
└── 卸载原彩ALS服务.command
```

构建验证（本机实跑，可复现）：

```
$ bash build.sh
[1/4] 编译 AMDSFHALSHID.cpp
[2/4] 编译 kmod_info.c
[3/4] 链接 KEXTBUNDLE
[4/4] 打包 .kext 并 ad-hoc 签名
完成：build/AMDSFHALSHID.kext
MH_MAGIC_64   X86_64        ALL  0x00  KEXTBUNDLE     8       1176   NOUNDEFS DYLDLINK TWOLEVEL
```

`_kmod_info` 字段布局已与系统里现成可加载的 kext（`/Library/Extensions/AMDMicrophoneContinuity.kext`）逐字节对齐验证：`name@+0x10`、`version@+0x50`、`reference_count@+0x90`、`start@+0xB4`、`stop@+0xBC`（`mach/kmod.h` 的 pack(4) 布局）。

### 状态：已构建，未上机验证

必须说清楚的三点：

1. **kext 已能编译/打包/签名，但没有在本机 `kmutil load` 过**——加载与 `hw.alscct` 注册、`ioreg` 出现 `AMDSFHALSHID`、系统设置里是否冒出「原彩显示」，都还没有实机证据。安装需要一次 sudo 密码（脚本已备好）。
2. **Intel 机型是否同样吃 `crgb` 未经证实**。一加项目是在自建 ARM64 XNU 内核 + Apple Silicon 形态的 CoreBrightness 上验证的；本机是 x86_64 + `MacBookPro16,2`，CoreBrightness 的判定分支可能不同。这是我们这条路的**唯一真实风险点**，也是最省事的一个实验：装上 kext，看显示器设置里有没有开关。
3. 若开关出现但画面不动，说明白点矩阵下发没走到我们这条 gamma 通道——那就退回 `tools/alscct` 的软件白点（现状），两者可共存。

### 回滚

`卸载原彩ALS服务.command`：`kmutil unload` → 删 `/Library/Extensions/AMDSFHALSHID.kext` → `kmutil install --update-all`。因为不写 EFI、不改 `config.plist`、不碰内核，最坏情况（kext 加载失败）只是白装一次，重启即恢复。

---

## 三、这个项目里其它能用上的东西

按「对本机有没有用」过了一遍（817 个源文件，重点看 `drivers/common`、`drivers/soc`、`userland`、`docs`）：

| 它做了什么 | 位置 | 本机能不能用 |
| --- | --- | --- |
| **ALS → 原彩链路**（用法页 0xFF00/4、`crgb`、XYZ 事件、CCT 字段、Krystek 公式） | `drivers/soc/sensors/Sm8750Sensors/` | ✅ **已搬**，就是本文档与 `kexts/AMDSFHALSHID` |
| 传感器统一以 `IOHIDEventService` 发布（温度/电流/电压也给 app 读） | 同上 + `docs/ARCHITECTURE.md:314` | 🟡 可扩展：本机的 SMC 温度键可包装成 HID 传感器服务，给 Stats 之类原生读；当前 SMC 通道已够用，暂不必要 |
| CoreBrightness 背光属性协议（`brightness` 的 min/max/value、nits 16.16、ramp 去抖） | `drivers/common/include/Sm8750BacklightProperties.h`、`drivers/board/erhai/backlight/Backlight.cpp` | 🟡 本机 OLED 亮度已由 AppleBacklight + 快捷键工作，nits 上报属「更好看」而非「能不能用」 |
| 夜览矩阵走 DPU `set_matrix`（slot 309）+ 线性光计算 | `drivers/soc/display/NativeGopDisplay/NativeGopDisplay.cpp:243、673–677、3549` | ❌ 需要改本机显示驱动链路；我们已有软件 gamma 通道（`alscct`），系统夜览本来也正常 |
| 视频：VT 契约、硬解硬编 | `userland/video-service/`、`docs/CAPABILITIES.md` 视频节 | ❌ 本机 VCN 2.2 已由 TurboAPU 驱动并实测（`docs/VCN硬件编解码能力实测.md`） |
| 触摸/笔（SPI 引擎）、SMART PA 功放、充电模型 | `drivers/board/erhai/`、`drivers/soc/power/ChargeModel.h`、`drivers/soc/audio/SpeakerAmps.cpp` | ❌ 形态不同：本机是 I2C 触摸板（VoodooI2C 已跑）、ALC 声卡（AppleALC 已跑）、SMC 电池（已跑） |
| 内核补丁集（`kernel/patches/xnu-12377.121.6/`） | 自建内核 | ❌ 本机是原版 Intel 内核 + OpenCore 注入，不走这条路 |
| 面板刷新率工具（`userland/panel-rate`）、GOP 截图、`virt/` 虚拟化 | `userland/` | ❌ 与本机（AMD iGPU、60 Hz OLED）无关 |

**结论：原彩那一条是本项目对我们唯一「决定性」的可复用件**，其余要么形态不同，要么我们已经有等价或更好的实现。

---

## 四、本机硬件实现现状（对照「全部驱动起来」）

| 硬件 | 状态 | 依据 |
| --- | --- | --- |
| CPU / 8 核调度 / 电源管理 | ✅ | TurboAPU 0.7.5，S3 睡眠/唤醒正常 |
| iGPU（Renoir `1002:1638`） | ✅ | TurboAPU，Metal 可用 |
| 内屏 eDP OLED 3456×2160@60 10bpc | ✅ | 亮度滑块/快捷键正常 |
| 触摸板（I2C 精密触摸板） | ✅ | VoodooI2C 2.9.1 + VoodooInput |
| 键盘 / 热键 | ✅ | VoodooPS2 |
| 声卡（扬声器/耳机/HDMI 音频） | ✅ | AppleALC 1.9.9；HDMI 音频外接显示已实测可用 |
| Wi-Fi（Intel AX210） | ✅ | AirportItlwm-Sequoia 2.4.0 |
| 蓝牙 | ✅ | Intel 三件套 + `-btlfx*` 参数 |
| 电池 / 电量 / 适配器 | ✅ | SMCBatteryManager |
| 摄像头 | ✅ | UVC |
| 指纹（FPC1022） | ✅ | NativeTouchID 1.0.1 + FPC1022 后端（录入/锁屏/唤醒已跑通） |
| VCN 硬件编解码 | ✅ | `IOGVACodec=AMDVCN2`，六组解码实测有中断计数（`docs/VCN硬件编解码能力实测.md`） |
| HDMI 外接显示 | ✅ | 用户实机确认 |
| **原生原彩开关** | 🟡 | 链路已逆向清楚、kext 已构建，**待上机验证**（本文档） |
| 亮度滑块 + 自动亮度复选框 | 🟡 | `SSDT-ALS0` 已放回待重启验证；CCT 通道落地后自动亮度也走同一条 HID 事件 |
| 开机首次登录取指纹 | ❌（放弃） | 用户决定不做 |
| GUI 管理员密码框指纹 | ❌ | 需要 Secure-Enclave 形态的授权插件，未做 |
| 4K60 HEVC 流畅播放 | ❌（硬件上限） | VCN2 硬解 35 fps / 软解 43 fps |

所以准确的说法是：**除「原生原彩/自动亮度」这一条正在收尾、以及两个结构性做不了的点之外，本机硬件已经全部驱动**。

---

## 五、下一步（一次实验就能定生死）

1. 双击 `kexts/AMDSFHALSHID/安装原彩ALS服务.command`（输一次密码）。
2. 看 `ioreg -rc AMDSFHALSHID` 有没有 `AMDSFHALSHIDLux` / `crgb`，`sysctl hw.alscct` 是否可写。
3. 打开 系统设置 → 显示器：**「原彩显示」出现 → 攻击成功**；没出现 → 说明 Intel 侧 CoreBrightness 不认 `crgb`，改用「`IOHIDEventSystemClient` 侧证 + 保留软件白点」的退路，我把结论写进本文件。
4. 若开关出现：把 `tools/alscct` 的 CCT 写到 `hw.alscct`（守护脚本），观察屏幕是否随环境光冷暖变化；此时可以关掉 `alscct` 的 gamma 白点，避免双重校正。

---

### 免责声明

本项目为个人设备上的研究与自用移植，涉及未签名的第三方内核扩展与 SIP 关闭状态。按本文档操作前请自行备份 `/Library/Extensions` 与 EFI；一切后果自负。文中引用的上游项目版权归其作者所有，本仓库只记录分析与适配代码。
