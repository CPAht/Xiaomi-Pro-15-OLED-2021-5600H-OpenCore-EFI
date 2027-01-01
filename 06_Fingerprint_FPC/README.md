# 触控 ID（NativeTouchID + FPC 1022 传感器后端）

> 目录名 `06_Fingerprint_FPC` 是历史遗留（早期是纯用户态 PAM 方案）。**现行方案已经是原生 Touch ID**：
> macOS 系统设置 →「触控 ID 与密码」→ 添加指纹，走 Apple 私有 BiometricKit 协议，
> 由 `NativeTouchID.kext` + 用户态守护进程 `ntidd` + 本机自建的 `fpc1022` 传感器后端实现。

## 1. 硬件与约束

| 项目 | 值 |
|---|---|
| 传感器 | Fingerprint Cards **FPC 1022**，USB `10a5:9200`，「FPC Sensor Controller」 |
| 固件 | `L:0003 FW:011.26.1.40`（与 Windows 驱动包 `OFilm_FP_FWDriver_11.26.1.40` 同版本） |
| 分辨率 | 112×88 @508 dpi（5.6×4.4 mm），按压面积小，纹理细节少 |
| 通信 | USB full-speed + **TLS 1.2-PSK**，主机侧充当 TLS 服务端（传感器是客户端） |
| 命令面 | 我们只用到 8 条命令（`CMD_INDICATE_S_STATE` / `CMD_ARM` / `CMD_GET_IMG` / 事件 `EVT_FINGER_DWN/UP` 等），Windows 驱动里共有 24 条命令 + 11 个事件，见 `docs/FPC1022-Windows驱动逆向与优化.md` |

本机**没有 Secure Enclave**，所以只能由软件实现匹配；好处是模板、算法、阈值全在我们手里，坏处是必须自己保证布防/录入协议完全符合 kext 的契约。

## 2. 组件与安装位置

| 组件 | 路径 | 说明 |
|---|---|---|
| kext | `EFI/OC/Kexts/NativeTouchID.kext`（`com.lzhoang2801.NativeTouchID` 1.0.1） | 已在 `Kernel → Add` 第 2 项，Comment `V1.0.1-FPC1022` |
| 守护进程 | `/usr/local/libexec/ntidd` | `--sensor auto --verbose`，日志 `/var/log/ntidd.log` |
| 控制工具 | `/usr/local/bin/ntidctl` | socket `/var/run/ntid.sock`（需 sudo） |
| launchd | `/Library/LaunchDaemons/com.lzhoang2801.ntidd.plist` | `RunAtLoad=1`，`KeepAlive.SuccessfulExit=false`，`ThrottleInterval=5` |
| 模板库 | `/var/db/NativeTouchID/` | root 0700，格式 `NFP1`，含多份模板 + zone 位图 |

源码工程：`NativeTouchID.xcodeproj`（target `ntidd`，也产出 `ntidctl` 与 `NativeTouchID.kext`）。

## 3. 构建与部署

```bash
# 1) kext（改了 kext 才需要）
xcodebuild -project NativeTouchID.xcodeproj -target NativeTouchID -configuration Release build
# 拷到 EFI/OC/Kexts/NativeTouchID.kext 后重启生效

# 2) 用户态（改 daemon 后）
xcodebuild -project NativeTouchID.xcodeproj -target ntidd -configuration Release build
sudo cp build/Release/ntidd   /usr/local/libexec/ntidd
sudo cp build/Release/ntidctl /usr/local/bin/ntidctl
sudo codesign -f -s - /usr/local/libexec/ntidd   # adhoc 签名，确保 launchd 能起

# 3) 重载守护进程
sudo launchctl bootout   system/com.lzhoang2801.ntidd 2>/dev/null
sudo launchctl bootstrap system /Library/LaunchDaemons/com.lzhoang2801.ntidd.plist
sudo ntidctl status
```

> ⚠️ `launchctl bootout` 之后**必须** `bootstrap`，否则锁屏/唤醒解锁会失效（历史事故：只 bootout 没 bootstrap，表现为「指纹没反应」，`/var/log/ntidd.log` 时间戳停住）。

## 4. 本机改动（相对上游 NativeTouchID）

全部在用户态，kext 一行未改：

1. `daemon/sensors/fpc1022/` — 新增 `INTIDSensorDriver` 实现：TLS1.2-PSK 握手、布防、取图、坏点图、`EVT_FINGER_DWN/UP` 事件循环。
2. `daemon/matcher/fpc/` — 自带匹配器（本机没有 Secure Enclave，不用上游的 SEP 路径）：
   - `fpcimg.c`：`fpc_suppress_defects()` 坏点清洗、`fpc_subtract_reference()` 参考帧扣除、`local_normalize()` 16×16 分块局部归一化（增益夹 0.5–2.2）、`fpc_coverage_mask()`、`fpc_match_zones()`、`fpc_orientation_score()`。
   - `ntid_fpc_matcher.cpp`：录入先压坏点再评估质量/覆盖；匹配用 zone 相关 + 早退出（`earlyExitScore = max(threshold+0.20, 0.62)`），满模板时替换最冗余样本并回传合并后的 `updatedBlob`。
3. `ntid_sensor_registry.cpp::registerBuiltInDrivers()` — 注册 `fpc1022`。

### 两个已修的契约性 bug（很关键）

| 现象 | 根因 | 修法 |
|---|---|---|
| 录入卡在「继续调整，获取指纹边缘」，图形中心 1/3 变红不动 | 匹配成功后驱动**自行 `disarm()`**，违反「布防由上层管理」的契约 | 匹配后保持布防；改由 `kFingerUpTimeoutMs` 收尾 |
| 录入到 4/6 就停 | `extend-enroll` 没有回传合并后的 `updatedBlob` | 返回合并模板（含新增样本与重算 zone） |

> 注意：`sudo ntidctl status` 显示 `mode=0 op=0` 但核心侧仍持 op，是「驱动误解除布防」的首选手法。

### 速度优化（用户反馈「反应慢」）

| 项 | 改前 | 改后 |
|---|---|---|
| 布防 | 每次匹配后重新 arm | **常驻布防 standby** |
| 轮询间隔 | 250 ms | **25 ms** |
| `kFingerUpTimeoutMs` | 1500 | **400** |
| arm profile | 默认 | **45/45/45**（`--arm-bench` 实测 45/45/45 与 30/30/30 各 10/10 成功） |
| 匹配 | 8 份模板全扫 | 早退出，命中即返回（时延热点由 ~224 ms 降到局部扫描） |
| 判定阈值 | 旧用户态方案 0.52 | `kDefaultThreshold = 0.36`（两者不可混用，`ntid_fpc_matcher.hpp:59`） |

实测：录入 18 次采样质量 0.78–0.88 全通过，9 次匹配全命中 —— 所以「慢」不是指纹质量差，是链路时序。

## 5. 验证

```bash
sudo ntidctl status                     # mode/op/arm 状态
sudo tail -f /var/log/ntidd.log         # 录入/匹配实时日志
kextstat | grep -i nativetouchid        # com.lzhoang2801.NativeTouchID (1.0.1)
```

典型日志：

```
enroll: sample 6/6 quality=0.86 coverage=1.00
match: uid=501 score=0.758 slot=0 zones=0x1ff zfrac=0.98 zmean=0.61 orient=2.1
no match (score=0.29 < 0.36 orientReject=0 zfrac=0.12)
fpc1022 reinitialized            # 睡眠唤醒后重新初始化
```

`biometrickitd` 侧：`log stream --predicate 'process == "biometrickitd"'` 可见 `TouchID state:3 - Active`。

## 6. 能力与限制

| 能力 | 状态 |
|---|---|
| 系统设置原生录入（触控 ID 与密码） | ✅ |
| 锁屏解锁（`match score=0.758`） | ✅ |
| 睡眠唤醒后解锁（`match score=0.710`） | ✅ |
| `sudo` 认证走 Touch ID（系统弹窗） | ✅（由 biometrickitd 提供） |
| 开机 / 重启后首次登录取指纹 | ❌ macOS keybag/AKS 限制，已放弃 |
| GUI 管理员密码框（SecurityAgent 自绘输入框） | ❌ 密码在 PAM 之前收集 |
| 多用户 / 多指纹 | ✅（模板库按 uid 分目录，`slot` 区分不同手指） |

## 7. 与上游的互动

- 上游工程：[lzhoang2801/NativeTouchID](https://github.com/lzhoang2801/NativeTouchID)
- 讨论帖：[hackintosh-user/hack-touchid #31](https://github.com/hackintosh-user/hack-touchid/issues/31#issuecomment-8182990497)
- 我们已在上游反馈：FPC1022 后端已全链路跑通（录入/锁屏/唤醒）；维护者给的 `./prep_and_build.sh --sensor fpc` 可成功构建（产物为 `./hack-touchid`，仓库里并没有 `hack_touchid_client` 这个二进制）；`--session-fpc` 的 TLS 会话测试因本机已被自研后端独占 USB 而未运行。

## 8. 历史方案（已废弃）

早期用 `fpccap / fpcd / pam_fpc.so / FpcUnlock.app` 的纯用户态方案（PAM + 辅助功能注入密码），
只能做到「sudo 免密 + 锁屏注入解锁」，**不是原生 Touch ID**，且锁屏依赖 AX 焦点判断。
代码在 [CPAht/macOS-FPC-Fingerprint](https://github.com/CPAht/macOS-FPC-Fingerprint)。
现行方案不需要 PAM、不需要辅助功能权限、不需要注入密码，模板与匹配也更强，故旧方案不再维护。

## 9. 免责声明

指纹模板存于本机 `/var/db/NativeTouchID/`，属于**本地生物特征数据**，不要随 EFI 或仓库分发。
本仓库只提供配置/算法说明，不包含任何模板文件。
