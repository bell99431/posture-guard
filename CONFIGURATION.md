# Configuration reference

All parameters live in `config.json` next to `PostureGuard.app` and can be edited from the menu bar → **Settings…** window. Changes to display settings restyle the capsule immediately; detection/camera settings are forwarded to the running worker without restarting calibration.

## Top-level keys

| Key | Type | Default | Description |
| --- | --- | --- | --- |
| `language` | `"zh"` \| `"en"` | `"zh"` | Hint and menu language. |
| `position` | `"bottom"` \| `"top"` | `"bottom"` | Capsule placement on the built-in display. |
| `banner_height` | int (22–60) | `30` | Capsule height in points. |
| `bottom_offset` | int (0–80) | `8` | Distance from the bottom edge in points. |
| `top_offset` | int (0–120) | `46` | Distance from the top edge in points (clears the notch / menu bar). |
| `font_size` | int (10–24) | `14` | Hint font size in points. |
| `hide_when_ok` | bool | `true` | Hide the capsule completely while posture is good. |
| `text_color` | `"black"` \| `"white"` | `"black"` | Hint text color. |
| `capsule_style` | `"light"` \| `"dark"` | `"light"` | Frosted capsule appearance; pick a contrasting `text_color`. |
| `invert_direction` | bool | `true` | Flip left/right correction wording. Mac front-camera raw frames are **not** mirrored, so `true` is correct for the built-in camera. |
| `fps` | int (3–30) | `10` | Frame sampling rate sent to the pose worker. |
| `gamma_power` | float (0.2–1.5) | `0.55` | Core Image gamma power applied before detection; lower values brighten dark rooms. |
| `target_width` | int (320–1280) | `640` | Width in pixels to which frames are resized before JPEG encoding. |

## `posture` section

| Key | Type | Default | Description |
| --- | --- | --- | --- |
| `lateral_threshold` | float | `0.10` | Shoulder-center sideways displacement (in shoulder widths) that triggers a torso hint. `0.10` ≈ 3–4 cm for an adult. |
| `tilt_threshold_deg` | float | `4.0` | Shoulder-line / torso tilt change in degrees that triggers a torso hint. |
| `head_shift_threshold` | float | `0.06` | Head horizontal offset relative to shoulders, in shoulder widths. |
| `head_roll_threshold_deg` | float | `3.0` | Head tilt in degrees. |
| `head_drop_threshold` | float | `0.16` | Head vertical drop relative to shoulder center, in shoulder widths. |
| `confirm_sec` | float | `0.45` | Seconds a deviation must persist before showing a hint. |
| `release_sec` | float | `0.9` | Seconds back near baseline before clearing a hint. |
| `switch_sec` | float | `0.8` | Seconds of strong opposite deviation required to flip direction. |
| `ema_alpha` | float | `0.28` | EMA weight for new frames: higher = faster response, lower = steadier. |
| `median_window` | int (1–9) | `3` | Number of recent frames used for outlier-rejecting median filtering. |

## Tuning guide

- **Too sensitive / too many hints:** raise `lateral_threshold` to `0.13`, `head_shift_threshold` to `0.08`, `tilt_threshold_deg` to `5.0`.
- **Too lax / hints arrive late:** lower thresholds by 20–30%, raise `ema_alpha` to `0.35`, lower `confirm_sec` to `0.3`.
- **Hints flicker left/right:** increase `switch_sec` to `1.2`, increase `median_window` to `5`, lower `ema_alpha` to `0.2`.
- **Dark room, person not detected:** lower `gamma_power` to `0.45`, move slightly farther from the camera so both shoulders fill roughly 1/3 of the frame width.
- **Wording points the wrong way:** toggle `invert_direction`.
- **External monitor is the main display:** the capsule targets the built-in display by default (`builtinScreen` in `PostureGuard.swift`).
