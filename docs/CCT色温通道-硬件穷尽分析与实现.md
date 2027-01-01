# CCT（色温/色度）通道：全硬件穷尽分析 + 实现方案

> **一句话结论**：这台机器**没有任何能直接输出色温的硬件**——SFH 环境光传感器给 macOS 的只有 1 个融合后的 lux 值（15 bit，寄存器 `0x10514`），ACPI 命名空间里连一个 `ACPI0008`/颜色传感器设备都没有。唯一带真实颜色信息的光学器件是那颗 UVC 摄像头 `13d3:5471`。
>
> 所以「CCT 通道」**只能软件合成**，分三层实现：
>
> | 层 | 本机可用方案 | 状态 |
> |---|---|---|
> | 传感器层 | 摄像头（唯一有 RGB 的器件） | ✅ 已跑通 |
> | 估计层 | 灰世界白平衡 → xy → McCamy 公式 → CCT | ✅ 已跑通，重复性 ±25K |
> | 执行层 | CoreGraphics 逐通道 gamma 增益（真正的白点平移，不是 Night Shift 减蓝） | ✅ 已跑通并回读校验 |
>
> 原型工具：`tools/alscct/alscct.m`（本文件同目录上一级的 `tools/alscct/`）。原生 True Tone 仍然做不到（缺 `DisplayServices` 的显示端能力位），但「跟随环境色温改变白点」这件事本身，现在可以在这台机器上真实跑起来了。

---

## 1. 硬件穷尽清单（2027-01-02 实测）

### 1.1 PCI

| 设备 | ID | 说明 | 有无颜色/色度输出 |
|---|---|---|---|
| Renoir iGPU | `1002:1638` | TurboAPU 驱动 | 无 |
| ACP | `1022:15e2` | 音频协处理器（AMD ACP） | 无 |
| HD Audio | `1022:15e3` | 声卡 | 无 |
| **SFH** | `1022:15e4` | **Sensor Fusion Hub**，`compatible = pci1d72,2031 / pci1022,15e4 / pciclass,118000 / MP2C` | **只有 lux**（见 §2） |
| NVMe / SATA / 网卡 / XHCI | — | 存储、网络、USB 控制器 | 无 |

### 1.2 USB（`system_profiler SPUSBDataType`）

| 设备 | VID:PID | 用途 |
|---|---|---|
| **XiaoMi Webcam** | `13d3:5471`（AzureWave，Built-In，USB3） | **唯一带 RGB 的光学器件** |
| FPC Sensor Controller | `10a5:9200` | 指纹（NativeTouchID 已接管） |
| Bluetooth USB Host Controller | `8087:0032` | Intel AX210 蓝牙 |
| VIA HUB `2109:0817/2817`、Realtek `0bda:8153`、Genesys `05e3:0749`、Logitech `046d:c52b` | — | 外接 HUB / 网卡 / 读卡器 / 罗技接收器 |

摄像头只有一个 USB 接口（`ioreg -rc IOUSBHostInterface` 只匹配到 1 个），**没有第二个 IR 视频接口**，也就是说没有 Windows Hello 那种 IR 模组可用。

### 1.3 I2C / SMBus

| 总线 | 内容 |
|---|---|
| `I2CD`（`IOACPIPlatformDevice`） | 只挂了触摸板：`VoodooI2CACPIController → VoodooI2CControllerDriver → VoodooI2CHIDDevice` |
| `SMBS@140000` / `AppleSMBusControllerMCP` | 电池 / EC |
| `MP2C@7` | SFH 的 ACPI 节点（传感器总线在固件里，macOS 侧不可见） |

### 1.4 ACPI 命名空间（`ioreg -p IOACPIPlane`）

关键节点：`PCI0 / MP2C@7 / I2CD / WCAM@2 / LID0 / PNLF / SMBS@140000 / TPDD / KBD0`。

- **没有任何 `ACPI0008`（Ambient Light Sensor）设备**（`ioreg -lw0 | grep -c ACPI0008` = `0`）；
- 没有任何 `ALS0/ALS1/CM32xx/TCS34xx` 之类的颜色传感器节点；
- HID 设备只有 `Keyboard / Mouse / Magic Trackpad 2 / USB Receiver`，**没有 light-sensor HID service**。

> 结论：**传感器层不存在第二条路**。要么用摄像头，要么去逆向 SFH 固件背后的 ALS 芯片（见 §3 路线 C）。

---

## 2. 为什么 SFH 只给一个 lux：反汇编证据

`com_amdsfh_als::readLux()`（`otool -tV` 偏移 `0x10f0`）：

```
00000000000010f0  pushq  %rbx
00000000000010f4  movl   $0x10514, %esi          ; MMIO 偏移
00000000000010f9  callq  com_amdsfh_als::rd32
00000000000010fe  andl   $0x7fff, %eax           ; 15 bit 掩码
0000000000001103  testl  %eax, %eax
0000000000001105  jne    0x1127
...                                            ; 读到 0 → 每 32 次 tick 调一次 enableALS()
0000000000001127  movb   $0x0, 0xa5(%rbx)       ; 清零「连续零」计数
```

`com_amdsfh_als::onLuxTick()`（`0x1140`）只做一件事：`readLux()` → `OSNumber::withNumber(lux, 0x20)` → `setProperty("Ampersand,Lux")`，然后用 `0x1f4`（500 ms）重挂定时器。

**含义**：lux 是 SFH **固件已经融合好的成品值**。host 侧既没有原始 R/G/B/IR/clear 通道，也没有任何「色度」寄存器被读取——不是驱动没写，而是这条路根本不存在公开寄存器映射。想拿通道值只能去逆向 SFH 固件（PCI 上跑的 Cortex-M 固件 + 私有 I2C 拓扑），风险与工作量都不成比例。

**旁证**：参考项目 `8rulerstar/macbook-als-spectral` 实测 Apple Silicon 的 ALS 通过 HID report 上报 **c0..c4 五个原始通道 + lux + 色温**；本机这条链上一个都没有。这就是「原生原彩」和「伪原彩」的根本差距。

---

## 3. 三条可落地的 CCT 路线（按可行性排序）

| # | 路线 | 传感器 | 精度 | 代价 | 可行性 |
|---|---|---|---|---|---|
| **A** | **摄像头灰世界（已实现）** | UVC `13d3:5471` | 重复性 ±25 K（1 mired）；绝对值受相机 AWB 压缩，需 `--amp` 放大 | 取帧瞬间摄像头指示灯亮、需相机权限 | ✅ 已跑通 |
| B | 摄像头 **AWB 增益回读**（UVC Processing Unit 的 `White Balance Temperature` GET_CUR） | 同上 | 更高（ISP 已算过光源） | 需 IOKit 直接发 UVC class-specific 请求，会与系统 UVC 驱动争用接口；不同固件兼容性未知 | ⚠️ 未验证，工作量中等 |
| C | 直连 ALS 芯片（绕开 SFH 固件） | SFH 内部 I2C 上的 ALS IC（型号未知，可能是 4 通道 RGBC 器件） | 最高（原生通道） | 需自写 AMD DesignWare I2C kext + 摸清芯片地址/寄存器 + 与固件抢总线；失败会让自动亮度一起崩 | ❌ 高风险，不建议先做 |
| D | 纯 lux 一维启发式 | SFH（现成 `ALV0`） | 只有「暗偏暖 / 亮偏冷」的粗趋势 | 无 | ✅ 最简单，但就是他之前那种「假原彩」 |

**执行层（白点落地）三档**：

| 通道 | API | 特点 | 本机实测 |
|---|---|---|---|
| **逐通道 gamma 增益** | `CGSetDisplayTransferByTable` | 真正的白点平移（线性光下每通道缩放），可任意方向 | ✅ 写入成功、`CGGetDisplayTransferByTable` 回读一致 |
| Night Shift 强度 | `CBBlueLightClient setStrength:` | 只能减蓝，粒度粗 | 可用，但不适合做白点 |
| ColorSync 描述文件替换 | ColorSync API | 最重，副作用大（影响截图/校色） | 未采用 |

---

## 4. GitHub 同类项目调研（2027-01-02 检索）

| 项目 | 星 | 做什么 | 对本机的可借鉴点 |
|---|---|---|---|
| `SaintD1smas/TrueTone` | 2 | 菜单栏 App：**用 MacBook ALS 的色温**驱动外接屏白点（DDC），按 EDID 基色算每通道增益 | **架构范本**：传感器 → 白点增益 → 应用；它直接用 HID 事件里的 CCT 字段，本机没有该字段，需换成摄像头估计 |
| `noahlincke/displaytint` | 0 | ~300 行 Swift：gamma 表 tint CLI + LaunchAgent 守护，按 Kelvin 设白点 | **执行层范本**：与我们的 `alscct apply` 同一套数学；它的「配置热加载 + 守护」形态值得抄 |
| `supercurio/xdr-tuner` | 28 | 用 gamma/白点参数调屏，让 XDR 屏更暗且不丢 HDR 峰值 | 白点/gamma 与 HDR 并存的处理经验 |
| `tank-jw/Whiteout` | 1 | 菜单栏降低白点强度（CoreGraphics gamma table） | 交互与权限模型 |
| `8rulerstar/macbook-als-spectral` | 1 | 读 Apple Silicon ALS 的 5 个原始通道 + lux + 色温 | **反面证据**：证明「有通道才有 CCT」，本机硬件没有 |
| `alimzhan-kydyrzhanov/als-validation-kit` | 0 | C11：ALS 驱动 bring-up + lux/CCT + 自动量程 | 估计算法/校准思路参考 |
| `dianageorge6160-stack/smartphone-cct-sensing` | 1 | 用手机自带 ALS 做 CCT 检测 | 同类思路，硬件前提不同 |
| `retroplasma` 的 Pseudo True Tone（gist） | — | 摄像头估环境色温 → `CBBlueLightClient` | 与本机处境最接近的公开先例 |
| `martinrusetski/true-tone-manager`(12★) / `Joowonoil/LumiMax`(8★) / `alexios-y/TrueToneToggle` / `gwhobbs/TrueToneFixer` / `EZDisplay` | — | 全是「真 True Tone 存在时」的开关/亮度工具 | 对本机**无解**：`truetone` 在这里直接返回 hardware unsupported |

> 检索方式：`api.github.com/search/repositories?q=true+tone+macos`、`ambient+light+cct`、`color+temperature+sensor+macos`、`nightshift+macos+cli`、`white+point+gamma+macos`（各取前 6，按星排序）。
> **没有任何一个项目是「给没有 CCT 传感器的黑苹果造一条 CCT 通道」** —— 这条路要自己写，下面的原型就是第一版。

---

## 5. 已交付原型：`tools/alscct`

编译（无第三方依赖）：

```bash
cd tools/alscct
clang -O2 -fobjc-arc -o alscct alscct.m \
  -framework Foundation -framework AVFoundation -framework CoreMedia \
  -framework CoreVideo -framework CoreGraphics -framework IOKit
```

用法：

```bash
./alscct read                  # 打印 ALS lux + 摄像头估算的 xy / CCT
./alscct apply --cct 4000      # 直接把白点设成 4000K（不需要摄像头）
./alscct auto --interval 120 --amp 3.0 --trim 0 --alpha 0.35
./alscct reset                 # 还原 gamma 表
```

### 5.1 实测数据（2027-01-02，室内暗光 lux=10）

| 采样 | CCT |
|---|---|
| 1 | 5319 K |
| 2 | 5326 K |
| 3 | 5312 K |
| 4 | 5310 K |
| 5 | 5277 K |

**重复性 ±25 K（≈1 mired）**，远好于一次性抖动 → 可以安全地放大使用。
（首帧会读到 5503/6099 K，因为 UVC 的自动曝光/白平衡还没收敛，所以工具里先丢首帧、等 700 ms 再采。）

### 5.2 数学（全部在 `alscct.m` 内，可审计）

1. **灰世界**：取全帧均值 RGB（丢弃 luma<8 与任一通道>250 的像素，避开暗部噪声与截顶）；
2. 去 sRGB 编码（`^2.2`）→ 线性 RGB → `M(sRGB→XYZ)` → `xy`；
3. **McCamy**：`n = (x-0.3320)/(0.1858-y)`，`CCT = 449n³ + 3525n² + 6823.3n + 5520.33`；
4. **CCT→xy**：Kim et al. 三段式拟合（1667–25000 K）；
5. **xy→线性 sRGB 增益**：`XYZ→M⁻¹→(r,g,b)`，负值截 0，按最大通道归一化（保证不削顶）；
6. **落到 gamma 表**：`table[i] = (i/255) * g^(1/2.2)`（在 2.2 gamma 空间里做线性光增益）。

实测 `apply --cct 4000` 的输出与回读：

```
target CCT 4000K -> gains R=1.0000 G=0.6530 B=0.3770
readback: R[128]=0.5020 G[128]=0.4135 B[128]=0.3222
```

`0.653^(1/2.2)=0.819`、`0.377^(1/2.2)=0.635`，×0.5 后正是 0.410 / 0.318 —— **执行层确认生效且可回读**，不是「调了没反应」。

### 5.3 `auto` 的调度逻辑（对付相机 AWB）

相机 AWB 会把画面往中性拉，**绝对值会被压缩**，但**偏离方向与幅度是可用的**。所以在 mired（倒数色温）空间里：

```
target_mired = mired(D65) + amp × (measured_mired − mired(D65)) + trim
限制到 [153.8, 370.4] mired（6500K ~ 2700K）
state = alpha × target_mired + (1−alpha) × 上一轮状态    # EMA
仅当 |state − 上次已应用| > 2 mired 时才重写 gamma 表      # 抑制抖动
```

默认 `amp=3.0 / trim=0 / alpha=0.35`：`--amp` 越大越「像原彩」，`--trim` 用于整体偏暖校正（负值偏冷）。

---

## 6. 局限（必须说清楚）

1. **不是原生 True Tone**：`DisplayServices` 不认为这块屏支持 True Tone，`CBTrueToneClient` 依然会拒绝，系统设置里不会出现「原彩显示」开关。我们做的是**等价效果**，不是原生能力。
2. **相机会亮指示灯**：每次采样摄像头指示灯亮一下（典型 1 秒内）。建议 `--interval 120` 起步，屏幕睡眠/合盖时停止。
3. **屏幕自发光污染**：摄像头朝用户，屏幕的光会落在用户脸上被采到。夜里全屏白色内容时测得的 CCT 会偏冷，可通过 `--alpha` 慢跟随 + 死区抑制。
4. **AWB 压缩**：绝对值不可全信（本机实测 5300K，实际室内 LED 大概率更暖），所以用 `amp` 放大相对变化而不是直接照抄绝对色温。这是**已知偏差**，不是 bug。
5. **HDR/10bpc**：本机 OLED 走 TurboAPU，`CGSetDisplayTransferByTable` 已确认可写可读；但若开启 HDR 内容，gamma 表对 EDR 层的效果需另行实测。

---

## 7. 下一步（按性价比）

1. **AWB 锁定 / 增益回读（路线 B）**：用 IOKit 对 UVC Processing Unit 发 `GET_CUR(White Balance Temperature)`，把「ISP 测到的光源」直接读出来，精度会跳一个档；需要先确认 AzureWave 固件是否支持该 CS，且不与系统 UVC 驱动争用接口。
2. **一次性目视校准**：让用户在白纸/暖光下各跑一次 `read`，拟合出 `amp/trim` 的推荐值，写进 plist 默认值。
3. **守护化**：LaunchAgent 调 `alscct auto --interval 120`，加「屏幕睡眠→暂停」「合盖→暂停」「夜间时段→更暖」三条规则。
4. **与自动亮度协同**：等 `SSDT-ALS0` 生效（重启后确认「自动调节亮度」复选框出现）后，亮度由 lux 走系统原生链路、白点由本工具走摄像头链路，两者互不干扰。

---

## 8. 复现命令速查

```bash
# 1. lux 是否在动
ioreg -rc com_amdsfh_als -w0 | grep -i lux

# 2. SFH 只有 lux 的证据（readLux 只有 0x10514 & 0x7FFF）
otool -tV /Volumes/EFI/EFI/OC/Kexts/AMDSFHLightSensor.kext/Contents/MacOS/AMDSFHLightSensor | sed -n '/readLux/,/onLuxTick/p'

# 3. ACPI 里没有环境光设备
ioreg -lw0 | grep -c ACPI0008        # → 0

# 4. 唯一带 RGB 的器件
system_profiler SPUSBDataType | grep -A6 "XiaoMi Webcam"

# 5. 跑原型
cd tools/alscct && ./alscct read && ./alscct apply --cct 4500 && ./alscct reset
```

---

*免责声明：本文工具只写 CoreGraphics gamma 表（会话级、`reset` 可还原），不修改 EFI / 不写 NVRAM / 不装内核扩展。若后续做 launchd 守护或 UVC 直连，请自行评估风险并保留回滚路径。*
