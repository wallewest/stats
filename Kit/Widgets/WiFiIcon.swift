//
//  WiFiIcon.swift
//  Kit
//
//  Wi-Fi symbol widget in the Status Trio style: the system "wifi" glyph
//  (three arcs and a dot) whose brightness follows the signal strength.
//  The symbol size is adjustable in the widget settings.
//
//  Copyright © 2026 Serhiy Mytrovtsiy. All rights reserved.
//

import Cocoa
import CoreWLAN

public class WiFiIconWidget: WidgetWrapper {
    public struct State: Equatable {
        public var powered: Bool
        /// number of arcs drawn at full strength: 0...3
        public var signal: Int

        public init(powered: Bool, signal: Int = 3) {
            self.powered = powered
            self.signal = min(max(signal, 0), 3)
        }
    }

    public static let sizeRange: ClosedRange<Int> = 10...22
    public static let defaultSize: Int = 18

    private var state: State = State(powered: true)
    private var timer: Timer? = nil
    private var size: Int
    private let wifiQueue = DispatchQueue(label: "eu.exelban.Stats.WiFiIconWidget", qos: .utility)

    public init(title: String, preview: Bool = false) {
        self.size = Store.shared.int(
            key: "\(title)_\(widget_t.wifiIcon.rawValue)_size",
            defaultValue: WiFiIconWidget.defaultSize
        )

        super.init(.wifiIcon, title: title, frame: CGRect(
            x: 0,
            y: Constants.Widget.margin.y,
            width: WiFiIconWidget.width(for: self.size),
            height: Constants.Widget.height - (2*Constants.Widget.margin.y)
        ))

        if preview {
            self.state = State(powered: true)
        } else {
            self.refresh()
            self.timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true, block: { [weak self] _ in
                self?.refresh()
            })
        }
    }

    required public init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        self.timer?.invalidate()
        self.timer = nil
    }

    /// The variable value of the "wifi" symbol for a number of lit arcs.
    /// The symbol lights its layers from the dot upwards: a low value keeps
    /// only the dot bright (the look of a weak connection).
    private static func variableValue(for signal: Int) -> Double {
        switch signal {
        case 3: return 1.0
        case 2: return 0.75
        case 1: return 0.45
        default: return 0.12
        }
    }

    // The symbol is configured with the size only and recolored when drawn:
    // chaining a palette configuration either resets the point size (palette
    // applied last) or the hierarchical color (size applied last).
    private static func symbol(pointSize: CGFloat, variableValue: Double) -> NSImage? {
        let sizeConfiguration = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .semibold)
        let base: NSImage?
        if #available(macOS 13.0, *) {
            base = NSImage(systemSymbolName: "wifi", variableValue: variableValue, accessibilityDescription: nil)
        } else {
            base = NSImage(systemSymbolName: "wifi", accessibilityDescription: nil)
        }
        return base?.withSymbolConfiguration(sizeConfiguration)
    }

    // repaint a template glyph with a color, keeping its alpha
    private static func tinted(_ image: NSImage, _ color: NSColor) -> NSImage {
        let out = NSImage(size: image.size)
        out.lockFocus()
        let rect = NSRect(origin: .zero, size: image.size)
        image.draw(in: rect)
        color.set()
        rect.fill(using: .sourceIn)
        out.unlockFocus()
        return out
    }

    /// Ink bounding box of the symbol (the glyph without the side bearings
    /// of its layout box), measured once per size.
    private static var inkCache: [CGFloat: NSRect] = [:]

    private static func inkRect(_ image: NSImage) -> NSRect? {
        let key = image.size.height
        if let cached = inkCache[key] { return cached }

        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let w = cg.width
        let h = cg.height
        guard w > 0, h > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: w * h * 4)
        var minX = w, maxX = -1, minY = h, maxY = -1
        buffer.withUnsafeMutableBytes { (ptr: UnsafeMutableRawBufferPointer) in
            let bytes = ptr.bindMemory(to: UInt8.self)
            guard let context = CGContext(
                data: ptr.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return }
            context.interpolationQuality = .none
            context.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            for y in 0..<h {
                let row = y * w * 4
                for x in 0..<w {
                    if bytes[row + x*4 + 3] > 12 {
                        if x < minX { minX = x }
                        if x > maxX { maxX = x }
                        if y < minY { minY = y }
                        if y > maxY { maxY = y }
                    }
                }
            }
        }
        guard maxX >= minX, maxY >= minY else { return nil }

        // the cg image may be scaled relative to the image size
        let scaleX = image.size.width / CGFloat(w)
        let scaleY = image.size.height / CGFloat(h)
        let rect = NSRect(
            x: CGFloat(minX) * scaleX,
            y: image.size.height - CGFloat(maxY + 1) * scaleY,
            width: CGFloat(maxX - minX + 1) * scaleX,
            height: CGFloat(maxY - minY + 1) * scaleY
        )
        inkCache[key] = rect
        return rect
    }

    /// Width of the widget for a symbol size: the ink of the glyph plus margins.
    public static func width(for size: Int) -> CGFloat {
        let side = CGFloat(size)
        let symbolWidth: CGFloat
        if let image = Self.symbol(pointSize: side, variableValue: 1),
           let ink = Self.inkRect(image) {
            symbolWidth = ink.width
        } else {
            symbolWidth = side * 1.3
        }
        return ceil(symbolWidth) + (2*Constants.Widget.margin.x)
    }

    /// Lit arcs for an RSSI value in dBm; 0 (or a positive value) means "not reported".
    public static func signalLevel(rssi: Int) -> Int {
        guard rssi < 0 else { return 3 }
        if rssi >= -55 { return 3 }
        if rssi >= -67 { return 2 }
        return 1
    }

    private var sizeKey: String {
        "\(self.title)_\(self.type.rawValue)_size"
    }

    private func refresh() {
        // CoreWLAN talks to the Wi-Fi daemon: read it away from the main thread
        self.wifiQueue.async { [weak self] in
            guard let self else { return }
            let interface = CWWiFiClient.shared().interface()
            let powered = interface?.powerOn() ?? true
            let signal = Self.signalLevel(rssi: Int(interface?.rssiValue() ?? 0))
            DispatchQueue.main.async { self.apply(State(powered: powered, signal: signal)) }
        }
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

    public var symbolSize: Int {
        return self.size
    }

    private func resize(_ newSize: Int) {
        self.size = newSize
        self.setWidth(WiFiIconWidget.width(for: newSize))
        self.needsDisplay = true
    }

    public override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        let side = CGFloat(self.size)
        // the same inactive track alpha the Status Trio icon uses
        let dimmed = NSColor.labelColor.withAlphaComponent(0.22)

        // the dimmed full glyph as the track of the unlit arcs
        if let base = Self.symbol(pointSize: side, variableValue: 1) {
            Self.drawCentered(Self.tinted(base, dimmed), in: self.bounds)
        }

        // the lit layers of the connected state on top
        if self.state.powered, let lit = Self.symbol(
            pointSize: side,
            variableValue: Self.variableValue(for: self.state.signal)
        ) {
            Self.drawCentered(Self.tinted(lit, NSColor.labelColor), in: self.bounds)
        }
    }

    private static func drawCentered(_ image: NSImage, in bounds: NSRect) {
        let ink = Self.inkRect(image)
        let rect = NSRect(origin: .zero, size: image.size)
        var origin = CGPoint(x: bounds.midX - rect.midX, y: bounds.midY - rect.midY)
        if let ink {
            origin.x += rect.midX - ink.midX
            origin.y += rect.midY - ink.midY
        }
        image.draw(in: NSRect(origin: origin, size: rect.size))
    }

    // MARK: - Settings

    public override func settings() -> NSView {
        let view = SettingsContainerView()

        let valueLabel = NSTextField(labelWithString: "\(Int(self.size)) pt")
        valueLabel.font = NSFont.systemFont(ofSize: 12)
        valueLabel.alignment = .right
        valueLabel.widthAnchor.constraint(equalToConstant: 34).isActive = true

        let slider = NSSlider(
            value: Double(self.size),
            minValue: Double(WiFiIconWidget.sizeRange.lowerBound),
            maxValue: Double(WiFiIconWidget.sizeRange.upperBound),
            target: self,
            action: #selector(self.changeSize(_:))
        )
        slider.isContinuous = true
        slider.controlSize = .small
        slider.widthAnchor.constraint(equalToConstant: 140).isActive = true
        self.sliderValueLabel = valueLabel

        let row = NSStackView(views: [slider, valueLabel])
        row.orientation = .horizontal
        row.spacing = 6

        view.addArrangedSubview(PreferencesSection([
            PreferencesRow(localizedString("Wi-Fi icon size"), component: row)
        ]))

        return view
    }

    private weak var sliderValueLabel: NSTextField? = nil

    @objc private func changeSize(_ sender: NSSlider) {
        let value = Int(sender.doubleValue.rounded())
        self.sliderValueLabel?.stringValue = "\(Int(value)) pt"
        Store.shared.set(key: self.sizeKey, value: value)
        self.resize(value)
    }
}
