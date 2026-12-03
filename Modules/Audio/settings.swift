//
//  settings.swift
//  Audio
//
//  Created by Serhiy Mytrovtsiy on 27/11/2026
//  Using Swift 5.0
//  Running on macOS 13.2
//
//  Copyright © 2026 Serhiy Mytrovtsiy. All rights reserved.
//

import Cocoa
import CoreAudio
import Kit

private struct OutputDeviceRow {
    let id: AudioDeviceID
    let name: String
    let symbol: String
    let isCurrent: Bool
}

/// The undocumented CoreAudio properties AirPods use for their listening mode.
/// They are driven by their four-character codes so the build does not depend
/// on a private SDK declaration, and every access fails closed.
private enum ListeningModeProperty {
    static let current: AudioObjectPropertySelector = 0x6C73_746D // lstm
    static let supported: AudioObjectPropertySelector = 0x6C73_6D73 // lsms
}

private enum ListeningMode: UInt32, CaseIterable {
    case off = 1
    case noiseCancellation = 2
    case transparency = 3
    case adaptive = 4

    var supportBit: UInt32? {
        switch self {
        case .noiseCancellation: return 0x1 << 0
        case .transparency: return 0x1 << 1
        case .adaptive: return 0x1 << 2
        case .off: return nil
        }
    }

    var title: String {
        switch self {
        case .noiseCancellation: return localizedString("Noise cancellation")
        case .transparency: return localizedString("Transparency")
        case .adaptive: return localizedString("Adaptive")
        case .off: return localizedString("Off")
        }
    }

    static var selectable: [ListeningMode] {
        [.noiseCancellation, .transparency, .adaptive]
    }

    static func available(from mask: UInt32) -> [ListeningMode] {
        selectable.filter { mode in
            guard let bit = mode.supportBit else { return false }
            return mask & bit != 0
        }
    }
}

private struct ListeningCapability {
    let deviceID: AudioDeviceID
    let modes: [ListeningMode]
    let current: ListeningMode?
}

internal class Settings: NSStackView, Settings_v {
    public var callback: (() -> Void) = {}
    public var setInterval: ((_ value: Int) -> Void) = { _ in }

    private let title: String
    private var displayType: String
    private var scrollAdjust: Bool
    private var updateInterval: Int
    private var currentWidgets: [widget_t] = []

    private var listeningDeviceID: AudioDeviceID? = nil
    private var listeningModes: [ListeningMode] = []
    private var listeningCurrent: ListeningMode? = nil
    private var listeningButtons: [NSButton] = []

    private var outputWatcher: Timer? = nil
    private var watchedOutputID: AudioDeviceID? = nil

    public init(_ module: ModuleType) {
        self.title = module.stringValue
        self.displayType = Store.shared.string(key: "\(self.title)_displayType", defaultValue: "text")
        self.scrollAdjust = Store.shared.bool(key: "\(self.title)_scrollAdjust", defaultValue: true)
        self.updateInterval = Store.shared.int(key: "\(self.title)_updateInterval", defaultValue: 1)

        super.init(frame: NSRect.zero)

        self.orientation = .vertical
        self.spacing = Constants.Settings.margin
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public func load(widgets: [widget_t]) {
        self.currentWidgets = widgets
        self.subviews.forEach{ $0.removeFromSuperview() }

        self.addArrangedSubview(PreferencesSection([
            PreferencesRow(localizedString("Menu bar display"), component: self.selectView(
                action: #selector(self.changeDisplayType),
                items: [
                    KeyValue_t(key: "text", value: localizedString("Volume value")),
                    KeyValue_t(key: "icon", value: localizedString("Icon"))
                ],
                selected: self.displayType
            )),
            PreferencesRow(localizedString("Scroll to adjust volume"), component: self.switchView(
                action: #selector(self.toggleScrollAdjust),
                state: self.scrollAdjust
            )),
            PreferencesRow(localizedString("Update interval"), component: self.selectView(
                action: #selector(self.changeUpdateInterval),
                items: ReaderUpdateIntervals,
                selected: "\(self.updateInterval)"
            ))
        ]))

        let devices = self.deviceSection()
        devices.setContentHuggingPriority(.defaultLow, for: .horizontal)
        self.addArrangedSubview(devices)
        devices.widthAnchor.constraint(equalTo: self.widthAnchor).isActive = true
        self.addArrangedSubview(self.listeningModeSection())
        self.startOutputWatcher()
    }

    // MARK: - output devices

    private func deviceSection() -> PreferencesSection {
        let devices = Self.outputDevices()
        let rows: [NSView] = devices.isEmpty
            ? [PreferencesRow(localizedString("No output device"), component: NSView())]
            : devices.map({ self.deviceRow($0) })
        let section = PreferencesSection(title: localizedString("Output devices"), rows)
        // Custom rows have no intrinsic width; this makes the card and every
        // row span the whole settings column instead of hugging the content.
        section.fillRowsWidth()
        section.setContentHuggingPriority(.defaultLow, for: .horizontal)
        for row in rows {
            row.widthAnchor.constraint(equalTo: section.widthAnchor, constant: -2 * Constants.Settings.margin).isActive = true
        }
        return section
    }

    /// One output device. Laid out as a horizontal stack with an expanding
    /// spacer: the glyph and the name always sit on the left edge and the
    /// status ("in use") or the switch button always sits on the right edge,
    /// whatever width the card ends up with.
    private func deviceRow(_ device: OutputDeviceRow) -> NSView {
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: device.symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 14, weight: .regular))
        icon.contentTintColor = device.isCurrent ? .controlAccentColor : .labelColor
        icon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 20),
            icon.heightAnchor.constraint(equalToConstant: 20),
        ])

        let name = NSTextField(labelWithString: device.name)
        name.font = NSFont.systemFont(ofSize: 12, weight: device.isCurrent ? .semibold : .regular)
        name.textColor = device.isCurrent ? .controlAccentColor : .labelColor
        name.lineBreakMode = .byTruncatingMiddle
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        spacer.setContentCompressionResistancePriority(.init(1), for: .horizontal)

        let trailing: NSView
        if device.isCurrent {
            let state = NSTextField(labelWithString: "✓ \(localizedString("In use"))")
            state.font = NSFont.systemFont(ofSize: 11, weight: .regular)
            state.textColor = .controlAccentColor
            state.setContentHuggingPriority(.required, for: .horizontal)
            state.setContentCompressionResistancePriority(.required, for: .horizontal)
            trailing = state
        } else {
            let button = NSButton(
                title: localizedString("Switch"),
                target: self,
                action: #selector(self.selectOutputDevice(_:))
            )
            button.bezelStyle = .rounded
            button.controlSize = .small
            button.font = NSFont.systemFont(ofSize: 11, weight: .medium)
            button.tag = Int(device.id)
            button.toolTip = localizedString("Switch audio output to %0", device.name)
            button.setContentHuggingPriority(.required, for: .horizontal)
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
            trailing = button
        }
        trailing.translatesAutoresizingMaskIntoConstraints = false

        let row = NSStackView(views: [icon, name, spacer, trailing])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.distribution = .fill
        row.spacing = 8
        row.edgeInsets = NSEdgeInsets(top: 5, left: 0, bottom: 5, right: 0)
        row.translatesAutoresizingMaskIntoConstraints = false
        row.heightAnchor.constraint(greaterThanOrEqualToConstant: 32).isActive = true
        return row
    }

    @objc private func selectOutputDevice(_ sender: NSButton) {
        guard sender.tag > 0 else { return }
        let id = AudioDeviceID(sender.tag)
        guard id != Self.defaultOutputDeviceID() else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            Self.setDefaultOutputDevice(id)
            // The HAL applies the change asynchronously; ride it out, then
            // refresh the list (and the menu bar) on the main thread.
            for _ in 0..<20 {
                if Self.defaultOutputDeviceID() == id { break }
                Thread.sleep(forTimeInterval: 0.05)
            }
            DispatchQueue.main.async {
                self.watchedOutputID = Self.defaultOutputDeviceID()
                self.load(widgets: self.currentWidgets)
                self.callback()
            }
        }
    }

    private static func propertyAddress(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    private static func readUInt32(
        _ objectID: AudioObjectID,
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> UInt32? {
        var address = propertyAddress(selector, scope: scope)
        guard AudioObjectHasProperty(objectID, &address) else { return nil }
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    private static func readName(_ deviceID: AudioDeviceID) -> String {
        var address = propertyAddress(kAudioDevicePropertyDeviceName)
        var buffer = [CChar](repeating: 0, count: 512)
        var size = UInt32(MemoryLayout<CChar>.size * buffer.count)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &buffer) == noErr else {
            return localizedString("Unknown device")
        }
        return String(cString: buffer)
    }

    private static func hasOutputStreams(_ deviceID: AudioDeviceID) -> Bool {
        var address = propertyAddress(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeOutput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr else { return false }
        return size >= UInt32(MemoryLayout<AudioStreamID>.size)
    }

    private static func defaultOutputDeviceID() -> AudioDeviceID? {
        var address = propertyAddress(kAudioHardwarePropertyDefaultOutputDevice)
        var id = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id
        ) == noErr, id != kAudioObjectUnknown else { return nil }
        return id
    }

    private static func setDefaultOutputDevice(_ id: AudioDeviceID) {
        var address = propertyAddress(kAudioHardwarePropertyDefaultOutputDevice)
        var deviceID = id
        let size = UInt32(MemoryLayout<AudioDeviceID>.size)
        AudioObjectSetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, size, &deviceID
        )
    }

    /// Watches the system default output. The list refreshes when the user
    /// switches the device from Control Center or the Sound menu.
    private func startOutputWatcher() {
        self.outputWatcher?.invalidate()
        self.watchedOutputID = Self.defaultOutputDeviceID()
        self.outputWatcher = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            guard let self else { return }
            let current = Self.defaultOutputDeviceID()
            guard current != self.watchedOutputID else { return }
            self.watchedOutputID = current
            self.load(widgets: self.currentWidgets)
            self.callback()
        }
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if self.window == nil {
            self.outputWatcher?.invalidate()
            self.outputWatcher = nil
        }
    }

    private static func outputDevices() -> [OutputDeviceRow] {
        var address = propertyAddress(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size
        ) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard !ids.isEmpty, AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids
        ) == noErr else { return [] }

        let current = defaultOutputDeviceID()
        return ids.filter({ Self.hasOutputStreams($0) }).compactMap({ id in
            let name = Self.readName(id)
            let transport = Self.readUInt32(id, kAudioDevicePropertyTransportType)
            let dataSource = Self.readUInt32(
                id, kAudioDevicePropertyDataSource, scope: kAudioObjectPropertyScopeOutput
            )
            return OutputDeviceRow(
                id: id,
                name: name,
                symbol: StatsAudioDeviceIcon.symbol(forName: name, transport: transport, dataSource: dataSource),
                isCurrent: id == current
            )
        }).sorted { lhs, rhs in
            if lhs.isCurrent != rhs.isCurrent { return lhs.isCurrent }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    // MARK: - AirPods listening modes

    private func listeningModeSection() -> PreferencesSection {
        let capability = Self.listeningCapability()
        self.listeningDeviceID = capability?.deviceID
        self.listeningModes = capability?.modes ?? []
        self.listeningCurrent = capability?.current
        self.listeningButtons = []

        guard let capability, capability.modes.count >= 2 else {
            return PreferencesSection(title: localizedString("Listening mode"), [
                PreferencesRow(localizedString("No controllable headphones"), component: NSView())
            ])
        }

        let strip = NSStackView()
        strip.orientation = .horizontal
        strip.spacing = 6
        strip.translatesAutoresizingMaskIntoConstraints = false
        for mode in capability.modes {
            let button = NSButton(title: mode.title, target: self, action: #selector(self.changeListeningMode(_:)))
            button.bezelStyle = .rounded
            button.font = NSFont.systemFont(ofSize: 11, weight: .medium)
            button.contentTintColor = .secondaryLabelColor
            button.tag = Int(mode.rawValue)
            button.translatesAutoresizingMaskIntoConstraints = false
            strip.addArrangedSubview(button)
            self.listeningButtons.append(button)
        }
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        strip.addArrangedSubview(spacer)

        let row = NSView()
        row.addSubview(strip)
        NSLayoutConstraint.activate([
            strip.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            strip.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            strip.topAnchor.constraint(equalTo: row.topAnchor),
            strip.bottomAnchor.constraint(equalTo: row.bottomAnchor),
            strip.heightAnchor.constraint(equalToConstant: 26),
        ])
        self.applyListeningSelection()
        return PreferencesSection(title: localizedString("Listening mode"), [row])
    }

    private static func listeningCapability() -> ListeningCapability? {
        for device in Self.outputDevices() {
            guard let mask = Self.readUInt32(device.id, ListeningModeProperty.supported),
                  let raw = Self.readUInt32(device.id, ListeningModeProperty.current) else { continue }
            var address = Self.propertyAddress(ListeningModeProperty.current)
            var settable = DarwinBoolean(false)
            guard AudioObjectIsPropertySettable(device.id, &address, &settable) == noErr,
                  settable.boolValue else { continue }
            let modes = ListeningMode.available(from: mask)
            guard modes.count >= 2 else { continue }
            return ListeningCapability(
                deviceID: device.id,
                modes: modes,
                current: ListeningMode(rawValue: raw)
            )
        }
        return nil
    }

    private func applyListeningSelection() {
        for button in self.listeningButtons {
            guard let mode = ListeningMode(rawValue: UInt32(button.tag)) else { continue }
            let selected = mode == self.listeningCurrent
            button.contentTintColor = selected ? .white : .secondaryLabelColor
            button.wantsLayer = true
            button.layer?.cornerRadius = 9
            button.layer?.backgroundColor = selected
                ? NSColor.controlAccentColor.cgColor
                : NSColor.controlBackgroundColor.cgColor
        }
    }

    @objc private func changeListeningMode(_ sender: NSButton) {
        guard let deviceID = self.listeningDeviceID,
              let mode = ListeningMode(rawValue: UInt32(sender.tag)) else { return }
        self.listeningCurrent = mode
        self.applyListeningSelection()

        DispatchQueue.global(qos: .userInitiated).async {
            var address = Self.propertyAddress(ListeningModeProperty.current)
            var value = mode.rawValue
            let status = AudioObjectSetPropertyData(
                deviceID, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value
            )
            if status == noErr {
                // The HAL cache settles asynchronously. Trust the target only
                // after a bounded read-back, as Trio's controller does.
                for _ in 0..<16 {
                    Thread.sleep(forTimeInterval: 0.05)
                    if Self.readUInt32(deviceID, ListeningModeProperty.current) == mode.rawValue { break }
                }
            }
            let observed = Self.readUInt32(deviceID, ListeningModeProperty.current)
                .flatMap({ ListeningMode(rawValue: $0) })
            DispatchQueue.main.async {
                self.listeningCurrent = observed
                self.applyListeningSelection()
            }
        }
    }

    // MARK: - settings actions

    @objc private func changeDisplayType(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        self.displayType = key
        Store.shared.set(key: "\(self.title)_displayType", value: key)
        self.callback()
    }

    @objc private func toggleScrollAdjust(_ sender: NSControl) {
        self.scrollAdjust = controlState(sender)
        Store.shared.set(key: "\(self.title)_scrollAdjust", value: self.scrollAdjust)
    }

    @objc private func changeUpdateInterval(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String, let value = Int(key) else { return }
        self.updateInterval = value
        Store.shared.set(key: "\(self.title)_updateInterval", value: value)
        self.setInterval(value)
    }
}
