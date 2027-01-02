#!/bin/bash
# 安装并加载 AMDSFHALSHID.kext（原彩/自动亮度的原生 ALS 事件服务）
# 双击运行，按提示输入一次登录密码。可随时用「卸载原彩ALS服务.command」回滚。
set -u
cd "$(dirname "$0")"
KEXT="build/AMDSFHALSHID.kext"
NAME="AMDSFHALSHID.kext"

if [ ! -d "$KEXT" ]; then
  echo "还没有构建产物，先跑 ./build.sh"
  read -r -p "回车退出"; exit 1
fi

sudo cp -R "$KEXT" /Library/Extensions/
sudo chown -R root:wheel "/Library/Extensions/$NAME"
sudo chmod -R 755 "/Library/Extensions/$NAME"

echo "== 加载 =="
sudo kmutil load -p "/Library/Extensions/$NAME" 2>&1 | tail -5

echo "== 校验 =="
ioreg -rc AMDSFHALSHID -w0 | grep -E "AMDSFHALSHIDLux|AMDSFHALSHIDKelvin|crgb|PrimaryUsage" | head
echo
sysctl hw.alscct 2>&1
echo
echo "如出现 hw.alscct，说明 sysctl 通道已通。测试：sudo sysctl -w hw.alscct=4000"
echo "然后看 系统设置 → 显示器 是否出现「原彩显示」，以及屏幕是否随色温变化。"
read -r -p "回车关闭"
