#!/bin/bash
# 把 AMDHIDSensors.kext 注入 OpenCore（与本机其它 kext 完全相同的方式），重启后生效。
#
# 为什么不用 /Library/Extensions + kmutil load：
#   macOS 15 对第三方 kext 要求「系统设置 → 隐私与安全性 → 允许」并重启，
#   `kmutil load` 会报 Code=27 "not approved to load"；OC 注入不走这条审批。
set -u
cd "$(dirname "$0")"
KEXT="build/AMDHIDSensors.kext"
NAME="AMDHIDSensors.kext"

[ -d "$KEXT" ] || { echo "还没有构建产物，先跑 ./build.sh"; read -r -p "回车退出"; exit 1; }

if [ ! -d /Volumes/EFI/EFI/OC ]; then
  echo "== 挂载 EFI =="
  sudo diskutil mount /dev/disk0s1 || { echo "挂载失败，请确认 ESP 是 disk0s1"; read -r -p "回车退出"; exit 1; }
fi

echo "== 注入 kext =="
sudo rm -rf "/Volumes/EFI/EFI/OC/Kexts/$NAME"
sudo cp -R "$KEXT" /Volumes/EFI/EFI/OC/Kexts/
sudo chown -R 0:0 "/Volumes/EFI/EFI/OC/Kexts/$NAME"

echo "== 改 config.plist（Kernel → Add）=="
sudo cp /Volumes/EFI/EFI/OC/config.plist "/Volumes/EFI/EFI/OC/config.plist.bak-alshid-$(date +%H%M%S)"
sudo mkdir -p /tmp/alshid && sudo cp /Volumes/EFI/EFI/OC/config.plist /tmp/alshid/config.plist && sudo chown "$(id -u):$(id -g)" /tmp/alshid/config.plist
python3 - <<'PY'
import plistlib
p='/tmp/alshid/config.plist'
d=plistlib.load(open(p,'rb'))
add=d['Kernel']['Add']
if not any(e.get('BundlePath')=='AMDHIDSensors.kext' for e in add):
    entry={'Arch':'x86_64','BundlePath':'AMDHIDSensors.kext',
           'Comment':'原生原彩 ALS 事件服务（SFH lux + alscct CCT）',
           'Enabled':True,'ExecutablePath':'Contents/MacOS/AMDHIDSensors',
           'MaxKernel':'','MinKernel':'','PlistPath':'Contents/Info.plist'}
    idx=[i for i,e in enumerate(add) if e.get('BundlePath')=='AMDSFHALSPlugin.kext']
    add.insert(idx[0]+1 if idx else len(add), entry)
    plistlib.dump(d, open(p,'wb'))
    print("已插入 AMDHIDSensors.kext")
else:
    print("config 里已有该项，跳过")
PY
sudo cp /tmp/alshid/config.plist /Volumes/EFI/EFI/OC/config.plist
plutil -lint /Volumes/EFI/EFI/OC/config.plist
sudo rm -rf /Library/Extensions/AMDHIDSensors.kext   # 避免 macOS 弹「被阻止加载」提示
sync

echo
echo "完成。重启后自动生效。验证命令："
echo "  ioreg -rc AMDHIDSensors | grep -E 'CPUTemp|BatteryVoltage|BatteryCurrent'"
echo "  ioreg -rc IOHIDEventService | grep -E 'CPU Temperature|Battery'"
read -r -p "回车关闭"
