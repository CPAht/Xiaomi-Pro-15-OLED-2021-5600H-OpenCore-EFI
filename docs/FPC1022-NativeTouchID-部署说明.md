# FPC1022 × NativeTouchID：把原生 Touch ID 装到小米笔记本 Pro 15 OLED（黑苹果）

> 状态（2027-01-01 20:55）：源码 + 构建 + 离线自检 + kext/守护进程部署全部完成，**等一次重启**后即可在系统设置里录指纹。

## 1. 起因与结论

- 诉求：`lzhoang2801/NativeTouchID` 能把第三方指纹传感器接进 macOS 原生 Touch ID（系统设置录入、sudo、Passkey），但它**只支持 ELAN 与 Goodix**，支持表里没有 FPC。
- 本机传感器是 **FPC1022（USB `10a5:9200`，112×88 @508dpi）**，见 `hackintosh-user/hack-touchid#31`（用户自开议题）。
- 结论：**kext 一行都不用改**。NativeTouchID 的传感器后端全在用户态守护进程里，通过 `INTIDSensorDriver` 接口接入；只要新增一个 `fpc1022` 后端 + 一个相关性 matcher 并注册即可。
- 另一个关键判断：FPC 只能出约 4 个细节点，远低于 bozorth3 的下限 10，**不能塞进 `press`（关键点+描述子）或 `milan`（Goodix 私有）那两套匹配器**，必须自带「灰度图相关性匹配」——上游维护者在 issue 里的判断与此一致。

## 2. 架构

```
macOS 生物识别栈（biometrikitd / Touch ID 设置页）
        │  AKS/ACM/EOS 调用
NativeTouchID.kext  ←—— 本次部署到 EFI/OC/Kexts（config 第 1 项，紧跟 Lilu）
        │  UserClient
ntidd（/usr/local/libexec/ntidd，LaunchDaemon com.lzhoang2801.ntidd）
        ├─ sensors/fpc1022/  ← 新增：采集 + 会话 + 布防
        │     └─ fpc1022_core.c（USB + TLS1.2-PSK 服务端 + ARM/取图）
        └─ matcher/fpc/      ← 新增：高通去背景 + 旋转/平移全搜索 + 皮尔逊相关
              └─ fpcimg.c（来自 CPAht/macOS-FPC-Fingerprint，MIT）
```

## 3. 新增/修改文件

| 文件 | 行数 | 作用 |
|---|---|---|
| `NativeTouchID/daemon/sensors/fpc1022/fpc1022_core.h` | 53 | 常驻会话 API（open/arm/wait_finger/grab_image/wait_finger_up） |
| `NativeTouchID/daemon/sensors/fpc1022/fpc1022_core.c` | 891 | 由 `macOS-FPC-Fingerprint/src/fpccap.c` 移植：去掉 CLI `main()`，改成会话复用（设备只开一次、PSK/TLS 不重握手、每轮只重布防） |
| `NativeTouchID/daemon/sensors/fpc1022/ntid_sensor_fpc1022.hpp/.cpp` | 99 / 607 | `INTIDSensorDriver` 实现：descriptor（`10a5:9200`、`enrollSamples=6`、MatchOnHost+EncryptedTransport）、probe、open、worker 线程、enroll/match/presence、取消/休眠/唤醒、`capture` 独立工具 |
| `NativeTouchID/daemon/matcher/fpc/ntid_fpc_matcher.hpp/.cpp` | 71 / 202 | 模板结构、质量门（`kMinQuality=0.30`）、判重（`kDuplicateScore=0.92`）、阈值（默认 `0.36`，`NTID_FPC_THRESHOLD` 可覆盖）、序列化 `NFP1` |
| `NativeTouchID/daemon/matcher/fpc/fpcimg.c/.h` | 535 / 45 | 相关性匹配内核（原样搬入，MIT） |
| `NativeTouchID/daemon/sensors/ntid_sensor_registry.cpp` | 改 2 处 | include + `registerDriver(NTIDFpc1022Sensor::staticDescriptor(), ...)`（第 32 行） |
| `NativeTouchID/Tools/fpc1022_selftest.cpp` | 156 | 自检：合成图匹配 + USB 探测 + `--device` 真机取图 |

工程用的是 Xcode 16 的 **文件系统同步分组**（`daemon` 组只属于 `ntidd` target），所以新增文件自动进 `ntidd`，**不需要手改 pbxproj**。

## 4. 证据链

构建：

```
xcodebuild -project NativeTouchID.xcodeproj -target ntidd -configuration Release build   → BUILD SUCCEEDED
xcodebuild -project NativeTouchID.xcodeproj -scheme NativeTouchID -configuration Release build → kext + ntidd + ntidctl 全通过
```

匹配器自检（合成脊线图，同一手指的不同按压，无人值守可跑）：

```
[matcher] threshold=0.360
[matcher] enroll sample 0/1/2: accepted=1 quality=1.000/1.000/0.950
[matcher] serialize roundtrip ok: 29584 bytes, 3 samples
[matcher] genuine: matched=1 score=0.887
[matcher] impostor(72deg): matched=0 score=0.018
[matcher] impostor(flat): matched=0 score=0.000 poorQuality=1
[matcher] RESULT PASS
[usb] probe=1 FPC sensor 10a5:9200 present (FPC Sensor Controller)
```

守护进程识别（真机，无需重启）：

```
fpc1022   usb=10a5:9200   present=1 caps=0x5 (FPC1022 Fingerprint Sensor) - FPC sensor 10a5:9200 present (FPC Sensor Controller)
```

真机 USB 打开+握手（未重启时，以普通用户即可完成 INIT/PSK/TLS）：

```
[fpc1022] fpc1022 opened (112x88, TLS-PSK session established)
Place your finger on the FPC1022 sensor (112x88)...
```

守护进程当前日志（kext 未加载，故未启动，属预期）：

```
[ntid] NativeTouchID.kext is not active; exiting
```

## 5. 部署动作（已完成）

1. `NativeTouchID.kext` → `/Volumes/EFI/EFI/OC/Kexts/NativeTouchID.kext`（adhoc 签名、x86_64、`com.lzhoang2801.NativeTouchID`）。
2. `config.plist` 的 `Kernel → Add` 第 1 项（紧随 Lilu）新增该 kext，备份 `config.plist.bak-touchid-*`，`plutil -lint` 通过。
3. 守护进程已装：`/usr/local/libexec/ntidd`、`/usr/local/bin/ntidctl`、`/Library/LaunchDaemons/com.lzhoang2801.ntidd.plist`（`--debug`，日志 `/var/log/ntidd.log`），`KeepAlive.SuccessfulExit=false`，kext 未到位时会每 5s 重试。

## 6. 第二轮：录入卡在“继续调整，获取指纹边缘”的定位与修复

现象：重启后 kext（id 58）与 ntidd 都正常，录入前 6 次按压顺利完成（日志 `enroll: sample 1/6 … 6/6`、`completed with 6 samples`），进入边缘采集阶段后界面停在“放置手指 / 继续调整，获取指纹边缘”，再按也没反应。

日志与状态证据：

```
[ntid] enroll armed op=6 uid=501 sensor=fpc1022
enroll: sample 1/6 … 6/6 quality=0.78…0.82
enroll: completed with 6 samples (59152 bytes)
[ntid] extend-enroll match armed op=6 uid=501 uuid=350B0D2B-… flags=0x2 sensor=fpc1022
match: uid=501 score=0.936 slot=0          ← 第一轮边缘采集成功
（之后日志再无任何采集事件）
```

```
$ sudo ntidctl status
connected=... op=idle sensor=fpc1022:ready … mode=0 op=0
```

即：核心层仍挂着 extend-enroll（op=6，按设计“保持开启直到 UI 取消”），但**驱动侧已经回到 idle**，所以后续按压没有任何采集。

根因两条：

1. **驱动在匹配成功后自己解除了布防**。上游契约写在 `ntid_sensor.hpp` 里：“enroll 与 extendEnroll 期间保持布防，直到 `cancelOperation()`”；核心层在 `onQueueSensorMatch()` 的 extend 分支里明确“Keep extend-enroll match open until BiometricKitUI cancels it”。我第一版在每个 match 结尾都 `disarm()`，等于只允许一次边缘采集。
2. **边缘采集没有并入模板**。上游 `press` 匹配器会返回自适应合并后的 `updatedBlob`，核心层用 `updateIdentityBlob()` 落盘；我第一版传的是 `nullptr`，模板永远停在 6 份，覆盖度不增长。

修复（只改 daemon，kext 不动）：

- `ntid_sensor_fpc1022.cpp::handleMatchFrame`：匹配成功后**不再解除布防**；`extendEnroll`/`allowAdaptive` 时调用 `matcher_.extendTemplate()` 合并当前帧、序列化并作为 `updatedBlob` 回传，同时同步 `pendingGallery_` 里的模板。
- `ntid_fpc_matcher.cpp::extendTemplate()`：样本未满时追加；满 8 份后替换掉与当前帧最相似（最冗余）的那份，保证覆盖面继续变大；与已有样本相关度 >0.92 且样本已够 4 份时视为重复按压、不灌入。
- `Tools/fpc1022_selftest.cpp` 增加扩展自检。

离线自检（不改硬件即可复现）：

```
[matcher] genuine: matched=1 score=0.887
[matcher] extend: applied=1 samples=3->4 blob=29584->39440 ser=1
[matcher] impostor(72deg): matched=0 score=0.018
[matcher] RESULT PASS
```

部署：重新 `xcodebuild` → `install_daemon.sh --debug` 重装，运行中的 `ntidd`（pid 5462, 21:07）md5 与构建产物一致；模板存储 `/var/db/NativeTouchID` 为空（上一轮未完成的身份没有落盘），无需清理。

## 7. 重启后验证（待做）

```bash
sudo ntidctl sensors          # 应显示 fpc1022 present=1
sudo ntidctl status           # 应显示 ready
# 系统设置 → 触控 ID（或“触控 ID 与密码”）→ 添加指纹，按压 6 次
sudo ntidctl templates list   # 确认模板落盘（/var/db/NativeTouchID）
```

进阶：`Tools/install_daemon.sh` 可再跑一次启用 sudo PAM；Passkey 依赖原生栈自动生效。

## 8. 调参

| 参数 | 位置 | 说明 |
|---|---|---|
| 相关性阈值 | `NTID_FPC_THRESHOLD`（默认 0.36） | 0.36 是本机实测可用值；偏低会误接受。可在 plist 加 `EnvironmentVariables` 覆盖 |
| 录入样本数 | `d->enrollSamples = 6` | 112×88 覆盖小，6 份够了；调大可提升容错 |
| 质量门 | `kMinQuality = 0.30` | 低于此判 `poorRidgeContrast`，UI 提示重按 |
| 判重 | `kDuplicateScore = 0.92` | 同一帧重复上报不会灌满模板 |
| 布防窗口 | `kArmWindowMs = 30000` | 每次布防最多守 30s，之后重新 ARM |

## 9. 已知限制 / 风险

- 没有 Secure Enclave：模板与 PSK 存在本机（root 0700/0600），安全性低于真 Mac；建议开 FileVault。
- `0.36` 阈值只做过单指录入，**没有跨指 impostor 分数表**（上游维护者明确要求的数据），误接受率未知。
- 判重与阈值都在 112×88 小图上调，湿手/干手/侧按的稳健性需要实机验证。
- 与 `macOS-FPC-Fingerprint` 的 `fpcd` 守护进程**不能同时运行**（同一个 USB 设备只能被一个进程打开）。

## 10. 回滚

```bash
osascript -e 'do shell script "/Users/ht/Doubao/chats/2027-01-01/new-chat-7/TouchID/install_stage/install_daemon.sh uninstall" with administrator privileges'
cd /Volumes/EFI/EFI/OC && /usr/libexec/PlistBuddy -c "Delete :Kernel:Add:1" config.plist
rm -rf /Volumes/EFI/EFI/OC/Kexts/NativeTouchID.kext
# 或直接还原备份 config.plist.bak-touchid-*
```

## 11. 第三轮：把“反应慢”按毫秒拆开优化

结论先说：**不是指纹本身的问题**。18 次录入采样质量 0.78–0.88 全部通过、9 次匹配全命中、0 次 `rejected`/`skipped`，图像质量没有任何问题；慢的是**链路时序**——旧版本每次按压要“重新布防 + 250ms 轮询 + 120ms 稳定延时 + 逐份模板扫描”。

### 11.1 实测基准（可复现）

| 项目 | 旧值 | 新值 | 测量方式 |
|---|---|---|---|
| 一次布防 `fpc1022_arm()` | 245.8 ms（80/80/80） | **146.0 ms**（45/45/45） | `fpc1022_selftest --arm-bench`，各 10 次 10/10 成功 |
| 布防可压缩下限 | — | 30/30/30 = 104.3 ms，仍 10/10 成功 | 同上（暂不默认启用，留作余量） |
| 按压检测轮询间隔 | 250 ms | **25 ms** | `kArmPollMs` / `kStandbyPollMs` |
| 每次按压是否重新布防 | 是（必付 245ms） | **否，空闲常驻布防（standby）** | 日志出现 `standby armed` / `press already queued from standby` |
| 模板匹配 | 每份 ~21–25 ms，8 份实测 **224 ms** | 分数 ≥ max(阈值+0.20, 0.62) 即停 + 上次命中 slot 提前 ≈ **25–50 ms** | `/tmp/bench.cpp` 的 `fpc_match_wide` 基准 |
| 抬手等待 | 1500 ms | 400 ms | `kFingerUpTimeoutMs` |
| 抓图超时 | 2500 ms | 1500 ms | `kImageTimeoutMs` |

### 11.2 改了哪些文件

| 文件 | 改动 |
|---|---|
| `daemon/sensors/fpc1022/fpc1022_core.c/.h` | 三段布防延时参数化 `fpc1022_set_arm_profile(stop,abort,off,retry)`（默认仍 80/80/80，可回退）、抓图前 settle 参数化 `fpc1022_set_settle_ms`（默认 120ms） |
| `daemon/sensors/fpc1022/ntid_sensor_fpc1022.cpp` | 工作线程重写为**常驻布防**：无操作时保持武装并记住 `pendingDown_`，操作建立后 900ms 内复用该次按下；轮询 25ms；`timing:` 日志（press→image / image→result / total）；`lastMatchSlot_` 把上次命中 slot 提到首位；worker 默认 arm profile 45/45/45（`fpc-arm-profile` 可覆盖） |
| `daemon/matcher/fpc/ntid_fpc_matcher.cpp/.hpp` | 新增“明确命中提前退出”（`score ≥ max(threshold+0.20, 0.62)`，日志打 `match: early exit at slot i/n`） |
| `Tools/fpc1022_selftest.cpp` | 新增 `--arm-bench`（布防档位压测）、`--press-bench`（真机按下→出图时延） |

### 11.3 当前安装状态（重要）

- `xcodebuild -target ntidd` → **BUILD SUCCEEDED**；二进制已替换 `/usr/local/libexec/ntidd`（md5 `06dde559ec53aab46f278cddb8126040`）、`/usr/local/bin/ntidctl`。
- **守护进程当前处于“已卸载”状态**：修复过程中执行了 `launchctl bootout`，重新 `bootstrap` 需要管理员密码，而操作时屏幕已锁，弹窗被系统判为密码错误。
- 恢复方式二选一：
  1. 双击 `TouchID/重载指纹守护进程.command`，输入一次管理员密码；
  2. 直接重启（`/Library/LaunchDaemons/com.lzhoang2801.ntidd.plist` 里 `RunAtLoad=1` 且未被持久禁用，开机自动加载新二进制）。

### 11.4 如何验证“真的变快了”

```bash
# 每次按压都会打一行 timing，直接看数字
tail -f /var/log/ntidd.log | grep -E "standby armed|press already queued|timing:"
```

按一下指纹应看到类似 `timing: press->image 128 ms, image->result 34 ms, total 162 ms`，对比优化前约 700ms 级别的整链路。

### 11.5 参数回退（若 45/45/45 在本机不稳）

```xml
<!-- /Library/LaunchDaemons/com.lzhoang2801.ntidd.plist 的 ProgramArguments 追加 -->
<string>--driver-option</string><string>fpc-arm-profile=80/80/80</string>
<string>--driver-option</string><string>fpc-settle-ms=120</string>
```

`--arm-bench` 已证明 45/45/45 与 30/30/30 在本机各 10/10 成功，正常不需要回退。

---

## 12. 第 4 轮：对齐 Windows 驱动 FPC 算法判据（2027-01-02）

代码改动与逆向依据见独立文档 `FPC1022-Windows驱动逆向与优化.md`，这里只记部署事实。

| 项 | 值 |
| --- | --- |
| 新二进制 md5 | `d26adf2ea043969d52d9f6dcc7d28b8c`（`/usr/local/libexec/ntidd` 已替换） |
| 上一版备份 | `install_stage/ntidd.prev-zone-20270102`（md5 `385a1e1e...`） |
| 生效方式 | 双击 `重载指纹守护进程.command`（终端输入密码） |
| 模板格式 | 未变（`NFP1`），已录入指纹继续有效；zone 位图在加载时现算 |

新增日志字段（都在 `/var/log/ntidd.log`）：

```
enroll: sample 3/6 quality=0.86 coverage=1.00 newZone=1
match: uid=501 score=0.723 slot=0 zones=0x1ff zfrac=1.00 zmean=0.68 orient=0.94
match: no match (best=0.281, gallery=8, poorQuality=0, orientReject=0, zfrac=0.44)
timing: press->image 168 ms, image->result 45 ms, total 224 ms
```

新增三个环境变量开关（写进 plist 的 `EnvironmentVariables`）：

- `FPC_LOCAL_NORM=0`：关分块对比度归一，回到旧预处理（怀疑新预处理影响分数时先试这个）。
- `NTID_FPC_ZONE_GATE=1`：打开"至少一半有效 zone 成立"的硬门限（默认关）。
- `NTID_FPC_ORIENT_GATE=1`：打开脊线方向场门限 `orient ≥ 0.55`（默认关）。
