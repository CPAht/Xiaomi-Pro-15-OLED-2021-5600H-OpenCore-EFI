# VCN 硬件编解码能力实测（Renoir 5600H / Adreno-无 / TurboAPU 0.7.5）

> **结论先行**：VCN 硬件编解码**真的在工作**，不是"驱动挂了个名字"。
>
> | 能力 | 结果 | 依据 |
> |---|---|---|
> | VCN 引擎枚举 | **VCN 2.2**，`IOGVACodec = "AMDVCN2"`，`IOGVAHEVCDecode = 1` | IOAccelerator 属性 |
> | H.264 硬解 | ✅ 可用，**比软解快 24–34%** | VCN0Dec 计数器 + 吞吐 |
> | HEVC 硬解（8/10bit） | ✅ 引擎在跑，**但比软解慢 13–20%** | 同上 |
> | H.264 硬编 | ✅ 200 fps@1080p、58 fps@4K | VCN0EncLLQ 计数器 |
> | HEVC 硬编 | ✅ 199 fps@1080p、38 fps@4K | 同上 |
> | 4K60 HEVC 播放 | ❌ 硬件 35 fps、软件 43 fps，**都喂不满 60** | 实测 |

---

## 1. 驱动侧能力声明（先看证据）

```
IOGVACodec                    = "AMDVCN2"          <- 告诉 VideoToolbox 走 VCN2
IOGVAHEVCDecode               = "1"                <- HEVC 解码能力已声明
IOGVAHEVCDecodeCapabilities   = {VTSupportedProfileArray = (1,2,3), VTMaxDecodeLevel = 153}
IOGVAH264EncodeCapabilities   = {VTRating = 350, VTQualityRating = 50}
EnableVCNDPG                  = 1
turboapu-vcn                   = "VCN 2.2"
turboapu-vcn-ready             = 1
turboapu-vcn-vtable-fixed      = 23
turboapu-vcn-mmhub-sdma        = 1
turboapu-vcn-clock-guard       = 1
turboapu-vcn-engine-resets     = 0      <- 没有引擎复位（= 没崩过）
turboapu-vcn-faults-cleared    = 0
EnableSwVCNFWLoading           = 0      <- 固件走正规加载，不是软件兜底
```

VideoToolbox 注册的硬件编码器：

```
com.apple.videotoolbox.videoencoder.h264.gva            <-- 硬件
com.apple.videotoolbox.videoencoder.h264.gva.1000004bd  <-- 硬件（VCN2 具体实现）
com.apple.videotoolbox.videoencoder.hevc.gva
com.apple.videotoolbox.videoencoder.hevc.gva.1000004bd
```

---

## 2. 测试方法（可复现）

工具：`tools/vcntest/`（`vcntest` 测试台 + `vcnpoll.py` 计数器轮询）。

1. 用 `VTCompressionSession`（`RequireHardwareAcceleratedVideoEncoder = true`）实编 N 帧 420v/P010 渐变帧；
2. 用产出的码流建 `VTDecompressionSession`，分别跑「强制硬件」与「关闭硬件加速」两条路；
3. 每阶段记录：吞吐、进程 CPU、**整机 CPU**（含 `VTDecoderXPCService` 等外部进程，`host_statistics`）、VideoToolbox 的 `UsingHW` 标志；
4. 关键一步：`vcnpoll.py` 在运行期间每 80 ms 采一次 `IOAccelerator → PerformanceStatistics` 里的
   `HWChannel VCN0Dec/Enc/EncLLQ | Commands Submitted/Completed`，取峰值。
   > 注意：`PerformanceStatistics` 是**滚动窗口**，事后读经常是 0——必须运行中轮询，否则会误判成「没用硬件」。

```bash
cd tools/vcntest && ./build.sh
./vcntest                                   # 4 组矩阵（1080p/4K × H.264/HEVC）
./vcntest hevc 3840 2160 60                 # 单个 case
./vcntest hevc10 3840 2160 50               # 10-bit（HDR）HEVC
./vcnpoll.py hevc 1920 1080 90              # 带 VCN 计数器峰值
```

---

## 3. 实测结果（2027-01-02，macOS 15.8.3 / 24H241）

### 3.1 解码

| 格式 | 分辨率 | 硬解 fps | 软解 fps | 硬/软 | 硬解整机 CPU | 软解整机 CPU | VCN0Dec 命令 |
|---|---|---|---|---|---|---|---|
| H.264 8bit | 1080p | **142–147** | 109–113 | **×1.30** | 33–68% | 95–139% | 18 |
| HEVC 8bit | 1080p | 129–139 | 148–151 | ×0.87 | 33–67% | 84–143% | 16 |
| H.264 8bit | 4K | **38.0–38.5** | 28.3–29.0 | **×1.32** | 48–79% | 103–154% | 6 |
| HEVC 8bit | 4K | 34.3–35.0 | 39.9–41.3 | ×0.86 | 51–65% | 93–132% | 5 |
| HEVC 10bit | 1080p | 130.8 | 162.7 | ×0.80 | 113% | 112% | 16 |
| HEVC 10bit | 4K | 35.1 | 43.4 | ×0.81 | **52%** | 152% | 5 |

> VCN0Dec 的 `Submitted` 与 `Completed` 峰值**相等**（18/18、16/16、6/6、5/5）→ 命令全数完成，没有丢帧、没有引擎挂死。
> 10bit 也走 VCN，说明 Main10 硬解通路存在。

### 3.2 编码

| 格式 | 分辨率 | 硬编 fps | 进程 CPU | VCN0EncLLQ |
|---|---|---|---|---|
| H.264 | 1080p | **193–201** | ~105% | 31 |
| HEVC | 1080p | 172–199 | ~75% | 26 |
| H.264 | 4K | 56.7–58.4 | ~45% | 8 |
| HEVC | 4K | 38.3–38.6 | ~22% | 5 |

> `VCN0Enc` 环为 0、`VCN0EncLLQ` 有值：VCN2 的编码作业走**低延迟队列**提交，这是正常形态，不代表「没走硬件」。
> 编码 CPU 偏高（1080p 时 ~100%）是因为像素准备 + 驱动侧封装在 host 上，编码本体仍在 VCN。

---

## 4. 怎么解读这些数字

1. **"UsingHW=true" 不可单独作为证据**：HEVC 在硬解路径上反而更慢，但 VCN 计数器证明命令确实进了硬件。所以判断硬件有没有干活，**只看计数器 + CPU 特征**。
2. **H.264 硬解是真收益**：1080p 4.7× 实时（30fps 基准）、4K 1.27× 实时；CPU 省一半以上。
3. **HEVC 硬解在这版驱动上「通了但没优化」**：命令走得通、CPU 很省（4K 10bit 52% vs 软解 152%），但吞吐比软解低 13–20%。
   典型原因是 VCN2 的 HEVC 解码路径缺少多帧并行 / DPB 复用优化，每帧一次同步提交的固定开销吃掉了解码器优势。
   **实用建议**：4K HEVC 片源用硬件解码（省电、发热低、不掉帧在 30fps 内容上够用）；如果遇到 60fps HEVC 掉帧，宁可用软解（43 fps，比硬解 35 fps 更接近流畅）。
4. **4K60 在这台机器上无解**：H.264 4K 约 38 fps、HEVC 4K 约 35–43 fps，都到不了 60。这不是配置问题，是 Renoir 这一代 VCN2 + 该驱动组合的上限。
5. **编码够用**：1080p60 直播/录制宽裕（200 fps），4K30 录制可以（38–58 fps），4K60 录制不行。

---

## 5. 已知局限

1. 测试用的是**合成渐变帧**（高熵纹理），比真实影片更难压/更难解，所以真实片源数字通常**更好**。
2. 未测真实封装文件（mp4/mkv）与播放器实际取用路径；Safari/QuickTime 走同一套 VideoToolbox，结论可外推，但 `AVPlayer` 可能有额外色彩转换开销。
3. 整机 CPU 采样会被外部负载干扰（本机测试时并行在跑 ioreg 轮询），表里给的是区间。
4. `PerformanceStatistics` 是滚动窗口，采样间隔太粗会漏计——本工具的结论基于 80 ms 轮询峰值。

---

*免责声明：本工具只做 VideoToolbox 会话创建/销毁与编码解码，不修改系统、不写 EFI。*
