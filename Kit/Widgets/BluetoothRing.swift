//
//  BluetoothRing.swift
//  Kit
//
//  Bluetooth glyph inside a ring. One ring segment per connected device,
//  the filled part of a segment is the battery level of that device.
//
//  Copyright © 2026 Serhiy Mytrovtsiy. All rights reserved.
//

import Cocoa

/// The Bluetooth rune (ᛒ): a vertical stroke, a full diagonal from the upper
/// left to the lower right, and a jag from the top through the right back to
/// the lower left. SF Symbols ships no Bluetooth glyph, so it is drawn by hand.
public func drawBluetoothRune(center: CGPoint, height: CGFloat, color: NSColor) {
    let unit = height / 2
    let halfWidth = 0.55 * unit
    let lineWidth = max(1, height * 0.12)
    let path = NSBezierPath()
    path.lineWidth = lineWidth
    path.lineCapStyle = .round
    path.lineJoinStyle = .round
    // stem
    path.move(to: CGPoint(x: center.x, y: center.y - unit))
    path.line(to: CGPoint(x: center.x, y: center.y + unit))
    // full diagonal, upper left to lower right
    path.move(to: CGPoint(x: center.x - halfWidth, y: center.y + halfWidth))
    path.line(to: CGPoint(x: center.x + halfWidth, y: center.y - halfWidth))
    // jag: top of the stem, out to the right, back through the center to the lower left
    path.move(to: CGPoint(x: center.x, y: center.y + unit))
    path.line(to: CGPoint(x: center.x + halfWidth, y: center.y + halfWidth))
    path.line(to: CGPoint(x: center.x - halfWidth, y: center.y - halfWidth))
    color.setStroke()
    path.stroke()
}

public class BluetoothRingWidget: WidgetWrapper {
    public struct State: Equatable {
        public var powered: Bool
        public var levels: [Double?]

        public init(powered: Bool, levels: [Double?]) {
            self.powered = powered
            self.levels = levels
        }
    }

    private var state: State = State(powered: false, levels: [])
    private var observer: NSObjectProtocol? = nil

    public init(title: String, preview: Bool = false) {
        super.init(.btRing, title: title, frame: CGRect(
            x: 0,
            y: Constants.Widget.margin.y,
            width: 20 + (2*Constants.Widget.margin.x),
            height: Constants.Widget.height - (2*Constants.Widget.margin.y)
        ))

        if preview {
            self.state = State(powered: true, levels: [0.8, 0.55, nil])
        } else {
            let monitor = BluetoothBatteryMonitor.shared
            self.state = Self.state(from: monitor.snapshot)
            self.observer = NotificationCenter.default.addObserver(forName: BluetoothBatteryMonitor.updated, object: nil, queue: .main) { [weak self] _ in
                guard let self else { return }
                self.apply(Self.state(from: BluetoothBatteryMonitor.shared.snapshot))
            }
            monitor.start()
        }
    }

    required public init?(coder: NSCoder) {
        fatalError("init?(coder:) has not been implemented")
    }

    deinit {
        if let observer = self.observer {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    static private func state(from snapshot: BluetoothBatteryMonitor.Snapshot) -> State {
        State(powered: snapshot.powered, levels: snapshot.devices.map({ $0.level }))
    }

    /// Forces a state (used by the self-test to render every variant).
    public func apply(_ newState: State) {
        guard newState != self.state else { return }
        self.state = newState
        self.needsDisplay = true
    }

    public var currentState: State {
        return self.state
    }

    public override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        let lineWidth: CGFloat = 1.6
        let side = min(self.bounds.width, self.bounds.height) - lineWidth
        let radius = (side - lineWidth) / 2
        let center = CGPoint(x: self.bounds.width/2, y: self.bounds.height/2)

        // on: label color (white in the dark menu bar); off: gray
        let baseColor = self.state.powered
            ? NSColor.labelColor
            : NSColor.labelColor.withAlphaComponent(self.isDarkMode ? 0.42 : 0.36)

        // Bluetooth rune in the middle
        let innerDiameter = 2 * radius - lineWidth
        drawBluetoothRune(center: center, height: innerDiameter * 0.6, color: baseColor)

        func arc(start: CGFloat, sweep: CGFloat) -> NSBezierPath {
            let path = NSBezierPath()
            path.lineWidth = lineWidth
            path.lineCapStyle = .butt
            path.appendArc(withCenter: center, radius: radius, startAngle: start, endAngle: start - sweep, clockwise: true)
            return path
        }
        func stroke(_ path: NSBezierPath, _ color: NSColor) {
            color.setStroke()
            path.stroke()
        }

        let levels = self.state.levels
        if !self.state.powered || levels.isEmpty {
            // no devices: a plain unsegmented ring
            stroke(arc(start: 0, sweep: 360), baseColor)
            return
        }

        // every device gets its own segment and its own gap, so n devices close the ring
        // with n gaps: [seg gap seg gap seg gap]
        let gap: CGFloat = 8
        let segment = (360 - gap * CGFloat(levels.count)) / CGFloat(levels.count)
        for (i, level) in levels.enumerated() {
            let start = 90 - CGFloat(i) * (segment + gap)
            stroke(arc(start: start, sweep: segment), baseColor.withAlphaComponent(0.24))
            let filled = segment * CGFloat(level ?? 1)
            if filled > 0 {
                stroke(arc(start: start, sweep: max(1, filled)), baseColor)
            }
        }
    }
}

// a glyph that draws either an SF Symbol or the hand-made Bluetooth rune,
// tinted with a given color
public class BadgeGlyphView: NSView {
    public var symbol: String = "" { didSet { self.needsDisplay = true } }
    public var tint: NSColor = .white { didSet { self.needsDisplay = true } }

    override public func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        if self.symbol == "bluetooth" {
            drawBluetoothRune(center: CGPoint(x: self.bounds.midX, y: self.bounds.midY), height: self.bounds.height * 0.8, color: self.tint)
            return
        }
        guard !self.symbol.isEmpty, let image = NSImage(systemSymbolName: self.symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: self.bounds.height * 0.72, weight: .medium)) else {
            return
        }

        // tint the (template) symbol by repainting it with the tint color
        let tinted = NSImage(size: image.size)
        tinted.lockFocus()
        image.draw(in: NSRect(origin: .zero, size: image.size))
        self.tint.set()
        NSRect(origin: .zero, size: image.size).fill(using: .sourceIn)
        tinted.unlockFocus()

        let rect = NSRect(origin: .zero, size: image.size)
        let origin = CGPoint(x: self.bounds.midX - rect.midX, y: self.bounds.midY - rect.midY)
        tinted.draw(in: NSRect(origin: origin, size: rect.size))
    }
}

// circular glyph badge: accent fill with a white glyph for a connected device,
// a grey circle otherwise (the Status Trio row badge)
public class DeviceBadgeView: NSView {
    private var symbol: String = ""
    private var connected: Bool = false
    private let glyph: BadgeGlyphView

    override public init(frame: NSRect) {
        self.glyph = BadgeGlyphView(frame: frame.insetBy(dx: 4, dy: 4))
        super.init(frame: frame)

        // a fixed size: a plain NSView inside a stack view gets stretched otherwise
        self.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            self.widthAnchor.constraint(equalToConstant: frame.width),
            self.heightAnchor.constraint(equalToConstant: frame.height),
        ])

        self.glyph.translatesAutoresizingMaskIntoConstraints = false
        self.addSubview(self.glyph)
        NSLayoutConstraint.activate([
            self.glyph.topAnchor.constraint(equalTo: self.topAnchor, constant: 4),
            self.glyph.bottomAnchor.constraint(equalTo: self.bottomAnchor, constant: -4),
            self.glyph.leadingAnchor.constraint(equalTo: self.leadingAnchor, constant: 4),
            self.glyph.trailingAnchor.constraint(equalTo: self.trailingAnchor, constant: -4),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init?(coder:) has not been implemented")
    }

    // the circle is drawn instead of a layer background: layers do not render
    // into PDF captures and the drawing is identical on screen
    override public func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let circle = NSBezierPath(ovalIn: self.bounds.insetBy(dx: 0.5, dy: 0.5))
        (self.connected ? NSColor.controlAccentColor : NSColor.secondaryLabelColor.withAlphaComponent(0.14)).setFill()
        circle.fill()
    }

    public func update(symbol: String, connected: Bool) {
        guard self.symbol != symbol || self.connected != connected else { return }
        self.symbol = symbol
        self.connected = connected
        self.needsDisplay = true
        self.glyph.symbol = symbol
        self.glyph.tint = connected ? NSColor.white : NSColor.secondaryLabelColor
    }
}

// The Status Trio panel section glyph: a plain tinted symbol in front of the
// title (no colored tile), 24x24 like the Trio panel rows.
public enum TrioGlyphSource {
    case symbol(String)
    case wifi(signal: Int?)
    case bluetooth
    // hand-drawn runes for the module portals, in the same thin-stroke
    // monochrome style as the bluetooth glyph
    case cpu
    case gpu
    case memory
    case network
    case fan
    case sensors

    public func image() -> NSImage? {
        switch self {
        case .symbol(let name):
            return NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 15, weight: .medium))
        case .wifi(let signal):
            let value: Double
            switch signal ?? 3 {
            case 3: value = 1.0
            case 2: value = 0.72
            case 1: value = 0.45
            default: value = 0.2
            }
            let sizeConfiguration = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
            if #available(macOS 13.0, *),
               let variable = NSImage(systemSymbolName: "wifi", variableValue: value, accessibilityDescription: nil)?
                    .withSymbolConfiguration(sizeConfiguration) {
                return variable
            }
            return NSImage(systemSymbolName: "wifi", accessibilityDescription: nil)?.withSymbolConfiguration(sizeConfiguration)
        case .bluetooth:
            // the system's private bluetooth glyph: the rune the Status Trio
            // status bar draws (SF Symbols itself ships no bluetooth symbol);
            // scaled down PROPORTIONALLY (the template is a 16x21 tall rect,
            // forcing it square squashed it)
            if let template = NSImage(named: NSImage.bluetoothTemplateName) {
                let height: CGFloat = 18
                let width = round(height * template.size.width / template.size.height)
                let out = NSImage(size: NSSize(width: width, height: height))
                out.lockFocus()
                template.draw(in: NSRect(x: 0, y: 0, width: width, height: height))
                out.unlockFocus()
                out.isTemplate = true
                return out
            }
            return NSImage(systemSymbolName: "antenna.radiowaves.left.and.right", accessibilityDescription: nil)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 13, weight: .medium))
        case .cpu:
            // a chip with the pins on all four sides
            return Self.runeIcon { s in
                let body = NSBezierPath(roundedRect: NSRect(x: 7, y: 7, width: 10, height: 10), xRadius: 2, yRadius: 2)
                body.lineWidth = 1.5
                body.stroke()
                let core = NSBezierPath(rect: NSRect(x: 10, y: 10, width: 4, height: 4))
                core.lineWidth = 1.2
                core.stroke()
                let pins = NSBezierPath()
                pins.lineWidth = 1.5
                pins.lineCapStyle = .round
                for x in [9.5 as CGFloat, 12, 14.5] {
                    pins.move(to: NSPoint(x: x, y: 7)); pins.line(to: NSPoint(x: x, y: 4.5))
                    pins.move(to: NSPoint(x: x, y: 17)); pins.line(to: NSPoint(x: x, y: 19.5))
                    pins.move(to: NSPoint(x: 7, y: x)); pins.line(to: NSPoint(x: 4.5, y: x))
                    pins.move(to: NSPoint(x: 17, y: x)); pins.line(to: NSPoint(x: 19.5, y: x))
                }
                pins.stroke()
            }
        case .gpu:
            // a video card: board with a fan, a chip and the slot fingers
            return Self.runeIcon { s in
                let board = NSBezierPath(roundedRect: NSRect(x: 3.5, y: 6.5, width: 17, height: 10.5), xRadius: 1.5, yRadius: 1.5)
                board.lineWidth = 1.5
                board.stroke()
                let fan = NSBezierPath(ovalIn: NSRect(x: 6.25, y: 9, width: 5.5, height: 5.5))
                fan.lineWidth = 1.5
                fan.stroke()
                let chip = NSBezierPath(rect: NSRect(x: 14, y: 9.75, width: 4.5, height: 4))
                chip.lineWidth = 1.5
                chip.stroke()
                let fingers = NSBezierPath()
                fingers.lineWidth = 1.5
                fingers.lineCapStyle = .round
                for x in [6 as CGFloat, 8.5, 11, 13.5] {
                    fingers.move(to: NSPoint(x: x, y: 6.5)); fingers.line(to: NSPoint(x: x, y: 4))
                }
                fingers.stroke()
            }
        case .memory:
            // a RAM stick: board with two ICs and the contact pins below
            return Self.runeIcon { s in
                let board = NSBezierPath(roundedRect: NSRect(x: 3.5, y: 7.5, width: 17, height: 9), xRadius: 1, yRadius: 1)
                board.lineWidth = 1.5
                board.stroke()
                let first = NSBezierPath(rect: NSRect(x: 5.5, y: 9.5, width: 4.5, height: 5))
                first.lineWidth = 1.5
                first.stroke()
                let second = NSBezierPath(rect: NSRect(x: 12, y: 9.5, width: 4.5, height: 5))
                second.lineWidth = 1.5
                second.stroke()
                let pins = NSBezierPath()
                pins.lineWidth = 1.5
                pins.lineCapStyle = .round
                for x in [5.5 as CGFloat, 8, 10.5, 13, 15.5, 18] {
                    pins.move(to: NSPoint(x: x, y: 7.5)); pins.line(to: NSPoint(x: x, y: 5))
                }
                pins.stroke()
            }
        case .network:
            // a globe: circle with the equator, two latitude chords and a meridian
            return Self.runeIcon { s in
                let globe = NSBezierPath(ovalIn: NSRect(x: 4.5, y: 4.5, width: 15, height: 15))
                globe.lineWidth = 1.5
                globe.stroke()
                let lines = NSBezierPath()
                lines.lineWidth = 1.5
                lines.move(to: NSPoint(x: 4.5, y: 12)); lines.line(to: NSPoint(x: 19.5, y: 12))
                lines.move(to: NSPoint(x: 5.5, y: 8.5)); lines.line(to: NSPoint(x: 18.5, y: 8.5))
                lines.move(to: NSPoint(x: 5.5, y: 15.5)); lines.line(to: NSPoint(x: 18.5, y: 15.5))
                lines.stroke()
                let meridian = NSBezierPath(ovalIn: NSRect(x: 8.8, y: 4.5, width: 6.4, height: 15))
                meridian.lineWidth = 1.5
                meridian.stroke()
            }
        case .fan:
            // a four-blade fan: petals around a hub
            return Self.runeIcon { s in
                let center = NSPoint(x: 12, y: 12)
                for angle in [0.0, 90.0, 180.0, 270.0] {
                    let rad = angle * .pi / 180
                    let transform = NSAffineTransform()
                    transform.translateX(by: center.x, yBy: center.y)
                    transform.rotate(byRadians: rad)
                    transform.translateX(by: -center.x, yBy: -center.y)
                    let petal = NSBezierPath(roundedRect: NSRect(x: 9.8, y: 12, width: 4.4, height: 7.5), xRadius: 2.2, yRadius: 2.2)
                    petal.lineWidth = 1.5
                    petal.transform(using: transform as AffineTransform)
                    petal.stroke()
                }
                let hub = NSBezierPath(ovalIn: NSRect(x: 10.4, y: 10.4, width: 3.2, height: 3.2))
                hub.fill()
            }
        case .sensors:
            // a thermometer: bulb, stem and three scale ticks. Deliberately
            // different from the four-blade fan so the two never read alike.
            return Self.runeIcon { s in
                let stem = NSBezierPath(roundedRect: NSRect(x: 10.6, y: 6, width: 2.8, height: 10), xRadius: 1.4, yRadius: 1.4)
                stem.lineWidth = 1.5
                stem.stroke()
                let bulb = NSBezierPath(ovalIn: NSRect(x: 8.9, y: 15, width: 6.2, height: 6.2))
                bulb.lineWidth = 1.5
                bulb.stroke()
                let mercury = NSBezierPath(roundedRect: NSRect(x: 11.3, y: 11.5, width: 1.4, height: 8), xRadius: 0.7, yRadius: 0.7)
                mercury.fill()
                let ticks = NSBezierPath()
                ticks.lineWidth = 1.3
                ticks.lineCapStyle = .round
                for y in [8.5 as CGFloat, 11, 13.5] {
                    ticks.move(to: NSPoint(x: 15.2, y: y)); ticks.line(to: NSPoint(x: 17.2, y: y))
                }
                ticks.stroke()
            }
        }
    }

    // a hand-drawn monochrome rune: thin black strokes in a square canvas,
    // delivered as a template image so the image view tints it like the
    // bluetooth and wifi glyphs
    private static func runeIcon(_ draw: (CGFloat) -> Void) -> NSImage {
        let image = NSImage(size: NSSize(width: 24, height: 24))
        image.lockFocus()
        NSColor.black.setStroke()
        NSColor.black.setFill()
        draw(24)
        image.unlockFocus()
        image.isTemplate = true
        return image
    }
}
