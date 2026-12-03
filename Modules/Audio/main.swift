//
//  main.swift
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

public struct Audio_Value: Codable {
    public var volume: Double
    public var muted: Bool
    public var device: String?

    public init(volume: Double, muted: Bool, device: String?) {
        self.volume = volume
        self.muted = muted
        self.device = device
    }
}

public class Audio: Module {
    private let popupView: Popup
    private let settingsView: Settings

    internal var reader: AudioReader?
    internal var scrollMonitor: Any? = nil

    internal var scrollAdjust: Bool {
        get { Store.shared.bool(key: "Audio_scrollAdjust", defaultValue: true) }
        set { Store.shared.set(key: "Audio_scrollAdjust", value: newValue) }
    }

    public init() {
        self.popupView = Popup(.audio)
        self.settingsView = Settings(.audio)

        super.init(
            moduleType: .audio,
            popup: self.popupView,
            settings: self.settingsView
        )
        guard self.available else { return }

        self.reader = AudioReader(.audio) { [weak self] value in
            self?.callback(value)
        }

        self.settingsView.callback = { [weak self] in
            guard let self, self.enabled, let reader = self.reader else { return }
            reader.stop()
            reader.start()
        }
        self.settingsView.setInterval = { [weak self] value in
            self?.reader?.setInterval(value)
        }

        self.setReaders([self.reader])
        self.setupScrollMonitor()
    }

    deinit {
        if let monitor = self.scrollMonitor {
            NSEvent.removeMonitor(monitor)
            self.scrollMonitor = nil
        }
    }

    private func callback(_ value: Audio_Value?) {
        guard let value else { return }

        DispatchQueue.main.async(execute: {
            self.popupView.callback(value)
        })

        let displayType = Store.shared.string(key: "\(self.name)_displayType", defaultValue: "text")
        let text = displayType == "text" ? "\(Int((value.volume*100).rounded()))%" : ""

        self.menuBar.widgets.filter{ $0.isActive }.forEach { (w: SWidget) in
            switch w.item {
            case let widget as TextWidget: widget.setValue(text)
            default: break
            }
        }
    }
}
