#!/bin/bash
# 从 OpenCore 撤掉 AMDHIDSensors.kext（HID 传感器服务与背光标定）
set -u
cd "$(dirname "$0")"
NAME="AMDHIDSensors.kext"

[ -d /Volumes/EFI/EFI/OC ] || sudo diskutil mount /dev/disk0s1

sudo cp /Volumes/EFI/EFI/OC/config.plist "/Volumes/EFI/EFI/OC/config.plist.bak-alshid-rm-$(date +%H%M%S)"
sudo mkdir -p /tmp/alshid && sudo cp /Volumes/EFI/EFI/OC/config.plist /tmp/alshid/config.plist && sudo chown "$(id -u):$(id -g)" /tmp/alshid/config.plist
python3 - <<'PY'
import plistlib
p='/tmp/alshid/config.plist'
d=plistlib.load(open(p,'rb'))
before=len(d['Kernel']['Add'])
d['Kernel']['Add']=[e for e in d['Kernel']['Add'] if e.get('BundlePath')!='AMDHIDSensors.kext']
plistlib.dump(d, open(p,'wb'))
print("Kernel→Add: %d → %d 项" % (before, len(d['Kernel']['Add'])))
PY
sudo cp /tmp/alshid/config.plist /Volumes/EFI/EFI/OC/config.plist
sudo rm -rf "/Volumes/EFI/EFI/OC/Kexts/$NAME"
sudo rm -rf /Library/Extensions/$NAME
plutil -lint /Volumes/EFI/EFI/OC/config.plist
sync
echo "已撤除。重启后 macOS 里不再有 AMDHIDSensors。"
read -r -p "回车关闭"
