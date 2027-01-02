#!/bin/bash
# 卸载 AMDSFHALSHID.kext，恢复到「系统不认识任何 ALS」的原状
set -u
cd "$(dirname "$0")"
NAME="AMDSFHALSHID.kext"

sudo kmutil unload -p "/Library/Extensions/$NAME" 2>&1 | tail -3
sudo rm -rf "/Library/Extensions/$NAME"
sudo kmutil install --update-all 2>&1 | tail -3
sudo sysctl -w hw.alscct=0 2>/dev/null
echo "已卸载。重启后该系统完全回到未安装前的状态。"
read -r -p "回车关闭"
