"""坐姿几何指标计算与纠偏判定（全部在本地完成，不上传任何图像）。

坐标约定：worker 输入为前置摄像头的镜像（自拍）画面，因此 x 越大 = 用户身体右侧。
"""
from __future__ import annotations

from dataclasses import dataclass
import math
import statistics
import time

from i18n import t

# MediaPipe Pose 关键点索引
NOSE = 0
LEFT_EAR = 7
RIGHT_EAR = 8
LEFT_SHOULDER = 11
RIGHT_SHOULDER = 12
LEFT_HIP = 23
RIGHT_HIP = 24

MIN_VISIBILITY = 0.35


@dataclass
class Metrics:
    torso_shift: float = 0.0      # 肩中心横坐标 / 肩宽（相对画面左缘，距离无关），正=向右移动
    torso_tilt: float = 0.0       # 肩线倾斜角（度），正=右肩更低/向右倾
    lean_shift: float = 0.0       # 肩中心相对髋中心的横向差 / 肩宽，正=上身向右倾
    head_shift: float = 0.0       # 头部中心相对肩中心 / 肩宽，正=头向右偏
    head_roll: float = 0.0        # 头歪斜角（度），正=向右歪
    head_drop: float = 0.0        # 头相对肩中心纵向距离 / 肩宽，正=偏低/低头
    shoulder_width: float = 0.0   # 像素


def _pt(landmarks, idx: int, w: int, h: int):
    if idx >= len(landmarks):
        return None
    lm = landmarks[idx]
    vis = getattr(lm, "visibility", None)
    if vis is not None and vis < MIN_VISIBILITY:
        return None
    return (lm.x * w, lm.y * h)


def compute_metrics(landmarks, w: int, h: int) -> Metrics | None:
    """输入为水平镜像的自拍画面关键点，x 越大 = 用户身体右侧。"""
    ls = _pt(landmarks, LEFT_SHOULDER, w, h)
    rs = _pt(landmarks, RIGHT_SHOULDER, w, h)
    if not ls or not rs:
        return None

    # 按画面 x 排序，彻底避免 landmark 左右顺序与画面镜像方向不一致导致的 180° 角度错误
    lpt, rpt = (ls, rs) if ls[0] <= rs[0] else (rs, ls)
    sw = rpt[0] - lpt[0]
    if sw < 25:
        return None
    sx, sy = (lpt[0] + rpt[0]) / 2, (lpt[1] + rpt[1]) / 2

    m = Metrics(shoulder_width=sw)
    m.torso_shift = sx / sw
    m.torso_tilt = math.degrees(math.atan2(rpt[1] - lpt[1], sw))

    lh = _pt(landmarks, LEFT_HIP, w, h)
    rh = _pt(landmarks, RIGHT_HIP, w, h)
    if lh and rh:
        hx, hy = (lh[0] + rh[0]) / 2, (lh[1] + rh[1]) / 2
        if hy - sy > 40:
            m.lean_shift = (sx - hx) / sw
            m.torso_tilt = math.degrees(math.atan2(sx - hx, hy - sy))

    le = _pt(landmarks, LEFT_EAR, w, h)
    re = _pt(landmarks, RIGHT_EAR, w, h)
    nose = _pt(landmarks, NOSE, w, h)
    if le and re:
        lef, rif = (le, re) if le[0] <= re[0] else (re, le)
        hdx, hdy = (lef[0] + rif[0]) / 2, (lef[1] + rif[1]) / 2
        m.head_shift = (hdx - sx) / sw
        if rif[0] - lef[0] > 8:
            m.head_roll = math.degrees(math.atan2(rif[1] - lef[1], rif[0] - lef[0]))
        m.head_drop = (hdy - sy) / sw
    elif nose:
        m.head_shift = (nose[0] - sx) / sw
        m.head_drop = (nose[1] - sy) / sw

    return m


def _median(values: list[float]) -> float:
    return statistics.median(values) if values else 0.0


class PostureAnalyzer:
    """带自动校准、中值+EMA 平滑、迟滞与方向锁的坐姿判定器。"""

    def __init__(
        self,
        calibration_frames: int = 35,
        lateral_threshold: float = 0.10,    # 肩中心横向移动 / 肩宽
        tilt_threshold_deg: float = 4.0,    # 肩线倾斜变化（度）
        head_shift_threshold: float = 0.07, # 头部相对肩中心偏移 / 肩宽
        head_roll_threshold_deg: float = 3.5,
        head_drop_threshold: float = 0.16,
        confirm_sec: float = 0.45,
        release_sec: float = 0.9,
        switch_sec: float = 0.8,
        direction_sign: float = 1.0,
        ema_alpha: float = 0.28,
        median_window: int = 3,
        language: str = "zh",
    ):
        self.calibration_frames = calibration_frames
        self.lateral_threshold = lateral_threshold
        self.tilt_threshold_deg = tilt_threshold_deg
        self.head_shift_threshold = head_shift_threshold
        self.head_roll_threshold_deg = head_roll_threshold_deg
        self.head_drop_threshold = head_drop_threshold
        self.confirm_sec = confirm_sec
        self.release_sec = release_sec
        self.switch_sec = switch_sec
        self.direction_sign = direction_sign
        self.ema_alpha = ema_alpha
        self.median_window = max(1, median_window)
        self.language = language

        self.samples: list[Metrics] = []
        self.window: list[Metrics] = []
        self.baseline: Metrics | None = None
        self.ema: Metrics | None = None
        self.active: dict[str, bool] = {"torso": False, "head": False, "drop": False}
        self.sign: dict[str, int] = {"torso": 0, "head": 0, "drop": 0}
        self.since: dict[str, float] = {"torso": 0.0, "head": 0.0, "drop": 0.0}
        self.last_person_ts = time.monotonic()

    def reset_calibration(self) -> None:
        self.samples = []
        self.window = []
        self.baseline = None
        self.ema = None
        self.active = {"torso": False, "head": False, "drop": False}
        self.sign = {"torso": 0, "head": 0, "drop": 0}
        self.since = {"torso": 0.0, "head": 0.0, "drop": 0.0}

    def _smooth(self, m: Metrics) -> Metrics:
        self.window.append(m)
        if len(self.window) > self.median_window:
            self.window.pop(0)
        # 5 帧中值先剔除关键点抖动/离群值
        med = Metrics(
            torso_shift=_median([s.torso_shift for s in self.window]),
            torso_tilt=_median([s.torso_tilt for s in self.window]),
            lean_shift=_median([s.lean_shift for s in self.window]),
            head_shift=_median([s.head_shift for s in self.window]),
            head_roll=_median([s.head_roll for s in self.window]),
            head_drop=_median([s.head_drop for s in self.window]),
            shoulder_width=_median([s.shoulder_width for s in self.window]),
        )
        if self.ema is None:
            self.ema = med
            return med
        alpha = self.ema_alpha
        e = self.ema
        out = Metrics(
            torso_shift=e.torso_shift + alpha * (med.torso_shift - e.torso_shift),
            torso_tilt=e.torso_tilt + alpha * (med.torso_tilt - e.torso_tilt),
            lean_shift=e.lean_shift + alpha * (med.lean_shift - e.lean_shift),
            head_shift=e.head_shift + alpha * (med.head_shift - e.head_shift),
            head_roll=e.head_roll + alpha * (med.head_roll - e.head_roll),
            head_drop=e.head_drop + alpha * (med.head_drop - e.head_drop),
            shoulder_width=e.shoulder_width + alpha * (med.shoulder_width - e.shoulder_width),
        )
        self.ema = out
        return out

    def _update_state(self, key: str, deviation: float, now: float, allow_negative: bool = False) -> bool:
        """deviation 为归一化偏离度，1.0 表示触发纠正阈值；带方向锁防左右横跳。"""
        s = 1 if deviation >= 0 else -1
        mag = abs(deviation)
        if not allow_negative and s < 0:
            mag = 0.0

        if not self.active[key]:
            if self.sign[key] != 0 and self.sign[key] != s:
                # 尚未激活时，方向反转也要先持续一小段时间
                if mag >= 1.15:
                    if self.since[key] == 0.0:
                        self.since[key] = now
                    elif now - self.since[key] >= self.switch_sec:
                        self.sign[key] = s
                        self.since[key] = 0.0
                else:
                    self.since[key] = 0.0
            if self.sign[key] == 0 and mag >= 1.0:
                if self.since[key] == 0.0:
                    self.since[key] = now
                elif now - self.since[key] >= self.confirm_sec:
                    self.active[key] = True
                    self.sign[key] = s
                    self.since[key] = 0.0
            elif self.sign[key] == s and mag < 0.6:
                self.since[key] = 0.0
            return self.active[key]

        # 已激活：保持当前方向直到明显反向或回正
        cur = self.sign[key]
        if s != cur and mag >= 1.3:
            if self.since[key] == 0.0:
                self.since[key] = now
            elif now - self.since[key] >= self.switch_sec:
                self.sign[key] = s
                self.since[key] = 0.0
            return True
        if s == cur and mag >= 0.55:
            self.since[key] = 0.0
            return True
        if self.since[key] == 0.0:
            self.since[key] = now
        elif now - self.since[key] >= self.release_sec:
            self.active[key] = False
            self.sign[key] = 0
            self.since[key] = 0.0
            return False
        return True

    def update(self, metrics: Metrics | None, now: float | None = None) -> tuple[str, str, dict]:
        """返回 (提示文案, 状态, 调试数值)。"""
        now = now or time.monotonic()

        lang = self.language

        if metrics is None:
            if now - self.last_person_ts > 2.5:
                return t("not_detected", lang), "info", {}
            if self.baseline is None:
                return t("searching", lang), "info", {}
            return t("monitoring", lang), "info", {}

        self.last_person_ts = now
        e = self._smooth(metrics)

        if self.baseline is None:
            self.samples.append(metrics)
            remain = max(0, (self.calibration_frames - len(self.samples)) / 8.0)
            if len(self.samples) >= self.calibration_frames:
                self.baseline = Metrics(
                    torso_shift=_median([s.torso_shift for s in self.samples]),
                    torso_tilt=_median([s.torso_tilt for s in self.samples]),
                    lean_shift=_median([s.lean_shift for s in self.samples]),
                    head_shift=_median([s.head_shift for s in self.samples]),
                    head_roll=_median([s.head_roll for s in self.samples]),
                    head_drop=_median([s.head_drop for s in self.samples]),
                    shoulder_width=_median([s.shoulder_width for s in self.samples]),
                )
                return t("calibrated", lang), "ok", {}
            return t("calibrating", lang, sec=max(0, int(remain))), "info", {}

        b = self.baseline
        direction = self.direction_sign
        # 肩中心横向位移（直接响应身体左右移动）+ 髋肩横向倾斜 + 肩线倾斜
        d_lat = (e.torso_shift - b.torso_shift) / self.lateral_threshold
        d_lean = (e.lean_shift - b.lean_shift) / self.lateral_threshold
        d_tilt = (e.torso_tilt - b.torso_tilt) / self.tilt_threshold_deg
        lateral = d_lat + 0.8 * d_lean
        # 横向位移与肩线倾斜取主导项，避免二者抵消
        # direction_sign=-1 用于「摄像头与用户相对、画面未镜像」的情形：
        # 画面 x 越大实际是用户身体左侧，故纠偏方向整体取反
        d_torso = direction * (lateral if abs(lateral) >= abs(d_tilt) else d_tilt)
        d_head = direction * (0.65 * (e.head_shift - b.head_shift) / self.head_shift_threshold +
                              0.35 * (e.head_roll - b.head_roll) / self.head_roll_threshold_deg)
        d_drop = (e.head_drop - b.head_drop) / self.head_drop_threshold

        torso_on = self._update_state("torso", d_torso, now, allow_negative=True)
        head_on = self._update_state("head", d_head, now, allow_negative=True)
        drop_on = self._update_state("drop", d_drop, now, allow_negative=False)

        corrections: list[tuple[float, str]] = []
        if torso_on:
            s = self.sign["torso"]
            side = "left" if s > 0 else "right"
            mag = abs(d_torso)
            key = f"torso_{side}_strong" if mag >= 1.8 else f"torso_{side}"
            corrections.append((mag, t(key, lang)))
        if head_on:
            s = self.sign["head"]
            side = "left" if s > 0 else "right"
            mag = abs(d_head)
            key = f"head_{side}_strong" if mag >= 1.8 else f"head_{side}"
            corrections.append((mag, t(key, lang)))
        if drop_on:
            corrections.append((d_drop, t("drop_strong" if d_drop >= 1.8 else "drop_slight", lang)))

        debug = {
            "lat": round(d_lat, 2), "tilt": round(d_tilt, 2),
            "torso": round(d_torso, 2), "head": round(d_head, 2), "drop": round(d_drop, 2),
            "sign": dict(self.sign),
        }
        if corrections:
            corrections.sort(key=lambda x: x[0], reverse=True)
            return "  ·  ".join(text for _, text in corrections[:2]), "warn", debug
        return t("ok", lang), "ok", debug
