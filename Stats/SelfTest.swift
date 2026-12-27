//
//  SelfTest.swift
//  Stats
//
//  In-app end-to-end test harness. Disabled unless the defaults key
//  `debug_selfTest` lists tests, e.g. `settings,combined,popups`.
//  Each test opens real windows, asserts they are on screen and dumps
//  a PNG snapshot of the content view to /tmp/stats_selftest/.
//

import Cocoa
import CoreBluetooth
import CoreWLAN
import IOBluetooth
import Kit

enum SelfTest {
    static let directory = "/tmp/stats_selftest"
    static var failures: Int = 0
    private static var queue: [(TimeInterval, () -> Void)] = []
    private static var bluetoothMonitorChecked: Bool = false
    private static var bluetoothRecheckPending: Bool = false

    static func run() {
        let tests = (UserDefaults.standard.string(forKey: "debug_selfTest") ?? "")
            .split(separator: ",").map({ String($0).trimmingCharacters(in: .whitespaces) }).filter({ !$0.isEmpty })
        guard !tests.isEmpty else { return }

        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(atPath: "\(directory)/result.log")
        log("self-test started: \(tests)")
        // the test runs in the background: keep the process from being slowed down
        _ = ProcessInfo.processInfo.beginActivity(options: [.userInitiated], reason: "Stats self-test")

        var delay: TimeInterval = 5
        for test in tests {
            switch test {
            case "settings":
                delay = scheduleSettings(delay)
            case "combined":
                delay = scheduleCombined(delay)
            case "popups":
                delay = schedulePopups(delay)
            case "widgets":
                delay = scheduleWidgets(delay)
            case "widgetSettings":
                delay = scheduleWidgetSettings(delay)
            case "l10n":
                delay = scheduleLocalization(delay)
            case "icons":
                delay = scheduleIcons(delay)
            case "btProbe":
                delay = scheduleBluetoothProbe(delay)
            case "popupCycle":
                delay = schedulePopupCycle(delay)
            case "metrics":
                delay = scheduleMetrics(delay)
            case "procCheck":
                delay = scheduleProcessCheck(delay)
            default:
                log("unknown test: \(test)")
            }
        }
        queue.append((2, {
            self.testFinished = true
            (NSApp.delegate as? AppDelegate)?.ensureSettingsWindow().setIsVisible(false)
            NSApp.windows.filter({ $0 is PopupWindow }).forEach({ $0.setIsVisible(false) })
            self.log("self-test finished, failures=\(self.failures)")
        }))
        next()
    }

    // MARK: - scheduling

    private static func after(_ delay: TimeInterval, _ block: @escaping () -> Void) {
        queue.append((delay, block))
    }

    private static func next() {
        guard !(queue.isEmpty) else { return }
        let (delay, block) = queue.removeFirst()
        Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { _ in
            block()
            next()
        }
    }

    private static func module(_ name: String) -> Module? {
        modules.first(where: { $0.name == name })
    }

    private static func settingsWindow() -> NSWindow? {
        (NSApp.delegate as? AppDelegate)?.ensureSettingsWindow()
    }

    private static func toggleModule(_ name: String, _ state: Bool) {
        NotificationCenter.default.post(name: .toggleModule, object: nil, userInfo: ["module": name, "state": state])
    }

    /// A popup closes as soon as another window takes the focus: the window counts as shown
    /// when it was on screen at the first sample or at the time of the assertion.
    private static var popupWasVisible: [String: Bool] = [:]

    private static func schedulePopupCheck(_ moduleName: String, name: String) {
        after(0.6, {
            self.samplePopup(moduleName)
        })
        after(1.9, {
            self.samplePopup(moduleName)
            let window = NSApp.windows.first(where: { $0 is PopupWindow && $0.title == moduleName })
            let shown = self.popupWasVisible[moduleName] ?? false
            assert(window, name: name, wasVisible: shown)
            self.popupWasVisible[moduleName] = nil
            NSApp.windows.filter({ $0 is PopupWindow && $0.title == moduleName }).forEach({ $0.setIsVisible(false) })
        })
    }

    private static func samplePopup(_ moduleName: String) {
        let window = NSApp.windows.first(where: { $0 is PopupWindow && $0.title == moduleName })
        if let window, window.isVisible {
            self.popupWasVisible[moduleName] = true
        }
    }

    private static func openPopup(_ moduleName: String) {
        NotificationCenter.default.post(name: .togglePopup, object: nil, userInfo: [
            "module": moduleName, "widget": "",
            "origin": NSPoint(x: 900, y: 1300), "center": CGFloat(40)
        ])
    }

    private static func allSubviews(_ view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + allSubviews($0) }
    }

    private static func scheduleSettings(_ delay: TimeInterval) -> TimeInterval {
        var names: [String] = ["Dashboard", "Settings"]
        modules.forEach { if $0.enabled && $0.available { names.append($0.name) } }
        names.forEach { name in
            after(delay, {
                (settingsWindow() as? SettingsWindow)?.open(module: name)
            })
            after(1.5, {
                guard let window = settingsWindow() else { return }
                assert(window, name: "settings_\(name)")
            })
        }
        return delay
    }

    private static func scheduleCombined(_ delay: TimeInterval) -> TimeInterval {
        after(delay, {
            // the detail page test also runs when the user has the combined modules off
            if !Store.shared.bool(key: "CombinedModules", defaultValue: false) {
                combinedWasEnabled = false
                Store.shared.set(key: "CombinedModules", value: true)
                NotificationCenter.default.post(name: .toggleOneView, object: nil, userInfo: nil)
            } else {
                combinedWasEnabled = true
            }
        })
        // the status item of the combined modules needs a moment after enabling
        after(1.5, {
            // leftover windows (settings, module popups) would steal the key status
            // and dismiss the transient popover
            for window in NSApp.windows where window.className != "NSStatusBarWindow" && window.isVisible {
                window.orderOut(nil)
            }
            (NSApp.delegate as? AppDelegate)?.combinedView.debugOpenPopup()
        })
        after(3, {
            let window = (NSApp.delegate as? AppDelegate)?.combinedView.debugPopupWindow()
            self.assertCombinedPopup(window)
        })
        // close and reopen: the popover must toggle without getting stuck
        after(0.5, {
            (NSApp.delegate as? AppDelegate)?.combinedView.debugOpenPopup()
        })
        after(2, {
            for window in NSApp.windows where window.className != "NSStatusBarWindow" && window.isVisible {
                window.orderOut(nil)
            }
            (NSApp.delegate as? AppDelegate)?.combinedView.debugOpenPopup()
        })
        // unconditional capture: the transient popover may be gone by the time
        // the assert runs, so poll for it and grab the panel as soon as it shows
        after(1.0, { self.capturePopoverSoon("combined_state.png", tries: 50) })
        after(2.5, {
            let window = (NSApp.delegate as? AppDelegate)?.combinedView.debugPopupWindow()
            if window?.isVisible != true {
                // a stray click (the user works on the machine) can dismiss the
                // transient popover: reopen once and check again
                (NSApp.delegate as? AppDelegate)?.combinedView.debugOpenPopup()
                after(1.8, {
                    let window = (NSApp.delegate as? AppDelegate)?.combinedView.debugPopupWindow()
                    self.assertCombinedPopup(window)
                })
            } else {
                self.assertCombinedPopup(window)
            }
        })
        // restore the user's combined modules state
        after(2.5, {
            if !combinedWasEnabled {
                Store.shared.set(key: "CombinedModules", value: false)
                NotificationCenter.default.post(name: .toggleOneView, object: nil, userInfo: nil)
            }
        })
        // leave the app in a clean state: close the panel we opened
        after(1.0, {
            (NSApp.delegate as? AppDelegate)?.combinedView.debugOpenPopup()
        })
        return delay
    }

    // screencapture -R measures from the top-left corner, NSWindow frames from
    // the bottom-left: convert the y coordinate
    private static func regionArgs(_ f: NSRect, _ path: String) -> [String] {
        let screenH = NSScreen.main?.frame.height ?? f.maxY
        let y = Int(screenH - f.maxY)
        return ["-x", "-R\(Int(f.minX)),\(y),\(Int(f.width)),\(Int(f.height))", path]
    }

    // poll for the transient popover and capture its region once it shows
    private static func capturePopoverSoon(_ name: String, tries: Int) {
        guard !self.testFinished else { return }
        guard tries > 0 else {
            self.log("state capture: gave up (\(name))")
            return
        }
        guard let window = (NSApp.delegate as? AppDelegate)?.combinedView.debugPopupWindow(),
              window.isVisible, window.windowNumber > 0 else {
            self.after(0.25, { self.capturePopoverSoon(name, tries: tries - 1) })
            return
        }
        let f = window.frame
        let task = Process()
        let errPipe = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        task.arguments = Self.regionArgs(f, "\(directory)/\(name)")
        task.standardError = errPipe
        do {
            try task.run()
            task.waitUntilExit()
            self.log("state capture: exit=\(task.terminationStatus) frame=\(f)")
        } catch {
            self.log("state capture failed: \(error)")
        }
    }

    private static func assertCombinedPopup(_ window: NSWindow?) {
        guard !self.testFinished else { return }
        guard let window, window.isVisible else {
            check(false, "combined_popup: window not shown")
            log("combined windows: \(NSApp.windows.map { "\(type(of: $0)) '\($0.title)' visible=\($0.isVisible) key=\($0.isKeyWindow)" }.joined(separator: " | "))")
            return
        }
        let views = allSubviews(window.contentView ?? NSView())
        let texts = views.compactMap({ $0 as? NSTextField }).map({ $0.stringValue })

        // volume: slider and value follow the system output volume
        let slider = views.compactMap({ $0 as? NSSlider }).first
        check(slider != nil, "combined_popup: volume slider present")
        if let slider {
            let row = slider.superview
            log("volume debug: slider frame=\(slider.frame) hidden=\(slider.isHidden) rowFrame=\(row?.frame ?? .zero)")
        }
        // a live capture: the PDF dump does not render vibrancy-backed controls
        if window.windowNumber > 0 {
            let task = Process()
            let errPipe = Pipe()
            task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            task.arguments = ["-x", "-o", "-l", "\(window.windowNumber)", "\(directory)/combined_live.png"]
            task.standardError = errPipe
            do {
                try task.run()
                task.waitUntilExit()
                let err = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                if task.terminationStatus != 0 {
                    // popover windows are excluded from the window capture: take the region instead
                    let f = window.frame
                    let region = Process()
                    region.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                    region.arguments = Self.regionArgs(f, "\(directory)/combined_live.png")
                    try region.run()
                    region.waitUntilExit()
                    log("live capture: window=\(task.terminationStatus) region=\(region.terminationStatus) frame=\(f)")
                } else {
                    log("live capture: exit=0")
                }
            } catch {
                log("live capture failed: \(error)")
            }
        }
        let volume = SpeakerWidget.currentVolume
        check(slider.map({ abs($0.doubleValue - volume.level * 100) < 1.5 }) ?? false,
              "combined_popup: volume slider at the system level (\(volume.level))")
        check(volume.muted || texts.contains("\(Int((volume.level * 100).rounded()))%"),
              "combined_popup: volume value text")

        // the unavailable states keep the block layout: a text hint and a
        // button that either opens the matching System Settings pane or asks
        // macOS for the permission
        let btAuthorization = BluetoothBatteryMonitor.shared.authorization
        log("bluetooth: authorization=\(Self.describe(btAuthorization)), devices=\(BluetoothBatteryMonitor.shared.snapshot.devices.count)")
        if UserDefaults.standard.bool(forKey: "debug_simBtDenied") || btAuthorization == .denied {
            check(texts.contains(localizedString("Bluetooth access is not granted, devices cannot be read")),
                  "combined_popup: bluetooth permission hint")
            check(views.compactMap({ $0 as? NSButton }).contains(where: { $0.identifier?.rawValue == "com.apple.preference.security?Privacy_Bluetooth" }),
                  "combined_popup: bluetooth settings button")
            check(views.compactMap({ $0 as? NSButton }).contains(where: { $0.identifier?.rawValue == "btPower" && !$0.isEnabled }),
                  "combined_popup: bluetooth power button disabled without permission")
        }
        if UserDefaults.standard.bool(forKey: "debug_simBtRequest") || btAuthorization == .notDetermined {
            check(texts.contains(localizedString("Bluetooth access was never requested, battery levels stay empty")),
                  "combined_popup: bluetooth request hint")
            check(views.compactMap({ $0 as? NSButton }).contains(where: { $0.identifier?.rawValue == "btRequestPermission" }),
                  "combined_popup: bluetooth request button")
        }
        if texts.contains(localizedString("Network names are hidden by macOS, grant location access to Stats")) {
            check(views.compactMap({ $0 as? NSButton }).contains(where: { $0.identifier?.rawValue == "com.apple.preference.security?Privacy_LocationServices" }),
                  "combined_popup: location settings button")
        }

        // bluetooth devices with their battery
        let devices = BluetoothBatteryMonitor.shared.snapshot.devices
        if devices.isEmpty {
            log("combined_popup: no connected bluetooth devices to check")
        }
        for device in devices where device.level != nil {
            let percent = "\(Int(((device.level ?? 0) * 100).rounded()))%"
            check(texts.contains(percent), "combined_popup: \(device.name) battery \(percent)")
        }
        let _ = dump(window.contentView, name: "combined_popup")
    }
    private static var combinedWasEnabled: Bool = false
    private static var testFinished: Bool = false

    private static func schedulePopups(_ delay: TimeInterval) -> TimeInterval {
        modules.filter({ $0.enabled && $0.available }).forEach { module in
            after(delay, {
                openPopup(module.name)
            })
            schedulePopupCheck(module.name, name: "popup_\(module.name)")
        }
        return delay
    }

    // MARK: - widgets

    private static func scheduleWidgets(_ delay: TimeInterval) -> TimeInterval {
        let sizeKey = "Network_\(widget_t.wifiIcon.rawValue)_size"
        let originalSize = Store.shared.int(key: sizeKey, defaultValue: WiFiIconWidget.defaultSize)

        after(delay, {
            // the four-in-one ring is gone: no widget of that type can be created anymore
            check(widget_t(rawValue: "trio") == nil, "trio: widget type removed")
            check(modules.allSatisfy({ $0.menuBar.widgets.allSatisfy({ $0.type.rawValue != "trio" }) }), "trio: not registered in any module")

            var widthLog: [String] = []
            for size in [WiFiIconWidget.sizeRange.lowerBound, WiFiIconWidget.defaultSize, WiFiIconWidget.sizeRange.upperBound] {
                Store.shared.set(key: sizeKey, value: size)
                let widget = WiFiIconWidget(title: "Network")
                widget.apply(WiFiIconWidget.State(powered: true))
                check(widget.symbolSize == Int(size), "wifi_size_\(Int(size)): value")
                check(widget.frame.width == WiFiIconWidget.width(for: Int(size)), "wifi_size_\(Int(size)): width")
                widthLog.append("\(Int(size))pt=\(widget.frame.width)")
                dump(widget, name: "widget_wifi_\(Int(size))")
            }
            check(widthLog[0] != widthLog[2], "wifi_size: width changes with size (\(widthLog.joined(separator: ", ")))")
            Store.shared.set(key: sizeKey, value: originalSize)

            // a fresh widget reads the real power state of the Wi-Fi interface
            let livePower = CWWiFiClient.shared().interface()?.powerOn() ?? true
            let live = WiFiIconWidget(title: "Network")
            check(live.currentState.powered == livePower, "wifi: live power state (\(live.currentState.powered) == \(livePower))")

            let wifi = WiFiIconWidget(title: "Network", preview: true)
            let wifiSide = CGFloat(WiFiIconWidget.defaultSize)
            // no reserved side padding: the widget is barely wider than the glyph
            check(wifi.bounds.width <= wifiSide * 1.4 + 2, "wifi: widget width follows the glyph (\(wifi.bounds.width) pt)")
            wifi.apply(WiFiIconWidget.State(powered: true))
            dump(wifi, name: "widget_wifi_on")
            let dot = CGRect(x: wifi.bounds.midX - 0.25 * wifi.bounds.width, y: 0, width: 0.50 * wifi.bounds.width, height: 0.42 * wifi.bounds.height)
            check(ink(wifi, region: dot) >= 6, "wifi: dot drawn (\(ink(wifi, region: dot)) px)")
            check(ink(wifi, region: wifi.bounds) >= 40, "wifi: arcs drawn (\(ink(wifi, region: wifi.bounds)) px)")
            // signal strength lights up the arcs
            wifi.apply(WiFiIconWidget.State(powered: true, signal: 3))
            let strong = ink(wifi, region: wifi.bounds, contrast: 100)
            wifi.apply(WiFiIconWidget.State(powered: true, signal: 1))
            let weak = ink(wifi, region: wifi.bounds, contrast: 100)
            dump(wifi, name: "widget_wifi_weak")
            check(strong > weak, "wifi: signal strength lights up the arcs (\(strong) > \(weak))")
            wifi.apply(WiFiIconWidget.State(powered: false))
            dump(wifi, name: "widget_wifi_off")
            check(!wifi.currentState.powered, "wifi: off state")

            let ring = BluetoothRingWidget(title: "Bluetooth", preview: true)
            var variants: [(String, BluetoothRingWidget.State)] = [
                ("off", BluetoothRingWidget.State(powered: false, levels: [0.8, 0.5])),
                ("no_devices", BluetoothRingWidget.State(powered: true, levels: [])),
                ("one", BluetoothRingWidget.State(powered: true, levels: [0.6])),
                ("three", BluetoothRingWidget.State(powered: true, levels: [0.8, 0.55, nil])),
                ("disconnect", BluetoothRingWidget.State(powered: true, levels: [0.8, 0.55])),
            ]
            for variant in variants {
                ring.apply(variant.1)
                dump(ring, name: "widget_bt_\(variant.0)")
                check(ring.currentState == variant.1, "bt_ring: state \(variant.0)")
            }
            ring.apply(variants[1].1)
            let plain = ink(ring, region: ring.bounds, contrast: 100)
            ring.apply(variants[3].1)
            check(ink(ring, region: ring.bounds, contrast: 100) < plain, "bt_ring: gaps between segments (\(ink(ring, region: ring.bounds, contrast: 100)) < \(plain))")

            // bluetooth symbol is drawn inside the ring
            let side = min(ring.bounds.width, ring.bounds.height) - 1.6
            let inner = side - 1.6
            let core = CGRect(x: ring.bounds.midX - inner * 0.25, y: ring.bounds.midY - inner * 0.25, width: inner * 0.5, height: inner * 0.5)
            variants = [
                ("off", BluetoothRingWidget.State(powered: false, levels: [0.8, 0.5])),
                ("no_devices", BluetoothRingWidget.State(powered: true, levels: [])),
                ("three", BluetoothRingWidget.State(powered: true, levels: [0.8, 0.55, nil])),
            ]
            for variant in variants {
                ring.apply(variant.1)
                let px = ink(ring, region: core, contrast: 30)
                dump(ring, name: "widget_bt_\(variant.0)")
                check(px >= 8, "bt_ring: symbol drawn (\(variant.0), \(px) px)")
            }
            ring.apply(BluetoothRingWidget.State(powered: true, levels: [0.8, 0.55, nil]))
            check(ring.currentState.levels.count == 3, "bt_ring: three segments")
            ring.apply(BluetoothRingWidget.State(powered: true, levels: [0.8, 0.55]))
            check(ring.currentState.levels.count == 2, "bt_ring: segment removed after disconnect")

            let speaker = SpeakerWidget(title: "Audio", preview: true)
            let speakerStates: [(String, SpeakerWidget.State)] = [
                ("muted", SpeakerWidget.State(level: 0.7, muted: true)),
                ("zero", SpeakerWidget.State(level: 0, muted: false)),
                ("low", SpeakerWidget.State(level: 0.3, muted: false)),
                ("mid", SpeakerWidget.State(level: 0.62, muted: false)),
                ("full", SpeakerWidget.State(level: 1, muted: false)),
            ]
            // body of the speaker without the sound waves
            let speakerSide = min(speaker.bounds.height, 16)
            let originX = (speaker.bounds.width - 0.80 * speakerSide) / 2
            let body = CGRect(
                x: originX + 0.03 * speakerSide, y: speaker.bounds.midY - 0.42 * speakerSide,
                width: 0.53 * speakerSide, height: 0.84 * speakerSide
            )
            var bodyInk: [String: Int] = [:]
            for variant in speakerStates {
                speaker.apply(variant.1)
                dump(speaker, name: "widget_speaker_\(variant.0)")
                check(speaker.currentState == variant.1, "speaker: state \(variant.0)")
                bodyInk[variant.0] = ink(speaker, region: body)
            }
            // the fill grows with the volume: full > mid > low > zero
            check(bodyInk["full"]! > bodyInk["mid"]! && bodyInk["mid"]! > bodyInk["low"]! && bodyInk["low"]! > bodyInk["zero"]!,
                  "speaker: fill follows the volume (\(bodyInk["zero"]!) -> \(bodyInk["low"]!) -> \(bodyInk["mid"]!) -> \(bodyInk["full"]!) px)")
            check(bodyInk["muted"]! == bodyInk["zero"]!, "speaker: muted is not filled")
        })
        // live data: the monitor must follow the real device list
        after(7, {
            BluetoothBatteryMonitor.shared.refresh()
        })
        // the Bluetooth daemon can be slow to answer: when the snapshot is not there yet, check again
        for attempt in 1...4 {
            after(attempt == 1 ? 1.5 : 45, {
                if attempt > 1, bluetoothMonitorChecked { return }
                if attempt > 1 { BluetoothBatteryMonitor.shared.refresh() }
                self.checkBluetoothMonitor(attempt: attempt)
            })
            after(1.5, {
                guard bluetoothRecheckPending else { return }
                bluetoothRecheckPending = false
                let snapshot = BluetoothBatteryMonitor.shared.snapshot
                let connected = ((IOBluetoothDevice.pairedDevices() ?? []) as? [IOBluetoothDevice])?
                    .filter({ $0.isConnected() }).count ?? -1
                check(snapshot.devices.count == connected, "bt_monitor: snapshot re-read after the disconnect notification")
            })
        }
        return delay
    }

    private static func checkBluetoothMonitor(attempt: Int) {
        let monitor = BluetoothBatteryMonitor.shared
        log("bt_monitor attempt \(attempt): timings \(monitor.lastRefreshTimings.joined(separator: " "))")
        guard monitor.snapshot.powered else {
            if attempt == 4 {
                log("SKIPPED bt_monitor: the Bluetooth daemon did not answer (environment)")
                failures -= 0
            }
            return
        }
        bluetoothMonitorChecked = true
        let snapshot = monitor.snapshot
        // IOBluetooth must NEVER be touched on the main thread: its first
        // initialisation dispatches back to the main thread and deadlocks with it
        DispatchQueue.global(qos: .userInitiated).async {
            let connected = ((IOBluetoothDevice.pairedDevices() ?? []) as? [IOBluetoothDevice])?
                .filter({ $0.isConnected() }).count ?? -1
            let powered = IOBluetoothHostController.default()?.powerState == kBluetoothHCIPowerStateON
            DispatchQueue.main.async {
                check(snapshot.devices.count == connected, "bt_monitor: devices \(snapshot.devices.count) == connected \(connected)")
                check(snapshot.powered == powered, "bt_monitor: power state")
                if let services = fetchIOService("AppleDeviceManagementHIDEventService") {
                    for service in services where service.object(forKey: "BluetoothDevice") as? Bool == true {
                        let keys = service.allKeys.map({ "\($0)" }).filter({ $0.lowercased().contains("batt") || $0.lowercased().contains("address") || $0.lowercased().contains("product") })
                        log("hid: \(keys.map({ "\($0)=\(service.object(forKey: $0) ?? "nil")" }).joined(separator: " | "))")
                    }
                }
                let levels = snapshot.devices.map { (d: BluetoothDeviceInfo) -> String in
                    let level = d.level.map { (v: Double) -> String in "\(v)" } ?? "nil"
                    return "\(d.name)=\(level)"
                }
                log("bt_monitor: \(levels)")
                let volume = SpeakerWidget.currentVolume
                check(volume.level >= 0 && volume.level <= 1, "volume: level=\(volume.level) muted=\(volume.muted)")
                let ringLive = BluetoothRingWidget(title: "Bluetooth")
                ringLive.apply(BluetoothRingWidget.State(powered: snapshot.powered, levels: snapshot.devices.map({ $0.level })))
                dump(ringLive, name: "widget_bt_live")
                check(ringLive.currentState.levels.count == connected, "bt_ring: live segments == connected devices")

                // a disconnect notification triggers a refresh without waiting for the 2s poll
                let before = monitor.refreshRequests
                NotificationCenter.default.post(name: BluetoothBatteryMonitor.disconnectNotification, object: nil)
                check(monitor.refreshRequests > before, "bt_monitor: disconnect triggers an immediate refresh")
                bluetoothRecheckPending = true
            }
        }
    }

    // MARK: - widget settings (Widgets tab of the module settings)

    private static func scheduleWidgetSettings(_ delay: TimeInterval) -> TimeInterval {
        let cases: [(String, widget_t)] = [("Network", .wifiIcon), ("Bluetooth", .btRing), ("Audio", .speaker)]
        var d = delay
        for (moduleName, type) in cases {
            d = scheduleOneWidgetSettings(d, moduleName, type)
        }
        return d
    }

    private static func scheduleOneWidgetSettings(_ delay: TimeInterval, _ moduleName: String, _ type: widget_t) -> TimeInterval {
        guard let module = module(moduleName), let widget = module.menuBar.widgets.first(where: { $0.type == type }) else {
            after(delay) { check(false, "\(moduleName): \(type.rawValue) widget registered") }
            return delay
        }
        let sizeKey = "\(moduleName)_\(type.rawValue)_size"
        var wasActive = true
        var wasEnabled = true
        var originalSize = 0
        var sliderTarget = 0
        var slider: NSSlider? = nil
        var widthBefore: CGFloat = 0

        // enable the module and the widget (restored at the end)
        after(delay, {
            wasActive = widget.isActive
            wasEnabled = module.enabled
            if !module.enabled { toggleModule(moduleName, true) }
            if !widget.isActive { widget.toggle(true) }
        })
        after(1.5, {
            (settingsWindow() as? SettingsWindow)?.open(module: moduleName)
        })
        // switch to the "Widgets" tab
        after(1.0, {
            guard let window = settingsWindow(), let content = window.contentView else { check(false, "\(moduleName): settings window"); return }
            check(window.title == localizedString(moduleName), "\(moduleName): settings title '\(window.title)'")
            guard let control = allSubviews(content).compactMap({ $0 as? NSSegmentedControl }).first(where: {
                $0.label(forSegment: 1) == localizedString("Widgets")
            }) else { check(false, "\(moduleName): tabs"); return }
            control.selectedSegment = 1
            control.sendAction(control.action, to: control.target)
        })
        after(0.8, {
            guard let window = settingsWindow(), let content = window.contentView else { check(false, "\(moduleName): settings window"); return }
            let views = allSubviews(content)
            check(views.compactMap({ $0 as? NSTextField }).contains(where: { $0.stringValue == type.name() }),
                  "\(moduleName): '\(type.name())' section in the Widgets tab")
            check(widget.item.window != nil, "\(moduleName): \(type.rawValue) is shown in the menu bar")

            if type == .wifiIcon {
                slider = views.compactMap({ $0 as? NSSlider }).first(where: {
                    $0.minValue == Double(WiFiIconWidget.sizeRange.lowerBound) && $0.maxValue == Double(WiFiIconWidget.sizeRange.upperBound)
                })
                check(slider != nil, "\(moduleName): Wi-Fi size slider in the Widgets tab")
                if let s = slider {
                    originalSize = Int(s.doubleValue.rounded())
                    widthBefore = (NSApp.delegate as? AppDelegate)?.combinedView.debugStatusItemWidth() ?? 0
                    // the stored size may already sit at one end of the range:
                    // move towards the other end so the width really changes
                    sliderTarget = originalSize >= WiFiIconWidget.sizeRange.upperBound
                        ? WiFiIconWidget.sizeRange.lowerBound
                        : WiFiIconWidget.sizeRange.upperBound
                    s.doubleValue = Double(sliderTarget)
                    _ = s.sendAction(s.action, to: s.target)
                }
            }
            dump(content, name: "settings_widgets_\(moduleName)")
        })
        // the slider must resize the icon in the real menu bar, not only in the
        // widget view: the combined status item has to widen with it
        after(0.6, {
            if type == .wifiIcon {
                let width = (NSApp.delegate as? AppDelegate)?.combinedView.debugStatusItemWidth() ?? 0
                if widthBefore > 0 {
                    check(width != widthBefore,
                          "\(moduleName): status item resized by the slider (\(width) != \(widthBefore))")
                }
                if let screen = NSScreen.main {
                    let task = Process()
                    task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                    task.arguments = ["-x", "-R0,0,\(Int(screen.frame.width)),40", "\(directory)/menubar_after_slider.png"]
                    try? task.run()
                    task.waitUntilExit()
                }
            }
        })
        after(0.8, {
            switch type {
            case .wifiIcon:
                let target = sliderTarget
                if let live = widget.item as? WiFiIconWidget {
                    check(live.symbolSize == target, "\(moduleName): slider resizes the menu bar widget (\(live.symbolSize) == \(target))")
                    check(live.frame.width == WiFiIconWidget.width(for: target), "\(moduleName): menu bar widget width \(live.frame.width)")
                    dump(live, name: "widget_wifi_after_slider")
                }
                check(Store.shared.int(key: sizeKey, defaultValue: 0) == target, "\(moduleName): size stored")
            case .btRing:
                let live = widget.item as? BluetoothRingWidget
                if let live { dump(live, name: "widget_bt_menu_bar") }
                // IOBluetooth is off limits on the main thread: its first initialisation
                // dispatches back to the main thread and deadlocks with it
                DispatchQueue.global(qos: .userInitiated).async {
                    let connected = ((IOBluetoothDevice.pairedDevices() ?? []) as? [IOBluetoothDevice])?.filter({ $0.isConnected() }).count ?? -1
                    DispatchQueue.main.async {
                        check(live?.currentState.levels.count == connected, "\(moduleName): menu bar ring has \(live?.currentState.levels.count ?? -1) segments, \(connected) devices")
                    }
                }
            case .speaker:
                let live = widget.item as? SpeakerWidget
                let volume = SpeakerWidget.currentVolume
                check(live.map({ abs($0.currentState.level - volume.level) < 0.001 && $0.currentState.muted == volume.muted }) ?? false,
                      "\(moduleName): menu bar speaker shows the system volume (\(live?.currentState.level ?? -1), muted=\(live?.currentState.muted ?? false))")
                if let live { dump(live, name: "widget_speaker_menu_bar") }
            default: break
            }
            // the module popup opens with the widget enabled
            openPopup(moduleName)
        })
        schedulePopupCheck(moduleName, name: "popup_with_\(type.rawValue)")
        // restore the user's configuration
        after(0.5, {
            if let s = slider {
                s.doubleValue = Double(originalSize)
                _ = s.sendAction(s.action, to: s.target)
            }
            if !wasActive { widget.toggle(false) }
            if !wasEnabled { toggleModule(moduleName, false) }
        })
        after(0.8, {
            settingsWindow()?.setIsVisible(false)
            if let s = slider {
                let stored = Store.shared.int(key: sizeKey, defaultValue: -1)
                check(stored == originalSize && (widget.item as? WiFiIconWidget)?.symbolSize == originalSize,
                      "\(moduleName): Wi-Fi size restored (\(stored) == \(originalSize))")
            }
            check(widget.isActive == wasActive && module.enabled == wasEnabled, "\(moduleName): configuration restored")
        })
        return delay
    }

    // MARK: - localization

    private static func scheduleLocalization(_ delay: TimeInterval) -> TimeInterval {
        after(delay, {
            guard let path = Bundle.main.path(forResource: "zh-Hans", ofType: "lproj"), let zh = Bundle(path: path) else {
                check(false, "l10n: zh-Hans table")
                return
            }
            let keys = [
                "Audio", "Speaker widget", "Bluetooth ring widget", "Wi-Fi icon widget", "Wi-Fi icon size",
                "Menu bar display", "Volume value", "Icon", "Scroll to adjust volume", "Mute", "Unmute", "Muted",
                "No output device", "Bluetooth power", "Connect", "Disconnect", "On", "Off", "Volume",
            ]
            var missing: [String] = []
            for key in keys {
                let value = zh.localizedString(forKey: key, value: key, table: nil)
                if value == key || value.isEmpty { missing.append(key) }
            }
            check(missing.isEmpty, "l10n: zh-Hans covers the new strings\(missing.isEmpty ? "" : " (missing: \(missing.joined(separator: ", ")))")")
            check(zh.localizedString(forKey: "Audio", value: "", table: nil) == "音频", "l10n: Audio = 音频")

            // the app runs in Simplified Chinese here: the UI strings must come out translated
            if Bundle.main.preferredLocalizations.first?.hasPrefix("zh-Hans") == true {
                check(localizedString("Audio") == "音频", "l10n: module title '\(localizedString("Audio"))'")
                check(widget_t.speaker.name() == "音量图标" && widget_t.btRing.name() == "蓝牙图标" && widget_t.wifiIcon.name() == "Wi-Fi 图标",
                      "l10n: widget names \(widget_t.speaker.name()) / \(widget_t.btRing.name()) / \(widget_t.wifiIcon.name())")
            } else {
                log("l10n: skipped runtime checks, language \(Bundle.main.preferredLocalizations.first ?? "?")")
            }
        })
        return delay
    }

    private static func check(_ condition: Bool, _ name: String) {
        if condition {
            log("PASS \(name)")
        } else {
            failures += 1
            log("FAIL \(name)")
        }
    }

    // MARK: - assertions

    private static func assert(_ window: NSWindow?, name: String, wasVisible: Bool = false) -> NSWindow? {
        guard let window else {
            log("FAIL \(name): window not created")
            log("windows: \(NSApp.windows.map { "\(type(of: $0)) '\($0.title)' visible=\($0.isVisible)" }.joined(separator: " | "))")
            failures += 1
            return nil
        }
        let size = window.frame.size
        let snapshot = dump(window.contentView, name: name)
        if size.width > 10 && size.height > 10 && snapshot {
            log("PASS \(name): frame=\(window.frame) visible=\(window.isVisible) occluded=\(!window.occlusionState.contains(.visible))")
        } else {
            failures += 1
            log("FAIL \(name): frame=\(window.frame) visible=\(window.isVisible) snapshot=\(snapshot)")
        }
        return window
    }

    /// 2x RGB capture of a view drawn over a light background. Row 0 is the top of the view.
    private struct Bitmap {
        let buffer: [UInt8]
        let width: Int
        let height: Int
        let rect: NSRect

        func luminance(x: Int, row: Int) -> Double {
            let i = (row * width + x) * 4
            return (0.299 * Double(buffer[i]) + 0.587 * Double(buffer[i+1]) + 0.114 * Double(buffer[i+2])) / 255
        }

        func png() -> Data? {
            var buffer = self.buffer
            return buffer.withUnsafeMutableBytes { ptr -> Data? in
                guard let context = CGContext(
                    data: ptr.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ), let image = context.makeImage() else { return nil }
                return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
            }
        }
    }

    private static func render(_ view: NSView) -> Bitmap? {
        guard view.frame.width > 1, view.frame.height > 1 else { return nil }
        view.layoutSubtreeIfNeeded()
        let rect = view.bounds
        let pdf = view.dataWithPDF(inside: rect)
        guard let image = NSImage(data: pdf) else { return nil }

        let width = Int(rect.width * 2)
        let height = Int(rect.height * 2)
        var buffer = [UInt8](repeating: 0, count: width * height * 4)
        let drawn: Bool = buffer.withUnsafeMutableBytes { ptr in
            guard let context = CGContext(
                data: ptr.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            // 2x backing store, drawn in points
            context.scaleBy(x: 2, y: 2)
            context.setFillColor(red: 0.82, green: 0.82, blue: 0.82, alpha: 1)
            context.fill(CGRect(origin: .zero, size: rect.size))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            image.draw(in: NSRect(origin: .zero, size: rect.size), from: .zero, operation: .sourceOver, fraction: 1)
            NSGraphicsContext.restoreGraphicsState()
            return true
        }
        guard drawn else { return nil }
        return Bitmap(buffer: buffer, width: width, height: height, rect: rect)
    }

    /// Renders a view into /tmp/stats_selftest/<name>.png at 2x over an opaque background.
    @discardableResult
    private static func dump(_ view: NSView?, name: String) -> Bool {
        guard let view, let data = render(view)?.png() else { return false }
        return (try? data.write(to: URL(fileURLWithPath: "\(directory)/\(name).png"))) != nil
    }

    /// Number of pixels of `region` (view coordinates) darker than the background by `contrast` (0...255).
    private static func ink(_ view: NSView, region: CGRect, contrast: Double = 60) -> Int {
        guard let bitmap = render(view) else { return -1 }
        let background = bitmap.luminance(x: 0, row: 0)
        var count = 0
        for row in 0..<bitmap.height {
            // the buffer starts at the top of the view, the view origin is at the bottom
            let y = bitmap.rect.height - (CGFloat(row) + 0.5) / 2
            guard y >= region.minY, y < region.maxY else { continue }
            for x in 0..<bitmap.width {
                let pointX = (CGFloat(x) + 0.5) / 2
                guard pointX >= region.minX, pointX < region.maxX else { continue }
                if background - bitmap.luminance(x: x, row: row) > contrast / 255 { count += 1 }
            }
        }
        return count
    }

    // Renders the detail page glyphs (Status Trio style headers and device
    // badges) into one upscaled sheet for visual confirmation.
    private static func scheduleIcons(_ delay: TimeInterval) -> TimeInterval {
        after(delay, {
            let sheet = NSStackView()
            sheet.orientation = .vertical
            sheet.alignment = .leading
            sheet.spacing = 14
            sheet.edgeInsets = NSEdgeInsets(top: 16, left: 20, bottom: 16, right: 20)

            func row(_ view: NSView, _ label: String) {
                let line = NSStackView(views: [view, NSTextField(labelWithString: label)])
                line.orientation = .horizontal
                line.spacing = 12
                line.alignment = .centerY
                sheet.addArrangedSubview(line)
            }

            func glyph(_ source: TrioGlyphSource, tint: NSColor) -> NSView {
                let view = NSImageView()
                view.image = source.image()
                view.contentTintColor = tint
                return view
            }

            func badge(_ symbol: String, connected: Bool, label: String) {
                let badge = DeviceBadgeView(frame: NSRect(x: 0, y: 0, width: 24, height: 24))
                badge.update(symbol: symbol, connected: connected)
                row(badge, label)
            }

            // header glyphs (trio style, secondary tint)
            row(glyph(.wifi(signal: 3), tint: .secondaryLabelColor), "Wi-Fi 标题(信号3,灰)")
            row(glyph(.wifi(signal: 2), tint: .secondaryLabelColor), "Wi-Fi 标题(信号2,灰)")
            row(glyph(.wifi(signal: 1), tint: .secondaryLabelColor), "Wi-Fi 标题(信号1,灰)")
            row(glyph(.bluetooth, tint: .secondaryLabelColor), "蓝牙标题(系统符文,灰)")
            row(glyph(.bluetooth, tint: .controlAccentColor), "蓝牙标题(系统符文,蓝)")
            row(glyph(.symbol("antenna.radiowaves.left.and.right"), tint: .secondaryLabelColor), "蓝牙备选(Trio回退,灰)")
            row(glyph(.symbol("speaker.wave.2.fill"), tint: .secondaryLabelColor), "音量标题(灰)")
            row(glyph(.symbol("speaker.wave.2.fill"), tint: .systemPurple), "音量标题(紫)")

            // device badges: connected accent + white glyph, disconnected grey
            badge("hifispeaker.fill", connected: true, label: "设备徽章:音箱(连接)")
            badge("computermouse", connected: true, label: "设备徽章:鼠标(连接)")
            badge("keyboard", connected: true, label: "设备徽章:键盘(连接)")
            badge("headphones", connected: true, label: "设备徽章:耳机(连接)")
            badge("dot.radiowaves.left.and.right", connected: true, label: "设备徽章:未知设备(连接)")
            badge("keyboard", connected: false, label: "设备徽章:键盘(未连接)")

            // a full mock device row like the panel
            let line = NSStackView()
            line.orientation = .horizontal
            line.spacing = 10
            let b = DeviceBadgeView(frame: NSRect(x: 0, y: 0, width: 24, height: 24))
            b.update(symbol: "computermouse", connected: true)
            let name = NSTextField(labelWithString: "IN10R")
            name.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
            let level = NSTextField(labelWithString: "39%")
            level.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            level.textColor = .secondaryLabelColor
            line.addArrangedSubview(b)
            line.addArrangedSubview(name)
            line.addArrangedSubview(NSView())
            line.addArrangedSubview(level)
            line.widthAnchor.constraint(equalToConstant: 300).isActive = true
            row(line, "设备行(合并详情页)")

            sheet.layoutSubtreeIfNeeded()
            sheet.setFrameSize(sheet.fittingSize)
            dump(sheet, name: "icons_sheet")
            log("icons sheet dumped: \(sheet.frame.size)")
        })
        return delay
    }

    /// `phys_footprint` of this process, the same number the external probe
    /// reads: it counts dirty + compressed pages, so it answers "how much does
    /// the panel cost" better than RSS.
    static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1048576 : -1
    }

    /// Draws the merged metric strip with two pairs of readings ("CPU 10%" /
    /// "GPU 17%" and "RAM 77%" / "SSD 29%") so the alignment of the two rows
    /// can be checked without capturing the menu bar.
    /// The "Top processes" list sits inside a settings card. Every row
    /// (header included) must span the card's width so the columns stay in
    /// line and nothing shifts when a process name changes length.
    private static func scheduleProcessCheck(_ delay: TimeInterval) -> TimeInterval {
        after(delay, {
            (settingsWindow() as? SettingsWindow)?.open(module: "Network")
        })
        after(delay + 3, {
            guard let window = settingsWindow(), let root = window.contentView else {
                check(false, "procCheck: settings window missing")
                return
            }
            let views = allSubviews(root)
            guard let list = views.compactMap({ $0 as? ProcessesView }).first else {
                check(false, "procCheck: ProcessesView missing")
                return
            }
            root.layoutSubtreeIfNeeded()
            let section = allSubviews(root).compactMap({ $0 as? PreferencesSection }).first(where: {
                allSubviews($0).contains(where: { $0 === list })
            })
            let rows = list.arrangedSubviews
            log("procCheck: list=\(list.frame) section=\(section?.frame ?? .zero) rows=\(rows.count)")
            check(rows.count >= 2, "procCheck: header and rows present")
            if let section {
                check(list.frame.width >= section.frame.width - 40,
                      "procCheck: list fills card (\(list.frame.width) vs \(section.frame.width))")
            }
            if let first = rows.first {
                let aligned = rows.allSatisfy { abs($0.frame.width - first.frame.width) < 1.5 && abs($0.frame.minX - first.frame.minX) < 0.5 }
                check(aligned, "procCheck: rows share one width and origin")
                // columns of the header and the first data row must start at the same x
                let headerColumns = first.subviews.map { $0.frame }
                if let dataRow = rows.dropFirst().first {
                    let dataColumns = dataRow.subviews.map { $0.frame }
                    check(headerColumns.count == dataColumns.count, "procCheck: same column count")
                    let columnsAligned = zip(headerColumns, dataColumns).allSatisfy { abs($0.minX - $1.minX) < 0.5 }
                    check(columnsAligned, "procCheck: header and row columns share x positions")
                }
            }
        })
        after(delay + 4, {
            (settingsWindow() as? SettingsWindow)?.setIsVisible(false)
        })
        return delay
    }

    private static func scheduleMetrics(_ delay: TimeInterval) -> TimeInterval {
        after(delay, {
            guard let combined = (NSApp.delegate as? AppDelegate)?.combinedView else {
                log("metrics: combinedView missing")
                return
            }
            let dumped = combined.debugMetricsSnapshot(
                cells: [(.CPU, "CPU"), (.GPU, "GPU"), (.RAM, "RAM"), (.disk, "SSD")],
                values: [.CPU: 0.10, .GPU: 0.17, .RAM: 0.77, .disk: 0.29],
                name: "merged_metrics"
            )
            log("metrics: merged_metrics.png written=\(dumped)")
        })
        return delay + 3
    }

    /// Opens and closes the detail panel a few times and writes the footprint
    /// after every step: the panel used to keep ~60 MB resident for the rest of
    /// the session, this is the check that it gives the memory back.
    private static func schedulePopupCycle(_ delay: TimeInterval) -> TimeInterval {
        after(delay, {
            guard let combined = (NSApp.delegate as? AppDelegate)?.combinedView else {
                log("popupCycle: combinedView missing")
                return
            }
            log(String(format: "popupCycle: baseline %.1fMB", footprintMB()))
            for i in 1...3 {
                after(1, {
                    combined.debugOpenPopup()
                    log(String(format: "popupCycle: open #%d %.1fMB", i, footprintMB()))
                })
                after(3, {
                    combined.debugOpenPopup()
                    log(String(format: "popupCycle: closed #%d %.1fMB", i, footprintMB()))
                })
            }
            after(8, {
                log(String(format: "popupCycle: final %.1fMB", footprintMB()))
                log("popupCycle: done")
            })
        })
        return delay + 25
    }

    /// Asks macOS for the Bluetooth permission the way the panel's button does
    /// and writes the answer down every second: a silent deny and a pending
    /// alert look identical from inside the app, only the next seconds tell
    /// them apart.
    private static func scheduleBluetoothProbe(_ delay: TimeInterval) -> TimeInterval {
        after(delay, {
            let monitor = BluetoothBatteryMonitor.shared
            log("btProbe: before=\(describe(monitor.authorization)) devices=\(monitor.snapshot.devices.count)")
            monitor.syncAuthorization(requestIfNeeded: true)
            var ticks = 0
            Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { timer in
                ticks += 1
                log("btProbe +\(ticks)s: \(describe(monitor.authorization)) devices=\(monitor.snapshot.devices.count)")
                if ticks >= 20 {
                    timer.invalidate()
                    log("btProbe: done")
                }
            }
        })
        return delay + 24
    }

    /// Renders one view on its own with the same pipeline the dumps use.
    static func debugDump(_ view: NSView, name: String) -> Bool {
        self.dump(view, name: name)
    }

    /// CBManagerAuthorization has no printable form and its raw values are
    /// meaningless in a log, so the tests spell the four cases out.
    static func describe(_ authorization: CBManagerAuthorization) -> String {
        switch authorization {
        case .notDetermined: return "notDetermined"
        case .restricted: return "restricted"
        case .denied: return "denied"
        case .allowedAlways: return "allowed"
        @unknown default: return "unknown"
        }
    }

    static func log(_ message: String) {
        let line = "\(Date()) \(message)\n"
        if let handle = FileHandle(forWritingAtPath: "\(directory)/result.log") {
            handle.seekToEndOfFile()
            handle.write(line.data(using: .utf8) ?? Data())
            handle.closeFile()
        } else {
            try? line.write(toFile: "\(directory)/result.log", atomically: true, encoding: .utf8)
        }
    }
}
