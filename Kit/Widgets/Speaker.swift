//
//  Speaker.swift
//  Kit
//
//  Speaker symbol widget. The body is filled from the bottom up to the
//  current output volume; a diagonal bar is shown while muted.
//
//  Copyright © 2026 Serhiy Mytrovtsiy. All rights reserved.
//

import Cocoa
import CoreAudio

/// Output volume of the default output device, pushed on change. Also the
/// control point for every volume UI (slider, scroll wheel, mute).
public final class SystemVolumeMonitor {
    public static let shared = SystemVolumeMonitor()

    public struct Value: Equatable {
        public var level: Double
        public var muted: Bool
    }

    public private(set) var value = Value(level: 0, muted: false)
    private var observers: [NSObjectProtocol] = []

    private var deviceID: AudioObjectID = 0
    private var deviceListener: AudioObjectPropertyListenerBlock? = nil
    private var started = false

    private init() {}

    /// Subscribes to volume changes. Returns a token for `removeObserver`.
    @discardableResult
    public func observe(_ handler: @escaping () -> Void) -> NSObjectProtocol {
        let token = NotificationCenter.default.addObserver(forName: Self.changed, object: nil, queue: .main) { _ in
            handler()
        }
        self.observers.append(token)
        self.start()
        DispatchQueue.main.async { handler() }
        return token
    }

    public func removeObserver(_ token: NSObjectProtocol) {
        NotificationCenter.default.removeObserver(token)
        self.observers.removeAll(where: { $0 === token })
    }

    public static let changed = Notification.Name("eu.exelban.Stats.SystemVolumeChanged")

    public func start() {
        guard !self.started else { return }
        self.started = true

        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let handler: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.rebind()
        }
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, handler)
        self.rebind()
    }

    /// Sets the output volume (0...1); un-mutes when muted.
    public func setLevel(_ level: Double) {
        let deviceID = self.currentDevice()
        guard deviceID != 0 else { return }
        if Self.readMute(deviceID: deviceID) {
            Self.setMute(deviceID: deviceID, muted: false)
        }
        Self.writeVolume(deviceID: deviceID, level: min(max(level, 0), 1))
        self.update()
    }

    public func setMuted(_ muted: Bool) {
        let deviceID = self.currentDevice()
        guard deviceID != 0 else { return }
        Self.setMute(deviceID: deviceID, muted: muted)
        self.update()
    }

    private func currentDevice() -> AudioObjectID {
        if self.deviceID != 0 { return self.deviceID }
        self.rebind()
        return self.deviceID
    }

    private func rebind() {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID: AudioObjectID = 0
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID) == noErr, deviceID != 0 else {
            return
        }

        if let listener = self.deviceListener, self.deviceID != 0 {
            for selector in [kAudioDevicePropertyVolumeScalar, kAudioDevicePropertyMute] {
                var address = AudioObjectPropertyAddress(
                    mSelector: selector,
                    mScope: kAudioDevicePropertyScopeOutput,
                    mElement: kAudioObjectPropertyElementMain
                )
                AudioObjectRemovePropertyListenerBlock(self.deviceID, &address, .main, listener)
            }
        }

        self.deviceID = deviceID
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.update()
        }
        self.deviceListener = listener
        for selector in [kAudioDevicePropertyVolumeScalar, kAudioDevicePropertyMute] {
            var address = AudioObjectPropertyAddress(
                mSelector: selector,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectAddPropertyListenerBlock(deviceID, &address, .main, listener)
        }
        self.update()
    }

    private func update() {
        let level = Self.readVolume(deviceID: self.deviceID)
        let muted = Self.readMute(deviceID: self.deviceID)
        let value = Value(level: level, muted: muted)
        guard value != self.value else { return }
        self.value = value
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    private static func readVolume(deviceID: AudioObjectID) -> Double {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var scalar: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        if AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &scalar) == noErr {
            return Double(min(max(scalar, 0), 1))
        }
        // no master channel: average the first two channels
        var sum: Float32 = 0
        var count: Float32 = 0
        for channel in [UInt32(1), 2] {
            var size = UInt32(MemoryLayout<Float32>.size)
            address.mElement = channel
            if AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &scalar) == noErr {
                sum += scalar
                count += 1
            }
        }
        return count == 0 ? 0 : Double(min(max(sum / count, 0), 1))
    }

    private static func readMute(deviceID: AudioObjectID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var muted: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &muted) == noErr else {
            return false
        }
        return muted != 0
    }

    private static func writeVolume(deviceID: AudioObjectID, level: Double) {
        var scalar = Float32(level)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectSetPropertyData(deviceID, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &scalar) == noErr {
            return
        }
        // no master channel: set the first two channels
        for channel in [UInt32(1), 2] {
            address.mElement = channel
            AudioObjectSetPropertyData(deviceID, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &scalar)
        }
    }

    private static func setMute(deviceID: AudioObjectID, muted: Bool) {
        var value: UInt32 = muted ? 1 : 0
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectSetPropertyData(deviceID, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value)
    }
}

/// Trio's volume-change tick. CoreAudio writes are not one of the system paths
/// that plays the "Play feedback when volume is changed" sound, so Stats has to
/// play the bundled tick itself, gated on the same global preference and
/// throttled like the system's repeated beep.
public final class VolumeFeedbackPlayer {
    public static let shared = VolumeFeedbackPlayer()

    private static let preferenceKey = "com.apple.sound.beep.feedback"
    private static let minimumInterval: TimeInterval = 0.1

    private var sound: NSSound?
    private var lastPlayedAt: TimeInterval = -Double.infinity

    public func playIfEnabled() {
        let stored = UserDefaults.standard.object(forKey: Self.preferenceKey)
        let enabled: Bool = {
            guard let stored else { return true }
            return (stored as? NSNumber)?.boolValue ?? true
        }()
        guard enabled else { return }

        let now = ProcessInfo.processInfo.systemUptime
        guard now - self.lastPlayedAt >= Self.minimumInterval else { return }
        self.lastPlayedAt = now

        if self.sound == nil, let url = Bundle.main.url(forResource: "VolumeFeedback", withExtension: "wav") {
            self.sound = NSSound(contentsOf: url, byReference: true)
        }
        guard let sound = self.sound else { return }
        sound.stop()
        sound.play()
    }
}

public class SpeakerWidget: WidgetWrapper {
    public struct State: Equatable {
        public var level: Double
        public var muted: Bool

        public init(level: Double, muted: Bool) {
            self.level = min(max(level, 0), 1)
            self.muted = muted
        }
    }

    private var state: State = State(level: 0, muted: false)
    private var observer: NSObjectProtocol? = nil

    public init(title: String, preview: Bool = false) {
        super.init(.speaker, title: title, frame: CGRect(
            x: 0,
            y: Constants.Widget.margin.y,
            width: 15 + (2*Constants.Widget.margin.x),
            height: Constants.Widget.height - (2*Constants.Widget.margin.y)
        ))

        if preview {
            self.state = State(level: 0.62, muted: false)
        } else {
            self.observer = SystemVolumeMonitor.shared.observe({ [weak self] in
                guard let self else { return }
                self.apply(State(level: SystemVolumeMonitor.shared.value.level, muted: SystemVolumeMonitor.shared.value.muted))
            })
        }
    }

    required public init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        if let observer = self.observer {
            SystemVolumeMonitor.shared.removeObserver(observer)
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

    /// Current system output volume (starts monitoring on first access).
    public static var currentVolume: State {
        let monitor = SystemVolumeMonitor.shared
        monitor.start()
        return State(level: monitor.value.level, muted: monitor.value.muted)
    }

    public override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        let side = min(self.bounds.height, 16)
        let lineWidth: CGFloat = 1.1
        let midY = self.bounds.height/2
        let originX = (self.bounds.width - 0.80 * side)/2
        let x0 = originX + 0.03 * side
        let x1 = originX + 0.30 * side
        let x2 = originX + 0.56 * side

        let color = NSColor.labelColor

        let body = NSBezierPath()
        body.move(to: CGPoint(x: x0, y: midY - 0.20 * side))
        body.line(to: CGPoint(x: x1, y: midY - 0.20 * side))
        body.line(to: CGPoint(x: x2, y: midY - 0.42 * side))
        body.line(to: CGPoint(x: x2, y: midY + 0.42 * side))
        body.line(to: CGPoint(x: x1, y: midY + 0.20 * side))
        body.line(to: CGPoint(x: x0, y: midY + 0.20 * side))
        body.close()

        // fill of the body grows with the volume
        NSGraphicsContext.saveGraphicsState()
        body.addClip()
        NSColor.labelColor.withAlphaComponent(0.18).setFill()
        body.fill()
        let level = self.state.muted ? 0 : self.state.level
        let fillHeight = 0.84 * side * CGFloat(level)
        color.setFill()
        NSRect(x: x0, y: midY - 0.42 * side, width: x2 - x0, height: fillHeight).fill()
        NSGraphicsContext.restoreGraphicsState()

        body.lineWidth = lineWidth
        body.lineJoinStyle = .round
        color.setStroke()
        body.stroke()

        if self.state.muted {
            let slash = NSBezierPath()
            slash.lineWidth = lineWidth
            slash.lineCapStyle = .round
            slash.move(to: CGPoint(x: x2 + 0.04 * side, y: midY + 0.24 * side))
            slash.line(to: CGPoint(x: x2 + 0.24 * side, y: midY - 0.24 * side))
            color.setStroke()
            slash.stroke()
        } else {
            let waves = self.state.level <= 0 ? 0 : (self.state.level < 0.5 ? 1 : 2)
            for (i, radius) in [0.26 * side, 0.44 * side].enumerated() where i < waves {
                let arc = NSBezierPath()
                arc.lineWidth = lineWidth
                arc.lineCapStyle = .round
                arc.appendArc(
                    withCenter: CGPoint(x: x1, y: midY),
                    radius: radius,
                    startAngle: -40,
                    endAngle: 40,
                    clockwise: false
                )
                color.setStroke()
                arc.stroke()
            }
        }
    }
}
