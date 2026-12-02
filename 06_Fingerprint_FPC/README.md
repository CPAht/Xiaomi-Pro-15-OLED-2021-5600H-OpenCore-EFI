# 06 · 指纹（FPC 1022 `10a5:9200`）

这台机器唯一的"非标准硬件"里，指纹是最后一块拼图：它没有 Touch ID、没有 Secure
Enclave，传感器只有 **112×88 @508dpi（5.6×4.4 mm）**，市面上没有任何现成驱动。
本目录只是索引，完整代码、文档、问题清单都在独立仓库：

> **https://github.com/CPAht/macOS-FPC-Fingerprint**

---

## 能做什么

| 能力 | 状态 | 说明 |
|---|---|---|
| `sudo` 免密 | ✅ 实机 | PAM 模块 + `/etc/pam.d/sudo_local`，通过即放行，失败自动回落密码 |
| 终端提示不挡路 | ✅ 实机 | 打一行提示，**你一敲键盘立刻让位**给密码，不等超时 |
| 15 秒内按过就免提示 | ✅ 实机 | 先按手指再敲 `sudo`，连提示都不出现 |
| 锁屏指纹解锁 | ✅ 实机 | `⌃⌘Q` 锁屏 → 轻触 → 自动填密码并回车 |
| 系统认证框代填 | 🟡 | 系统设置上锁 / Finder / 安装器 / 磁盘工具 / 密码 App；白名单之外不动 |
| 加密模板库 | ✅ | AES-256 sparsebundle，模板与密码都在里面，关机/换系统读不到 |
| 一键安装 | ✅ | `sudo ./install.sh`：编译→部署→建卷→存密码→录入→代理 |

## 做不到什么（说清楚，别浪费时间）

| 项 | 原因 |
|---|---|
| 图形管理员授权框（带挂锁的弹窗） | SecurityAgent **先收密码再交给 PAM**（`use_first_pass`），指纹插不进去；能驱动生物识别的 `authorization_la` 栈要 Touch ID 硬件 |
| FileVault 预启动解锁 | 预启动阶段没有用户态、没有 PAM |
| 浏览器 / 网页密码框 | 安全边界：永不对白名单外的进程注入登录密码 |
| 自绘密码框 | 不是标准 `AXSecureTextField`，AX 拿不到焦点 |

## 安装

```bash
git clone https://github.com/CPAht/macOS-FPC-Fingerprint.git
cd macOS-FPC-Fingerprint
sudo ./install.sh
```

装完：

```bash
sudo -k; sudo -v      # 应提示按指纹
sudo fpctid status    # 全链路体检
```

## 为什么不用 kext

Touch ID 的比对在 Secure Enclave 里，Mac 上没有这个硬件；但 FPC 这类模组是
"图像回传型"器件——你 `ARM` 之后它回传一帧灰度图，走 TLS 1.2-PSK，密钥在
`GET_TLS_KEY` 里现场派生。于是整件事变成纯软件问题：**取图 → 比对 → 放行某个动作**。
取图用 IOKit（用户态），比对用归一化互相关，放行动作用 PAM 和 CGEvent。

好处很直接：系统升级不会因为 kext 签名/版本对不上而崩，也不需要关 SIP。

## 和 EFI 的关系

完全独立。不动 `config.plist`、不加 kext、不改 ACPI；卸载只要
`sudo ./uninstall.sh`，`sudo` 立刻回到系统默认。
