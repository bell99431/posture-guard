#!/bin/bash
# 启动坐姿守护（原生 macOS 常驻应用，屏幕底部紧凑提示胶囊）
# 通过 open 启动以获得正确的 App 身份与摄像头授权归属
DIR="$(cd "$(dirname "$0")" && pwd)"
if [ "$#" -eq 0 ]; then
  open "$DIR/PostureGuard.app"
else
  open "$DIR/PostureGuard.app" --args "$@"
fi
