#!/bin/bash
# Build PostureGuard.app and its local Python pose worker on macOS 13+ (Apple Silicon).
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$DIR"

MODEL_URL="https://storage.googleapis.com/mediapipe-models/pose_landmarker/pose_landmarker_lite/float16/1/pose_landmarker_lite.task"
MODEL_PATH="models/pose_landmarker_lite.task"

echo "[1/4] Preparing Python environment..."
if [ ! -x ".venv/bin/python" ]; then
  python3 -m venv .venv
fi
.venv/bin/pip install --upgrade pip --quiet
.venv/bin/pip install -r requirements.txt --quiet

echo "[2/4] Preparing MediaPipe pose model..."
mkdir -p models
if [ ! -f "$MODEL_PATH" ] || [ ! -s "$MODEL_PATH" ]; then
  curl -fL --max-time 300 -o "$MODEL_PATH" "$MODEL_URL"
fi

echo "[3/4] Compiling native macOS app..."
mkdir -p PostureGuard.app/Contents/MacOS PostureGuard.app/Contents/Resources
cp Info.plist PostureGuard.app/Contents/Info.plist
printf 'APPL????' > PostureGuard.app/Contents/PkgInfo
swiftc -O -target arm64-apple-macos13.0 PostureGuard.swift \
  -o PostureGuard.app/Contents/MacOS/PostureGuard
chmod +x PostureGuard.app/Contents/MacOS/PostureGuard
codesign --force --deep --sign - PostureGuard.app

echo "[4/4] Build complete."
echo "Run:  ./start.sh"
echo "Tests: .venv/bin/python -m unittest discover -s tests -v"
