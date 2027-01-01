#!/bin/bash
# 构建 VCN / VideoToolbox 编解码能力测试台
set -e
cd "$(dirname "$0")"
clang -O2 -fobjc-arc -o vcntest vcntest.m \
  -framework Foundation -framework VideoToolbox -framework CoreMedia \
  -framework CoreVideo -framework CoreGraphics -framework IOSurface
echo "built: $(pwd)/vcntest"
