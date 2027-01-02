# HID 传感器服务与内屏背光标定：实现说明

> 目标两项（此前标为「🟡 可选增强」）：
> ① 把温度/电流/电压以 **macOS 原生 HID 传感器服务** 发布，第三方 app（Stats、iStat、传感器面板类）直接读硬件的标准通路，而不是只靠 SMC 私有键；
> ② 按 **CoreBrightness 背光属性协议** 给内屏补标定/亮度元数据。
> 代码：`kexts/AMDHIDSensors/`；参考实现：`yzddmr6/onepluspad-2pro-macos`。

---

## 一、协议从哪来（逆向依据）

一加项目把「读数」和「发布」解耦：驱动只把读数写成注册表属性，一个通用 HID 服务按需把属性读成事件。

`drivers/common/hid/Sm8750HidSensor.h`：

| 行 | 内容 |
| --- | --- |
| 17–19 | `kTemperature{0xff00, 5, kIOHIDEventTypeTemperature, 0}`、`kCurrent{0xff08, 2, kIOHIDEventTypePower, 1}`、`kVoltage{0xff08, 3, kIOHIDEventTypePower, 2}` |
| 27–31 | `fixed(raw, perUnit)`：整数读数 → `IOFixed`（16.16），负数四舍五入朝零 |
| 33–47 | `copyReading()`：从 provider 的注册表属性取值 → `IOHIDEvent::temperatureEvent()` 或 `powerEvent(now, value, powerType)`；**属性不在了就不发事件**（避免重复陈旧值） |
| 48–64 | `publish()`：给每条读数 attach 一个 `IOHIDEventService` 子类，`configure → attach → start` |
| 注释 | 用法页/用法「与 Mac 的 `AppleARMPMUTempSensor` / `AppleARMPMUPowerSensor` 发布的一致」——这就是第三方 app 认得出的原因 |

背光侧，`drivers/common/include/Sm8750BacklightProperties.h`：

| 行 | 内容 |
| --- | --- |
| 65–73 | `publishCalibration()`：`backlight-calibration-parameters`（`lMinProduct/lMidProduct/lMaxProduct/lMinPanel/lMidPanel/lMaxPanel`，nits 16.16）、`backlight-marketing-table`（3 个原始 nits 的 `OSData`）、`LminProduct/LmidProduct/LmaxProduct` 标量，最后 `backlight-control = true` |
| 60–63 | `publish()`：把 `brightness` 与 `BrightnessMilliNits` 两个 range 塞进 `IODisplayParameters`（这是**接管**亮度的那一半） |

---

## 二、本机怎么落（`AMDHIDSensors.kext`）

### 数据源

| 读数 | 本机来源 | 说明 |
| --- | --- | --- |
| CPU 温度 | AMD SMN `0x00059800`（`THM_TCON_CUR_TMP`） | 经 `00:00.0` 主桥（`IOName = pci1022,1630`）的 `0xB8` 索引 / `0xBC` 数据寄存器间接读写；`CurTmp = (raw >> 21) & 0x7FF`，单位 0.125 ℃ |
| 电池电压 | `AppleSmartBattery` → `Voltage`（mV） | 实测 8419 mV |
| 电池电流 | `AppleSmartBattery` → `Amperage`（mA，带符号，负为放电），缺失时退 `LegacyBatteryInfo.Current` | 实测 0 mA（接电源） |
| 电池温度 | `AppleSmartBattery` → `Temperature`（0.1 K） | 实测 2931 → 换算 20.0 ℃ |

### 发布的四个服务

| Product | 用法页/用法 | 事件 | 读数键（本 kext 属性） | 换算 |
| --- | --- | --- | --- | --- |
| CPU Temperature | `0xFF00` / 5 | Temperature | `CPUTemp` | 0.125 ℃ 整数 → ℃ |
| Battery Temperature | `0xFF00` / 5 | Temperature | `BatteryTemp` | 0.1 ℃ 整数 → ℃ |
| Battery Voltage | `0xFF08` / 3 | Power (type 2) | `BatteryVoltage` | mV → V |
| Battery Current | `0xFF08` / 2 | Power (type 1) | `BatteryCurrent` | mA → A |

控制器每秒刷新一次属性；传感器服务被查询时才取属性（与一加同构，不自己跑定时器）。

### 背光：只加标定，不接管

本机亮度已在 `AppleBacklightDisplay`（IOGraphicsFamily）上正常工作，`IODisplayParameters` 里已有
`brightness {min 0, max 1024, value 657}`、`linear-brightness`、`brightness-probe` 等，但**没有** nits 标定。
所以本 kext 只补三样只读元数据（对应 `publishCalibration` 的前半段）：

- `backlight-calibration-parameters`：`lMin/lMid/lMax × Product/Panel` = 2 / 200 / 400 nits（16.16）
- `backlight-marketing-table`：`{2, 200, 400}` 的 `OSData`
- `LminProduct/LmidProduct/LmaxProduct`：2 / 200 / 400

**故意不做**：`backlight-control = true`、`force-brightness-control`、改 `IODisplayParameters` 里的
`brightness`/`BrightnessMilliNits` —— 那是「自己的背光控制器」才该做的事，我们一动就会和 AppleBacklight 抢亮度，风险远大于收益。要改 nits 就改 `src/AMDHIDSensors.cpp` 里那三行注释标了「本机内屏」的常量。

---

## 三、验证（重启后）

```bash
# 1) 控制器起来了、读数在动
ioreg -rc AMDHIDSensors -w0 | grep -E 'CPUTemp|BatteryVoltage|BatteryCurrent|BatteryTemp|CPUTempC'

# 2) 四个 HID 传感器服务注册成功（应用就是看这些）
ioreg -rc IOHIDEventService -w0 | grep -E 'CPU Temperature|Battery (Voltage|Current|Temperature)|PrimaryUsage'

# 3) 背光标定已写进显示服务
ioreg -rc AppleBacklightDisplay -w0 | grep -E 'backlight-calibration-parameters|backlight-marketing-table|LmaxProduct'
```

预期：`CPUTempC` 空闲 40–65 ℃ 区间；插/拔电源时 `BatteryCurrent` 变号；`ioreg` 里能看到
`"PrimaryUsagePage" = 65280`（温度）与 `65288`（`0xFF08`，功率）两组服务。

若 `CPUTemp` 一直是 0 或 100+ ℃：SMN 读取或 Tctl 偏移不对（部分 SKU 要减 49 或 27），
改 `readCpuTempEighths()` 里的判断/换算即可，读数会同时写进 `CPUTempC` 便于核对。

---

## 四、风险与回滚

- 只读硬件寄存器（SMN 0xB8/0xBC 配置空间）、只读 `AppleSmartBattery` 属性、只往显示服务写三个**新增**属性；不接管亮度、不改电源、不碰 SMC 键。
- 回滚：`双击 kexts/AMDHIDSensors/卸载…command`（撤 `Kernel → Add` 条目 + 删 EFI 里的 kext），重启即恢复；注入前备份 `EFI/OC/config.plist.bak-sensors`。

## 五、状态

- 代码：`kexts/AMDHIDSensors/src/AMDHIDSensors.cpp`（约 300 行）+ `kmod_info.c`，`build.sh` 一键出 `KEXTBUNDLE`，ad-hoc 签名完成。
- 符号：`kmutil libraries -p` 全解析（`IOHIDEvent::temperatureEvent`、`IOHIDEvent::powerEvent` 均在 `IOHIDFamily`）。
- 注入：`EFI/OC/Kexts/AMDHIDSensors.kext`，`Kernel → Add` 第 28 项（`Arch=x86_64`），`config.plist` 备份 `config.plist.bak-sensors`。
- **尚未重启验证**：`CPUTemp` 的 SMN 读数是否为真值、四个服务是否被系统枚举、第三方 app 是否看到，都待重启后按第三节核对。
