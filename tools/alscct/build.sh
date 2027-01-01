#!/bin/bash
# 构建 alscct（CCT 色温通道原型）。无第三方依赖，只需要 Xcode 命令行工具。
set -e
cd "$(dirname "$0")"
clang -O2 -fobjc-arc -o alscct alscct.m \
  -framework Foundation -framework AVFoundation -framework CoreMedia \
  -framework CoreVideo -framework CoreGraphics -framework IOKit
echo "built: $(pwd)/alscct"
