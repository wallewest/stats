//
//  settings.swift
//  Bluetooth
//
//  Created by Serhiy Mytrovtsiy on 07/07/2021.
//  Using Swift 5.0.
//  Running on macOS 10.15.
//
//  Copyright © 2021 Serhiy Mytrovtsiy. All rights reserved.
//

import Cocoa
import Kit

internal class Settings: NSStackView, Settings_v {
    private var section: PreferencesSection? = nil
    private var devices: [BluetoothDeviceInfo] = []

    public init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 0, height: 0))

        self.orientation = .vertical
        self.distribution = .gravityAreas
        self.spacing = Constants.Settings.margin

        NotificationCenter.default.addObserver(
            self, selector: #selector(self.reloadDevices),
            name: BluetoothBatteryMonitor.updated, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(self.reloadDevices),
            name: .toggleModule, object: nil
        )
        BluetoothBatteryMonitor.shared.start()
        self.reloadDevices()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    internal func load(widgets: [widget_t]) {
        self.reloadDevices()
    }

    @objc private func reloadDevices() {
        let monitor = BluetoothBatteryMonitor.shared
        // the permission can change while this page is open
        monitor.syncAuthorization()
        let denied = UserDefaults.standard.bool(forKey: "debug_simBtDenied") || monitor.isDenied
        let undetermined = !denied && (UserDefaults.standard.bool(forKey: "debug_simBtRequest") || monitor.isUndetermined)
        self.devices = (denied || undetermined) ? [] : monitor.snapshot.devices

        // Rebuild the whole section so the rounded card, separators and row
        // width match every other settings page (Audio, Net, ...). A bare
        // NSStackView left the device rows floating unstyled.
        self.section?.removeFromSuperview()
        let section = PreferencesSection()
        section.fillRowsWidth()

        if denied {
            section.add(self.permissionRow(
                localizedString("Bluetooth access is not granted, devices cannot be read"),
                action: localizedString("Open Bluetooth settings"),
                selector: #selector(self.openBluetoothPrivacy(_:)),
                identifier: "com.apple.preference.security?Privacy_Bluetooth"
            ))
        } else if undetermined {
            section.add(self.permissionRow(
                localizedString("Bluetooth access was never requested, battery levels stay empty"),
                action: localizedString("Request access"),
                selector: #selector(self.requestBluetoothAccess(_:)),
                identifier: "btRequestPermission"
            ))
        } else if !monitor.snapshot.powered {
            section.add(self.hint(localizedString("Bluetooth is off")))
        } else if self.devices.isEmpty {
            section.add(self.hint(localizedString("No connected devices")))
        } else {
            self.devices.forEach { device in
                section.add(self.row(device))
            }
        }

        self.section = section
        self.addArrangedSubview(section)
    }

    // A line of explanation with the one button that can fix it: System
    // Settings when the permission was refused, an in-app request when macOS
    // has never asked.
    private func permissionRow(_ text: String, action: String, selector: Selector, identifier: String) -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.heightAnchor.constraint(equalToConstant: 44).isActive = true

        let field = NSTextField(wrappingLabelWithString: text)
        field.font = NSFont.systemFont(ofSize: 12, weight: .regular)
        field.textColor = .secondaryLabelColor
        field.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(field)

        let button = NSButton(title: action, target: self, action: selector)
        button.bezelStyle = .rounded
        button.controlSize = .small
        button.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        button.identifier = NSUserInterfaceItemIdentifier(identifier)
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        button.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(button)

        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            field.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            field.trailingAnchor.constraint(equalTo: button.leadingAnchor, constant: -8),
            button.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            button.centerYAnchor.constraint(equalTo: row.centerYAnchor),
        ])
        return row
    }

    @objc private func openBluetoothPrivacy(_ sender: NSButton) {
        guard let target = sender.identifier?.rawValue,
              let url = URL(string: "x-apple.systempreferences:\(target)") else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func requestBluetoothAccess(_ sender: NSButton) {
        BluetoothBatteryMonitor.shared.syncAuthorization(requestIfNeeded: true)
        BluetoothBatteryMonitor.shared.refresh()
        self.reloadDevices()
    }

    private func hint(_ text: String) -> NSView {
        let field = NSTextField(labelWithString: text)
        field.font = NSFont.systemFont(ofSize: 12, weight: .regular)
        field.textColor = .secondaryLabelColor
        field.alignment = .center
        field.translatesAutoresizingMaskIntoConstraints = false
        field.heightAnchor.constraint(equalToConstant: 40).isActive = true
        return field
    }

    /// Connected device row: family icon, name, battery level and disconnect.
    private func row(_ device: BluetoothDeviceInfo) -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.heightAnchor.constraint(equalToConstant: 32).isActive = true

        let badge = DeviceBadgeView(frame: NSRect(x: 0, y: 0, width: 24, height: 24))
        badge.update(symbol: device.symbol, connected: true)
        badge.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(badge)

        let name = NSTextField(labelWithString: device.name)
        name.font = NSFont.systemFont(ofSize: 12, weight: .regular)
        name.textColor = .labelColor
        name.lineBreakMode = .byTruncatingTail
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        name.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(name)

        let action = NSButton(title: localizedString("Disconnect"), target: self, action: #selector(self.disconnect(_:)))
        action.bezelStyle = .rounded
        action.controlSize = .small
        action.font = NSFont.systemFont(ofSize: 10, weight: .regular)
        action.identifier = NSUserInterfaceItemIdentifier(device.address)
        action.setContentHuggingPriority(.required, for: .horizontal)
        action.setContentCompressionResistancePriority(.required, for: .horizontal)
        action.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(action)

        var leading = action.leadingAnchor
        if let level = device.level {
            let field = NSTextField(labelWithString: "\(Int((level * 100).rounded()))%")
            field.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            field.textColor = .labelColor
            field.setContentHuggingPriority(.required, for: .horizontal)
            field.setContentCompressionResistancePriority(.required, for: .horizontal)
            field.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(field)
            NSLayoutConstraint.activate([
                field.trailingAnchor.constraint(equalTo: action.leadingAnchor, constant: -8),
                field.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            ])
            leading = field.leadingAnchor
        }

        NSLayoutConstraint.activate([
            badge.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            badge.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            badge.widthAnchor.constraint(equalToConstant: 24),
            badge.heightAnchor.constraint(equalToConstant: 24),
            name.leadingAnchor.constraint(equalTo: badge.trailingAnchor, constant: 8),
            name.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            name.trailingAnchor.constraint(lessThanOrEqualTo: leading, constant: -8),
            action.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            action.centerYAnchor.constraint(equalTo: row.centerYAnchor),
        ])
        return row
    }

    @objc private func disconnect(_ sender: NSButton) {
        guard let address = sender.identifier?.rawValue else { return }
        sender.isEnabled = false
        sender.title = localizedString("Processing")
        BluetoothBatteryMonitor.shared.disconnect(address: address) { [weak self] _ in
            sender.isEnabled = true
            sender.title = localizedString("Disconnect")
            BluetoothBatteryMonitor.shared.refresh()
            self?.reloadDevices()
        }
    }
}
