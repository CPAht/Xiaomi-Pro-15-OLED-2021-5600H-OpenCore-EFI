# 从 Windows 侧「电源驱动 + 系统报告」里能挖到什么：对照本机黑苹果的落地清单

> 输入：桌面 `软件/电源驱动`（3 个文件，16 KB）、`软件/U盘/xm系统报告`（6.6 MB，含 AIDA/HWiNFO 报告、全套 ACPI 转储、OC 补丁集、一份「夜间省电」指南 + 两个脚本）
> 对照对象：本机 EFI（`/Volumes/EFI/EFI/OC`）、已加载 kext、运行中的 pmset/ioreg 状态
> 结论先行：**这两份材料里 90% 的东西本机已经落地或不需要；真正能用的只有一条——Windows 自适应亮度的真实 ALR 曲线**，它补上了我们「有传感器、没曲线」的那一环。

---

## 一、材料清单与真值提取

### 1. `电源驱动`（Windows 侧注册表补丁）

| 文件 | 内容 | 解码后的真值 |
| --- | --- | --- |
| `ALRPoints.reg` | `HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\AdaptiveDisplayBrightness\{23B44AF2-...}` | `CRI = 0xBB8 = 3000`、`CS = 0x32 = 50`、`ALRPoints` 8 个 DWORD → 4 个点：**(0 lux, 20%)、(101 lux, 50%)、(201 lux, 80%)、(901 lux, 100%)** |
| `Win10_Force_Connected_to_Disconnected.reg` | `SYSTEM\ControlSet001\Control\Power\EnforceDisconnectedStandby = 1` | 强制走传统 S3，禁用 Modern Standby（Connected Standby） |
| `Install.cmd` | 提权 → 导入两个 reg → 重启 | — |

**这两条说明了什么**：①「Adaptive Brightness」这个 Windows 特性在本机是可用的，且曲线是**厂商/系统调好的 4 点映射**；②本机 BIOS 默认是 Modern Standby，需要打补丁才走 S3 —— 与 macOS 侧我们用的 `SSDT-PTSWAK` + `GPRW→XPRW` 是两条完全独立的路径。

### 2. `xm系统报告`

| 文件/目录 | 是什么 | 对本机的价值 |
| --- | --- | --- |
| `DxDiag.txt` | Windows DirectX 诊断 | 设备 ID 真值（`AMD Sensor Fusion Hub = 1022:15E4`、`AMD Audio CoProcessor = 1022:15E2`、`AMD SMBus = 790B`、Wi-Fi `8086:...`） |
| `小米笔记本PRO15.HTM` / `Report.htm` | AIDA64 / HWiNFO 全量硬件报告 | **面板型号 `ATNA56XG04-0`**（Samsung 15.6" OLED，3456×2160，10 bpc，sRGB 150.4%、DCI-P3 110.8%、HDR 支持）、内存 `M471A1G44AB0-CWE` DDR4-3200 8G×2、SSD `INTEL SSDPEKNW512G8H`（660p 512G） |
| `ACPIs/` | 本机 ACPI 全量转储（DSDT + SSDT1~14 + 各静态表） | 后续要核对 `_PTS/_WAK`、EC 字段、`PNLF` 时的一手资料 |
| `ACPIs/Results/` + `Ryzen-笔记本-定制SSDT/` | SSDT-CPUR / EC-USBX / GPRW / HPET / PNLF / SBUS-MCHC / XOSI / PLUG-ALT + `patches_OC.plist` | 与本机 EFI 逐项对比（见第二节） |
| `macOS黑苹果夜间休眠能耗压榨与暗唤醒根治指南.md` + 两个 `.command` | 第三方给的「暗唤醒封杀」方案 | 与本机现状逐项比对（见第三节） |

---

## 二、SSDT / 补丁对照：本机已经不用再动

| 材料里的项 | 本机现状 | 判定 |
| --- | --- | --- |
| `SSDT-PLUG-ALT.aml` | `/Volumes/EFI/EFI/OC/ACPI/SSDT-PLUG-ALT.aml` 已启用 | ✅ 已有 |
| `SSDT-EC-USBX-LAPTOP.aml` | 拆成 `SSDT-EC.aml` + `SSDT-USBX.aml`，均已启用 | ✅ 已有（更细） |
| `SSDT-PNLF.aml` | 已有并启用 | ✅ 已有 |
| `SSDT-GPRW.aml` | 已有，且 `GPRW→XPRW` 改名补丁已启用 | ✅ 已有 |
| `SSDT-SBUS-MCHC.aml` | 已有（`SSDT-MCHC-SBUS.aml`） | ✅ 已有 |
| `SSDT-XOSI.aml` | 已有，`_OSI→XOSI` 两条改名（DSDT + XMCC2031）已启用 | ✅ 已有 |
| `SSDT-CPUR.aml` | 未用；本机靠 `Kernel → Quirks → ProvideCurrentCpuInfo = true` | ⚪ 不必（12 核 24 线程已正确识别） |
| `SSDT-HPET.aml` + `HPET _STA/_CRS` 改名 | 本机两条 HPET 改名**关闭**，`ioreg` 里 `AppleHPET` 已正常实例化 | ⚪ 不必（开着反而可能抢中断） |
| `SSDT-PTSWAK` | 本机额外有 `SSDT-PTSWAK.aml` + `_PTS→ZPTS`、`_WAK→ZWAK` 改名，材料里没有 | ✅ 本机更完整 |
| `patches_OC.plist`（ACPI 补丁 7 条） | 本机 10 条里同款 8 条（IRQ 三条 + `_OSI` + `GPRW`） | ✅ 等价覆盖 |

结论：**U 盘里这套 SSDT/补丁是「通用 Ryzen 笔记本模板」，本机 EFI 的版本更针对 onyx 平台（多出 PTSWAK/EXT3-WSC/ALS0），没有一项需要从材料里补进来。**

---

## 三、夜间省电指南：本机已落地 90%，只剩「唤醒源」这一块

逐项核对（全部为运行中实测）：

| 指南要求 | 本机状态 | 证据 |
| --- | --- | --- |
| 关闭 `CoreSmartPowerNap` | **已落地**（2026-11-25 写入） | `/Library/Preferences/FeatureFlags/Domain/powerd.plist` 存在，80 字节，`root:wheel` |
| `pmset` 全套优化 | **已落地** | `hibernatemode 0`、`powernap 0`、`tcpkeepalive 0`、`proximitywake 0`、`womp 0`、`standby 0`、`ttyskeepawake 0` |
| 清空并 `schg` 锁死 `AutoWake.plist` | **未按指南做，而且不建议做** | 现文件 643 字节、今天 10:04 仍被系统正常改写；`schg` 锁会连带封掉正常 RTC 预约（定时唤醒/时间机器/系统升级），一旦锁上还得手动解锁才能升级 |
| 内核层封 RTC 唤醒 | **已用更干净的做法** | `Kernel → Patch` 第 27 条：**Disable RTC wake scheduling (kill Gauging DarkWake at source)**，比改 plist 更靠底层 |
| 断言「整夜 0 次 DarkWake」 | **本机不成立** | `pmset -g log` 有 19 条 DarkWake；且真实模式是反复 `Wake from Normal Sleep [CDNVA] : due to /HID Activity`（23:15、23:26、23:37、01:14、10:04 多次，其中一次醒着 633 秒） |

**真正的唤醒源**（`pmset -g assertions`）：

```
pid 159(WindowServer): UserIsActive named: "com.apple.iohideventsystem.queue.tickle serviceID:100000810
                        service:AppleUserHIDEventService product:USB Receiver eventType:17"
Kernel Assertions: USB  → owner=USB2.0 Hub / USB3.0 Hub / USB Receiver / Android
```

即：一枚 **2.4G 无线接收器（USB Receiver）** 在持续产生 HID 活动，机器于是「睡 3 秒 → 被 HID 拉起 → 醒 10 分钟 → 再睡」。这是外设，不是 EFI/kext 的问题。建议按顺序验证：

1. 拔掉接收器（或换到不与 XHC 唤醒关联的口）合盖睡一晚，看 `pmset -g log | grep -c DarkWake` 是否掉到个位数；
2. 若确认是它，日常用蓝牙键鼠或把接收器插到 USB2.0 口并接受偶发唤醒；
3. 也可以在 `boot-args` 里试 `darkwake=0`（让 HID 活动只造成暗唤醒、不点屏）——但**这是行为级改动，建议先做第 1 步再决定**。

---

## 四、唯一真正能用的新东西：ALR 真实亮度曲线

### 为什么这条重要

本机「自动亮度」一直做不出来，卡点从来不是传感器：`com_amdsfh_als` 正在实时出数（本次实测 `Ampersand,Lux = 42`，几秒前是 26，说明随环境光在变）。缺的是**lux → 亮度百分比这条映射**，以及**能改亮度又不破坏现有背光链路的手段**。这次两个缺口同时被补上：

- 映射：`ALRPoints.reg` 的 4 个点（厂商/系统标定值，不是拍脑袋）；
- 节奏：同一注册表的 `CRI=3000`（3 秒响应时间）、`CS=50`（每步走剩余差的 50%，即平滑而非跳变）；
- 通道：**IOKit 正规通路** `IODisplayConnect → IODisplaySetFloatParameter(kIODisplayBrightnessKey)`，把值提交给 `AppleBacklight` 的参数处理器，不自己接管背光。

### 已实现（`tools/alrbright/`）

| 文件 | 作用 |
| --- | --- |
| `alrset_io.c` → `alrset_io` | **主用**：`IODisplayConnect` + `IODisplaySetFloatParameter` 读/写亮度，写入会落盘、稳定 |
| `alrset.c` → `alrset` | 诊断用：`DisplayServicesGet/SetBrightness`。**不要拿它读写亮度**（原因见下方实测） |
| `alrbright.sh` | 读 `Ampersand,Lux` → 按 ALR 曲线算目标 → 按 CRI/CS 渐进逼近；`--dry` 只算、`--apply` 立即调、`--apply --watch` 常驻跟随 |
| `build.sh` | 编译 `alrset`（用 `xcrun --show-sdk-path`，无需 Xcode 工程） |
| `com.cpaht.alrbright.plist` | 可选 LaunchAgent（**不自动安装**，需要时手动 `launchctl load`） |

实测记录（含一次踩坑与修正）：

```
# ① 曲线侧
$ ./alrbright.sh --dry   → lux=42 → 目标亮度 32.5%（当时实际 81.5%）
#    这就是「自动亮度从来没生效」的量化证据：按厂商曲线该是 33%，实际 81%

# ② 通道侧（关键发现）
$ ./alrset 0.35 ; 每秒读 → 0.3838 / 0.6426 / 0.7755 / 0.7874 / 0.7942 / 0.8044
#    DisplayServices 写入后，AppleBacklight 的 probe/restore 在 6 秒内把亮度拉回 ~0.80（启动亮度）
$ ./alrset_io 0.35 ; 每秒读 → 0.3496 恒定，连续 60 秒不动
#    IOKit 通路写入即提交到参数处理器，稳定不回弹
```

**踩坑结论（重要）**：`DisplayServicesSetBrightness` 在本机只是「临时覆盖」，`AppleBacklightDisplay` 的 `probe/restore`（`AppleRestoreBacklight`、`ApplePanelRawBrightness`）会把亮度拉回启动值；而且 DisplayServices 内部还有一份自己的「用户亮度」模型，**读一下它就可能把旧值（如 0.95）重新推回屏幕**。所以最终实现只用 IOKit 通路，`alrset` 仅留作诊断对比。

---

## 五、顺带校正的两处硬件真值

| 项 | 材料上说 | 实机核对 | 结论 |
| --- | --- | --- | --- |
| 面板 | `SAMSUNG ATNA56XG04-0`，3456×2160，10 bpc，sRGB 150.4%/DCI-P3 110.8%，HDR | macOS `AppleBacklightDisplay` 侧同分辨率、10 bpc、`brightness{0,1024}` | 面板型号入档；上一轮背光标定取的 **2 / 200 / 400 nits** 与三星 15.6" OLED 同级面板（400 nit SDR 级、DisplayHDR 600 档）一致，**无需改** |
| 无线网卡 | AIDA 报告写 `Intel Wi-Fi 6 AX200 160MHz` | macOS 侧 `IOName = pci8086,2725` = **AX210**，`PHY 802.11ax`、`itlwm 2.4.0` | 以实机为准：AX210。报告那份是 Windows 侧旧驱动误识；README 不用改 |

---

## 六、还剩什么没做（优先级）

1. **验证上一轮两个 kext**（`AMDSFHALSHID` 原彩、`AMDHIDSensors` 传感器+背光标定）——需一次重启，重启后按各自文档的三条命令核对。
2. **ALR 自动亮度**：**已启用并常驻**（`~/Library/LaunchAgents/com.cpaht.alrbright.plist`，`launchctl list` 可见）。手动调亮度会被识别，自动暂停 30 分钟或光线变化 ±25% 后接管回来自动跟随。停用：`launchctl bootout gui/$(id -u)/com.cpaht.alrbright`。
3. **唤醒源**：拔接收器做一晚对照（零成本、可逆）。
4. **原彩开关**：等第 1 项的 `crgb`/0xFF00/4 服务上线后，看系统设置是否出现「原彩显示」；不出现再查 `CoreBrightness` 是否枚举到该服务。

**明确不做的**：`schg` 锁 `AutoWake.plist`、`hibernatemode 25`、从材料里补 SSDT-CPUR/HPET、改 `IODisplayParameters` 抢背光。这些要么有害，要么已被现有方案覆盖。
