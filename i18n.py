"""Bilingual message catalog for PostureGuard (zh / en)."""
from __future__ import annotations

MESSAGES: dict[str, dict[str, str]] = {
    "zh": {
        "calibrating": "校准中，请保持端正坐姿（约 {sec} 秒）",
        "calibrating_short": "校准中，请保持端正坐姿…",
        "calibrated": "校准完成，保持坐姿即可",
        "ok": "坐姿端正",
        "not_detected": "未检测到人，请坐到摄像头前",
        "searching": "正在寻找坐姿…",
        "monitoring": "坐姿监测中…",
        "paused": "已暂停监测（点菜单栏继续）",
        "torso_left": "身躯往左一点",
        "torso_right": "身躯往右一点",
        "torso_left_strong": "身躯往左偏明显，坐正一点",
        "torso_right_strong": "身躯往右偏明显，坐正一点",
        "head_left": "头部往左偏一点",
        "head_right": "头部往右偏一点",
        "head_left_strong": "头部往左偏明显，摆正一点",
        "head_right_strong": "头部往右偏明显，摆正一点",
        "drop_slight": "稍微抬头一点",
        "drop_strong": "抬头一点，别低头",
    },
    "en": {
        "calibrating": "Calibrating — sit upright ({sec}s left)",
        "calibrating_short": "Calibrating — please sit upright…",
        "calibrated": "Calibration done — keep this posture",
        "ok": "Good posture",
        "not_detected": "No person detected — sit in front of the camera",
        "searching": "Looking for posture…",
        "monitoring": "Monitoring posture…",
        "paused": "Paused (resume from menu bar)",
        "torso_left": "Shift torso left a bit",
        "torso_right": "Shift torso right a bit",
        "torso_left_strong": "Torso leaning left — sit up straight",
        "torso_right_strong": "Torso leaning right — sit up straight",
        "head_left": "Tilt head left a bit",
        "head_right": "Tilt head right a bit",
        "head_left_strong": "Head leaning left — straighten it",
        "head_right_strong": "Head leaning right — straighten it",
        "drop_slight": "Lift your head slightly",
        "drop_strong": "Lift your head — don't slouch",
    },
}


def t(key: str, language: str = "zh", **kwargs) -> str:
    table = MESSAGES.get(language, MESSAGES["zh"])
    text = table.get(key, MESSAGES["zh"].get(key, key))
    return text.format(**kwargs) if kwargs else text
