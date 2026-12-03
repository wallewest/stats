//
//  readers.swift
//  Audio
//
//  Created by Serhiy Mytrovtsiy on 27/11/2026
//  Using Swift 5.0
//  Running on macOS 13.2
//
//  Copyright © 2026 Serhiy Mytrovtsiy. All rights reserved.
//

import Foundation
import CoreAudio
import Kit

internal class AudioReader: Reader<Audio_Value> {
    private let title: String = ModuleType.audio.stringValue

    private let stateQueue = DispatchQueue(label: "eu.exelban.Stats.Audio.state", qos: .utility)
    private var observedDevice: AudioDeviceID = 0
    private var defaultListenerInstalled: Bool = false

    public override func setup() {
        self.installDefaultDeviceListener()
        self.observeCurrentDevice()
    }

    public override func read() {
        let device = AudioReader.defaultOutputDevice()
        self.reobserve(device)

        let value = Audio_Value(
            volume: device.map { AudioReader.volume($0) } ?? 0,
            muted: device.map { AudioReader.isMuted($0) } ?? false,
            device: device.flatMap { AudioReader.deviceName($0) }
        )
        self.callback(value)
    }

    public override func terminate() {
        self.removeDeviceListener(self.observedDevice)
        self.removeDefaultDeviceListener()
        self.stateQueue.sync {
            self.observedDevice = 0
            self.defaultListenerInstalled = false
        }
    }

    // called by the CoreAudio listeners when the volume, the mute state or the device changes
    internal func refresh() {
        self.read()
    }

    // MARK: - listeners

    private func installDefaultDeviceListener() {
        self.stateQueue.sync {
            guard !self.defaultListenerInstalled else { return }
            self.defaultListenerInstalled = true
        }

        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            .main
        ) { [weak self] _, _ in
            guard let self else { return }
            DispatchQueue.global(qos: .utility).async {
                self.refresh()
            }
        }
    }

    private func removeDefaultDeviceListener() {
        self.stateQueue.sync {
            guard self.defaultListenerInstalled else { return }
            self.defaultListenerInstalled = false
        }

        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectRemovePropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            .main
        ) { [weak self] _, _ in
            guard let self else { return }
            self.refresh()
        }
    }

    private func observeCurrentDevice() {
        guard let device = AudioReader.defaultOutputDevice() else { return }
        self.addDeviceListener(device)
        self.stateQueue.sync { self.observedDevice = device }
    }

    private func reobserve(_ device: AudioDeviceID?) {
        self.stateQueue.sync {
            guard device != self.observedDevice else { return }
            self.removeDeviceListener(self.observedDevice)
            if let device {
                self.addDeviceListener(device)
            }
            self.observedDevice = device ?? 0
        }
    }

    private func addDeviceListener(_ device: AudioDeviceID) {
        guard device != 0 else { return }
        var volumeAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var muteAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectAddPropertyListenerBlock(device, &volumeAddress, .main) { [weak self] _, _ in
            guard let self else { return }
            DispatchQueue.global(qos: .utility).async {
                self.refresh()
            }
        }
        AudioObjectAddPropertyListenerBlock(device, &muteAddress, .main) { [weak self] _, _ in
            guard let self else { return }
            DispatchQueue.global(qos: .utility).async {
                self.refresh()
            }
        }
    }

    private func removeDeviceListener(_ device: AudioDeviceID) {
        guard device != 0 else { return }
        var volumeAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var muteAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectRemovePropertyListenerBlock(device, &volumeAddress, .main) { [weak self] _, _ in
            guard let self else { return }
            self.refresh()
        }
        AudioObjectRemovePropertyListenerBlock(device, &muteAddress, .main) { [weak self] _, _ in
            guard let self else { return }
            self.refresh()
        }
    }

    // MARK: - CoreAudio helpers

    internal static func defaultOutputDevice() -> AudioDeviceID? {
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID)
        guard status == noErr, deviceID != 0 else { return nil }
        return deviceID
    }

    internal static func deviceName(_ device: AudioDeviceID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var name: CFString? = nil
        var size = UInt32(MemoryLayout<CFString?>.size)
        let status = withUnsafeMutablePointer(to: &name) { ptr in
            ptr.withMemoryRebound(to: UnsafeMutableRawPointer?.self, capacity: 1) { raw in
                AudioObjectGetPropertyData(device, &address, 0, nil, &size, raw)
            }
        }
        guard status == noErr, let value = name else { return nil }
        return value as String
    }

    internal static func volume(_ device: AudioDeviceID) -> Double {
        if let master = AudioReader.volumeScalar(device, element: 0) {
            return Double(master)
        }

        var values: [Float32] = []
        let count = AudioReader.scalarChannelCount(device)
        for i in 0..<count {
            if let value = AudioReader.volumeScalar(device, element: UInt32(i)) {
                values.append(value)
            }
        }
        guard !values.isEmpty else { return 0 }
        return Double(values.reduce(0, +) / Float32(values.count))
    }

    internal static func setVolume(_ device: AudioDeviceID, _ value: Double) {
        let scalar = Float32(max(0, min(value, 1)))
        var size = UInt32(MemoryLayout<Float32>.size)

        let count = AudioReader.scalarChannelCount(device)
        guard count > 0 else {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: kAudioObjectPropertyScopeOutput,
                mElement: 0
            )
            var value = scalar
            AudioObjectSetPropertyData(device, &address, 0, nil, size, &value)
            return
        }

        for i in 0..<count {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: kAudioObjectPropertyScopeOutput,
                mElement: UInt32(i)
            )
            var value = scalar
            AudioObjectSetPropertyData(device, &address, 0, nil, size, &value)
        }
    }

    internal static func isMuted(_ device: AudioDeviceID) -> Bool {
        if let muted = AudioReader.muteState(device, element: 0) {
            return muted
        }

        let count = AudioReader.scalarChannelCount(device)
        for i in 0..<count {
            if let muted = AudioReader.muteState(device, element: UInt32(i)), muted {
                return true
            }
        }
        return false
    }

    internal static func setMuted(_ device: AudioDeviceID, _ state: Bool) {
        let count = max(AudioReader.scalarChannelCount(device), 1)
        for i in 0..<count {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyMute,
                mScope: kAudioObjectPropertyScopeOutput,
                mElement: UInt32(i)
            )
            var value = (state ? 1 : 0) as UInt32
            let size = UInt32(MemoryLayout<UInt32>.size)
            AudioObjectSetPropertyData(device, &address, 0, nil, size, &value)
        }
    }

    private static func volumeScalar(_ device: AudioDeviceID, element: UInt32) -> Float32? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: element
        )
        var value = Float32(0)
        var size = UInt32(MemoryLayout<Float32>.size)
        let status = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value)
        guard status == noErr else { return nil }
        return value
    }

    private static func muteState(_ device: AudioDeviceID, element: UInt32) -> Bool? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: element
        )
        var value = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value)
        guard status == noErr else { return nil }
        return value != 0
    }

    private static func scalarChannelCount(_ device: AudioDeviceID) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementWildcard
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        return Int(size) / MemoryLayout<Float32>.size
    }
}
