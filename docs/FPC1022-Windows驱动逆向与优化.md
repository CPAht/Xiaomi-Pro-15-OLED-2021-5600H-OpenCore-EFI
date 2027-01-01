# FPC1022 Windows 驱动逆向 → macOS Touch ID 栈优化报告

日期：2027-01-02　机型：小米笔记本 Pro 15 OLED 2021（TM2107 / Timi A35S）
传感器：FPC1022，USB `10a5:9200`，112×88 @508dpi，固件 `L:0003 FW:011.26.1.40`
分析对象：`~/Desktop/软件/FPC指纹驱动`（Windows 驱动包）、`~/Desktop/软件/指纹fpc源码`（自有 macOS 实现）
输出代码：`TouchID/NativeTouchID/NativeTouchID/daemon/matcher/fpc/`（已编译、已替换 `/usr/local/libexec/ntidd`，尚未重载）

---

## 1. 结论先行

| 问题 | 结论 |
| --- | --- |
| Windows 驱动里有没有"现成算法"能直接搬过来提高识别率？ | **没有可直接调的库**。真正的匹配算法在 `fpc_enclave.dll`（FPC Bio 算法 + SGX enclave 版），只有导出表、没有符号、且是 Windows x64 二进制，无法在 macOS 上加载。能拿的是**设计思路和判据**，不是代码。 |
| 那有什么可以立刻用上的？ | 三样东西：① **图像域的坏点/固定噪声处理**（对应 `CMD_GET_DEAD_PIXELS`、`FpcBioPixelNoiseCalibrationAddImage/Finish`）；② **"分数 + zones 位图 + coverage"的多判据判定**（对应 `decision = %d, matched: %d, score: %d, zones: 0x%x`）；③ **分块对比度归一**（对应其 PIXELS_0 / PIXELS_1 双缓冲管线）。这三样本轮已经落到我们的 matcher 里。 |
| 速度还能不能更快？ | 采集侧还有空间（见第 6 节），但**没有本轮就动**：那几个命令的 command ID 我没能从二进制里确定，盲发有触发 `CMD_FUSE_DEVICE` 一类不可逆操作的风险，必须先抓包/符号化确认。 |
| 最要紧的一条现实结论 | 我们这个"全局灰度相关 + 宽搜旋转/平移"的匹配器，对"同一脊线周期、流向只差十几度"的另一根手指区分力天生有限（合成数据实测假手指能拿到 0.58）。Windows 侧靠的是**细节点 + 分区**，要真正把 FAR 压下去，路子是补细节点级特征，而不是继续调相关系数阈值。 |

---

## 2. 驱动包到底有什么（文件角色）

| 文件 | 大小 | 作用 | 可复用性 |
| --- | --- | --- | --- |
| `x64/fpc_disum.dll` | 209 KB | UMDF 用户态 USB 驱动，实现整套 Disum 协议（控制传输 + TLS1.2-PSK 主机侧服务端） | **最有价值**：命令/事件全集在这里 |
| `x64/fpc_disum_fw.dll` | 32 KB | 固件升级流程（`CMD_BOOT0_REQ` / `EVT_INIT_RESULT` / MSOS 描述符） | 只在刷 FW 时用得到 |
| `FpcDisumEngine.dll` | 444 KB | WinBio **引擎适配层**（`EngineAdapterQueryCalibrationData`、`SetEnrollmentParameters`、`RetrieveImage`、`RunTemplateUpdate`…） | 只是适配层，算法不在这里 |
| `fpc_enclave.dll` | 1.0 MB | **FPC 算法 + 录入/匹配状态机**（SGX 版：`sgx_ecall`、`EnclaveWrapperCreate`），导出 `fpc_algo_*`、`fpc_enroll_*`、`fpc_identify_*` | 只能读思路，不能跑 |
| `fpc_disum.inf` / `fpc_disum_um_usb.inf` | — | 设备接口 GUID、电源策略 | 电源策略值得参考（见第 6 节） |
| 调试路径串 | — | `D:\work\...\Xiaomi_A35_DPL_...\fpc\hw_usb.c`、`fw_switch.c`、`host_tls.c` | 说明这是小米 A35 项目定制的 FPC 驱动，与我们的固件同源 |

---

## 3. 协议命令全集（从 `fpc_disum.dll` 字符串表提取）

我们 macOS 侧现在**只用了 8 条**，Windows 驱动有 **24 条命令 + 11 个事件**：

| 我们用到的 | 我们**没有**用到的 |
| --- | --- |
| `CMD_INIT`、`CMD_ARM`、`CMD_ABORT`、`CMD_TLS_INIT`、`CMD_TLS_DATA`、`CMD_INDICATE_S_STATE`、`CMD_GET_IMG`、`CMD_GET_TLS_KEY`（以及 `CMD_GET_STATE 0x50` 查询） | `CMD_GET_DEAD_PIXELS`、`CMD_GET_KPI`、`CMD_REFRESH_SENSOR`（+`EVT_REFRESH_SENSOR`）、`CMD_GET_FW_VERSION`、`CMD_GET_HW_UNIQUE_ID`、`CMD_SET_TLS_KEY`、`CMD_FLUSH_KEYS`、`CMD_FUSE_DEVICE`、`CMD_BOOT0_REQ`、`CMD_GET_MSOS`、`CMD_PASSTHRU_{INT_CONTROL,CS_CONTROL,INT_VALUE_IN,INT_VALUE_OUT,TO_SPI,FROM_SPI}` |

事件侧我们只处理 `EVT_IMG` / `EVT_FINGER_DWN` / `EVT_FINGER_UP`；Windows 还处理 `EVT_ARM_RESULT`、`EVT_HELLO`、`EVT_INIT_RESULT`、`EVT_TLS(_KEY)`、`EVT_DEAD_PIXEL_REPORT`、`EVT_REFRESH_SENSOR`、`EVT_USB_LOGS`（固件自己的日志通道！）。

**说明**：`EVT_USB_LOGS` 是固件把内部日志通过 USB 吐出来的通道，用来诊断"为什么这一帧质量差"，比我们现在的盲调靠谱得多。

---

## 4. 算法侧证据（`fpc_enclave.dll` 字符串，逐条对应到设计）

```
decision = %d, matched: %d, score: %d, zones: 0x%x        ← 判定是"分数 + zones 位图"双判据
Is a finger: %d, coverage: %d, quality: %d                ← 手指检测看覆盖率 + 质量，不只看对比度
FpcBioEnrolAddImage status: %d, progress: %d, remaining touches: %d,
        decision: %d, coverage %d, quality %d, reason %d, reject %d
                                                          ← 录入是"进度 + 覆盖率 + 每帧 decision/reject"
FpcBioPixelNoiseCalibrationAddImage / Finish              ← 无手指暗帧做固定模式噪声标定（"Got two images"）
FPC_BUFFER_TYPE_PIXELS_0 / _1 / DEAD_PIXELS               ← 双图缓冲 + 死点缓冲
Too many dead pixels                                      ← 死点数量有上限，超了判传感器异常
fpc_algo_load_configuration                               ← 算法有可加载配置（阈值/参数不在代码里写死）
```

对我们最有用的三点解读：

1. **`zones` 位图**：FPC 不是"一个全局分数过线就放行"，而是分区各自成立。这解释了为什么它能容忍"只压到一部分"的按压 —— 只要有足够多的 zone 各自匹配上就算过。
2. **`coverage` 参与录入**：录入阶段看的是"这一帧覆盖了多少有效脊线区域"，而不是简单数采样次数。我们原先 6 帧可能集中在同一个位置，模板区分度就低。
3. **像素噪声标定**：先拍"无手指暗帧"求每像素偏置/死点，再减掉。这一条直接决定弱对比帧的质量，是我们缺的。

---

## 5. 本轮已落地的代码（可回滚）

改动集中在三个文件，**模板格式不变**（仍是 `NFP1` 原始灰度），已录入的指纹继续有效；老模板反序列化时会**现算** zone 覆盖位图。

| 文件 | 新增/改动 | 作用 |
| --- | --- | --- |
| `daemon/matcher/fpc/fpcimg.c` | `fpc_suppress_defects()` | 8 邻域中值 + "只替换孤立极值"的坏点抑制（对应 `DEAD_PIXELS`） |
| | `fpc_subtract_reference()` | 参考帧（暗帧）逐像素扣除，为后续噪声标定留接口 |
| | `local_normalize()`（已接进 `fpc_preprocess`） | 16×16 块 / 步长 8 的分块增益归一，增益夹在 0.5–2.2，抵消按压不均导致的"某一块独占相关系数权重" |
| | `fpc_coverage_mask()` | 3×3 zone 覆盖位图（bit0..bit8） |
| | `fpc_match_zones()` | 全局宽搜定位姿后，按最优位姿算每个 zone 的局部相关，输出 `zfrac/zmean/mask` |
| | `fpc_orientation_score()` | 梯度结构张量的脊线方向场一致性（模 π，相位无关） |
| `daemon/matcher/fpc/ntid_fpc_matcher.{hpp,cpp}` | 录入路径改用"先压坏点再评估" | 避免个别坏点把 `quality` 拉低或把空 zone 判成有内容 |
| | 匹配路径改用 `fpc_match_zones`，结果带回 `zoneFrac/zoneMean/zoneMask/orientation` | 判定逻辑不变（阈值仍 0.36），只是把 FPC 那套指标算出来记日志 |
| | 覆盖率 < 20% 直接判 `poorQuality` | 只搭了个边的按压不再进入全模板搜索，省时间 |
| `daemon/sensors/fpc1022/ntid_sensor_fpc1022.cpp` | 日志字段扩展 | 录入：`coverage=/newZone=`；匹配：`zones=0x.. zfrac=.. zmean=.. orient=..`；不匹配：`orientReject=` |

### 开关（都在环境变量里，改 `com.lzhoang2801.ntidd.plist` 的 `EnvironmentVariables` 即可）

| 变量 | 默认 | 含义 |
| --- | --- | --- |
| `FPC_LOCAL_NORM` | 开（不设=开） | 设 `0` 关掉分块增益归一，回到旧预处理 |
| `NTID_FPC_ZONE_GATE` | **关** | 设 `1` 打开"至少一半有效 zone 成立"的硬门限 |
| `NTID_FPC_ORIENT_GATE` | **关** | 设 `1` 打开方向场门限（要求 `orient ≥ 0.55`） |

> 两个门限**故意默认关闭**：只有单指数据、没有跨指 impostor 分数表，先攒真机数据再决定。硬打开有可能把"手指放歪一点"的真按压拒掉。

### 合成数据 A/B（`/tmp/fpcwin/offtest`，30 真 / 30 假 / 20 局部按压）

| 配置 | 真手指通过 | 假手指通过 | 备注 |
| --- | --- | --- | --- |
| 旧预处理 + 纯全局分 | 30/30，avg 0.799，min 0.542 | 29/30，avg 0.622 | 基线 |
| 新预处理（坏点抑制 + 分块归一） | 30/30，avg 0.802，min 0.494 | 28/30，avg 0.584 | 假手指均分 −0.038，真手指均分 +0.003 |

**必须说明**：合成指纹是"规则光栅"，没有真实指纹的曲率和细节点，因此这组数字只能说明"改动没有引入回归、方向是对的"，**不能当作识别率提升的证据**；真真假假的分辨还得看真机。

---

## 6. 没做、以及为什么（重要的负面结论）

| 想做的事 | 卡在哪 |
| --- | --- |
| 直接用 `CMD_GET_DEAD_PIXELS` 拿传感器自己的死点表 | 命令 ID 没确定。`fpc_disum.dll` 里这些 `CMD_*` 只是日志用的字符串，没有可索引的名字数组；dispatch 是编译器 switch，没符号。**盲试 ID 有落到 `CMD_FUSE_DEVICE`（熔丝，不可逆）的风险，坚决不做。** 稳妥路径：Windows 侧 USBPcap 抓一次 Hello 流程，或对 dispatch 做动态调试。 |
| `CMD_GET_KPI` 拿固件侧计时 | 同上（ID 未知）。拿到后能把"按下→出图 165–212 ms"拆成固件侧/主机侧两段，直接指导调参。 |
| `CMD_REFRESH_SENSOR` 在长时间空闲后重新基线 | 同上。这条大概率能解决"放着不动一段时间后第一下不准"，但需要 ID + 事件 `EVT_REFRESH_SENSOR` 的确认。 |
| 录 `EVT_USB_LOGS` | 需要知道事件号和数据帧格式；有了它等于装上"固件黑匣子"。 |
| 抽出 FPC 的细节点匹配算法 | `fpc_enclave.dll` 是 SGX 版 x64 PE，无符号、算法在 enclave 里，跨平台不可用；重写细节点提取+比对是独立工程量（约 1–2k 行），本轮不现实。 |
| 把 `CMD_INDICATE_S_STATE` 用细（S0/S3/S4 区分） | 我们现在只会发一个固定的 S0 值；细分需要确认参数语义，否则可能让传感器在唤醒后不回 S0。 |

---

## 7. 部署状态与回滚

| 项 | 状态 |
| --- | --- |
| 新二进制 | `/usr/local/libexec/ntidd`，md5 **`d26adf2ea043969d52d9f6dcc7d28b8c`**（已替换） |
| 运行中进程 | 仍是上一版（替换文件不影响已运行进程），**需要重载才生效** |
| 上一版备份 | `TouchID/install_stage/ntidd.prev-zone-20270102`（md5 `385a1e1efcf80c34ee0caf992fff7327`） |
| 回滚 | `cp install_stage/ntidd.prev-zone-20270102 /usr/local/libexec/ntidd` 后再重载一次 |
| 重载 | 双击 `TouchID/重载指纹守护进程.command`，终端里输入密码 |

---

## 8. 真机验证怎么做（3 分钟）

1. 重载守护进程，然后锁屏、用指纹解锁 3 次、唤醒后再解锁 3 次。
2. 看新字段：

```bash
grep -E "match: uid|no match|enroll: sample" /var/log/ntidd.log | tail -20
```

期望看到类似：

```
match: uid=501 score=0.7xx slot=0 zones=0x1fb zfrac=1.00 zmean=0.6x orient=0.9x
```

- `zones=0x1ff` = 9 个 zone 全有内容；`0x1f`/`0xfb` 一类说明压偏了。
- 正常解锁的真手指 `orient` 应在 0.85 以上；如果某次 `orient` 很低却分数很高，说明这一对就是"相关性侥幸"，正是要补细节点的地方。
- 如果解锁反而变难（`no match` 增多），先按第 5 节把 `FPC_LOCAL_NORM=0` 回退，再跑一次对比。

3. 想试硬门限（可选，观察性试验）：在 plist 里加

```xml
<key>EnvironmentVariables</key>
<dict>
  <key>FPC_LOCAL_NORM</key><string>0</string>
</dict>
```

---

## 9. 下一步优先级（按收益/风险排序）

1. **确定命令 ID**：Windows 侧 USBPcap 抓包 或 对 `fpc_disum.dll` dispatch 动态跟踪 → 解锁 `GET_DEAD_PIXELS` / `GET_KPI` / `REFRESH_SENSOR` / `EVT_USB_LOGS`。这是所有采集侧优化的前置条件。
2. **暗帧标定**：拿"无手指帧"求每像素偏置，配 `fpc_subtract_reference()`（函数已就绪，缺数据来源）。弱对比帧（干手、轻按）质量提升最明显。
3. **细节点级特征**：在现有 zone/方向场之上加端点-分叉点提取与局部结构比对，把"同周期假手指"这类错误接受压下去 —— 这是唯一能把 FAR 从"相关系数水平"提升到"FPC 算法水平"的路。
4. **真机 impostor 数据**：录 3 根不同手指各 20 次，攒 `score/zfrac/orient` 分布表，再决定 `NTID_FPC_ZONE_GATE` / 阈值到底该开多大。

---

## 10. 免责声明

本报告基于静态逆向与合成数据验证，识别率/速度的真实结论以真机日志为准；修改系统级文件（EFI、kext、守护进程、模板库）存在导致无法解锁或触控 ID 失效的风险，回滚路径已列在第 7 节。
