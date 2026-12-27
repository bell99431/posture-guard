#!/usr/bin/env python3
"""Local pose worker for PostureGuard.

Reads length-prefixed JPEG frames from stdin (4-byte big-endian length + JPEG bytes)
and writes one JSON line per frame to stdout: {"text": ..., "state": ..., "debug": ...}.
Control commands arrive through control.txt: calibrate | pause | resume | config.
"""
from __future__ import annotations

import json
import os
import struct
import sys
import time

import cv2
import numpy as np
from mediapipe import Image, ImageFormat
from mediapipe.tasks import python as mp_python
from mediapipe.tasks.python import vision

from i18n import t
from posture import PostureAnalyzer, compute_metrics

BASE = os.path.dirname(os.path.abspath(__file__))
CONTROL_PATH = os.path.join(BASE, "control.txt")
CONFIG_PATH = os.path.join(BASE, "config.json")
MODEL_PATH = os.path.join(BASE, "models", "pose_landmarker_lite.task")
DEBUG_FLAG = os.path.join(BASE, "debug_metrics.txt")
METRICS_LOG = "/tmp/pg-metrics.log"

POSTURE_KEYS = {
    "lateral_threshold", "tilt_threshold_deg", "head_shift_threshold",
    "head_roll_threshold_deg", "head_drop_threshold", "confirm_sec",
    "release_sec", "switch_sec", "ema_alpha", "median_window",
}


def debug_line(obj: dict) -> None:
    """Optional diagnostics, enabled by creating debug_metrics.txt next to this file."""
    if os.path.exists(DEBUG_FLAG):
        with open(METRICS_LOG, "a", encoding="utf-8") as f:
            f.write(json.dumps(obj, ensure_ascii=False) + "\n")


def read_exact(n: int) -> bytes | None:
    buf = bytearray()
    while len(buf) < n:
        chunk = sys.stdin.buffer.read(n - len(buf))
        if not chunk:
            return None
        buf.extend(chunk)
    return bytes(buf)


def read_control() -> str | None:
    if not os.path.exists(CONTROL_PATH):
        return None
    try:
        with open(CONTROL_PATH, "r", encoding="utf-8") as f:
            cmd = f.read().strip()
        os.remove(CONTROL_PATH)
        return cmd or None
    except OSError:
        return None


def read_config() -> dict:
    try:
        with open(CONFIG_PATH, "r", encoding="utf-8") as f:
            cfg = json.load(f)
        return cfg if isinstance(cfg, dict) else {}
    except (OSError, ValueError):
        return {}


def apply_config(analyzer: PostureAnalyzer, cfg: dict) -> None:
    """Update thresholds in place without discarding the active calibration baseline."""
    analyzer.direction_sign = -1.0 if cfg.get("invert_direction", True) else 1.0
    analyzer.language = cfg.get("language", "zh")
    posture = cfg.get("posture", {})
    if not isinstance(posture, dict):
        return
    for key, raw in posture.items():
        if key not in POSTURE_KEYS:
            continue
        try:
            value = int(raw) if key == "median_window" else float(raw)
            setattr(analyzer, key, value)
        except (TypeError, ValueError):
            continue


def main() -> int:
    options = vision.PoseLandmarkerOptions(
        base_options=mp_python.BaseOptions(model_asset_path=MODEL_PATH),
        running_mode=vision.RunningMode.VIDEO,
        num_poses=1,
        min_pose_detection_confidence=0.2,
        min_pose_presence_confidence=0.2,
        min_tracking_confidence=0.35,
    )
    landmarker = vision.PoseLandmarker.create_from_options(options)
    cfg = read_config()
    analyzer = PostureAnalyzer(calibration_frames=35)
    apply_config(analyzer, cfg)
    t0 = time.monotonic()
    paused = False
    frame_no = 0

    try:
        while True:
            cmd = read_control()
            if cmd == "calibrate":
                analyzer.reset_calibration()
                paused = False
            elif cmd == "pause":
                paused = True
            elif cmd == "resume":
                paused = False
            elif cmd == "config":
                apply_config(analyzer, read_config())

            hdr = read_exact(4)
            if hdr is None:
                break
            size = struct.unpack(">I", hdr)[0]
            data = read_exact(size)
            if data is None:
                break

            arr = np.frombuffer(data, dtype=np.uint8)
            frame = cv2.imdecode(arr, cv2.IMREAD_COLOR)
            if frame is None:
                continue
            frame_no += 1
            if os.path.exists(DEBUG_FLAG) and frame_no % 20 == 1:
                cv2.imwrite("/tmp/pg-last.jpg", frame)
            if paused:
                sys.stdout.write(json.dumps(
                    {"text": t("paused", analyzer.language), "state": "info"},
                    ensure_ascii=False) + "\n")
                sys.stdout.flush()
                continue

            rgb = cv2.cvtColor(frame, cv2.COLOR_BGR2RGB)
            ts_ms = int((time.monotonic() - t0) * 1000)
            result = landmarker.detect_for_video(Image(image_format=ImageFormat.SRGB, data=rgb), ts_ms)
            landmarks = result.pose_landmarks[0] if result.pose_landmarks else None
            metrics = compute_metrics(landmarks, frame.shape[1], frame.shape[0]) if landmarks else None
            text, state, debug = analyzer.update(metrics)
            out = {"text": text, "state": state, "debug": debug}
            if metrics is not None:
                out["raw"] = {
                    "shift": round(metrics.torso_shift, 3),
                    "tilt": round(metrics.torso_tilt, 2),
                    "lean": round(metrics.lean_shift, 3),
                    "hshift": round(metrics.head_shift, 3),
                    "hroll": round(metrics.head_roll, 2),
                    "drop": round(metrics.head_drop, 3),
                    "sw": round(metrics.shoulder_width, 1),
                }
            debug_line(out)
            sys.stdout.write(json.dumps(out, ensure_ascii=False) + "\n")
            sys.stdout.flush()
    finally:
        landmarker.close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
