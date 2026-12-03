//
//  widget.swift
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

// scroll wheel support on the menu bar widgets to adjust the system volume
extension Audio {
    internal func setupScrollMonitor() {
        self.scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, self.enabled, self.scrollAdjust else { return event }
            guard let window = event.window, let contentView = window.contentView else { return event }

            let point = contentView.convert(event.locationInWindow, from: nil)
            guard let view = contentView.hitTest(point) else { return event }

            var current: NSView? = view
            while let v = current {
                if let widget = v as? WidgetWrapper, widget.title == self.name {
                    self.scrollVolume(event)
                    return nil
                }
                current = v.superview
            }
            return event
        }
    }

    private func scrollVolume(_ event: NSEvent) {
        guard let device = AudioReader.defaultOutputDevice() else { return }

        let step: CGFloat = event.hasPreciseScrollingDeltas ? 0.02 : 0.05
        let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.deltaY
        guard delta != 0 else { return }

        let volume = AudioReader.volume(device)
        var newVolume = volume + (delta > 0 ? Double(step) : -Double(step))
        newVolume = min(max(newVolume, 0), 1)

        if AudioReader.isMuted(device) {
            AudioReader.setMuted(device, false)
        }
        AudioReader.setVolume(device, newVolume)
    }
}
