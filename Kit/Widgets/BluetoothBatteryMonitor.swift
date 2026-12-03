//
//  BluetoothBatteryMonitor.swift
//  Kit
//
//  Shared monitor of connected Bluetooth devices and their battery levels.
//  Used by the Bluetooth ring widget. Levels come from the HID registry
//  (Apple accessories) or the BLE battery service (0x180F / 0x2A19).
//
//  Copyright © 2026 Serhiy Mytrovtsiy. All rights reserved.
//

import Cocoa
import CoreAudio
import CoreBluetooth
import Darwin
import IOBluetooth

public struct BluetoothDeviceInfo: Equatable {
    public let address: String
    public let name: String
    public let symbol: String
    /// 0...1, nil when the level is unknown
    public var level: Double?
}

/// Trio's output-device icon classification, shared by the audio device list,
/// the Bluetooth device rows and the arc device pickers. The rule set is the
/// same for every surface: product families first, then the name, then the
/// CoreAudio transport/data source. Unknown Bluetooth audio stays a speaker
/// only when its name says so; otherwise Trio's generic default is headphones.
public enum StatsAudioDeviceIcon {
    private static let builtInTransport: UInt32 = kAudioDeviceTransportTypeBuiltIn
    private static let bluetoothTransport: UInt32 = kAudioDeviceTransportTypeBluetooth
    private static let bluetoothLETransport: UInt32 = kAudioDeviceTransportTypeBluetoothLE
    private static let hdmiTransport: UInt32 = kAudioDeviceTransportTypeHDMI
    private static let displayPortTransport: UInt32 = kAudioDeviceTransportTypeDisplayPort
    private static let airPlayTransport: UInt32 = kAudioDeviceTransportTypeAirPlay

    private static func fourCC(_ code: String) -> UInt32 {
        code.utf8.reduce(0) { ($0 << 8) | UInt32($1) }
    }

    private static let headphoneSource = fourCC("hdpn")
    /// Picks the first symbol available on this macOS release, with a final
    /// system-visible fallback so a row never renders blank.
    public static func resolve(_ candidates: [String]) -> String {
        for name in candidates where NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil {
            return name
        }
        return candidates.last ?? "hifispeaker.fill"
    }

    public static func symbol(
        forName name: String?,
        transport: UInt32? = nil,
        dataSource: UInt32? = nil
    ) -> String {
        let text = (name ?? "").lowercased()

        // Apple and Beats families are identified by name the same way Trio
        // identifies them when no product ID is available.
        if text.contains("airpods pro") { return resolve(["airpods.pro", "airpodspro", "headphones"]) }
        if text.contains("airpods max") { return resolve(["airpodsmax", "airpods.max", "headphones"]) }
        if text.contains("airpods") { return resolve(["airpods", "headphones"]) }
        if text.contains("homepod mini") || text.contains("homepodmini") {
            return resolve(["homepodmini", "homepod.mini", "homepod", "hifispeaker.fill"])
        }
        if text.contains("homepod") { return resolve(["homepod", "hifispeaker.fill"]) }
        if text.contains("apple tv") || text.contains("appletv") { return resolve(["appletv", "display"]) }
        if text.contains("beats pill") { return resolve(["beats.pill", "beats.headphones", "headphones"]) }
        if text.contains("beats") { return resolve(["beats.headphones", "headphones"]) }

        if containsHeadphoneWord(text) { return "headphones" }

        if transport == builtInTransport {
            if dataSource == headphoneSource { return "headphones" }
            return builtInSpeakerSymbol()
        }

        if containsDisplayWord(text) || transport == hdmiTransport || transport == displayPortTransport {
            return "display"
        }
        if text.contains("airplay") || transport == airPlayTransport {
            return resolve(["airplayaudio", "hifispeaker.fill"])
        }
        if containsSpeakerWord(text) { return resolve(["hifispeaker.fill", "hifispeaker"]) }

        // Trio's Bluetooth fallback is headphones; a speaker name has already
        // been caught above, so an unnamed audio device does not claim to be a
        // built-in speaker.
        if transport == bluetoothTransport || transport == bluetoothLETransport { return "headphones" }
        return resolve(["hifispeaker.fill", "hifispeaker"])
    }

    /// IOBluetooth reports a class-of-device before a name is available. The
    /// audio major class is not enough to tell a speaker from headphones, so
    /// the name is consulted first and the class only supplies the fallback.
    public static func bluetoothSymbol(name: String, classOfDevice: UInt32?) -> String? {
        let text = name.lowercased()
        if containsHeadphoneWord(text) { return "headphones" }
        if containsSpeakerWord(text) { return resolve(["hifispeaker.fill", "hifispeaker"]) }
        guard let cod = classOfDevice else { return nil }
        let major = (cod >> 8) & 0x1F
        if major == 0x04 { return resolve(["hifispeaker.fill", "hifispeaker"]) }
        return nil
    }

    private static func containsHeadphoneWord(_ text: String) -> Bool {
        let words = ["headphone", "headset", "earbud", "earphone", "earpods", "耳机", "头戴", "耳塞", "听筒"]
        return words.contains { text.contains($0) }
    }

    private static func containsSpeakerWord(_ text: String) -> Bool {
        let words = [
            "speaker", "soundbar", "sound bar", "boombox", "home theater", "subwoofer",
            "soundlink", "sound link", "jbl flip", "jbl charge", "marshall", "bose sound",
            "扬声器", "音响", "音箱", "回音壁"
        ]
        return words.contains { text.contains($0) }
    }

    /// A product name is more specific than a class of device: Bluetooth
    /// speakers regularly report themselves as "Headset" because they use the
    /// A2DP profile, so the name has the final say about the glyph.
    public static func isSpeakerName(_ name: String) -> Bool {
        return containsSpeakerWord(name.lowercased())
    }

    public static func speakerSymbol() -> String {
        return resolve(["hifispeaker.fill", "hifispeaker"])
    }

    private static func containsDisplayWord(_ text: String) -> Bool {
        let words = ["display", "monitor", "hdmi", "显示器", "显示屏", "television", "tv", "电视"]
        return words.contains { text.contains($0) }
    }

    private static func builtInSpeakerSymbol() -> String {
        var size = 0
        guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 0 else {
            return "desktopcomputer"
        }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("hw.model", &buffer, &size, nil, 0) == 0 else { return "desktopcomputer" }
        let model = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self).lowercased()
        if model.hasPrefix("macbook") { return resolve(["laptopcomputer", "macbook", "hifispeaker.fill"]) }
        if model.hasPrefix("macmini") { return resolve(["macmini.gen2", "macmini", "desktopcomputer"]) }
        if model.hasPrefix("macstudio") { return resolve(["macstudio", "desktopcomputer"]) }
        if model.hasPrefix("macpro") { return resolve(["macpro.gen3", "desktopcomputer"]) }
        return "desktopcomputer"
    }
}

public final class BluetoothBatteryMonitor: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    public static let shared = BluetoothBatteryMonitor()
    public static let updated = Notification.Name("eu.exelban.Stats.BluetoothDevicesUpdated")

    public struct Snapshot: Equatable {
        public var powered: Bool
        public var devices: [BluetoothDeviceInfo]
    }

    public private(set) var snapshot = Snapshot(powered: false, devices: [])
    /// Whether macOS grants this app access to Bluetooth. `CBManager.authorization`
    /// is app-wide, so it is already correct when this monitor has not created
    /// its own central manager yet; taking it from `central.authorization` would
    /// stay `.notDetermined` forever in that case and hide a denied app.
    /// A denied app is not told "no": every query just returns nothing, which
    /// is why a missing permission looks like an empty (frozen) device list.
    public private(set) var authorization: CBManagerAuthorization = CBManager.authorization

    /// macOS will not answer Bluetooth queries: only System Settings can help.
    public var isDenied: Bool { self.authorization == .denied || self.authorization == .restricted }
    /// The app has never asked. Creating a central manager is what makes macOS
    /// show the permission alert.
    public var isUndetermined: Bool { self.authorization == .notDetermined }

    static let batteryServiceUUID = CBUUID(string: "0x180F")
    static let batteryCharacteristicUUID = CBUUID(string: "0x2A19")

    private var timer: Timer? = nil
    private var authorizationWatch: Timer? = nil
    private let queue = DispatchQueue(label: "eu.exelban.Stats.BluetoothBatteryMonitor", qos: .utility)
    private var central: CBCentralManager? = nil
    private var bleLevels: [UUID: Int] = [:]
    private var bleCharacteristics: [UUID: CBCharacteristic] = [:]
    private var initialized: Set<UUID> = []
    /// Battery service UUIDs subscribed so far.
    private var observers: [NSObjectProtocol] = []
    private var accessories: [String: (level: Double, category: String)] = [:]
    private var accessoriesFetched: Date? = nil
    /// Device types from `system_profiler SPBluetoothDataType` ("Mouse",
    /// "Keyboard", ...), cached for 10 seconds, keyed by address and by name.
    private var minorTypesByAddress: [String: String] = [:]
    private var minorTypesByName: [String: String] = [:]
    private var minorTypesFetched: Date? = nil
    /// Number of refresh requests received (the self-test checks that a disconnect triggers one).
    public private(set) var refreshRequests: Int = 0
    /// Durations of the system calls of the last refresh (diagnostics).
    public private(set) var lastRefreshTimings: [String] = []

    private let lock = NSLock()

    // Posted by IOBluetooth when a device connects/disconnects or the controller power changes
    public static let connectNotification = Notification.Name("IOBluetoothDeviceConnected")
    public static let disconnectNotification = Notification.Name("IOBluetoothDeviceDisconnected")
    public static let powerOnNotification = Notification.Name("IOBluetoothHostControllerPoweredOn")
    public static let powerOffNotification = Notification.Name("IOBluetoothHostControllerPoweredOff")

    /// Names of the IOBluetooth notifications the monitor reacts to.
    public static var observedNotifications: [Notification.Name] {
        [connectNotification, disconnectNotification, powerOnNotification, powerOffNotification]
    }

    private override init() {
        super.init()
    }

    /// Starts polling (2s) and BLE battery reads. Idempotent, call on the main thread.
    /// Creating the central manager here is also what makes macOS raise the
    /// Bluetooth permission alert the first time.
    public func start() {
        if self.timer != nil { return }
        self.central = CBCentralManager(delegate: self, queue: nil)
        self.timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true, block: { [weak self] _ in
            self?.refresh()
        })
        // a connect/disconnect is reflected without waiting for the next poll
        for name in [Self.connectNotification, Self.disconnectNotification, Self.powerOnNotification, Self.powerOffNotification] {
            self.observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.refresh()
                // the connection state settles a moment after the notification
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                    self?.refresh()
                }
            })
        }
        self.refresh()
    }

    /// Pulls the app-wide permission again (the user may have flipped it in
    /// System Settings while Stats was running) and asks for it when the app
    /// has never done so. Main thread.
    public func syncAuthorization(requestIfNeeded: Bool = false) {
        if requestIfNeeded && self.isUndetermined && self.central == nil {
            // Stats is a menu bar extra (LSUIElement): without activating it
            // the permission alert is raised behind every other window and
            // looks like nothing happened at all
            NSApp.activate(ignoringOtherApps: true)
            // building a manager is the request itself; the alert follows
            self.central = CBCentralManager(delegate: self, queue: nil)
            self.watchAuthorization()
        }
        let current = CBManager.authorization
        guard current != self.authorization else { return }
        self.authorization = current
        NotificationCenter.default.post(name: Self.updated, object: nil)
        guard current == .allowedAlways else { return }
        // A manager built while the app was still unauthorized stays in
        // `.unauthorized` after the user answers the alert: it has to be
        // replaced, otherwise BLE levels only come back on the next launch.
        if let old = self.central {
            old.delegate = nil
            self.central = nil
        }
        self.central = CBCentralManager(delegate: self, queue: nil)
        self.initialized.removeAll()
        self.bleCharacteristics.removeAll()
        self.refresh()
    }

    /// The alert is answered out of band: poll for a while after asking, so a
    /// grant fills the panel without the user relaunching or reopening it.
    private func watchAuthorization() {
        self.authorizationWatch?.invalidate()
        let deadline = Date().addingTimeInterval(30)
        self.authorizationWatch = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] timer in
            guard let self else {
                timer.invalidate()
                return
            }
            self.syncAuthorization()
            guard self.isUndetermined && Date() < deadline else {
                timer.invalidate()
                self.authorizationWatch = nil
                self.refresh()
                return
            }
        }
    }

    public func refresh() {
        // read the permission before touching IOBluetooth: without it every
        // query waits on / returns nothing, which reads as a hung panel
        self.syncAuthorization()
        self.lock.lock()
        self.refreshRequests += 1
        self.lock.unlock()
        self.queue.async { [weak self] in
            guard let self else { return }
            var timings: [String] = []
            var clock = Date()
            func mark(_ name: String) {
                let now = Date()
                timings.append("\(name)=\(Int(now.timeIntervalSince(clock) * 1000))ms")
                clock = now
            }

            let controller = IOBluetoothHostController.default()
            mark("controller")
            // a controller that cannot be reached keeps the last known power state
            let powered = controller.map { $0.powerState == kBluetoothHCIPowerStateON } ?? self.snapshot.powered
            mark("power")

            var devices: [BluetoothDeviceInfo] = []
            if powered {
                let hidLevels = self.hidBatteryLevels()
                let accessories = self.accessoryBatteryLevels()
                self.deviceMinorTypes()
                mark("hid")
                let paired = (IOBluetoothDevice.pairedDevices() ?? []).compactMap { $0 as? IOBluetoothDevice }
                mark("paired")
                for device in paired where device.isConnected() {
                    let address = Self.normalize(device.addressString)
                    let name = device.name ?? device.addressString ?? ""
                    let accessory = accessories[name.lowercased()]
                    let level = hidLevels[address] ?? accessory?.level ?? self.bleLevel(for: address)
                    devices.append(BluetoothDeviceInfo(
                        address: address,
                        name: name,
                        symbol: Self.symbolName(for: device),
                        level: level
                    ))
                }
                mark("connected")
            }

            DispatchQueue.main.async(execute: {
                let snapshot = Snapshot(powered: powered, devices: devices)
                self.lastRefreshTimings = timings
                let changed = snapshot != self.snapshot
                self.snapshot = snapshot
                if changed {
                    NotificationCenter.default.post(name: Self.updated, object: nil)
                }
                self.readBleLevels()
            })
        }
    }

    // MARK: - HID (keyboard, mouse, trackpad, ...)

    private func hidBatteryLevels() -> [String: Double] {
        guard let ioDevices = fetchIOService("AppleDeviceManagementHIDEventService") else {
            return [:]
        }

        var levels: [String: Double] = [:]
        ioDevices.filter { $0.object(forKey: "BluetoothDevice") as? Bool == true }.forEach { (d: NSDictionary) in
            guard let percent = d.object(forKey: "BatteryPercent") as? Int else { return }

            var address: String = ""
            if let addr = d.object(forKey: "DeviceAddress") as? String, !addr.isEmpty {
                address = addr
            } else if let addr = d.object(forKey: "SerialNumber") as? String, !addr.isEmpty {
                address = addr
            } else if let data = d.object(forKey: "BD_ADDR") as? Data, let addr = String(data: data, encoding: .utf8), !addr.isEmpty {
                address = addr
            }

            let normalized = Self.normalize(address)
            if !normalized.isEmpty {
                levels[normalized] = Double(min(max(percent, 0), 100)) / 100
            }
        }
        return levels
    }

    // Battery levels macOS reports for connected accessories through `pmset -g accps`.
    // Keyed by the lowercased device name, cached for 10 seconds.
    private func accessoryBatteryLevels() -> [String: (level: Double, category: String)] {
        if let fetched = self.accessoriesFetched, Date().timeIntervalSince(fetched) < 10 {
            return self.accessories
        }
        var result: [String: (level: Double, category: String)] = [:]
        if let res = process(path: "/usr/bin/pmset", arguments: ["-g", "accps", "-xml"], timeout: 10) {
            let plists = res.components(separatedBy: "<?xml")
                .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                .compactMap { chunk -> [String: Any]? in
                    guard let data = ("<?xml" + chunk).data(using: .utf8) else { return nil }
                    return try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
                }
            for dict in plists {
                guard let name = dict["Name"] as? String,
                      let capacity = dict["Current Capacity"] as? Int else { continue }
                result[name.lowercased()] = (
                    Double(min(max(capacity, 0), 100)) / 100,
                    dict["Accessory Category"] as? String ?? ""
                )
            }
        }
        self.accessories = result
        self.accessoriesFetched = Date()
        return result
    }

    /// SF Symbol for a device: the accessory category (pmset) narrows the glyph, the name fine-tunes it.
    /// Unknown devices draw the radio glyph Trio uses for a device whose class is not reported.
    /// What a device whose class is unknown draws: a radio glyph.
    public static let genericSymbol = "dot.radiowaves.left.and.right"

    public static func symbolName(category: String?, name: String) -> String {
        // The product name is more specific than the category macOS derives
        // from the class of device, so it wins first: a "… Bluetooth Speaker"
        // that reports itself as a headset still gets a speaker glyph.
        if StatsAudioDeviceIcon.isSpeakerName(name) { return StatsAudioDeviceIcon.speakerSymbol() }
        let text = "\((category ?? "").lowercased()) \(name.lowercased())"
        if text.contains("keyboard") || text.contains("键盘") { return "keyboard" }
        if text.contains("trackpad") || text.contains("触控板") { return "rectangle.and.hand.point.up.left" }
        if text.contains("mouse") || text.contains("鼠标") { return "computermouse" }
        if text.contains("gamepad") || text.contains("手柄") { return "gamecontroller" }
        if text.contains("iphone") { return "iphone" }
        if text.contains("ipad") { return "ipad" }
        if text.contains("watch") { return "watch.analog" }
        if text.contains("headset") || text.contains("headphone") || ["airpods", "buds", "head", "ear", "耳机"].contains(where: { text.contains($0) }) {
            return "headphones"
        }
        // Same classification Trio uses for output devices: a Bluetooth
        // speaker is a speaker, an unnamed audio device is not assumed to be a
        // headset, and system sound hardware keeps its machine glyph.
        if text.contains("speaker") || text.contains("音箱") || text.contains("扬声器") || text.contains("audio") {
            return StatsAudioDeviceIcon.symbol(forName: name)
        }
        return Self.genericSymbol
    }

    /// The device type macOS resolved for the device ("Mouse", "Keyboard",
    /// "Trackpad", "Headset", ...) mapped to an SF Symbol.
    public static func symbolName(minorType: String) -> String? {
        switch minorType.lowercased() {
        case "mouse": return "computermouse"
        case "keyboard": return "keyboard"
        case "trackpad": return "rectangle.and.hand.point.up.left"
        case "headset", "headphones", "hands-free device": return "headphones"
        case "speaker": return "hifispeaker.fill"
        case "gamepad", "joystick": return "gamecontroller"
        case "iphone", "smartphone": return "iphone"
        case "ipad", "tablet": return "ipad"
        case "watch", "wearable": return "watch.analog"
        case "desktop", "mac", "laptop", "notebook": return "desktopcomputer"
        default: return nil
        }
    }

    // The device types macOS reports for paired devices (connected and not
    // connected) via `system_profiler SPBluetoothDataType`. It is the only
    // source that knows a BLE mouse from its keyboard-looking class of device
    // (cheap mice report a COD that names both interfaces). Cached 10s.
    private func deviceMinorTypes() -> (byAddress: [String: String], byName: [String: String]) {
        if let fetched = self.minorTypesFetched, Date().timeIntervalSince(fetched) < 10 {
            return (self.minorTypesByAddress, self.minorTypesByName)
        }

        var byAddress: [String: String] = [:]
        var byName: [String: String] = [:]
        if let res = process(path: "/usr/sbin/system_profiler", arguments: ["SPBluetoothDataType", "-json"], timeout: 20),
           let data = res.data(using: .utf8),
           let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let items = (root["SPBluetoothDataType"] as? [[String: Any]])?.first {
            for group in ["device_connected", "device_not_connected"] {
                guard let list = items[group] as? [[String: Any]] else { continue }
                for entry in list {
                    for (name, value) in entry {
                        guard let dict = value as? [String: Any],
                              let minor = dict["device_minorType"] as? String, !minor.isEmpty else { continue }
                        byName[name.lowercased()] = minor
                        if let address = dict["device_address"] as? String {
                            byAddress[Self.normalize(address)] = minor
                        }
                    }
                }
            }
        }

        self.minorTypesByAddress = byAddress
        self.minorTypesByName = byName
        self.minorTypesFetched = Date()
        return (byAddress, byName)
    }

    /// The cached minor type of a device by its name (for the popup rows of
    /// devices that are paired but not connected). Only reads the cache: the
    /// fetch itself runs on the monitor queue during refresh.
    public func cachedMinorType(forName name: String) -> String? {
        return self.minorTypesByName[name.lowercased()]
    }

    public static func symbolName(for device: IOBluetoothDevice) -> String {
        let name = device.name ?? ""
        let address = Self.normalize(device.addressString)
        // 1. an explicit speaker name overrides the generic audio type macOS
        //    reports. Bluetooth speakers use the A2DP profile and are often
        //    classified as "Headset", which would wrongly draw headphones.
        if StatsAudioDeviceIcon.isSpeakerName(name) {
            return StatsAudioDeviceIcon.speakerSymbol()
        }
        // 2. what macOS resolved the device to be (a mouse that also exposes a
        //    HID keyboard interface is still a mouse). Cache only: the fetch
        //    runs on the monitor queue at the start of every refresh.
        let monitor = BluetoothBatteryMonitor.shared
        if let type = monitor.minorTypesByAddress[address] ?? monitor.minorTypesByName[name.lowercased()],
           let symbol = Self.symbolName(minorType: type) {
            return symbol
        }
        // 3. the class of device the device itself reports
        let cod: UInt32 = device.classOfDevice
        if let audioSymbol = StatsAudioDeviceIcon.bluetoothSymbol(name: name, classOfDevice: cod) {
            return audioSymbol
        }
        let major = (cod >> 8) & 0x1F
        let minorCod = cod & 0xFF
        if major != 0 {
            if major == 0x05 {
                if minorCod & 0x80 != 0 { return "computermouse" }
                if minorCod & 0x40 != 0 { return "keyboard" }
            }
            if major == 0x01 { return "desktopcomputer" }
            if major == 0x02 { return "iphone" }
        }
        // 4. the accessory category and the name
        let category = monitor.accessories[name.lowercased()]?.category
        return symbolName(category: category, name: name)
    }

    /// Asks the system to drop the connection of a paired device. The
    /// IOBluetooth call is synchronous and runs away from the main thread.
    public func disconnect(address: String, completion: @escaping (Bool) -> Void) {
        self.queue.async {
            let target = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice])?.first(where: {
                Self.normalize($0.addressString) == Self.normalize(address)
            })
            guard let device = target else {
                DispatchQueue.main.async { completion(false) }
                return
            }
            let result = device.closeConnection()
            self.refresh()
            DispatchQueue.main.async { completion(result == kIOReturnSuccess) }
        }
    }

    static private func normalize(_ address: String) -> String {
        address.replacingOccurrences(of: ":", with: "-").lowercased()
    }

    // MARK: - BLE battery service

    // Device address -> CoreBluetooth UUID, from the cache the system keeps
    private static var addressCache: [String: UUID] {
        guard let cache = UserDefaults(suiteName: "/Library/Preferences/com.apple.Bluetooth"),
              let coreCache = cache.object(forKey: "CoreBluetoothCache") as? [String: [String: Any]] else {
            return [:]
        }
        var result: [String: UUID] = [:]
        for (key, value) in coreCache {
            if let deviceAddress = value["DeviceAddress"] as? String, let uuid = UUID(uuidString: key) {
                result[normalize(deviceAddress)] = uuid
            }
        }
        return result
    }

    private func bleLevel(for address: String) -> Double? {
        guard let uuid = Self.addressCache[address], let level = self.bleLevels[uuid] else { return nil }
        return Double(min(max(level, 0), 100)) / 100
    }

    /// Main thread: reads the battery characteristic of the devices that are
    /// connected over BLE. The monitor never opens a connection by itself.
    private func readBleLevels() {
        guard let central = self.central, central.state == .poweredOn else { return }

        let addresses = self.snapshot.devices.map { $0.address }
        guard !addresses.isEmpty else { return }

        for peripheral in central.retrieveConnectedPeripherals(withServices: [Self.batteryServiceUUID]) {
            guard let address = Self.addressCache.first(where: { $0.value == peripheral.identifier })?.key,
                  addresses.contains(address) else { continue }
            if !self.initialized.contains(peripheral.identifier) {
                self.initialized.insert(peripheral.identifier)
                peripheral.delegate = self
                peripheral.discoverServices([Self.batteryServiceUUID])
            } else if let characteristic = self.bleCharacteristics[peripheral.identifier] {
                peripheral.readValue(for: characteristic)
            }
        }
    }

    // MARK: - CBCentralManagerDelegate / CBPeripheralDelegate

    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let changed = central.authorization != self.authorization
        self.authorization = central.authorization
        if changed {
            NotificationCenter.default.post(name: Self.updated, object: nil)
        }
        guard central.state == .poweredOn else { return }
        self.readBleLevels()
    }


    public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard error == nil,
              let service = peripheral.services?.first(where: { $0.uuid == Self.batteryServiceUUID }) else {
            return
        }
        peripheral.discoverCharacteristics([Self.batteryCharacteristicUUID], for: service)
    }

    public func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard error == nil,
              let characteristic = service.characteristics?.first(where: { $0.uuid == Self.batteryCharacteristicUUID }) else {
            return
        }
        self.bleCharacteristics[peripheral.identifier] = characteristic
        peripheral.readValue(for: characteristic)
    }

    public func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard error == nil, characteristic.uuid == Self.batteryCharacteristicUUID, let level = characteristic.value?.first else {
            return
        }
        self.bleLevels[peripheral.identifier] = Int(level)
        self.refresh()
    }
}
