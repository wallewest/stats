//
//  popup.swift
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

internal class Popup: PopupWrapper {
    private var value: Audio_Value? = nil
    private let cache = PopupCache<Audio_Value>()
    private var volumeObserver: NSObjectProtocol? = nil

    private let deviceField: NSTextField = TextView()
    private let volumeField: NSTextField = TextView()
    private let slider: NSSlider = NSSlider(value: 0, minValue: 0, maxValue: 100, target: nil, action: nil)
    private let muteButton: NSButton = NSButton()

    public init(_ module: ModuleType) {
        super.init(module, frame: NSRect(x: 0, y: 0, width: Constants.Popup.width, height: 0))

        self.orientation = .vertical
        self.spacing = Constants.Popup.margins
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func loadContent() {
        let container: NSStackView = NSStackView()
        container.orientation = .vertical
        container.spacing = Constants.Popup.margins
        container.edgeInsets = NSEdgeInsets(
            top: Constants.Popup.margins,
            left: Constants.Popup.margins,
            bottom: Constants.Popup.margins,
            right: Constants.Popup.margins
        )

        let titleRow: NSStackView = NSStackView()
        titleRow.orientation = .horizontal
        titleRow.distribution = .fill
        titleRow.spacing = Constants.Popup.margins

        self.deviceField.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        self.deviceField.textColor = .tertiaryLabelColor
        self.deviceField.cell?.truncatesLastVisibleLine = true
        self.deviceField.stringValue = localizedString("No output device")

        self.volumeField.font = NSFont.systemFont(ofSize: 12, weight: .regular)
        self.volumeField.textColor = .secondaryLabelColor
        self.volumeField.alignment = .trailing
        self.volumeField.stringValue = ""

        titleRow.addArrangedSubview(self.deviceField)
        titleRow.addArrangedSubview(NSView())
        titleRow.addArrangedSubview(self.volumeField)

        let controlRow: NSStackView = NSStackView()
        controlRow.orientation = .horizontal
        controlRow.distribution = .fill
        controlRow.spacing = Constants.Popup.margins

        self.muteButton.bezelStyle = .rounded
        self.muteButton.image = iconFromSymbol(name: "speaker.slash.fill", scale: .medium)
        self.muteButton.imagePosition = .imageOnly
        self.muteButton.action = #selector(self.toggleMute)
        self.muteButton.target = self
        self.muteButton.toolTip = localizedString("Mute")
        self.muteButton.focusRingType = .none
        self.muteButton.widthAnchor.constraint(equalToConstant: 27).isActive = true
        self.muteButton.heightAnchor.constraint(equalToConstant: 27).isActive = true

        self.slider.isContinuous = true
        self.slider.controlSize = .small
        self.slider.action = #selector(self.changeVolume)
        self.slider.target = self
        self.slider.setContentHuggingPriority(.defaultLow, for: .horizontal)

        controlRow.addArrangedSubview(self.muteButton)
        controlRow.addArrangedSubview(self.slider)

        container.addArrangedSubview(titleRow)
        container.addArrangedSubview(controlRow)
        // the rows are in the hierarchy: the width constraints can be activated
        titleRow.widthAnchor.constraint(equalTo: container.widthAnchor).isActive = true
        controlRow.widthAnchor.constraint(equalTo: container.widthAnchor).isActive = true

        self.addArrangedSubview(container)
        self.recalculateHeight()

        // Bind directly to the system output volume so the slider, readout and
        // mute button always mirror what the system is doing (including changes
        // made from outside Stats). Replaces the reader-driven render below.
        self.volumeObserver = SystemVolumeMonitor.shared.observe({ [weak self] in
            self?.applySystemVolume()
        })
    }

    public override func unloadContent() {
        self.value = nil
        if let observer = self.volumeObserver {
            SystemVolumeMonitor.shared.removeObserver(observer)
            self.volumeObserver = nil
        }
    }

    internal func callback(_ value: Audio_Value) {
        self.value = value
        self.apply(value, to: self.cache, render: self.render)
    }

    private func render(_ value: Audio_Value) {
        defer { self.recalculateHeight() }

        self.deviceField.stringValue = value.device ?? localizedString("No output device")
        self.applySystemVolume()
    }

    // Mirror the live system output volume (the same source the combined
    // detail panel uses), so the popup stays in sync even when the change is
    // made outside Stats. The icon shows the current state: a slashed speaker
    // when muted, a speaker with waves otherwise.
    private func applySystemVolume() {
        let system = SystemVolumeMonitor.shared.value
        self.volumeField.stringValue = system.muted
            ? localizedString("Muted")
            : "\(Int((system.level*100).rounded()))%"
        self.slider.doubleValue = system.level * 100
        self.slider.isEnabled = !system.muted
        self.muteButton.image = iconFromSymbol(
            name: system.muted ? "speaker.slash.fill" : "speaker.wave.1.fill",
            scale: .medium
        )
        self.muteButton.toolTip = localizedString(system.muted ? "Unmute" : "Mute")
    }

    private func recalculateHeight() {
        let h = self.arrangedSubviews.map({ $0.fittingSize.height + self.spacing }).reduce(0, +) - self.spacing
        if h > 0 && self.frame.size.height != h {
            self.setFrameSize(NSSize(width: self.frame.width, height: h))
            self.sizeCallback?(self.frame.size)
        }
    }

    @objc private func changeVolume(_ sender: NSSlider) {
        SystemVolumeMonitor.shared.setLevel(sender.doubleValue / 100)
        VolumeFeedbackPlayer.shared.playIfEnabled()
    }

    @objc private func toggleMute(_ sender: NSButton) {
        SystemVolumeMonitor.shared.setMuted(!SystemVolumeMonitor.shared.value.muted)
    }
}
