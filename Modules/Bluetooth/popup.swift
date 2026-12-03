//
//  popup.swift
//  Bluetooth
//
//  Created by Serhiy Mytrovtsiy on 22/06/2021.
//  Using Swift 5.0.
//  Running on macOS 10.15.
//
//  Copyright © 2021 Serhiy Mytrovtsiy. All rights reserved.
//

import Cocoa
import Kit
import IOBluetooth

internal class Popup: PopupWrapper {
    private var emptyView: EmptyView? = nil
    private var powerField: NSTextField? = nil
    private let cache = PopupCache<[BLEDevice]>()
    
    public init() {
        super.init(ModuleType.bluetooth, frame: NSRect(x: 0, y: 0, width: Constants.Popup.width, height: 30))
        
        self.orientation = .vertical
        self.spacing = Constants.Popup.margins
    }
    
    public override func loadContent() {
        self.emptyView = EmptyView(height: 30, isHidden: false, msg: localizedString("No Bluetooth devices are available"))
        
        let row: NSStackView = NSStackView(frame: NSRect(x: 0, y: 0, width: self.frame.width, height: 30))
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 4
        row.wantsLayer = true
        row.edgeInsets = NSEdgeInsets(top: 0, left: 5, bottom: 0, right: 5)
        row.layer?.cornerRadius = 2
        
        let title: NSTextField = TextView(frame: NSRect(x: 0, y: 0, width: 0, height: 16))
        title.font = NSFont.systemFont(ofSize: 13, weight: .light)
        title.stringValue = localizedString("Bluetooth power")
        
        let value: NSTextField = TextView(frame: NSRect(x: 0, y: 0, width: 0, height: 13))
        value.font = NSFont.systemFont(ofSize: 12, weight: .regular)
        value.stringValue = localizedString("Unknown")
        self.powerField = value
        
        row.addArrangedSubview(title)
        row.addArrangedSubview(NSView())
        row.addArrangedSubview(value)
        self.addArrangedSubview(row)
        
        self.updatePowerState()
    }
    
    public override func unloadContent() {
        self.emptyView = nil
        self.powerField = nil
    }
    
    public override func appear() {
        self.replay(self.cache, render: self.render)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    internal func batteryCallback(_ list: [BLEDevice]) {
        self.apply(list, to: self.cache, render: self.render)
    }
    
    private func updatePowerState() {
        // IOBluetooth waits for the Bluetooth daemon: never called on the main thread
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let text: String
            if let controller = IOBluetoothHostController.default() {
                text = controller.powerState == kBluetoothHCIPowerStateON ? localizedString("On") : localizedString("Off")
            } else {
                text = localizedString("Unavailable")
            }
            DispatchQueue.main.async { self?.powerField?.stringValue = text }
        }
    }
    
    // Ask the system to connect or disconnect a paired device. The IOBluetooth
    // calls are synchronous and can block until the page timeout when a device
    // is out of range, so they run on a background queue. Whether the link
    // actually comes up is decided by the next reader pass, never by the return
    // value, which only says whether the system accepted the request.
    private func setConnection(_ connect: Bool, address: String, completion: @escaping (Bool) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let target = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice])?.first(where: {
                $0.addressString.replacingOccurrences(of: ":", with: "-").lowercased() == address.lowercased()
            })
            guard let device = target else {
                completion(false)
                return
            }
            let result = connect ? device.openConnection() : device.closeConnection()
            completion(result == kIOReturnSuccess)
        }
    }
    
    private func render(_ list: [BLEDevice]) {
        guard let emptyView = self.emptyView else { return }
        defer {
            self.updatePowerState()
            
            if list.isEmpty && emptyView.superview == nil {
                self.addArrangedSubview(emptyView)
            } else if !list.isEmpty && emptyView.superview != nil {
                emptyView.removeFromSuperview()
            }
            
            let h = self.arrangedSubviews.map({ $0.bounds.height + self.spacing }).reduce(0, +) - self.spacing
            if h > 0 && self.frame.size.height != h {
                self.setFrameSize(NSSize(width: self.frame.width, height: h))
                self.sizeCallback?(self.frame.size)
            }
        }
        
        let views = self.subviews.filter{ $0 is BLEView }.map{ $0 as! BLEView }
        views.filter{ v in !list.contains(where: { $0.address == v.address }) }.forEach { (v: BLEView) in
            v.removeFromSuperview()
        }
        
        list.reversed().forEach { (ble: BLEDevice) in
            if let view = self.subviews.filter({ $0 is BLEView }).map({ $0 as! BLEView }).first(where: { $0.address == ble.address }) {
                view.update(ble)
            } else {
                let view = BLEView(width: self.frame.width, device: ble)
                view.actionCallback = { [weak self] address, connect, completion in
                    self?.setConnection(connect, address: address, completion: completion)
                }
                self.addArrangedSubview(view)
            }
        }
    }
}

// Device rows in the Status Trio panel style: a circular glyph badge, the device
// name and the battery level with its glyph at the trailing edge.
internal class BLEView: NSStackView {
    public var address: String
    internal var actionCallback: ((String, Bool, @escaping (Bool) -> Void) -> Void)? = nil

    private var device: BLEDevice? = nil
    private var connecting: Bool = false
    private let badge: DeviceBadgeView = DeviceBadgeView(frame: NSRect(x: 0, y: 0, width: 24, height: 24))
    private let nameView: NSTextField = TextView(frame: NSRect(x: 0, y: 0, width: 0, height: 16))
    private let batteryView: NSTextField = TextView(frame: NSRect(x: 0, y: 0, width: 0, height: 14))
    private let actionButton: NSButton = NSButton(title: "", target: nil, action: nil)

    public init(width: CGFloat, device: BLEDevice) {
        self.address = device.address
        self.device = device

        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 30))

        self.orientation = .horizontal
        self.alignment = .centerY
        self.spacing = 8
        self.edgeInsets = NSEdgeInsets(top: 0, left: 5, bottom: 0, right: 5)

        self.nameView.font = NSFont.systemFont(ofSize: 13, weight: .regular)
        self.nameView.stringValue = device.name
        self.nameView.toolTip = device.address
        self.nameView.lineBreakMode = .byTruncatingTail
        self.nameView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        self.batteryView.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        self.batteryView.textColor = .secondaryLabelColor

        self.actionButton.bezelStyle = .rounded
        self.actionButton.controlSize = .small
        self.actionButton.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        self.actionButton.target = self
        self.actionButton.action = #selector(self.toggleConnection)

        self.addArrangedSubview(self.badge)
        self.addArrangedSubview(self.nameView)
        self.addArrangedSubview(NSView())
        self.addArrangedSubview(self.batteryView)
        self.addArrangedSubview(self.actionButton)
        self.update(device)
    }

    required init?(coder: NSCoder) {
        fatalError("init?(coder:) has not been implemented")
    }

    public func update(_ device: BLEDevice) {
        self.device = device

        let normalized = device.address.replacingOccurrences(of: ":", with: "-").lowercased()
        let monitor = BluetoothBatteryMonitor.shared
        let symbol = monitor.snapshot.devices.first(where: { $0.address == normalized })?.symbol
            ?? monitor.cachedMinorType(forName: device.name).flatMap(BluetoothBatteryMonitor.symbolName(minorType:))
            ?? BluetoothBatteryMonitor.symbolName(category: nil, name: device.name)
        self.badge.update(symbol: symbol, connected: device.isConnected)
        self.nameView.font = NSFont.systemFont(ofSize: 13, weight: device.isConnected ? .semibold : .regular)
        self.batteryView.attributedStringValue = Self.batteryText(device.batteryLevel)
        self.batteryView.isHidden = device.batteryLevel.isEmpty

        self.actionButton.isHidden = !device.isPaired
        guard !self.connecting else { return }
        self.actionButton.title = localizedString(device.isConnected ? "Disconnect" : "Connect")
    }

    // battery glyph + value(s): a single level draws one run, component
    // batteries (case, left, right) draw labelled pieces like Trio does
    private static func batteryText(_ levels: [KeyValue_t]) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for (index, pair) in levels.enumerated() {
            let percent = Int(pair.value.filter({ $0.isNumber })) ?? 0
            let glyph = percent >= 90 ? "battery.100" : percent >= 65 ? "battery.75" : percent >= 35 ? "battery.50" : "battery.25"
            if index > 0 {
                result.append(NSAttributedString(string: "  "))
            }
            let key = pair.key.lowercased()
            if key.contains("left") || key.contains("right") || key.contains("case") {
                let prefix: String = key.contains("left") ? "L " : (key.contains("right") ? "R " : "Case ")
                result.append(NSAttributedString(string: prefix))
            }
            if let base = NSImage(systemSymbolName: glyph, accessibilityDescription: nil) {
                let attachment = NSTextAttachment()
                attachment.image = base.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 10, weight: .regular))
                let run = NSMutableAttributedString(attachment: attachment)
                run.addAttribute(.baselineOffset, value: -1, range: NSRange(location: 0, length: run.length))
                result.append(run)
            }
            var text = " \(pair.value)%"
            if let additional = pair.additional as? String, additional == "charging" {
                text += " \u{26A1}"
            }
            result.append(NSAttributedString(string: text, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular),
                .foregroundColor: NSColor.secondaryLabelColor,
            ]))
        }
        return result
    }

    @objc private func toggleConnection() {
        guard let device = self.device, !self.connecting else { return }
        let connect = !device.isConnected

        self.connecting = true
        self.actionButton.isEnabled = false
        self.actionButton.title = localizedString("Processing")

        self.actionCallback?(device.address, connect) { [weak self] success in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.connecting = false
                self.actionButton.isEnabled = true
                if success, var d = self.device {
                    d.isConnected = connect
                    self.device = d
                }
                let connected = self.device?.isConnected ?? false
                self.actionButton.title = localizedString(connected ? "Disconnect" : "Connect")
            }
        }
    }
}
