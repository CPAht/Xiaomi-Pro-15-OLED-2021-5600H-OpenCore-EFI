#!/bin/bash
# 构建 AMDHIDSensors.kext —— 不依赖 Xcode 工程，只用 clang + MacKernelSDK。
# 产出：build/AMDHIDSensors.kext（KEXTBUNDLE Mach-O，含手工 kmod_info，已 ad-hoc 签名）
set -euo pipefail
cd "$(dirname "$0")"

KSDK="${KSDK:-/Users/ht/MacKernelSDK}"
[ -d "$KSDK/Headers" ] || { echo "找不到 MacKernelSDK：$KSDK"; exit 1; }
SDK="$(xcrun --sdk macosx --show-sdk-path)"

CFLAGS=(-arch x86_64 -nostdinc -fno-builtin -I"$KSDK/Headers" -I"$SDK/usr/include"
        -D__KERNEL__ -DKERNEL -DKERNEL_PRIVATE)
CXXFLAGS=("${CFLAGS[@]}" -std=c++17 -fapple-kext -fno-rtti -fno-exceptions -fno-common -nostdinc++)

mkdir -p build
echo "[1/4] 编译 AMDHIDSensors.cpp"
clang++ "${CXXFLAGS[@]}" -c src/AMDHIDSensors.cpp -o build/AMDHIDSensors.o

echo "[2/4] 编译 kmod_info.c"
clang "${CFLAGS[@]}" -x c -std=gnu11 -c src/kmod_info.c -o build/kmod_info.o

echo "[3/4] 链接 KEXTBUNDLE"
clang++ -arch x86_64 -nostdlib -Wl,-kext -Wl,-undefined,dynamic_lookup -Wl,-no_pie \
    -o build/AMDHIDSensors \
    build/kmod_info.o build/AMDHIDSensors.o \
    -L"$KSDK/Library/x86_64" -lkmod \
    -L"$KSDK/Library/universal" -lkmodc++

echo "[4/4] 打包 .kext 并 ad-hoc 签名"
rm -rf build/AMDHIDSensors.kext
mkdir -p build/AMDHIDSensors.kext/Contents/MacOS
cp Info.plist build/AMDHIDSensors.kext/Contents/
cp build/AMDHIDSensors build/AMDHIDSensors.kext/Contents/MacOS/AMDHIDSensors
codesign -s - -f --deep build/AMDHIDSensors.kext

echo "完成：build/AMDHIDSensors.kext"
otool -hv build/AMDHIDSensors.kext/Contents/MacOS/AMDHIDSensors | tail -1
