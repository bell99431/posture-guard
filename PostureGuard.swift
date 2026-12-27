import AppKit
import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation
import ImageIO

// PostureGuard: local macOS posture monitor with a compact floating hint capsule.
// Camera authorization and the HUD are provided by this native App. Video frames are
// brightened, scaled and piped to a local Python/MediaPipe worker for pose landmarks.
// All image data stays in local memory — never saved, never uploaded.
// Parameters live in config.json and can be edited live from the Preferences window.

final class PostureGuardApp: NSObject, NSApplicationDelegate, AVCaptureVideoDataOutputSampleBufferDelegate {
    private var window: NSWindow!
    private var effect: NSVisualEffectView!
    private var label: NSTextField!
    private var dot: NSView!
    private var statusItem: NSStatusItem!
    private var pauseMenuItem: NSMenuItem!

    private var captureSession: AVCaptureSession?
    private var workerProcess: Process?
    private var workerInput: FileHandle?
    private var workerBuffer = ""
    private let frameQueue = DispatchQueue(label: "local.postureguard.frames", qos: .userInitiated)
    private let ciContext = CIContext(options: nil)

    // Defaults (overridden by config.json)
    private var position = "bottom"       // bottom | top
    private var bannerHeight: CGFloat = 30
    private var bottomOffset: CGFloat = 8
    private var topOffset: CGFloat = 46
    private var fontSize: CGFloat = 14
    private var hideWhenOk = true
    private var textColorName = "black"   // black | white
    private var capsuleStyle = "light"    // light | dark
    private var targetWidth: CGFloat = 640
    private var fps: Double = 10
    private var gammaPower: Double = 0.55
    private var displayPref = "builtin"
    private var language = "zh"           // zh | en

    private func tr(_ zh: String, _ en: String) -> String {
        language == "en" ? en : zh
    }

    private var logPath: String?
    private var lastFrameTs = 0.0
    private var lastText = ""
    private var lastState = ""
    private var currentText = ""
    private var currentState = "info"
    private var paused = false
    private var frameCount = 0

    // Preferences UI
    private var settingsWindow: NSWindow?
    private var settingsFields: [String: NSTextField] = [:]
    private var settingsToggles: [String: NSButton] = [:]
    private var settingsPopups: [String: NSPopUpButton] = [:]
    private var settingsStatus: NSTextField!

    private let defaultConfig: [String: Any] = [
        "position": "bottom",
        "banner_height": 30,
        "bottom_offset": 8,
        "top_offset": 46,
        "font_size": 14,
        "hide_when_ok": true,
        "text_color": "black",
        "capsule_style": "light",
        "invert_direction": true,
        "posture": [
            "lateral_threshold": 0.10,
            "tilt_threshold_deg": 4.0,
            "head_shift_threshold": 0.06,
            "head_roll_threshold_deg": 3.0,
            "head_drop_threshold": 0.16,
            "confirm_sec": 0.45,
            "release_sec": 0.9,
            "switch_sec": 0.8,
            "ema_alpha": 0.28,
            "median_window": 3,
        ],
        "target_width": 640,
        "fps": 10,
        "gamma_power": 0.55,
        "language": "zh",
    ]

    private var configURL: URL {
        URL(fileURLWithPath: appDir + "/config.json")
    }

    private var appDir: String {
        var dir = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
        for _ in 0..<6 {
            if FileManager.default.fileExists(atPath: dir.appendingPathComponent("worker.py").path) {
                return dir.path
            }
            dir = dir.deletingLastPathComponent()
        }
        return Bundle.main.bundleURL.deletingLastPathComponent().path
    }

    private func log(_ msg: String) {
        guard let path = logPath else { return }
        let line = "\(Date().description) \(msg)\n"
        if let handle = FileHandle(forWritingAtPath: path) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            handle.closeFile()
        } else {
            try? line.write(toFile: path, atomically: true, encoding: .utf8)
        }
    }

    private func readConfigDict() -> [String: Any] {
        var cfg = defaultConfig
        if let data = try? Data(contentsOf: configURL),
           let saved = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            for (k, v) in saved {
                if k == "posture", let p = v as? [String: Any], var base = cfg["posture"] as? [String: Any] {
                    for (pk, pv) in p { base[pk] = pv }
                    cfg["posture"] = base
                } else {
                    cfg[k] = v
                }
            }
        }
        return cfg
    }

    private func writeConfigDict(_ cfg: [String: Any]) {
        if let data = try? JSONSerialization.data(withJSONObject: cfg, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: configURL, options: .atomic)
        }
    }

    private func loadConfig() {
        let cfg = readConfigDict()
        if let s = cfg["position"] as? String, s == "bottom" || s == "top" { position = s }
        if let v = cfg["banner_height"] as? NSNumber { bannerHeight = CGFloat(v.doubleValue) }
        if let v = cfg["bottom_offset"] as? NSNumber { bottomOffset = CGFloat(v.doubleValue) }
        if let v = cfg["top_offset"] as? NSNumber { topOffset = CGFloat(v.doubleValue) }
        if let v = cfg["font_size"] as? NSNumber { fontSize = CGFloat(v.doubleValue) }
        if let v = cfg["hide_when_ok"] as? Bool { hideWhenOk = v }
        if let s = cfg["text_color"] as? String, s == "black" || s == "white" { textColorName = s }
        if let s = cfg["capsule_style"] as? String, s == "light" || s == "dark" { capsuleStyle = s }
        if let v = cfg["target_width"] as? NSNumber { targetWidth = CGFloat(v.doubleValue) }
        if let v = cfg["fps"] as? NSNumber { fps = max(1, v.doubleValue) }
        if let v = cfg["gamma_power"] as? NSNumber { gammaPower = v.doubleValue }
        if let s = cfg["language"] as? String, s == "zh" || s == "en" { language = s }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let args = CommandLine.arguments
        func arg(_ name: String, fallback: String) -> String {
            if let i = args.firstIndex(of: name), i + 1 < args.count { return args[i + 1] }
            return fallback
        }
        loadConfig()
        if let v = Double(arg("--top-offset", fallback: "")) { topOffset = CGFloat(v) }
        if let v = Double(arg("--height", fallback: "")) { bannerHeight = CGFloat(v) }
        displayPref = arg("--display", fallback: "builtin")
        logPath = args.contains("--log") ? arg("--log", fallback: "") : nil

        setupBanner(displayPref: displayPref)
        setupMenu()
        apply(tr("正在请求摄像头权限…", "Requesting camera access…"), "info")
        requestCamera()
        if args.contains("--settings") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.openSettings() }
        }
    }

    // MARK: - Hint capsule

    private func builtinScreen(pref: String) -> NSScreen? {
        if pref == "builtin" {
            return NSScreen.screens.first { s in
                guard let id = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return false }
                return CGDisplayIsBuiltin(CGDirectDisplayID(id.uint32Value)) != 0
            } ?? NSScreen.main
        }
        return NSScreen.main
    }

    private func setupBanner(displayPref: String) {
        guard let screen = builtinScreen(pref: displayPref) else { exit(1) }
        let frame = screen.frame
        let rect = NSRect(x: frame.origin.x, y: frame.origin.y, width: 200, height: bannerHeight)

        window = NSWindow(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.floatingWindow)) + 2)
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.titlebarAppearsTransparent = true

        effect = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: 200, height: bannerHeight))
        let isLight = capsuleStyle == "light"
        effect.appearance = NSAppearance(named: isLight ? .aqua : .darkAqua)
        effect.material = isLight ? .popover : .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = bannerHeight / 2
        effect.layer?.masksToBounds = true
        effect.layer?.borderWidth = 1
        effect.layer?.borderColor = isLight
            ? NSColor.black.withAlphaComponent(0.12).cgColor
            : NSColor.white.withAlphaComponent(0.16).cgColor
        if isLight {
            effect.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.72).cgColor
        }
        window.contentView = effect

        dot = NSView(frame: NSRect(x: 0, y: 0, width: 8, height: 8))
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 4
        dot.layer?.backgroundColor = NSColor.systemGray.cgColor
        effect.addSubview(dot)

        label = NSTextField(labelWithString: "")
        label.font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        label.textColor = textColorName == "black"
            ? NSColor.black.withAlphaComponent(0.9)
            : .white
        label.isBezeled = false
        label.drawsBackground = false
        label.lineBreakMode = .byTruncatingTail
        effect.addSubview(label)

        layoutContent(text: "")
        window.orderFrontRegardless()
    }

    private func anchorFrame(width: CGFloat) -> NSRect {
        guard let screen = builtinScreen(pref: displayPref) else { return window.frame }
        let frame = screen.frame
        let w = min(max(width, 110), frame.width - 40)
        let x = frame.origin.x + (frame.width - w) / 2
        let y = position == "bottom"
            ? frame.origin.y + bottomOffset
            : frame.origin.y + frame.height - topOffset - bannerHeight
        return NSRect(x: x, y: y, width: w, height: bannerHeight)
    }

    private func layoutContent(text: String) {
        let maxTextW: CGFloat = 460
        label.stringValue = text
        label.sizeToFit()
        let textW = min(label.frame.width, maxTextW)
        let w = textW + 8 + 10 + 22
        let newFrame = anchorFrame(width: w)
        window.setFrame(newFrame, display: true)
        effect.frame = NSRect(x: 0, y: 0, width: newFrame.width, height: bannerHeight)
        dot.frame = NSRect(x: 16, y: (bannerHeight - 8) / 2, width: 8, height: 8)
        label.frame = NSRect(x: 34, y: (bannerHeight - label.frame.height) / 2,
                             width: textW, height: label.frame.height)
    }

    private func apply(_ text: String, _ state: String) {
        guard text != lastText || state != lastState else { return }
        lastText = text
        lastState = state
        currentText = text
        currentState = state
        log("banner [\(state)] \(text)")
        DispatchQueue.main.async {
            let color: NSColor
            switch state {
            case "warn": color = .systemOrange
            case "ok": color = .systemGreen
            case "bad": color = .systemRed
            default: color = .systemTeal
            }
            self.dot.layer?.backgroundColor = color.cgColor
            if state == "ok" && self.hideWhenOk {
                self.window.orderOut(nil)
            } else {
                self.layoutContent(text: text)
                self.window.orderFrontRegardless()
            }
        }
    }

    // MARK: - Menu bar

    private func setupMenu() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.title = "坐姿守护"
        let menu = NSMenu()
        let settings = NSMenuItem(title: tr("参数设置…", "Settings…"), action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)
        let calibrate = NSMenuItem(title: tr("重新校准（保持端正坐姿）", "Recalibrate (sit upright)"),
                                   action: #selector(recalibrate), keyEquivalent: "c")
        calibrate.target = self
        menu.addItem(calibrate)
        pauseMenuItem = NSMenuItem(title: tr("暂停监测", "Pause Monitoring"),
                                   action: #selector(togglePause), keyEquivalent: "p")
        pauseMenuItem.target = self
        menu.addItem(pauseMenuItem)
        menu.addItem(NSMenuItem.separator())
        let quit = NSMenuItem(title: tr("退出监测", "Quit"), action: #selector(quitApp), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
        statusItem.menu = menu
    }

    private func writeControl(_ cmd: String) {
        try? cmd.write(toFile: appDir + "/control.txt", atomically: true, encoding: .utf8)
    }

    @objc private func recalibrate() {
        writeControl("calibrate")
        paused = false
        pauseMenuItem.title = tr("暂停监测", "Pause Monitoring")
        apply(tr("校准中，请保持端正坐姿…", "Calibrating — please sit upright…"), "info")
    }

    @objc private func togglePause() {
        paused.toggle()
        pauseMenuItem.title = paused
            ? tr("继续监测", "Resume Monitoring")
            : tr("暂停监测", "Pause Monitoring")
        writeControl(paused ? "pause" : "resume")
        apply(paused
              ? tr("已暂停监测（点菜单栏继续）", "Paused (resume from menu bar)")
              : tr("坐姿监测中…", "Monitoring posture…"), "info")
    }

    @objc private func quitApp() {
        captureSession?.stopRunning()
        workerProcess?.terminate()
        NSApp.terminate(nil)
    }

    // MARK: - Preferences window

    @objc private func openSettings() {
        if settingsWindow == nil {
            buildSettingsWindow()
        }
        populateSettings()
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    private func buildSettingsWindow() {
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 660),
                           styleMask: [.titled, .closable, .miniaturizable],
                           backing: .buffered, defer: false)
        win.title = "PostureGuard Settings"
        if let screen = builtinScreen(pref: "builtin") {
            let f = screen.frame
            win.setFrame(NSRect(x: f.origin.x + (f.width - 460) / 2,
                                y: f.origin.y + (f.height - 660) / 2,
                                width: 460, height: 660), display: true)
        } else {
            win.center()
        }
        win.isReleasedWhenClosed = false

        let content = NSView(frame: NSRect(x: 0, y: 0, width: 460, height: 660))
        win.contentView = content

        let scroll = NSScrollView(frame: NSRect(x: 0, y: 64, width: 460, height: 596))
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        let doc = NSView(frame: NSRect(x: 0, y: 0, width: 440, height: 1000))
        scroll.documentView = doc
        content.addSubview(scroll)

        var y: CGFloat = 970
        func section(_ title: String) {
            let h = NSTextField(labelWithString: title)
            h.font = NSFont.systemFont(ofSize: 13, weight: .bold)
            h.frame = NSRect(x: 22, y: y, width: 380, height: 22)
            doc.addSubview(h)
            y -= 30
        }
        func addRow(_ label: String, _ field: NSView) {
            let l = NSTextField(labelWithString: label)
            l.font = NSFont.systemFont(ofSize: 12)
            l.frame = NSRect(x: 22, y: y + 3, width: 250, height: 20)
            doc.addSubview(l)
            field.frame = NSRect(x: 286, y: y, width: 130, height: 24)
            doc.addSubview(field)
            y -= 32
        }
        func field(_ key: String) -> NSTextField {
            let f = NSTextField()
            f.alignment = .right
            f.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            f.bezelStyle = .roundedBezel
            settingsFields[key] = f
            return f
        }
        func toggle(_ key: String) -> NSButton {
            let b = NSButton(checkboxWithTitle: "", target: nil, action: nil)
            settingsToggles[key] = b
            return b
        }
        func popup(_ key: String, _ items: [String]) -> NSPopUpButton {
            let p = NSPopUpButton(frame: .zero, pullsDown: false)
            p.addItems(withTitles: items)
            settingsPopups[key] = p
            return p
        }

        section("Hint Capsule")
        addRow("Language (zh / en)", popup("language", ["zh", "en"]))
        addRow("Position (bottom / top)", popup("position", ["bottom", "top"]))
        addRow("Capsule height (pt)", field("banner_height"))
        addRow("Bottom offset (pt)", field("bottom_offset"))
        addRow("Top offset (pt)", field("top_offset"))
        addRow("Font size (pt)", field("font_size"))
        addRow("Hide when posture is OK", toggle("hide_when_ok"))
        addRow("Text color (black / white)", popup("text_color", ["black", "white"]))
        addRow("Capsule style (light / dark)", popup("capsule_style", ["light", "dark"]))

        y -= 8
        section("Posture Detection")
        addRow("Invert left/right direction", toggle("invert_direction"))
        addRow("Torso lateral threshold (shoulder width)", field("lateral_threshold"))
        addRow("Shoulder tilt threshold (deg)", field("tilt_threshold_deg"))
        addRow("Head shift threshold (shoulder width)", field("head_shift_threshold"))
        addRow("Head roll threshold (deg)", field("head_roll_threshold_deg"))
        addRow("Head drop threshold", field("head_drop_threshold"))
        addRow("Confirm delay (s)", field("confirm_sec"))
        addRow("Release delay (s)", field("release_sec"))
        addRow("Direction switch delay (s)", field("switch_sec"))
        addRow("Smoothing alpha (higher = faster)", field("ema_alpha"))
        addRow("Median window (frames)", field("median_window"))

        y -= 8
        section("Camera")
        addRow("Sample rate (fps)", field("fps"))
        addRow("Gamma power (lower = brighter)", field("gamma_power"))
        addRow("Frame width (px)", field("target_width"))

        doc.frame = NSRect(x: 0, y: 0, width: 440, height: max(1000, 1000 - y + 40))

        let bar = NSView(frame: NSRect(x: 0, y: 0, width: 460, height: 64))
        bar.wantsLayer = true
        bar.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        content.addSubview(bar)

        let save = NSButton(title: "Save & Apply", target: self, action: #selector(saveSettings))
        save.bezelStyle = .rounded
        save.keyEquivalent = "\r"
        save.frame = NSRect(x: 22, y: 16, width: 125, height: 32)
        bar.addSubview(save)

        let reset = NSButton(title: "Reset Defaults", target: self, action: #selector(resetSettings))
        reset.bezelStyle = .rounded
        reset.frame = NSRect(x: 155, y: 16, width: 120, height: 32)
        bar.addSubview(reset)

        let calibrate = NSButton(title: "Recalibrate", target: self, action: #selector(recalibrate))
        calibrate.bezelStyle = .rounded
        calibrate.frame = NSRect(x: 283, y: 16, width: 105, height: 32)
        bar.addSubview(calibrate)

        settingsStatus = NSTextField(labelWithString: "")
        settingsStatus.font = NSFont.systemFont(ofSize: 11)
        settingsStatus.textColor = .secondaryLabelColor
        settingsStatus.frame = NSRect(x: 22, y: 48, width: 400, height: 14)
        bar.addSubview(settingsStatus)

        settingsWindow = win
    }

    private func populateSettings() {
        let cfg = readConfigDict()
        func num(_ key: String) -> String {
            if let v = cfg[key] as? NSNumber { return "\(v.doubleValue)" }
            return ""
        }
        func pnum(_ key: String) -> String {
            if let p = cfg["posture"] as? [String: Any], let v = p[key] as? NSNumber { return "\(v.doubleValue)" }
            return ""
        }
        settingsPopups["language"]?.selectItem(withTitle: cfg["language"] as? String ?? "zh")
        settingsPopups["position"]?.selectItem(withTitle: cfg["position"] as? String ?? "bottom")
        settingsPopups["text_color"]?.selectItem(withTitle: cfg["text_color"] as? String ?? "black")
        settingsPopups["capsule_style"]?.selectItem(withTitle: cfg["capsule_style"] as? String ?? "light")
        settingsToggles["hide_when_ok"]?.state = (cfg["hide_when_ok"] as? Bool ?? true) ? .on : .off
        settingsToggles["invert_direction"]?.state = (cfg["invert_direction"] as? Bool ?? true) ? .on : .off
        for k in ["banner_height", "bottom_offset", "top_offset", "font_size", "fps", "gamma_power", "target_width"] {
            settingsFields[k]?.stringValue = num(k)
        }
        for k in ["lateral_threshold", "tilt_threshold_deg", "head_shift_threshold",
                  "head_roll_threshold_deg", "head_drop_threshold", "confirm_sec",
                  "release_sec", "switch_sec", "ema_alpha", "median_window"] {
            settingsFields[k]?.stringValue = pnum(k)
        }
        settingsStatus.stringValue = ""
    }

    @objc private func saveSettings() {
        var cfg = readConfigDict()
        func val(_ key: String, lo: Double, hi: Double, fallback: Double) -> Double {
            let raw = Double(settingsFields[key]?.stringValue ?? "") ?? fallback
            return Swift.min(Swift.max(raw, lo), hi)
        }
        func intval(_ key: String, lo: Double, hi: Double, fallback: Double) -> Int {
            Int(val(key, lo: lo, hi: hi, fallback: fallback).rounded())
        }
        cfg["language"] = settingsPopups["language"]?.selectedItem?.title ?? "zh"
        cfg["position"] = settingsPopups["position"]?.selectedItem?.title ?? "bottom"
        cfg["text_color"] = settingsPopups["text_color"]?.selectedItem?.title ?? "black"
        cfg["capsule_style"] = settingsPopups["capsule_style"]?.selectedItem?.title ?? "light"
        cfg["hide_when_ok"] = (settingsToggles["hide_when_ok"]?.state == .on)
        cfg["invert_direction"] = (settingsToggles["invert_direction"]?.state == .on)
        cfg["banner_height"] = intval("banner_height", lo:  22, hi: 60, fallback: 30)
        cfg["bottom_offset"] = intval("bottom_offset", lo:  0, hi: 80, fallback: 8)
        cfg["top_offset"] = intval("top_offset", lo:  0, hi: 120, fallback: 46)
        cfg["font_size"] = intval("font_size", lo:  10, hi: 24, fallback: 14)
        cfg["fps"] = intval("fps", lo:  3, hi: 30, fallback: 10)
        cfg["gamma_power"] = val("gamma_power", lo:  0.2, hi: 1.5, fallback: 0.55)
        cfg["target_width"] = intval("target_width", lo:  320, hi: 1280, fallback: 640)

        var posture = cfg["posture"] as? [String: Any] ?? [:]
        posture["lateral_threshold"] = val("lateral_threshold", lo:  0.02, hi: 0.5, fallback: 0.10)
        posture["tilt_threshold_deg"] = val("tilt_threshold_deg", lo:  1, hi: 20, fallback: 4.0)
        posture["head_shift_threshold"] = val("head_shift_threshold", lo:  0.02, hi: 0.5, fallback: 0.06)
        posture["head_roll_threshold_deg"] = val("head_roll_threshold_deg", lo:  1, hi: 20, fallback: 3.0)
        posture["head_drop_threshold"] = val("head_drop_threshold", lo:  0.05, hi: 1.0, fallback: 0.16)
        posture["confirm_sec"] = val("confirm_sec", lo:  0.1, hi: 3.0, fallback: 0.45)
        posture["release_sec"] = val("release_sec", lo:  0.2, hi: 5.0, fallback: 0.9)
        posture["switch_sec"] = val("switch_sec", lo:  0.2, hi: 5.0, fallback: 0.8)
        posture["ema_alpha"] = val("ema_alpha", lo:  0.05, hi: 1.0, fallback: 0.28)
        posture["median_window"] = intval("median_window", lo:  1, hi: 9, fallback: 3)
        cfg["posture"] = posture

        writeConfigDict(cfg)
        loadConfig()
        window?.orderOut(nil)
        window = nil
        setupBanner(displayPref: displayPref)
        writeControl("config")

        let prevText = currentText
        let prevState = currentState
        lastText = ""
        lastState = ""
        apply(tr("设置已保存并生效", "Settings saved and applied"), "info")
        settingsStatus.stringValue = tr("Saved to config.json and applied live.", "Saved to config.json and applied live.")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in
            guard let self = self else { return }
            self.lastText = ""
            self.lastState = ""
            self.apply(prevText, prevState)
        }
    }

    @objc private func resetSettings() {
        writeConfigDict(defaultConfig)
        populateSettings()
        saveSettings()
        settingsStatus.stringValue = "Restored defaults and applied."
    }

    // MARK: - Camera & worker

    private func requestCamera() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            startCamera()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    if granted { self?.startCamera() }
                    else {
                        self?.apply(self?.tr("请在系统设置 → 隐私与安全性 → 摄像头中允许「坐姿守护」",
                                            "Allow PostureGuard in System Settings → Privacy & Security → Camera") ?? "", "bad")
                    }
                }
            }
        default:
            apply(tr("摄像头权限被拒绝，请在系统设置中开启「坐姿守护」",
                     "Camera permission denied — enable PostureGuard in System Settings"), "bad")
        }
    }

    private func startWorker() {
        let worker = Process()
        worker.executableURL = URL(fileURLWithPath: appDir + "/.venv/bin/python")
        worker.arguments = [appDir + "/worker.py"]
        let inPipe = Pipe()
        let outPipe = Pipe()
        worker.standardInput = inPipe
        worker.standardOutput = outPipe
        worker.standardError = FileHandle.nullDevice
        do {
            try worker.run()
        } catch {
            apply("姿态识别服务启动失败：\(error.localizedDescription)", "bad")
            return
        }
        workerProcess = worker
        workerInput = inPipe.fileHandleForWriting
        outPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let chunk = String(data: data, encoding: .utf8) else { return }
            guard let self = self else { return }
            self.workerBuffer += chunk
            while let idx = self.workerBuffer.firstIndex(of: "\n") {
                let line = String(self.workerBuffer[..<idx])
                self.workerBuffer.removeSubrange(...idx)
                guard let json = line.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
                      let text = obj["text"] as? String,
                      let state = obj["state"] as? String else { continue }
                DispatchQueue.main.async { self.apply(text, state) }
            }
        }
        log("worker started: \(appDir)/worker.py")
    }

    private func startCamera() {
        startWorker()
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front) else {
            apply("未找到内置摄像头", "bad")
            return
        }
        let session = AVCaptureSession()
        session.sessionPreset = .vga640x480
        do {
            let input = try AVCaptureDeviceInput(device: device)
            guard session.canAddInput(input) else { apply("无法连接摄像头", "bad"); return }
            session.addInput(input)
            let output = AVCaptureVideoDataOutput()
            output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            output.alwaysDiscardsLateVideoFrames = true
            guard session.canAddOutput(output) else { apply("无法读取摄像头画面", "bad"); return }
            session.addOutput(output)
            output.setSampleBufferDelegate(self, queue: frameQueue)
            captureSession = session
            frameQueue.async { session.startRunning() }
            apply("坐姿监测启动中…", "info")
        } catch {
            apply("摄像头初始化失败：\(error.localizedDescription)", "bad")
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        let now = Date().timeIntervalSinceReferenceDate
        guard !paused, now - lastFrameTs >= 1.0 / fps else { return }
        lastFrameTs = now
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer),
              let workerInput = workerInput else { return }

        let rawW = CVPixelBufferGetWidth(pixelBuffer)
        let rawH = CVPixelBufferGetHeight(pixelBuffer)
        frameCount += 1

        // Gamma brightening + contrast boost for dark rooms, then proportional resize
        var ci = CIImage(cvPixelBuffer: pixelBuffer)
        let gamma = CIFilter(name: "CIGammaAdjust")
        gamma?.setValue(ci, forKey: kCIInputImageKey)
        gamma?.setValue(gammaPower, forKey: "inputPower")
        if let out = gamma?.outputImage { ci = out }
        let controls = CIFilter(name: "CIColorControls")
        controls?.setValue(ci, forKey: kCIInputImageKey)
        controls?.setValue(0.05, forKey: kCIInputBrightnessKey)
        controls?.setValue(1.15, forKey: kCIInputContrastKey)
        if let out = controls?.outputImage { ci = out }

        let src = ci.extent
        let scale = targetWidth / src.width
        ci = ci.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let rect = src.applying(CGAffineTransform(scaleX: scale, y: scale)).integral
        guard let cg = ciContext.createCGImage(ci, from: rect) else { return }

        let jpeg = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(jpeg as CFMutableData, "public.jpeg" as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, cg, [kCGImageDestinationLossyCompressionQuality: 0.7] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return }

        if frameCount <= 3 || frameCount % 100 == 0 {
            log("frame raw=\(rawW)x\(rawH) ci.extent=\(src) rect=\(rect) jpeg=\(cg.width)x\(cg.height) bytes=\(jpeg.length) mirrored=\(connection.isVideoMirrored)")
        }

        var length = UInt32(jpeg.length).bigEndian
        workerInput.write(Data(bytes: &length, count: 4))
        workerInput.write(jpeg as Data)
    }
}

let app = NSApplication.shared
let delegate = PostureGuardApp()
app.delegate = delegate
app.run()
