"""Unit tests for posture geometry and decision logic."""
from __future__ import annotations

import math
import unittest

from i18n import t
from posture import (
    LEFT_EAR, LEFT_HIP, LEFT_SHOULDER, NOSE, RIGHT_EAR, RIGHT_HIP, RIGHT_SHOULDER,
    PostureAnalyzer, Metrics, compute_metrics,
)


class Point:
    def __init__(self, x: float, y: float, visibility: float = 1.0):
        self.x = x
        self.y = y
        self.visibility = visibility


def make_landmarks(
    shoulder_cx: float = 0.5,
    shoulder_dy: float = 0.0,
    head_dx: float = 0.0,
    shoulder_w: float = 0.35,
    with_hips: bool = False,
    hip_cx: float = 0.5,
):
    """Synthetic landmarks in normalized [0,1] coordinates (raw camera view)."""
    pts = [Point(0.5, 0.5, 0.0) for _ in range(34)]
    lx = shoulder_cx - shoulder_w / 2
    rx = shoulder_cx + shoulder_w / 2
    sy = 0.55
    pts[LEFT_SHOULDER] = Point(lx, sy - shoulder_dy / 2)
    pts[RIGHT_SHOULDER] = Point(rx, sy + shoulder_dy / 2)
    pts[NOSE] = Point(shoulder_cx + head_dx, sy - 0.18)
    pts[LEFT_EAR] = Point(shoulder_cx + head_dx - 0.06, sy - 0.20)
    pts[RIGHT_EAR] = Point(shoulder_cx + head_dx + 0.06, sy - 0.20)
    if with_hips:
        pts[LEFT_HIP] = Point(hip_cx - 0.15, 0.90)
        pts[RIGHT_HIP] = Point(hip_cx + 0.15, 0.90)
    return pts


class ComputeMetricsTests(unittest.TestCase):
    def test_level_shoulders_give_zero_tilt(self):
        m = compute_metrics(make_landmarks(), 640, 360)
        self.assertIsNotNone(m)
        self.assertAlmostEqual(m.torso_tilt, 0.0, places=3)
        self.assertGreater(m.shoulder_width, 200)

    def test_shoulder_slope_sign(self):
        m = compute_metrics(make_landmarks(shoulder_dy=0.07), 640, 360)
        self.assertGreater(m.torso_tilt, 5.0)
        m2 = compute_metrics(make_landmarks(shoulder_dy=-0.07), 640, 360)
        self.assertLess(m2.torso_tilt, -5.0)

    def test_low_visibility_rejected(self):
        pts = make_landmarks()
        pts[LEFT_SHOULDER] = Point(0.3, 0.55, 0.1)
        self.assertIsNone(compute_metrics(pts, 640, 360))

    def test_hips_enable_lean_metric(self):
        pts = make_landmarks(shoulder_cx=0.60, with_hips=True)
        m = compute_metrics(pts, 640, 360)
        self.assertAlmostEqual(m.lean_shift, (0.60 - 0.50) / 0.35, places=3)


class AnalyzerTests(unittest.TestCase):
    @staticmethod
    def warmup(analyzer: PostureAnalyzer, metrics: Metrics, now: float) -> float:
        for _ in range(analyzer.calibration_frames):
            now += 0.1
            analyzer.update(metrics, now)
        return now

    def test_direction_inversion(self):
        base = compute_metrics(make_landmarks(), 640, 360)
        shifted = compute_metrics(make_landmarks(shoulder_cx=0.55), 640, 360)
        for sign, expected in [(1.0, "身躯往左一点"), (-1.0, "身躯往右一点")]:
            a = PostureAnalyzer(calibration_frames=3, direction_sign=sign)
            now = self.warmup(a, base, 0.0)
            for _ in range(15):
                now += 0.1
                text, state, _ = a.update(shifted, now)
            self.assertEqual(state, "warn")
            self.assertIn(expected, text)

    def test_recovery_and_no_flicker(self):
        base = compute_metrics(make_landmarks(), 640, 360)
        shifted = compute_metrics(make_landmarks(shoulder_cx=0.55), 640, 360)
        a = PostureAnalyzer(calibration_frames=3, direction_sign=-1.0)
        now = self.warmup(a, base, 0.0)
        for _ in range(15):
            now += 0.1
            text, state, _ = a.update(shifted, now)
        self.assertEqual(state, "warn")
        # Small opposing jitter must not flip direction
        jitter = compute_metrics(make_landmarks(shoulder_cx=0.57), 640, 360)
        for _ in range(3):
            now += 0.1
            text, state, _ = a.update(jitter, now)
        self.assertIn("往右", text)
        # Returning to baseline clears the warning
        for _ in range(15):
            now += 0.1
            text, state, _ = a.update(base, now)
        self.assertEqual(state, "ok")

    def test_english_messages(self):
        a = PostureAnalyzer(calibration_frames=3, direction_sign=-1.0, language="en")
        base = compute_metrics(make_landmarks(), 640, 360)
        shifted = compute_metrics(make_landmarks(shoulder_cx=0.55), 640, 360)
        now = self.warmup(a, base, 0.0)
        for _ in range(15):
            now += 0.1
            text, state, _ = a.update(shifted, now)
        self.assertEqual(state, "warn")
        self.assertIn("Shift torso", text)
        self.assertEqual(t("ok", "en"), "Good posture")


if __name__ == "__main__":
    unittest.main()
