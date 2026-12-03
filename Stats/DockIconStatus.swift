//
//  DockIconStatus.swift
//  Stats
//
//  Ported from Status Trio concept: shows a battery status badge on the
//  application Dock icon. The badge is drawn with SF Symbols to stay
//  consistent with the Stats icon language.
//

import Cocoa
import IOKit.ps
import Kit

public final class DockIconStatus {
    public static let shared = DockIconStatus()

    private var originalIcon: NSImage?
    private var runLoopSource: CFRunLoopSource?
    private var isActive: Bool = false

    private var strokeKey: String {
        Store.shared.string(key: "appIcon_ringStroke", defaultValue: "regular")
    }

    private struct BatteryState {
        var level: Int
        var charging: Bool
    }

    private init() {
        NotificationCenter.default.addObserver(
            self, selector: #selector(self.ringStrokeChanged),
            name: Notification.Name("appIconRingStrokeChanged"), object: nil
        )
    }

    public func setActive(_ state: Bool) {
        guard state != self.isActive else { return }
        self.isActive = state

        if state {
            if self.originalIcon == nil {
                self.originalIcon = NSApp.applicationIconImage
            }
            self.installNotifications()
            self.render()
        } else {
            self.uninstallNotifications()
            self.restore()
        }
    }

    public func render() {
        guard self.isActive else { return }
        let state = self.readBattery()

        guard let original = self.originalIcon else { return }
        let size = original.size
        let image = NSImage(size: size, flipped: false) { _ in
            original.draw(in: NSRect(origin: .zero, size: size))

            let badgeSide = size.width * 0.44
            let badgeRect = NSRect(
                x: size.width - badgeSide - size.width * 0.02,
                y: size.height - badgeSide - size.height * 0.02,
                width: badgeSide,
                height: badgeSide
            )

            let badge = NSBezierPath(ovalIn: badgeRect.insetBy(dx: 1, dy: 1))
            NSColor.white.setFill()
            badge.fill()
            NSColor.systemGray.setStroke()
            badge.lineWidth = max(1, size.width * 0.012)
            badge.stroke()

            let symbolName: String = state.charging
                ? "battery.100percent.bolt"
                : "battery.\(self.symbolLevel(state.level))percent"
            let tintColor = self.tintColor(state.level, charging: state.charging)

            let config: NSImage.SymbolConfiguration
            switch self.strokeKey {
            case "light": config = NSImage.SymbolConfiguration(pointSize: badgeSide * 0.52, weight: .light)
            case "bold": config = NSImage.SymbolConfiguration(pointSize: badgeSide * 0.52, weight: .bold)
            default: config = NSImage.SymbolConfiguration(pointSize: badgeSide * 0.52, weight: .regular)
            }
            if let symbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
                .withSymbolConfiguration(config) {
                let tinted = symbol.tinted(tintColor)
                let inset = badgeSide * 0.2
                let symbolRect = NSRect(
                    x: badgeRect.minX + inset,
                    y: badgeRect.minY + inset,
                    width: badgeRect.width - inset * 2,
                    height: badgeRect.height - inset * 2
                )
                // vertically center the battery glyph
                let ratio = symbolRect.height / max(symbol.size.height, 1)
                let drawHeight = symbol.size.height * ratio
                let drawRect = NSRect(
                    x: symbolRect.minX,
                    y: symbolRect.midY - drawHeight / 2,
                    width: symbolRect.width,
                    height: drawHeight
                )
                tinted.draw(in: drawRect)
            }
            return true
        }

        NSApp.applicationIconImage = image
    }

    private func symbolLevel(_ level: Int) -> String {
        switch level {
        case 0...24: return "0"
        case 25...49: return "25"
        case 50...74: return "50"
        case 75...89: return "75"
        default: return "100"
        }
    }

    private func tintColor(_ level: Int, charging: Bool) -> NSColor {
        if charging { return NSColor.systemGreen }
        if level <= 20 { return NSColor.systemRed }
        if level <= 50 { return NSColor.systemOrange }
        return NSColor.systemGreen
    }

    private func readBattery() -> BatteryState {
        var state = BatteryState(level: 100, charging: false)
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef] else {
            return state
        }
        for source in sources {
            if let description = IOPSGetPowerSourceDescription(snapshot, source)?.takeUnretainedValue() as? [String: Any],
               (description[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType {
                state.level = description[kIOPSCurrentCapacityKey] as? Int ?? 100
                state.charging = description[kIOPSIsChargingKey] as? Bool ?? false
            }
        }
        return state
    }

    private func installNotifications() {
        guard self.runLoopSource == nil else { return }
        let opaque = Unmanaged.passUnretained(self).toOpaque()
        let callback: IOPowerSourceCallbackType = { _ in
            DockIconStatus.shared.render()
        }
        let source = IOPSNotificationCreateRunLoopSource(callback, opaque)?.takeRetainedValue()
        if let source {
            self.runLoopSource = source
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
        }
        NotificationCenter.default.addObserver(
            self, selector: #selector(self.themeChanged),
            name: NSNotification.Name("AppleInterfaceThemeChangedNotification"),
            object: nil
        )
    }

    private func uninstallNotifications() {
        if let source = self.runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .defaultMode)
            self.runLoopSource = nil
        }
        NotificationCenter.default.removeObserver(
            self, name: NSNotification.Name("AppleInterfaceThemeChangedNotification"), object: nil
        )
    }

    @objc private func ringStrokeChanged() {
        self.render()
    }

    @objc private func themeChanged() {
        self.render()
    }

    private func restore() {
        if let original = self.originalIcon {
            NSApp.applicationIconImage = original
        }
    }
}

extension NSImage {
    fileprivate func tinted(_ color: NSColor) -> NSImage {
        let image = NSImage(size: self.size, flipped: false) { rect in
            color.set()
            self.draw(in: rect)
            return true
        }
        return image
    }
}
