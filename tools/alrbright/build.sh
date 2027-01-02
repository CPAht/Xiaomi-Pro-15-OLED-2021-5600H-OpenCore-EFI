#!/bin/bash
# 构建 alrset（亮度读写小工具）
set -e
cd "$(dirname "$0")"
SDK=$(xcrun --show-sdk-path 2>/dev/null || echo /Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk)
clang -O2 -isysroot "$SDK" -o alrset    alrset.c    -framework ApplicationServices
clang -O2 -isysroot "$SDK" -o alrset_io alrset_io.c -framework IOKit -framework CoreFoundation
echo "构建完成: $PWD/alrset（DisplayServices 对照）+ $PWD/alrset_io（IOKit 主用）"
