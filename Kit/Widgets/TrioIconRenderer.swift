// Trio menu-bar icon renderer, ported from Status Trio (origin/main).
// Self-contained AppKit/CoreGraphics rendering of the arc gauge.
import AppKit
import Combine
import CoreGraphics
import CoreText
import Foundation
import ImageIO

// ===== Models/BatteryStatusColors.swift =====

/// One drawable state role that can carry a user-chosen colour.
///
/// This stays separate from `IconColorRole` because `IconColorRole` is the
/// renderer's resolution vocabulary (it also carries `.primary`, `.inactive`
/// and `.bluetooth`, which are not customisable), while this type is the
/// settings-facing identity of a customisable battery state.
enum BatteryStatusColorRole: String, CaseIterable, Hashable, Sendable {
    /// The plain "on battery, not connected to power" state (#357). Defaults to
    /// the system foreground colour so an existing install gains the state
    /// without changing its saved palette.
    case discharging
    /// Actively charging (the battery is gaining charge).
    case charging
    /// Connected to power without charging. Split from `charging` so the two
    /// states can carry independent colours (#389).
    case connected
    case lowPower
    /// High Power Mode's ring colour (#235). Defaults to the system blue so an
    /// existing install gains the state without changing its saved palette.
    case highPower
    case critical
}

/// The colour a user picked for one role.
///
/// `.system` means "use the system semantic colour" and is the default, so an
/// upgrade never changes an existing icon. `.preset` names one of the built-in
/// palettes, which adapts to the menu bar's light/dark appearance by itself.
/// `.custom` stores the colour the picker reported and applies it unchanged to
/// both appearances, apart from the visibility floor.
enum BatteryStatusColorSelection: Equatable, Hashable, Sendable {
    case system
    case preset(BatteryStatusColorPreset)
    case custom(BatteryStatusColorComponents)

    var isSystem: Bool {
        if case .system = self { return true }
        return false
    }
}

/// Built-in alternatives to the system colour.
///
/// The concrete values live in `BatteryStatusColorResolver` so this model layer
/// stays free of AppKit; the raw values are persisted, so they must not change.
enum BatteryStatusColorPreset: String, CaseIterable, Hashable, Sendable {
    case mint
    case sky
    case lavender
    case amber
    case rose
    case slate
}

/// An HSB triple.
///
/// Stored as three components rather than RGB or a hex string so the picker and
/// the persisted value stay in the colour model the user edited. Presets are
/// fixed HSB pairs; a custom colour is mixed in RGB only when the visibility
/// floor needs it.
struct BatteryStatusColorComponents: Equatable, Hashable, Sendable {
    let hue: Double
    let saturation: Double
    let brightness: Double

    init(hue: Double, saturation: Double, brightness: Double) {
        self.hue = Self.clamp(hue)
        self.saturation = Self.clamp(saturation)
        self.brightness = Self.clamp(brightness)
    }

    private static func clamp(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return min(1, max(0, value))
    }
}

/// The per-role custom colour configuration, carried by `BatteryIconOptions`
/// and from there into the scene and the render environment, so the menu bar,
/// the Dock, the popover and every settings preview resolve one shared answer.
struct BatteryStatusColors: Equatable, Hashable, Sendable {
    var discharging: BatteryStatusColorSelection
    var charging: BatteryStatusColorSelection
    var connected: BatteryStatusColorSelection
    var lowPower: BatteryStatusColorSelection
    var highPower: BatteryStatusColorSelection
    var critical: BatteryStatusColorSelection

    init(
        discharging: BatteryStatusColorSelection = .system,
        charging: BatteryStatusColorSelection = .system,
        connected: BatteryStatusColorSelection = .system,
        lowPower: BatteryStatusColorSelection = .system,
        highPower: BatteryStatusColorSelection = .system,
        critical: BatteryStatusColorSelection = .system
    ) {
        self.discharging = discharging
        self.charging = charging
        self.connected = connected
        self.lowPower = lowPower
        self.highPower = highPower
        self.critical = critical
    }

    static let standard = BatteryStatusColors()

    /// Whether any role overrides the system colour. Used by the settings page
    /// to decide if the "follow system" reset is worth offering.
    var hasOverrides: Bool {
        !discharging.isSystem || !charging.isSystem || !connected.isSystem
            || !lowPower.isSystem || !highPower.isSystem || !critical.isSystem
    }

    func selection(for role: BatteryStatusColorRole) -> BatteryStatusColorSelection {
        switch role {
        case .discharging: discharging
        case .charging: charging
        case .connected: connected
        case .lowPower: lowPower
        case .highPower: highPower
        case .critical: critical
        }
    }

}

// MARK: - Persistence

extension BatteryStatusColorSelection {
    /// A compact defaults value. Kept deliberately parseable-by-hand so a
    /// corrupted preference falls back to `.system` instead of trapping.
    var storageValue: String {
        switch self {
        case .system:
            "system"
        case .preset(let preset):
            "preset:\(preset.rawValue)"
        case .custom(let components):
            "custom:\(components.hue),\(components.saturation),\(components.brightness)"
        }
    }

    init(storageValue: String) {
        if storageValue == "system" {
            self = .system
            return
        }
        if storageValue.hasPrefix("preset:"),
           let preset = BatteryStatusColorPreset(rawValue: String(storageValue.dropFirst("preset:".count))) {
            self = .preset(preset)
            return
        }
        if storageValue.hasPrefix("custom:") {
            let parts = storageValue.dropFirst("custom:".count).split(separator: ",")
            if parts.count == 3,
               let hue = Double(parts[0]),
               let saturation = Double(parts[1]),
               let brightness = Double(parts[2]),
               hue.isFinite, saturation.isFinite, brightness.isFinite {
                self = .custom(BatteryStatusColorComponents(
                    hue: hue,
                    saturation: saturation,
                    brightness: brightness
                ))
                return
            }
        }
        self = .system
    }
}


// ===== Models/BatteryStatusShim.swift =====
/// Minimal battery status used by the charging-effect event type. Stats reads
/// battery state from its own readers; this only satisfies the renderer's
/// scenario type so it compiles standalone.
struct TrioBatteryStatus: Equatable, Sendable {
    let rawPercentage: Int?
    let isPresent: Bool
    let isCharging: Bool
    var isCharged: Bool = false
    var isLowPowerMode: Bool = false
    var isConnectedToPower: Bool = false
    static let placeholder = TrioBatteryStatus(
        rawPercentage: 100, isPresent: true, isCharging: false
    )
    var percentage: Int {
        guard isPresent else { return 100 }
        return min(100, max(0, rawPercentage ?? 100))
    }
}


// ===== Models/BatteryTopMarker.swift =====

/// What a battery's top gap shows in a given power state (#315).
///
/// The settings surface offers one choice per state — on battery, charging, and
/// connected-without-charging — so each state can carry its own marker: the
/// level percentage, the lightning bolt, the plug, or nothing. This replaces the
/// older pairing of a "show percentage" toggle and a "charging indicator" toggle
/// plus a "connected without charging" choice, whose interactions were hard to
/// reason about.
enum BatteryTopMarker: String, CaseIterable, Identifiable, Sendable {
    /// The level percentage numerals.
    case percentage
    /// The lightning bolt.
    case bolt
    /// The plug.
    case plug
    /// Nothing: the top gap closes.
    case hidden

    var id: Self { self }

    /// On battery the Mac is not on power, so a bolt or plug would be a lie: only
    /// the percentage or nothing is offered.
    static let onBatteryOptions: [BatteryTopMarker] = [.percentage, .hidden]
    /// Charging and connected states can carry any of the four markers.
    static let onPowerOptions: [BatteryTopMarker] = [.percentage, .bolt, .plug, .hidden]
    /// A battery-less Mac only has a decorative plug or bolt, or nothing.
    static let noBatteryOptions: [BatteryTopMarker] = [.plug, .bolt, .hidden]
}


// ===== Models/BluetoothIconColorSelection.swift =====

/// How the middle Bluetooth glyph is coloured (#275).
///
/// `.systemBlue` keeps the historical Bluetooth blue. `.primary` follows the
/// menu bar's adaptive label colour (black on light bars, white on dark ones).
/// `.custom` stores the colour the picker reported. The stored raw value is kept
/// hand-parseable so a corrupted preference falls back to the blue default.
enum BluetoothIconColorSelection: Equatable, Hashable, Sendable {
    case systemBlue
    case primary
    case custom(BatteryStatusColorComponents)

    static let `default` = BluetoothIconColorSelection.systemBlue

    var isCustom: Bool {
        if case .custom = self { return true }
        return false
    }

    /// The custom colour the picker should start from.
    var customComponents: BatteryStatusColorComponents? {
        if case let .custom(components) = self { return components }
        return nil
    }
}

extension BluetoothIconColorSelection {
    var storageValue: String {
        switch self {
        case .systemBlue:
            "blue"
        case .primary:
            "primary"
        case .custom(let components):
            "custom:\(components.hue),\(components.saturation),\(components.brightness)"
        }
    }

    init(storageValue: String) {
        if storageValue == "primary" {
            self = .primary
            return
        }
        if storageValue == "blue" {
            self = .systemBlue
            return
        }
        if storageValue.hasPrefix("custom:") {
            let parts = storageValue.dropFirst("custom:".count).split(separator: ",")
            if parts.count == 3,
               let hue = Double(parts[0]),
               let saturation = Double(parts[1]),
               let brightness = Double(parts[2]),
               hue.isFinite, saturation.isFinite, brightness.isFinite {
                self = .custom(BatteryStatusColorComponents(
                    hue: hue,
                    saturation: saturation,
                    brightness: brightness
                ))
                return
            }
        }
        self = .default
    }
}


// ===== Models/BottomIndicatorSource.swift =====

/// What the bottom indicator under the status icon reports.
///
/// The data source is deliberately separate from `VolumeDisplayStyle`, which
/// only controls how the indicator is *drawn* (four dots or a bottom arc).
/// Every source reuses the same dot/arc artwork; the source decides which
/// quantity fills it. Keeping the two axes apart preserves the stored
/// `volumeDisplayStyle` value and its meaning across upgrades.
enum BottomIndicatorSource: String, CaseIterable, Identifiable, Codable, Sendable {
    /// The original behaviour: the system output volume.
    case volume
    /// Wi-Fi signal strength, reusing the icon`s existing bar mapping.
    case wifi
    /// The internal battery level.
    case battery
    /// A hardware-monitor metric (CPU/GPU usage, memory, temperature, fan, or
    /// network speed), mirroring the top marker's metric choices. The concrete
    /// metric lives in `SettingsStore.bottomIndicatorMetric`; this case only
    /// says "draw that metric". Kept as its own case (rather than more cases)
    /// because the metric list is defined by `HardwareMonitorMetric` and grows
    /// independently.
    case metric
    /// Draw nothing in the bottom indicator area.
    case hidden

    var id: String { rawValue }

    /// The source every install falls back to, matching the pre-existing
    /// volume indicator so upgrades keep the same look.
    static let `default`: BottomIndicatorSource = .volume

    /// Only the volume source feeds the Bluetooth audio colour rule; the
    /// other sources have no audio device to tint against.
    var supportsBluetoothVolumeColor: Bool {
        self == .volume
    }

    /// Whether the four-dot / arc appearance options apply. Hidden has no
    /// artwork, so its style is irrelevant.
    var showsStyleOptions: Bool {
        self != .hidden
    }
}


// ===== Models/IconRGBA.swift =====
struct IconRGBA: Codable, Equatable, Hashable, Sendable {
    var red: Double
    var green: Double
    var blue: Double
    var alpha: Double

    static let white = Self(red: 1, green: 1, blue: 1, alpha: 1)

    /// Converts the picker's HSB components into a drawable RGB colour. Used by
    /// the icon ring, which paints a concrete colour rather than carrying the
    /// appearance-dependent visibility floor the menu-bar glyph applies.
    static func hsb(hue: Double, saturation: Double, brightness: Double, alpha: Double = 1) -> Self {
        func clamp(_ value: Double) -> Double { value.isFinite ? min(1, max(0, value)) : 0 }
        let h = (clamp(hue) * 6).truncatingRemainder(dividingBy: 6)
        let s = clamp(saturation)
        let v = clamp(brightness)
        let sector = Int(floor(h))
        let f = h - floor(h)
        let p = v * (1 - s)
        let q = v * (1 - s * f)
        let t = v * (1 - s * (1 - f))
        let rgb: (Double, Double, Double) = switch sector % 6 {
        case 0: (v, t, p)
        case 1: (q, v, p)
        case 2: (p, v, t)
        case 3: (p, q, v)
        case 4: (t, p, v)
        default: (v, p, q)
        }
        return Self(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: clamp(alpha))
    }

    func normalized() -> Self {
        func component(_ value: Double, fallback: Double) -> Double {
            value.isFinite ? min(1, max(0, value)) : fallback
        }
        return Self(
            red: component(red, fallback: 1),
            green: component(green, fallback: 1),
            blue: component(blue, fallback: 1),
            alpha: component(alpha, fallback: 1)
        )
    }
}


// ===== Models/RingStrokeStyle.swift =====

/// Line thickness of the status ring, the continuous volume arc, and the
/// discrete volume dots.
///
/// The menu bar icon and the Dock icon are drawn by the same renderer, so this
/// value is carried through `BatteryIconOptions` and `VolumeIconOptions` and
/// applies to both surfaces rather than to the menu bar alone.
enum RingStrokeStyle: String, CaseIterable, Identifiable, Codable, Sendable {
    /// The hairline thickness the app shipped with before this option existed.
    case light
    case regular
    case bold

    var id: String { rawValue }

    /// Stroke multiplier applied to the battery ring and the volume arc.
    var scale: Double {
        switch self {
        case .light: return 1.0
        case .regular: return 1.25
        case .bold: return 1.5
        }
    }

    /// Decoding also accepts descriptive synonyms, so a hand-edited defaults
    /// value or a later rename resolves to a usable style instead of silently
    /// falling back to the default.
    init?(rawValue: String) {
        switch rawValue {
        case "light", "standard": self = .light
        case "regular", "normal": self = .regular
        case "bold", "heavy": self = .bold
        default: return nil
        }
    }
}


// ===== Presentation/Icon/CenterState.swift =====
enum CenterState: Equatable, Hashable, Sendable {
    case symbol(IconSymbolState)
    case text(IconTextState)
}


extension CenterState {
    var normalizedSizePercentageValue: Double? {
        switch self {
        case let .symbol(symbol): symbol.normalizedSizePercentage
        case let .text(text): text.normalizedSizePercentage
        }
    }
}

extension CenterState {
    /// Stable identity of the centre's kind (not its live value), used as part
    /// of the reference-calibration cache key.
    var kindIdentity: String {
        switch self {
        case .symbol: "symbol"
        case .text: "text"
        }
    }
}


// ===== Presentation/Icon/Configuration/IconSizingPolicy.swift =====

/// Shared sizing contract for every item occupying the center of a status icon.
/// Percentages describe measured visible ink height, not the renderer's raw
/// point-size multiplier.
enum IconCenterSizingPolicy {
    static let percentageRange: ClosedRange<Double> = 1.0...1.8
    static let percentageStep = 0.05
    /// Shared raster calibration selected from v1.4.0 Wi-Fi scale-1.0 and
    /// scale-1.8 menu-bar/Dock ink bounds; explicit percentages share it.
    static let baselineVisibleHeight = 31.1
    /// Ignore subpixel antialias fringes so different glyph renderers share a stable ink edge.
    static let visibleInkAlphaThreshold: UInt8 = 128
    /// Alpha floor for the centre artwork's mask crop.
    ///
    /// A variable-value SF Symbol paints the part it has not filled yet in a
    /// muted tint — `wifi` measures 77/255 for its unlit arcs — which sits far
    /// below `visibleInkAlphaThreshold`. Cropping the mask at the *visible*
    /// threshold therefore deleted that track and left a weak signal drawing a
    /// lone dot. The crop keeps every pixel the one-pass drawing paints; only
    /// the ink measurements that size the centre keep using
    /// `visibleInkAlphaThreshold`.
    static let artworkCropAlphaThreshold: UInt8 = 1
    static let legacyPersistedPercentageRange: ClosedRange<Double> = 0.5...1.8
    static let legacyPercentageVisibleHeightAtRendererScaleOne = 31.0
    static let legacyWiFiVisibleHeightAtRendererScaleOne = 34.0
    /// Historical normalizedPercentageScale conversion, intentionally decoupled
    /// from the newer shared visible-size baseline above.
    private static let legacyNormalizedPercentageBaselineVisibleHeight = 28.0
    static let legacyPercentageRendererScale =
        legacyNormalizedPercentageBaselineVisibleHeight / legacyPercentageVisibleHeightAtRendererScaleOne
    static let legacyWiFiRendererScale =
        legacyNormalizedPercentageBaselineVisibleHeight / legacyWiFiVisibleHeightAtRendererScaleOne
    static let persistedScaleRange = legacyPersistedPercentageRange
    static let commonVisibleHeight = baselineVisibleHeight
    static let percentageVisibleHeightAtRendererScaleOne = legacyPercentageVisibleHeightAtRendererScaleOne
    static let wifiVisibleHeightAtRendererScaleOne = legacyWiFiVisibleHeightAtRendererScaleOne
    static let percentageScaleForCommonSize = legacyPercentageRendererScale
    static let wifiScaleForCommonPercentageSize = legacyWiFiRendererScale

    static func normalizedPercentage(_ value: Double) -> Double {
        guard value.isFinite else { return percentageRange.lowerBound }
        return min(percentageRange.upperBound, max(percentageRange.lowerBound, value))
    }

    static func drawingMultiplier(percentage: Double, referenceVisibleHeight: Double) -> Double {
        guard referenceVisibleHeight.isFinite, referenceVisibleHeight > 0 else { return 1 }
        return baselineVisibleHeight * normalizedPercentage(percentage) / referenceVisibleHeight
    }
}

/// Designer percentages are relative to the historical regular stroke while
/// persisted raw scales remain untouched for backward compatibility.
enum IconStrokeSizingPolicy {
    static let persistedScaleRange: ClosedRange<Double> = 0.5...2.5
    static let interactiveScaleRange: ClosedRange<Double> = 0.8...1.2
    static let percentageStep = 0.05
    static let baselineScale = RingStrokeStyle.regular.scale

    static func strokeScale(for percentage: Double) -> Double {
        let bounded = percentage.isFinite
            ? min(interactiveScaleRange.upperBound, max(interactiveScaleRange.lowerBound, percentage))
            : 1
        return baselineScale * bounded
    }

    static func percentage(for strokeScale: Double) -> Double {
        guard strokeScale.isFinite else { return 1 }
        return strokeScale / baselineScale
    }

    static func label(for strokeScale: Double) -> String {
        guard strokeScale.isFinite else { return "100%" }
        return String(format: "%.0f%%", percentage(for: strokeScale) * 100)
    }
}

typealias CenterPercentageScaleCalibration = IconCenterSizingPolicy


// ===== Presentation/Icon/FooterState.swift =====
struct DotsState: Equatable, Hashable, Sendable {
    let count: Int
    let activeCount: Int
    let color: IconColorRole
    let strokeScale: Double
    let inactiveColor: IconColorRole

    init(count: Int, activeCount: Int, color: IconColorRole, strokeScale: Double = 1.25,
         inactiveColor: IconColorRole = .inactive) {
        let normalizedCount = max(0, count)
        self.count = normalizedCount
        self.activeCount = min(normalizedCount, max(0, activeCount))
        self.color = color
        self.strokeScale = OuterRingState.normalizedStrokeScale(strokeScale)
        self.inactiveColor = inactiveColor
    }
}

struct ArcState: Equatable, Hashable, Sendable {
    let progress: Double
    let color: IconColorRole
    let strokeScale: Double
    let inactiveColor: IconColorRole

    init(progress: Double, color: IconColorRole, strokeScale: Double = 1.25,
         inactiveColor: IconColorRole = .inactive) {
        self.progress = RingSegmentState.normalizedProgress(progress)
        self.color = color
        self.strokeScale = OuterRingState.normalizedStrokeScale(strokeScale)
        self.inactiveColor = inactiveColor
    }
}

enum FooterState: Equatable, Hashable, Sendable {
    case dots(DotsState)
    case arc(ArcState)
}


// ===== Presentation/Icon/IconColorRole.swift =====

enum IconColorRole: Equatable, Hashable, Sendable {
    static let inactiveTrackOpacity = 0.22

    case primary
    /// Plain battery discharge, not connected to power (#357). Resolves to the
    /// user-chosen discharging colour; `.system` keeps the label colour.
    case discharging
    case inactive
    case critical
    case lowPower
    /// High Power Mode ring colour (#235).
    case highPower
    case powered
    /// Connected to power without charging (#389). Resolves to the user-chosen
    /// connected colour; `.system` keeps the same green baseline as `powered`.
    case connected
    /// The volume footer's Bluetooth tint.
    case bluetooth
    case custom(IconRGBA)
    /// The middle Bluetooth glyph, which may carry a user-chosen colour (#275).
    case bluetoothIcon
}


// ===== Presentation/Icon/IconSceneRegion.swift =====
/// One drawing primitive of the menu bar icon.
///
/// Splitting the scene by region is how the menu bar hands the monochrome
/// primitives to the system as a template image while the status colours stay
/// in a separate custom raster: the system re-tints template images for the
/// Space that is on top, including while a switch is being dragged, and a custom
/// multi-colour bitmap cannot follow (#112). The split holds because the
/// renderer paints the primitives in `allPrimitives` order, so every status
/// colour is drawn after the chrome it sits on and the raster above the template
/// reproduces the one-pass picture (`IconSceneRegionTests`).
struct IconSceneRegion: OptionSet, Hashable, Sendable {
    let rawValue: Int

    /// The battery ring's unfilled track. Always the appearance's label colour.
    static let ringTrack = IconSceneRegion(rawValue: 1 << 0)
    /// The battery ring's progress arc, which carries the battery's status colour.
    static let ringFill = IconSceneRegion(rawValue: 1 << 1)
    /// The charging effect's highlight, drawn over the ring.
    static let ringEffect = IconSceneRegion(rawValue: 1 << 2)
    /// The bolt, plug, or percentage drawn in the ring's top gap.
    static let ringAccessory = IconSceneRegion(rawValue: 1 << 3)
    /// The middle connection glyph or text.
    static let center = IconSceneRegion(rawValue: 1 << 4)
    /// The volume indicator's inactive track: hidden dots or the arc's base.
    static let footerTrack = IconSceneRegion(rawValue: 1 << 5)
    /// The volume indicator's active dots, or the arc's fill.
    static let footerFill = IconSceneRegion(rawValue: 1 << 6)

    /// Every primitive, listed in draw order.
    static let allPrimitives: [IconSceneRegion] = [
        .ringTrack, .ringFill, .ringEffect, .ringAccessory, .center, .footerTrack, .footerFill
    ]

    /// Every primitive.
    static let all: IconSceneRegion = allPrimitives.reduce(into: IconSceneRegion()) {
        $0.formUnion($1)
    }

    /// Primitives the renderer only ever draws with the appearance's label
    /// colour, so they can always be tinted by the system.
    static let alwaysMonochrome: IconSceneRegion = [.ringTrack, .footerTrack]
}


// ===== Presentation/Icon/IconSceneState.swift =====
struct IconSceneState: Equatable, Hashable, Sendable {
    let outerRing: OuterRingState?
    let center: CenterState?
    let footer: FooterState?
    /// The per-role colour overrides carried with the scene so every copy — the
    /// render caches, the Dock key, the menu-bar overlay — resolves the same
    /// answer and a colour change invalidates the cached raster. `.standard`
    /// keeps the system semantic colours.
    let statusColors: BatteryStatusColors
    /// The middle Bluetooth glyph colour (#275). It rides the scene so both
    /// surfaces and every render cache agree on the same colour.
    let bluetoothIconColor: BluetoothIconColorSelection
    /// Which quantity the footer reports. It rides the scene so
    /// `isVolumeValueChange` can tell a genuine volume change from a Wi-Fi or
    /// battery update, and so a source change invalidates the Dock cache.
    let bottomIndicatorSource: BottomIndicatorSource

    init(
        outerRing: OuterRingState? = nil,
        center: CenterState? = nil,
        footer: FooterState? = nil,
        statusColors: BatteryStatusColors = .standard,
        bluetoothIconColor: BluetoothIconColorSelection = .default,
        bottomIndicatorSource: BottomIndicatorSource = .volume
    ) {
        self.outerRing = outerRing
        self.center = center
        self.footer = footer
        self.statusColors = statusColors
        self.bluetoothIconColor = bluetoothIconColor
        self.bottomIndicatorSource = bottomIndicatorSource
    }
}

extension IconSceneState {
    /// Every colour role the scene draws with, in draw order. The renderer
    /// resolves each role against the menu bar appearance, so this list is the
    /// single source of truth for whether the artwork needs more than one colour.
    var colorRoles: [IconColorRole] {
        var roles: [IconColorRole] = []
        if let outerRing {
            roles.append(contentsOf: outerRing.segments.map(\.color))
            switch outerRing.accessory {
            case let .symbol(symbol): roles.append(symbol.color)
            case let .text(text): roles.append(text.color)
            case nil: break
            }
        }
        switch center {
        case let .symbol(symbol): roles.append(symbol.color)
        case let .text(text): roles.append(text.color)
        case nil: break
        }
        switch footer {
        case let .dots(dots): roles.append(dots.color)
        case let .arc(arc): roles.append(arc.color)
        case nil: break
        }
        return roles
    }

    /// `true` when the scene draws with the appearance's own label colour alone:
    /// every role is `.primary` or `.inactive`, and no chroma status colour
    /// (`critical`, `lowPower`, `powered`, `bluetooth`) is present.
    ///
    /// The menu bar uses this to hand such a scene to the system as a template
    /// image, which the system re-tints per Space in real time. A scene with any
    /// status colour stays a custom multi-colour raster because the system cannot
    /// re-tint it.
    var usesOnlyMonochromeRoles: Bool {
        chromaticRegions.isEmpty
    }

    /// The primitives the menu bar can hand to the system as a template image:
    /// everything that never carries a status colour, plus the primitives whose
    /// role resolves to the label colour.
    var templateRegions: IconSceneRegion {
        IconSceneRegion.all.subtracting(chromaticRegions)
    }

    /// The primitives that need a custom raster because they carry a status
    /// colour, or because the charging effect animates them.
    var chromaticRegions: IconSceneRegion {
        var regions: IconSceneRegion = []
        if let ring = outerRing {
            // The charging effect re-colours the ring fill and paints a highlight
            // derived from it, and it scales and tints the bolt when the heartbeat
            // is on. Each of those has to ride the animated overlay even when its
            // role alone would be the label colour. The percentage indicator is
            // not animated, so it stays with the template and keeps re-tinting.
            let hasEffect = ring.effect != nil
            if hasEffect || isChromatic(ring.segments.first?.color) {
                regions.insert(.ringFill)
            }
            if hasEffect { regions.insert(.ringEffect) }
            if ring.effect?.pulsesAccessory == true || isChromatic(ring.accessory?.colorRole) {
                regions.insert(.ringAccessory)
            }
        }
        if isChromatic(center?.colorRole) { regions.insert(.center) }
        if isChromatic(footer?.colorRole) { regions.insert(.footerFill) }
        return regions.intersection(IconSceneRegion.all)
    }

    private func isChromatic(_ role: IconColorRole?) -> Bool {
        guard let role else { return false }
        if role == .primary || role == .inactive { return false }
        // A discharging ring whose colour is still the system label colour
        // stays monochrome, so the menu bar can keep handing it to the system
        // as a template image. Only a real override makes it chromatic.
        if role == .discharging { return !statusColors.discharging.isSystem }
        return true
    }
}

extension RingAccessoryState {
    var colorRole: IconColorRole {
        switch self {
        case let .symbol(symbol): symbol.color
        case let .text(text): text.color
        }
    }
}

extension CenterState {
    var colorRole: IconColorRole {
        switch self {
        case let .symbol(symbol): symbol.color
        case let .text(text): text.color
        }
    }
}

extension FooterState {
    var colorRole: IconColorRole {
        switch self {
        case let .dots(dots): dots.color
        case let .arc(arc): arc.color
        }
    }
}

extension IconSceneState {
    /// Tells a continuous volume *value* change apart from every other scene
    /// change. The Dock uses this to coalesce continuous volume adjustment
    /// without delaying settings or non-volume scene updates.
    ///
    /// It is a value change only when the source is volume on both scenes, the
    /// ring, centre and per-role colours are untouched, and the footer kept its
    /// kind, colour and stroke: a dots↔arc switch, a stroke change, a colour
    /// change, a source switch, or any ring/centre change is a settings or
    /// device change and stays on the immediate path. A Wi-Fi or battery footer
    /// update is never a volume change, so it must not be rate-limited as one.
    func isVolumeValueChange(from previous: IconSceneState) -> Bool {
        guard bottomIndicatorSource == .volume,
              previous.bottomIndicatorSource == .volume,
              outerRing == previous.outerRing,
              center == previous.center,
              statusColors == previous.statusColors,
              footer != previous.footer else {
            return false
        }
        switch (previous.footer, footer) {
        case let (.some(.dots(old)), .some(.dots(new))):
            return old.count == new.count
                && old.color == new.color
                && old.strokeScale == new.strokeScale
        case let (.some(.arc(old)), .some(.arc(new))):
            return old.color == new.color
                && old.strokeScale == new.strokeScale
        default:
            return false
        }
    }
}


// ===== Presentation/Icon/IconSymbolState.swift =====

enum IconPrimitive: Equatable, Hashable, Sendable {
    case wiredPort
    case screenWedge
    case arrowWedge
    case bolt
    case plug
    /// A vertical battery glyph. While charging it carries a larger yellow
    /// bolt with a dark outline.
    case batteryVertical(level: Double, charging: Bool)
}

enum IconSymbolSource: Equatable, Hashable, Sendable {
    case symbol(name: String, variableValue: Double?, fallback: String?)
    case image(url: URL, fallbackSymbol: String)
    case primitive(IconPrimitive)
}

struct IconSymbolState: Equatable, Hashable, Sendable {
    let source: IconSymbolSource
    let color: IconColorRole
    let scale: Double
    let normalizedSizePercentage: Double?

    /// Keeps supplied, context-validated scales intact and replaces unusable
    /// values with the context-neutral symbol scale used by current defaults.
    init(source: IconSymbolSource, color: IconColorRole, scale: Double, normalizedSizePercentage: Double? = nil) {
        self.source = Self.normalized(source)
        self.color = color
        self.scale = Self.normalizedScale(scale)
        self.normalizedSizePercentage = normalizedSizePercentage.map { IconCenterSizingPolicy.normalizedPercentage($0) }
    }

    static func normalizedScale(_ scale: Double) -> Double {
        guard scale.isFinite, scale > 0 else { return 1 }
        return scale
    }

    private static func normalized(_ source: IconSymbolSource) -> IconSymbolSource {
        guard case let .symbol(name, variableValue, fallback) = source,
              let variableValue else {
            return source
        }

        guard variableValue.isFinite else {
            return .symbol(name: name, variableValue: nil, fallback: fallback)
        }

        return .symbol(
            name: name,
            variableValue: min(1, max(0, variableValue)),
            fallback: fallback
        )
    }
}

struct IconTextState: Equatable, Hashable, Sendable {
    let text: String
    let color: IconColorRole
    let scale: Double
    let normalizedSizePercentage: Double?

    /// Mapper supplies the relevant option value; invalid values fall back to
    /// the context-neutral text scale of 1.0.
    init(text: String, color: IconColorRole, scale: Double, normalizedSizePercentage: Double? = nil) {
        self.text = text
        self.color = color
        self.scale = IconSymbolState.normalizedScale(scale)
        self.normalizedSizePercentage = normalizedSizePercentage.map { IconCenterSizingPolicy.normalizedPercentage($0) }
    }
}


// ===== Presentation/Icon/OuterRingState.swift =====
enum RingLayout: Equatable, Hashable, Sendable {
    case standard
    case leftRight
}

enum RingSegmentPosition: Equatable, Hashable, Sendable {
    case left
    case right
}

enum RingGapStyle: Equatable, Hashable, Sendable {
    case closed
    case indicator
    case value
}

/// How a top gap with content treats progress (#205).
enum GapProgressMode: Equatable, Hashable, Sendable {
    /// The historical look: the gap occupies its share of the ring, so progress
    /// falling inside it collapses onto the gap's leading edge.
    case absorbed
    /// The visible arc carries the whole 0–100% scale: the left visible half is
    /// 0–50% and the right visible half is 50–100%, so the gap no longer hides
    /// any progress.
    case split
}

enum RingAccessoryState: Equatable, Hashable, Sendable {
    case symbol(IconSymbolState)
    case text(IconTextState)
}

struct RingSegmentState: Equatable, Hashable, Sendable {
    let progress: Double
    let color: IconColorRole
    let position: RingSegmentPosition?

    init(progress: Double, color: IconColorRole, position: RingSegmentPosition? = nil) {
        self.progress = Self.normalizedProgress(progress)
        self.color = color
        self.position = position
    }

    static func normalizedProgress(_ progress: Double) -> Double {
        guard progress.isFinite else { return 0 }
        return min(1, max(0, progress))
    }
}

struct RingEffectState: Equatable, Hashable, Sendable {
    let pulsesAccessory: Bool
    let tintsAccessory: Bool
}

struct OuterRingState: Equatable, Hashable, Sendable {
    let segments: [RingSegmentState]
    let layout: RingLayout
    let isPartial: Bool
    let gap: RingGapStyle
    let accessory: RingAccessoryState?
    let effect: RingEffectState?
    let strokeScale: Double
    let inactiveColor: IconColorRole
    /// Whether a top gap absorbs progress or the visible arc is split across it.
    let gapProgressMode: GapProgressMode
    /// Narrower (or wider) top gap than the stock symbol/text widths, so a small
    /// bolt or plug does not leave a wide hole between the arc ends.
    let gapWidthScale: Double

    init(
        segments: [RingSegmentState],
        gap: RingGapStyle,
        layout: RingLayout = .standard,
        isPartial: Bool = false,
        accessory: RingAccessoryState? = nil,
        effect: RingEffectState? = nil,
        strokeScale: Double = 1.25,
        inactiveColor: IconColorRole = .inactive,
        gapProgressMode: GapProgressMode = .absorbed,
        gapWidthScale: Double = 1
    ) {
        self.segments = segments
        self.layout = layout
        self.isPartial = isPartial
        self.gap = gap
        self.accessory = accessory
        self.effect = effect
        self.strokeScale = Self.normalizedStrokeScale(strokeScale)
        self.inactiveColor = inactiveColor
        self.gapProgressMode = gapProgressMode
        self.gapWidthScale = gapWidthScale.isFinite ? min(1.5, max(0.4, gapWidthScale)) : 1
    }

    static func normalizedStrokeScale(_ scale: Double) -> Double {
        guard scale.isFinite else { return 1.25 }
        return min(2.5, max(0.5, scale))
    }
}


// ===== UI/BluetoothDeviceRowIcon.swift =====
/// Minimal compatibility shim: the renderer only reads `genericSymbol`, a fixed
/// SF Symbol name used for the Bluetooth centre glyph. Stats has no Trio device
/// identity model, so the device-specific overloads are intentionally omitted.
enum BluetoothDeviceRowIcon {
    static let genericSymbol = "bluetooth"
}


// ===== UI/Icon/BatteryStatusColorPalette.swift =====

/// Concrete colours resolved once per render, before drawing any primitives.
///
/// The system semantic colours are starting points, not a promise that they
/// match the system battery icon pixel for pixel. Resolving once here keeps the
/// renderer's non-main-actor raster path off `NSAppearance.performAsCurrentDrawingAppearance`
/// per primitive, and lets a real appearance (including high contrast) decide
/// the variant instead of a hard-coded aqua/darkAqua guess.
struct BatteryStatusColorPalette {
    /// The plain discharging baseline: the label colour, matching the renderer's
    /// `foreground` so a `.system` selection is pixel-identical to the old look.
    let discharging: CGColor
    /// True while the discharging role is still the system default. The renderer
    /// then reuses its own exact `foreground`, keeping `.discharging` pixel-for-
    /// pixel identical to the old `.primary` ring on every surface (the Dock's
    /// near-black ink differs from `labelColor`, so a palette colour would drift).
    let dischargingIsSystem: Bool
    let charging: CGColor
    /// Connected to power without charging (#389). Its `.system` baseline is the
    /// same green as `charging`, so an upgrade never changes the connected look.
    let connected: CGColor
    let lowPower: CGColor
    let highPower: CGColor
    let critical: CGColor
    /// The middle Bluetooth glyph colour, resolved from the scene selection.
    let bluetoothIcon: CGColor

    static func resolved(appearance: NSAppearance) -> Self {
        var result = Self(
            discharging: CGColor(gray: 0, alpha: 1),
            dischargingIsSystem: true,
            charging: CGColor(gray: 1, alpha: 1),
            connected: CGColor(gray: 1, alpha: 1),
            lowPower: CGColor(gray: 1, alpha: 1),
            highPower: CGColor(gray: 1, alpha: 1),
            critical: CGColor.redFallback,
            bluetoothIcon: CGColor(gray: 0, alpha: 1)
        )
        appearance.performAsCurrentDrawingAppearance {
            // The discharging baseline must equal the renderer's `foreground`
            // (black in light, white in dark), so derive it from the label colour
            // exactly the way `renderEnvironment` derives its ink.
            let isDark = (NSColor.labelColor.usingColorSpace(.deviceRGB)?.brightnessComponent ?? 0) > 0.5
            result = Self(
                discharging: CGColor(gray: isDark ? 1 : 0, alpha: 1),
                dischargingIsSystem: true,
                charging: rgb(.systemGreen),
                connected: rgb(.systemGreen),
                lowPower: rgb(.systemYellow),
                highPower: rgb(.systemBlue),
                critical: rgb(.systemRed),
                bluetoothIcon: rgb(.systemBlue)
            )
        }
        return result
    }

    static func resolved(dark: Bool) -> Self {
        let name: NSAppearance.Name = dark ? .darkAqua : .aqua
        return resolved(appearance: NSAppearance(named: name) ?? NSAppearance.currentDrawing())
    }

    /// Explicit-ink renderers (including headless fixtures) infer appearance
    /// from their supplied ink; live menu-bar rendering supplies its real one.
    static func inferred(foreground: CGColor, critical: CGColor) -> Self {
        let brightness = NSColor(cgColor: foreground)?.usingColorSpace(.deviceRGB)?.brightnessComponent ?? 0
        let resolved = resolved(dark: brightness >= 0.5)
        return Self(
            discharging: foreground,
            dischargingIsSystem: true,
            charging: resolved.charging,
            connected: resolved.connected,
            lowPower: resolved.lowPower,
            highPower: resolved.highPower,
            critical: critical,
            bluetoothIcon: BluetoothIconColorResolver.resolve(
                .systemBlue,
                foreground: foreground,
                darkAppearance: brightness >= 0.5
            )
        )
    }

    func color(for role: BatteryStatusColorRole) -> CGColor {
        switch role {
        case .discharging: discharging
        case .charging: charging
        case .connected: connected
        case .lowPower: lowPower
        case .highPower: highPower
        case .critical: critical
        }
    }

    /// Replaces the semantic baselines with the user's per-role selections. The
    /// `.system` roles keep `self`'s resolved baseline, so a real high-contrast
    /// appearance is preserved instead of being re-derived from a light/dark flag.
    func applying(_ statusColors: BatteryStatusColors, darkAppearance: Bool) -> Self {
        guard statusColors.hasOverrides else { return self }
        func resolve(_ role: BatteryStatusColorRole, _ baseline: CGColor) -> CGColor {
            BatteryStatusColorResolver.resolve(
                selection: statusColors.selection(for: role),
                systemBaseline: baseline,
                darkAppearance: darkAppearance
            ).color
        }
        return Self(
            discharging: resolve(.discharging, discharging),
            dischargingIsSystem: statusColors.discharging.isSystem,
            charging: resolve(.charging, charging),
            connected: resolve(.connected, connected),
            lowPower: resolve(.lowPower, lowPower),
            highPower: resolve(.highPower, highPower),
            critical: resolve(.critical, critical),
            bluetoothIcon: bluetoothIcon
        )
    }

    /// Replaces the Bluetooth icon colour with the scene's own selection. Kept
    /// separate from the battery status colours because the two settings are
    /// independent.
    func applying(
        bluetoothIcon selection: BluetoothIconColorSelection,
        foreground: CGColor,
        darkAppearance: Bool
    ) -> Self {
        Self(
            discharging: discharging,
            dischargingIsSystem: dischargingIsSystem,
            charging: charging,
            connected: connected,
            lowPower: lowPower,
            highPower: highPower,
            critical: critical,
            bluetoothIcon: BluetoothIconColorResolver.resolve(
                selection,
                foreground: foreground,
                darkAppearance: darkAppearance
            )
        )
    }

    private static func rgb(_ color: NSColor) -> CGColor {
        color.usingColorSpace(.deviceRGB)?.cgColor ?? color.cgColor
    }
}

private extension CGColor {
    static var redFallback: CGColor {
        CGColor(red: 255.0 / 255.0, green: 59.0 / 255.0, blue: 48.0 / 255.0, alpha: 1)
    }
}


// ===== UI/Icon/BatteryStatusColorResolver.swift =====

/// One role's colour after the user selection is applied.
struct BatteryStatusColorResolution: Equatable {
    let color: CGColor
    /// Worst-case WCAG contrast against the reference backgrounds and tracks.
    /// A reference floor, not a guarantee for a translucent menu bar or an
    /// arbitrary wallpaper.
    let referenceContrast: Double
    /// True when a custom colour had to be lifted to reach the visibility floor.
    let wasAdjusted: Bool
}

/// Resolves a role's user selection into a drawable colour.
///
/// `system` keeps the semantic baseline. `preset` is a fixed light/dark HSB
/// pair. `custom` is the picker's colour used as-is unless its worst-case
/// contrast against the reference menu-bar backgrounds and their 22% ink track
/// falls below the visibility floor, in which case it is mixed toward black or
/// white just far enough to pass. The original selection is always preserved
/// for persistence; only the drawn colour moves.
enum BatteryStatusColorResolver {
    static let minimumReferenceContrast: Double = 1.2

    /// Reference menu-bar backgrounds (light, dark) and the 22% ink track drawn
    /// over each. Worst case for a sRGB fill drawn on top.
    private static let references: [RGB] = [
        RGB(1, 1, 1),
        RGB(0, 0, 0),
        RGB(0.78, 0.78, 0.78),
        RGB(0.22, 0.22, 0.22)
    ]

    static func resolution(
        for role: BatteryStatusColorRole,
        selection: BatteryStatusColorSelection,
        darkAppearance: Bool
    ) -> BatteryStatusColorResolution {
        let baseline = BatteryStatusColorPalette.resolved(dark: darkAppearance).color(for: role)
        return resolve(selection: selection, systemBaseline: baseline, darkAppearance: darkAppearance)
    }

    static func resolve(
        selection: BatteryStatusColorSelection,
        systemBaseline: CGColor,
        darkAppearance: Bool
    ) -> BatteryStatusColorResolution {
        switch selection {
        case .system:
            return BatteryStatusColorResolution(
                color: systemBaseline,
                referenceContrast: minimumContrast(of: systemBaseline),
                wasAdjusted: false
            )
        case .preset(let preset):
            let color = presetColor(preset, darkAppearance: darkAppearance)
            return BatteryStatusColorResolution(
                color: color,
                referenceContrast: minimumContrast(of: color),
                wasAdjusted: false
            )
        case .custom(let components):
            return customResolution(components)
        }
    }

    static func presetColor(_ preset: BatteryStatusColorPreset, darkAppearance: Bool) -> CGColor {
        let components = presetComponents(preset, darkAppearance: darkAppearance)
        return color(from: components)
    }

    static func customComponents(from color: NSColor) -> BatteryStatusColorComponents {
        let hsb = color.usingColorSpace(.deviceRGB) ?? color
        return BatteryStatusColorComponents(
            hue: Double(hsb.hueComponent),
            saturation: Double(hsb.saturationComponent),
            brightness: Double(hsb.brightnessComponent)
        )
    }

    static func nsColor(from components: BatteryStatusColorComponents) -> NSColor {
        NSColor(
            hue: CGFloat(components.hue),
            saturation: CGFloat(components.saturation),
            brightness: CGFloat(components.brightness),
            alpha: 1
        )
    }

    static func color(from components: BatteryStatusColorComponents) -> CGColor {
        nsColor(from: components).usingColorSpace(.deviceRGB)?.cgColor
            ?? CGColor(gray: 1, alpha: 1)
    }

    // MARK: - Presets

    /// Fixed HSB pairs chosen so each preset is visible on its own appearance.
    private static func presetComponents(
        _ preset: BatteryStatusColorPreset,
        darkAppearance: Bool
    ) -> BatteryStatusColorComponents {
        switch preset {
        case .mint:
            return darkAppearance
                ? BatteryStatusColorComponents(hue: 0.44, saturation: 0.65, brightness: 0.82)
                : BatteryStatusColorComponents(hue: 0.44, saturation: 0.55, brightness: 0.55)
        case .sky:
            return darkAppearance
                ? BatteryStatusColorComponents(hue: 0.55, saturation: 0.70, brightness: 0.85)
                : BatteryStatusColorComponents(hue: 0.55, saturation: 0.60, brightness: 0.55)
        case .lavender:
            return darkAppearance
                ? BatteryStatusColorComponents(hue: 0.72, saturation: 0.55, brightness: 0.85)
                : BatteryStatusColorComponents(hue: 0.72, saturation: 0.45, brightness: 0.60)
        case .amber:
            return darkAppearance
                ? BatteryStatusColorComponents(hue: 0.10, saturation: 0.85, brightness: 0.95)
                : BatteryStatusColorComponents(hue: 0.10, saturation: 0.80, brightness: 0.70)
        case .rose:
            return darkAppearance
                ? BatteryStatusColorComponents(hue: 0.95, saturation: 0.65, brightness: 0.88)
                : BatteryStatusColorComponents(hue: 0.95, saturation: 0.55, brightness: 0.62)
        case .slate:
            return darkAppearance
                ? BatteryStatusColorComponents(hue: 0.58, saturation: 0.22, brightness: 0.78)
                : BatteryStatusColorComponents(hue: 0.58, saturation: 0.18, brightness: 0.45)
        }
    }

    // MARK: - Custom visibility

    private static func customResolution(
        _ components: BatteryStatusColorComponents
    ) -> BatteryStatusColorResolution {
        let base = color(from: components)
        guard let baseRGB = rgb(base) else {
            return BatteryStatusColorResolution(
                color: base,
                referenceContrast: 1,
                wasAdjusted: false
            )
        }

        let originalContrast = minimumContrast(baseRGB, references: references)
        if originalContrast >= minimumReferenceContrast {
            return BatteryStatusColorResolution(
                color: base,
                referenceContrast: originalContrast,
                wasAdjusted: false
            )
        }

        // Search a bounded sequence of mixes toward white or black.
        // This keeps the user's hue as long as possible while restoring
        // visibility on both reference backgrounds.
        var best: (rgb: RGB, contrast: Double, amount: Double)?
        for destination in [RGB(1, 1, 1), RGB(0, 0, 0)] {
            for step in 1...40 {
                let amount = Double(step) / 40.0
                let candidate = mix(baseRGB, destination, amount: amount)
                let contrast = minimumContrast(candidate, references: references)
                if contrast >= minimumReferenceContrast {
                    if best == nil || amount < best!.amount {
                        best = (candidate, contrast, amount)
                    }
                    break
                }
            }
        }

        if let best {
            return BatteryStatusColorResolution(
                color: makeColor(best.rgb),
                referenceContrast: best.contrast,
                wasAdjusted: true
            )
        }

        // A middle grey always separates from the four reference luminances;
        // use a bounded maximin search if a narrow interval escaped the mixes.
        let fallback = (0...255).map { value -> (RGB, Double) in
            let grey = Double(value) / 255
            let color = RGB(grey, grey, grey)
            return (color, minimumContrast(color, references: references))
        }.max { $0.1 < $1.1 }!
        return BatteryStatusColorResolution(
            color: makeColor(fallback.0),
            referenceContrast: fallback.1,
            wasAdjusted: true
        )
    }

    // MARK: - WCAG helpers

    private struct RGB {
        let red: Double
        let green: Double
        let blue: Double

        init(_ red: Double, _ green: Double, _ blue: Double) {
            self.red = red
            self.green = green
            self.blue = blue
        }
    }

    private static func minimumContrast(of color: CGColor) -> Double {
        guard let rgb = rgb(color) else { return 1 }
        return minimumContrast(rgb, references: references)
    }

    private static func minimumContrast(_ color: RGB, references: [RGB]) -> Double {
        references.map { contrastRatio(color, $0) }.min() ?? 1
    }

    private static func rgb(_ color: CGColor) -> RGB? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let converted = color.converted(to: space, intent: .defaultIntent, options: nil),
              let values = converted.components, values.count >= 3 else {
            return nil
        }
        return RGB(
            Double(min(1, max(0, values[0]))),
            Double(min(1, max(0, values[1]))),
            Double(min(1, max(0, values[2])))
        )
    }

    private static func mix(_ start: RGB, _ end: RGB, amount: Double) -> RGB {
        RGB(
            start.red + (end.red - start.red) * amount,
            start.green + (end.green - start.green) * amount,
            start.blue + (end.blue - start.blue) * amount
        )
    }

    private static func makeColor(_ color: RGB) -> CGColor {
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        return CGColor(
            colorSpace: space,
            components: [CGFloat(color.red), CGFloat(color.green), CGFloat(color.blue), 1]
        ) ?? CGColor(gray: 1, alpha: 1)
    }

    private static func contrastRatio(_ first: RGB, _ second: RGB) -> Double {
        let firstLuminance = relativeLuminance(first)
        let secondLuminance = relativeLuminance(second)
        return (max(firstLuminance, secondLuminance) + 0.05)
            / (min(firstLuminance, secondLuminance) + 0.05)
    }

    private static func relativeLuminance(_ color: RGB) -> Double {
        0.2126 * linear(color.red)
            + 0.7152 * linear(color.green)
            + 0.0722 * linear(color.blue)
    }

    private static func linear(_ channel: Double) -> Double {
        channel <= 0.04045
            ? channel / 12.92
            : pow((channel + 0.055) / 1.055, 2.4)
    }
}


// ===== UI/Icon/BluetoothIconColorResolver.swift =====

/// Resolves the middle Bluetooth glyph's colour selection into a drawable
/// colour. Blue keeps the existing light/dark Bluetooth blue; primary uses the
/// menu bar's label ink; a custom colour is applied as-is unless the shared
/// visibility floor lifts it.
enum BluetoothIconColorResolver {
    static func resolve(
        _ selection: BluetoothIconColorSelection,
        foreground: CGColor,
        darkAppearance: Bool
    ) -> CGColor {
        let baseline = StatusIconRenderer.bluetoothColor(foreground: foreground)
        switch selection {
        case .systemBlue:
            return baseline
        case .primary:
            return foreground
        case .custom(let components):
            return BatteryStatusColorResolver.resolve(
                selection: .custom(components),
                systemBaseline: baseline,
                darkAppearance: darkAppearance
            ).color
        }
    }
}


// ===== UI/Icon/ChargingEffectEvent.swift =====

enum ChargingEffectEvent: Equatable, Sendable {
    case pluggedIn
    case levelAdvanced

    static func between(
        previous: TrioBatteryStatus,
        current: TrioBatteryStatus
    ) -> ChargingEffectEvent? {
        guard current.isCharging, !current.isCharged else { return nil }

        if !previous.isCharging {
            return .pluggedIn
        }
        guard !previous.isCharged,
              current.percentage > previous.percentage else {
            return nil
        }
        return .levelAdvanced
    }
}


// ===== UI/Icon/ChargingEffectPalette.swift =====

enum ChargingEffectPalette {
    static let minimumContrastRatio = 1.8
    private static let sRGBColorSpace = CGColorSpace(name: CGColorSpace.sRGB)
        ?? CGColorSpaceCreateDeviceRGB()

    static func automaticHighlight(for fillColor: CGColor) -> CGColor {
        guard let base = components(of: fillColor) else {
            return CGColor(gray: 1, alpha: fillColor.alpha)
        }

        let white = RGB(red: 1, green: 1, blue: 1, alpha: base.alpha)
        if contrastRatio(between: base, and: white) >= minimumContrastRatio {
            return contrastingMix(from: base, toward: white)
        }

        let black = RGB(red: 0, green: 0, blue: 0, alpha: base.alpha)
        if contrastRatio(between: base, and: black) >= minimumContrastRatio {
            return contrastingMix(from: base, toward: black)
        }

        let destination = contrastRatio(between: base, and: white)
            >= contrastRatio(between: base, and: black)
            ? white
            : black
        return contrastingMix(from: base, toward: destination)
    }

    static func chargingBoltHighlight(
        for fillColor: CGColor,
        using automaticHighlight: CGColor
    ) -> CGColor {
        guard let base = components(of: fillColor) else { return fillColor }
        guard let highlighted = components(of: automaticHighlight),
              relativeLuminance(highlighted) > relativeLuminance(base) else {
            return blend(fillColor, with: CGColor(gray: 1, alpha: fillColor.alpha), amount: 0.35)
        }
        return automaticHighlight
    }

    static func blend(_ first: CGColor, with second: CGColor, amount: Double) -> CGColor {
        guard let firstRGB = components(of: first), let secondRGB = components(of: second) else {
            return amount >= 0.5 ? second : first
        }
        let result = mix(firstRGB, secondRGB, amount: min(1, max(0, amount)))
        return makeColor(result)
    }

    private struct RGB {
        let red: Double
        let green: Double
        let blue: Double
        let alpha: Double
    }

    private static func components(of color: CGColor) -> RGB? {
        guard let converted = color.converted(
            to: sRGBColorSpace,
            intent: .defaultIntent,
            options: nil
        ), let values = converted.components, values.count >= 3 else {
            return nil
        }
        return RGB(
            red: min(1, max(0, Double(values[0]))),
            green: min(1, max(0, Double(values[1]))),
            blue: min(1, max(0, Double(values[2]))),
            alpha: values.count >= 4 ? min(1, max(0, Double(values[3]))) : 1
        )
    }

    private static func contrastingMix(from base: RGB, toward destination: RGB) -> CGColor {
        var low = 0.0
        var high = 1.0
        for _ in 0..<32 {
            let midpoint = (low + high) / 2
            let mixed = mix(base, destination, amount: midpoint)
            if contrastRatio(between: base, and: mixed) >= minimumContrastRatio {
                high = midpoint
            } else {
                low = midpoint
            }
        }
        let result = mix(base, destination, amount: high)
        return makeColor(result)
    }

    private static func makeColor(_ color: RGB) -> CGColor {
        let values: [CGFloat] = [
            CGFloat(color.red),
            CGFloat(color.green),
            CGFloat(color.blue),
            CGFloat(color.alpha)
        ]
        return CGColor(colorSpace: sRGBColorSpace, components: values)
            ?? CGColor(gray: 1, alpha: 1)
    }

    private static func mix(_ start: RGB, _ end: RGB, amount: Double) -> RGB {
        RGB(
            red: start.red + (end.red - start.red) * amount,
            green: start.green + (end.green - start.green) * amount,
            blue: start.blue + (end.blue - start.blue) * amount,
            alpha: start.alpha + (end.alpha - start.alpha) * amount
        )
    }

    private static func contrastRatio(between first: RGB, and second: RGB) -> Double {
        let firstLuminance = relativeLuminance(first)
        let secondLuminance = relativeLuminance(second)
        return (max(firstLuminance, secondLuminance) + 0.05)
            / (min(firstLuminance, secondLuminance) + 0.05)
    }

    private static func relativeLuminance(_ color: RGB) -> Double {
        func linearize(_ component: Double) -> Double {
            component <= 0.04045
                ? component / 12.92
                : pow((component + 0.055) / 1.055, 2.4)
        }

        return 0.2126 * linearize(color.red)
            + 0.7152 * linearize(color.green)
            + 0.0722 * linearize(color.blue)
    }
}


// ===== UI/Icon/ChargingEffectPhase.swift =====

struct ChargingEffectPhase: Equatable, Hashable, Sendable {
    enum Kind: Equatable, Hashable, Sendable {
        case burst
        case steady
    }

    let step: Int
    let stepsPerCycle: Int
    let kind: Kind
    let heartbeatMultiplier: Double

    init(
        step: Int,
        stepsPerCycle: Int,
        kind: Kind,
        heartbeatMultiplier: Double = 1
    ) {
        self.step = step
        self.stepsPerCycle = stepsPerCycle
        self.kind = kind
        self.heartbeatMultiplier = heartbeatMultiplier
    }
}


// ===== UI/Icon/ChargingEffectPolicy.swift =====

struct ChargingEffectFrame: Equatable, Sendable {
    let tailRange: ClosedRange<Double>?
    let headProgress: Double
    let headIsVisible: Bool
    let tailAlpha: Double
    let beadAlpha: Double
    let heartbeatAlpha: Double
    let heartbeatScale: Double
    let boltScale: Double
    let boltArcColorAmount: Double
}

enum ChargingEffectPolicy {
    static let tailRatio = 0.32
    static let maximumTailToFillRatio = 0.78
    static let minimumVisibleFillRatio = 0.25
    static let heartbeatDuration: TimeInterval = 0.25

    static func frame(
        progress: Double,
        phase: ChargingEffectPhase,
        hasTopGap: Bool,
        topGapWidth: CGFloat = StatusIconGeometry.batteryChargingBoltTopGapWidth
    ) -> ChargingEffectFrame? {
        guard progress.isFinite,
              phase.stepsPerCycle > 0,
              phase.step >= 0,
              phase.step < phase.stepsPerCycle,
              phase.heartbeatMultiplier.isFinite,
              phase.heartbeatMultiplier >= 0 else {
            return nil
        }

        let batteryProgress = min(1, max(0, progress))
        let visibleArcLength = StatusIconGeometry.visibleFraction(
            forProgress: 1,
            hasTopGap: hasTopGap,
            topGapWidth: topGapWidth
        )
        let visibleFill = StatusIconGeometry.visibleFraction(
            forProgress: batteryProgress,
            hasTopGap: hasTopGap,
            topGapWidth: topGapWidth
        )
        let endpoint = StatusIconGeometry.lastVisibleProgress(
            forProgress: batteryProgress,
            hasTopGap: hasTopGap,
            topGapWidth: topGapWidth
        )

        let heartbeatSteps = min(
            phase.stepsPerCycle,
            max(1, Int((heartbeatDuration * Double(ChargingEffectTimeline.framesPerSecond)).rounded()))
        )
        let travelSteps = max(1, phase.stepsPerCycle - heartbeatSteps)
        let travelFraction = min(1, Double(phase.step) / Double(travelSteps))
        let head = endpoint * travelFraction
        let heartbeatProgress: Double
        if phase.step >= travelSteps {
            let pulseStep = phase.step - travelSteps
            heartbeatProgress = heartbeatSteps <= 1
                ? 0
                : Double(pulseStep) / Double(heartbeatSteps - 1)
        } else {
            heartbeatProgress = 0
        }

        let boundedHeartbeatProgress = min(1, max(0, heartbeatProgress))
        let pulse = boundedHeartbeatProgress == 0 || boundedHeartbeatProgress == 1
            ? 0
            : sin(.pi * boundedHeartbeatProgress)
        let multiplier = min(1.35, phase.heartbeatMultiplier)
        let heartbeatAlpha = pulse * multiplier
        let isHeartbeatStep = phase.step >= travelSteps
        let heartbeatScale = isHeartbeatStep
            ? (1 + 0.55 * (1 - pulse)) * multiplier
            : 1
        let headVisible = abs(
            StatusIconGeometry.lastVisibleProgress(
                forProgress: head,
                hasTopGap: hasTopGap,
                topGapWidth: topGapWidth
            ) - head
        ) < 1e-9

        // The top gap occupies the progress range [topGapStart, topGapEnd]
        // (the two are symmetric around 0.5). Both the bolt-pulse transition and
        // the tail clamp below refer to these bounds.
        let topGapStart = hasTopGap
            ? StatusIconGeometry.lastVisibleProgress(
                forProgress: 0.5,
                hasTopGap: true,
                topGapWidth: topGapWidth
            )
            : 0
        let topGapEnd = hasTopGap ? 1 - topGapStart : 0

        let boltScale: Double
        let boltArcColorAmount: Double
        if hasTopGap {
            if endpoint >= topGapEnd, head > topGapStart, head < topGapEnd {
                let pulse = boltGapPulse(at: (head - topGapStart) / (topGapEnd - topGapStart))
                boltScale = 1 + 0.2 * pulse
                boltArcColorAmount = pulse
            } else {
                boltScale = 1
                boltArcColorAmount = 0
            }
        } else {
            boltScale = 1
            boltArcColorAmount = 0
        }

        let minimumTailFill = minimumVisibleFillRatio * visibleArcLength
        let tailLength = min(
            tailRatio * visibleArcLength,
            maximumTailToFillRatio * visibleFill
        )
        // The tail must only ever draw the visible side the head currently
        // sits on. When the head has advanced past the top gap, the unwrapped
        // tail range would reach back across the gap into the left arc; that
        // left sliver lingers as a flickering residue (#254). Clamp the tail to
        // the head's own visible side so it never spans the gap, and hide it
        // entirely while the head is inside the gap.
        let tailRange: ClosedRange<Double>?
        if visibleFill >= minimumTailFill, head > 0, tailLength > 0,
           !hasTopGap || head <= topGapStart || head >= topGapEnd {
            let visibleHead = StatusIconGeometry.visibleFraction(
                forProgress: head,
                hasTopGap: hasTopGap,
                topGapWidth: topGapWidth
            )
            let visibleTailStart = max(0, visibleHead - tailLength)
            let tailStart = StatusIconGeometry.progress(
                forVisibleFraction: visibleTailStart,
                hasTopGap: hasTopGap,
                topGapWidth: topGapWidth
            )
            let tailEnd = StatusIconGeometry.progress(
                forVisibleFraction: visibleHead,
                hasTopGap: hasTopGap,
                topGapWidth: topGapWidth
            )
            let sideStart = hasTopGap && head >= topGapEnd
                ? max(tailStart, topGapEnd) : tailStart
            // At the gap's exact right edge the inverse visible mapping selects
            // its left edge. No right-side tail has grown yet; never construct
            // a descending ClosedRange at this boundary.
            tailRange = tailEnd > sideStart ? sideStart...tailEnd : nil
        } else {
            tailRange = nil
        }

        return ChargingEffectFrame(
            tailRange: tailRange,
            headProgress: head,
            headIsVisible: headVisible,
            tailAlpha: tailRange == nil ? 0 : 1,
            beadAlpha: headVisible
                ? (isHeartbeatStep ? max(0, 1 - boundedHeartbeatProgress) : 1)
                : 0,
            heartbeatAlpha: heartbeatAlpha,
            heartbeatScale: heartbeatScale,
            boltScale: boltScale,
            boltArcColorAmount: boltArcColorAmount
        )
    }

    private static func boltGapPulse(at progress: Double) -> Double {
        sin(.pi * min(1, max(0, progress)))
    }
}


// ===== UI/Icon/ChargingEffectTimeline.swift =====

enum ChargingEffectTimeline {
    static let framesPerSecond = 20
    static let steadyCycleDuration: TimeInterval = 1.8
    static let burstDuration: TimeInterval = 0.6
    static let levelAdvancedBurstDuration: TimeInterval = 0.3

    static func phase(
        elapsed: TimeInterval,
        kind: ChargingEffectPhase.Kind,
        event: ChargingEffectEvent? = nil,
        heartbeatMultiplier: Double = 1
    ) -> ChargingEffectPhase? {
        guard elapsed.isFinite,
              elapsed >= 0,
              heartbeatMultiplier.isFinite,
              heartbeatMultiplier >= 0 else {
            return nil
        }

        let duration = cycleDuration(for: kind, event: event)
        let stepsPerCycle = Int((duration * Double(framesPerSecond)).rounded())
        guard stepsPerCycle > 0 else { return nil }

        let cycleElapsed = elapsed.truncatingRemainder(dividingBy: duration)
        // Date intervals have roughly 50 ns granularity near these values, so an
        // exact 20-Hz edge can arrive just short by about 1e-6 frame units.
        // Snap only that residue forward to avoid a one-tick stall.
        let framePosition = cycleElapsed * Double(framesPerSecond)
        let roundedStep = Int((framePosition + 1e-6).rounded(.down))
        let step = roundedStep % stepsPerCycle
        return ChargingEffectPhase(
            step: step,
            stepsPerCycle: stepsPerCycle,
            kind: kind,
            heartbeatMultiplier: heartbeatMultiplier
        )
    }

    static func cycleDuration(
        for kind: ChargingEffectPhase.Kind,
        event: ChargingEffectEvent? = nil
    ) -> TimeInterval {
        switch kind {
        case .burst:
            event == .levelAdvanced ? levelAdvancedBurstDuration : burstDuration
        case .steady:
            steadyCycleDuration
        }
    }
}


// ===== UI/Icon/IconImageDecodeCache.swift =====

/// The file version is part of an icon's cache identity. A source can keep the
/// same URL while replacing its artwork, so URL alone is not a stable image key.
struct IconImageFileIdentity: Hashable {
    let url: URL
    let modificationDate: Date?
    let fileSize: Int?

    init(url: URL) {
        let standardizedURL = url.standardizedFileURL
        let attributes = try? standardizedURL.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        self.url = standardizedURL
        self.modificationDate = attributes?.contentModificationDate
        self.fileSize = attributes?.fileSize
    }

    var hasFileVersion: Bool {
        modificationDate != nil && fileSize != nil
    }

    var cacheToken: String {
        let modified = modificationDate.map { String($0.timeIntervalSince1970.bitPattern, radix: 16) } ?? "missing"
        let size = fileSize.map { String($0) } ?? "missing"
        return "\(url.path)|mtime=\(modified)|bytes=\(size)"
    }
}

/// Bounded cache of decoded icon images keyed by their file URL and size.
///
/// The menu bar draws through an `NSImage` drawing handler on every display
/// pass, so without this each pass would re-read and re-decode the same input
/// source or audio-device icon from disk. URL plus modification date and file
/// size identify each version. Decoded images and their monochrome masks share
/// one bitmap-byte budget; images too large for that budget are returned without
/// retention.
final class IconImageDecodeCache: @unchecked Sendable {
    static let shared = IconImageDecodeCache()

    private enum Kind: Int, Hashable {
        case decoded = 0
        case inputSourceMask = 1
    }

    private struct Key: Hashable {
        let identity: IconImageFileIdentity
        let normalizedPixelLength: Int
        let kind: Kind
    }

    private struct Entry {
        let image: NSImage
        let byteCount: Int
    }

    private let lock = NSLock()
    private let maximumEntries: Int
    private let maximumResidentBytes: Int
    private var storage: [Key: Entry] = [:]
    private var order: [Key] = []
    private var residentBytes = 0
    private var epoch: UInt64 = 0
    private var lastKnownFileVersions: [URL: IconImageFileIdentity] = [:]

    init(
        maximumEntries: Int = 8,
        maximumResidentBytes: Int = 8 * 1024 * 1024
    ) {
        precondition(maximumEntries > 0, "the cache needs room for at least one image")
        precondition(maximumResidentBytes > 0, "the cache needs room for at least one byte")
        self.maximumEntries = maximumEntries
        self.maximumResidentBytes = maximumResidentBytes
    }

    var entryCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return storage.count
    }

    var residentByteCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return residentBytes
    }

    /// Returns the cached image for `url`, loading it through `load` once when
    /// absent or when its file version changes. A failed load is not cached.
    func image(
        for url: URL,
        maximumPixelLength: Int = 512,
        load: (URL) -> NSImage?
    ) -> NSImage? {
        let identity = resolvedIdentity(for: url)
        return image(
            for: Key(
                identity: identity,
                normalizedPixelLength: maximumPixelLength,
                kind: .decoded
            ),
            load: {
                load(identity.url)
            }
        )
    }

    private func image(for key: Key, load: () -> NSImage?) -> NSImage? {
        let loadEpoch: UInt64
        lock.lock()
        if let cached = storage[key] {
            touch(key)
            let image = cached.image
            lock.unlock()
            return image
        }
        loadEpoch = epoch
        lock.unlock()

        guard let image = load() else { return nil }
        guard let byteCount = Self.bitmapByteCount(of: image) else { return image }

        guard byteCount <= maximumResidentBytes else { return image }

        lock.lock()
        defer { lock.unlock() }
        guard epoch == loadEpoch else { return image }
        if let existing = storage[key] {
            touch(key)
            return existing.image
        }

        storage[key] = Entry(image: image, byteCount: byteCount)
        residentBytes += byteCount
        order.append(key)
        while order.count > maximumEntries || residentBytes > maximumResidentBytes {
            let oldest = order.removeFirst()
            if let removed = storage.removeValue(forKey: oldest) {
                residentBytes -= removed.byteCount
            }
        }
        return image
    }

    /// Convenience for callers whose loader is the bounded image rasterizer.
    func decodedImage(
        for identity: IconImageFileIdentity,
        maximumPixelLength: Int = 512
    ) -> NSImage? {
        image(
            for: Key(
                identity: identity,
                normalizedPixelLength: maximumPixelLength,
                kind: .decoded
            ),
            load: {
                IconImageRasterizer.image(
                    at: identity.url,
                    maximumPixelLength: maximumPixelLength
                )
            }
        )
    }

    func decodedImage(
        for url: URL,
        maximumPixelLength: Int = 512
    ) -> NSImage? {
        decodedImage(
            for: resolvedIdentity(for: url),
            maximumPixelLength: maximumPixelLength
        )
    }

    func reset() {
        lock.lock()
        defer { lock.unlock() }
        epoch &+= 1
        storage.removeAll(keepingCapacity: false)
        order.removeAll(keepingCapacity: false)
        residentBytes = 0
        lastKnownFileVersions.removeAll(keepingCapacity: false)
    }

    func resolvedIdentity(for url: URL) -> IconImageFileIdentity {
        let standardizedURL = url.standardizedFileURL
        let current = IconImageFileIdentity(url: standardizedURL)
        lock.lock()
        defer { lock.unlock() }
        if current.hasFileVersion {
            lastKnownFileVersions[standardizedURL] = current
            return current
        }
        return lastKnownFileVersions[standardizedURL] ?? current
    }

    private func touch(_ key: Key) {
        order.removeAll { $0 == key }
        order.append(key)
    }

    private static func bitmapByteCount(of image: NSImage) -> Int? {
        guard !image.representations.isEmpty else { return 0 }

        var total = 0
        for representation in image.representations {
            guard let bitmap = representation as? NSBitmapImageRep else {
                return nil
            }
            let planeCount = max(1, bitmap.numberOfPlanes)
            let bytesPerPlane = bitmap.isPlanar
                ? max(0, bitmap.bytesPerPlane)
                : max(0, bitmap.bytesPerRow) * max(0, bitmap.pixelsHigh)
            total += planeCount * bytesPerPlane
        }
        return total
    }
}


// ===== UI/Icon/IconImageRasterizer.swift =====

/// Reads an icon file into one bounded bitmap representation.
///
/// Input-source and audio-device icons can be multi-representation ICNS or
/// TIFF files, or a large PNG. NSImage keeps every representation it read, so
/// the decode cache cannot account for, or bound, what is resident. ImageIO can
/// produce a transformed thumbnail without materialising the full-size source.
enum IconImageRasterizer {
    static func image(at url: URL, maximumPixelLength: Int) -> NSImage? {
        guard maximumPixelLength > 0 else { return nil }
        if usesPDFDocumentPath(type: nil, url: url) {
            return pdfImage(at: url, maximumPixelLength: maximumPixelLength)
        }

        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetCount(source) > 0 else {
            return nil
        }

        let type = CGImageSourceGetType(source) as String?
        if usesPDFDocumentPath(type: type, url: url) {
            return pdfImage(at: url, maximumPixelLength: maximumPixelLength)
        }

        let index = bestRasterIndex(
            in: source,
            maximumPixelLength: maximumPixelLength
        )
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil)
            as? [CFString: Any]
        let selectedPixelLength = pixelLength(from: properties) ?? maximumPixelLength
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: min(
                maximumPixelLength,
                selectedPixelLength
            ),
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true
        ]
        // ImageIO's thumbnail max applies within the selected representation.
        // Selection prefers the smallest representation large enough to serve
        // the request, then falls back to the largest one when all are smaller.
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(
            source,
            index,
            options as CFDictionary
        ) else {
            return nil
        }

        let pointSize = logicalPointSize(properties: properties, cgImage: cgImage)
        return makeImage(from: cgImage, pointSize: pointSize)
    }

    private static func bestRasterIndex(
        in source: CGImageSource,
        maximumPixelLength: Int
    ) -> Int {
        let count = CGImageSourceGetCount(source)
        var largestIndex = 0
        var largestLength = 0
        var smallestSufficientIndex: Int?
        var smallestSufficientLength = Int.max
        for index in 0..<count {
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil)
                as? [CFString: Any]
            let width = properties?[kCGImagePropertyPixelWidth] as? Int ?? 0
            let height = properties?[kCGImagePropertyPixelHeight] as? Int ?? 0
            let length = max(width, height)
            guard length > 0 else { continue }
            if length > largestLength {
                largestIndex = index
                largestLength = length
            }
            if length >= maximumPixelLength,
               length < smallestSufficientLength {
                smallestSufficientIndex = index
                smallestSufficientLength = length
            }
        }
        if let smallestSufficientIndex {
            return smallestSufficientIndex
        }
        return largestIndex
    }

    private static func pdfImage(at url: URL, maximumPixelLength: Int) -> NSImage? {
        guard let document = CGPDFDocument(url as CFURL),
              let page = document.page(at: 1) else {
            return nil
        }
        let cropBox = page.getBoxRect(.cropBox)
        guard cropBox.width.isFinite, cropBox.height.isFinite,
              cropBox.width > 0, cropBox.height > 0 else {
            return nil
        }
        let rotation = (Int(page.rotationAngle) % 360 + 360) % 360
        let displayedPointSize = rotation == 90 || rotation == 270
            ? CGSize(width: cropBox.height, height: cropBox.width)
            : cropBox.size
        let scale = min(
            CGFloat(maximumPixelLength) / displayedPointSize.width,
            CGFloat(maximumPixelLength) / displayedPointSize.height
        )
        let width = max(1, Int((displayedPointSize.width * scale).rounded()))
        let height = max(1, Int((displayedPointSize.height * scale).rounded()))
        guard width <= maximumPixelLength,
              height <= maximumPixelLength,
              let context = CGContext(
                  data: nil,
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bytesPerRow: width * 4,
                  space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return nil
        }
        let logicalBounds = CGRect(
            x: 0,
            y: 0,
            width: displayedPointSize.width,
            height: displayedPointSize.height
        )
        let pageTransform = page.getDrawingTransform(
            .cropBox,
            rect: logicalBounds,
            rotate: 0,
            preserveAspectRatio: true
        )
        // CGPDFPage can clamp this transform at 1:1 instead of enlarging the
        // page. Apply the requested pixel scale explicitly so a 16 pt vector
        // icon still fills its bounded raster.
        context.scaleBy(x: scale, y: scale)
        context.concatenate(pageTransform)
        context.drawPDFPage(page)
        guard let cgImage = context.makeImage() else { return nil }
        return makeImage(from: cgImage, pointSize: displayedPointSize)
    }

    private static func usesPDFDocumentPath(type: String?, url: URL) -> Bool {
        type == "com.adobe.pdf"
            || type == "public.pdf"
            || type == "public.pdf-page"
            || url.pathExtension.caseInsensitiveCompare("pdf") == .orderedSame
    }

    private static func logicalPointSize(
        properties: [CFString: Any]?,
        cgImage: CGImage
    ) -> CGSize {
        logicalPointSize(
            properties: properties,
            imageWidth: cgImage.width,
            imageHeight: cgImage.height
        )
    }

    internal static func logicalPointSize(
        properties: [CFString: Any]?,
        imageWidth: Int,
        imageHeight: Int
    ) -> CGSize {
        let dpiWidth = (properties?[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue ?? 72
        let dpiHeight = (properties?[kCGImagePropertyDPIHeight] as? NSNumber)?.doubleValue ?? 72
        let sourceWidth = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue
            ?? Double(imageWidth)
        let sourceHeight = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue
            ?? Double(imageHeight)
        var pointSize = CGSize(
            width: max(1, sourceWidth * 72 / max(1, dpiWidth)),
            height: max(1, sourceHeight * 72 / max(1, dpiHeight))
        )
        let orientation = properties?[kCGImagePropertyOrientation] as? Int ?? 1
        if (5...8).contains(orientation) {
            pointSize = CGSize(width: pointSize.height, height: pointSize.width)
        }
        return pointSize
    }

    private static func pixelLength(from properties: [CFString: Any]?) -> Int? {
        let width = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let height = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        let length = max(width, height)
        return length > 0 ? length : nil
    }

    private static func makeImage(from cgImage: CGImage, pointSize: CGSize) -> NSImage? {
        guard pointSize.width.isFinite, pointSize.height.isFinite,
              pointSize.width > 0, pointSize.height > 0 else {
            return nil
        }
        let representation = NSBitmapImageRep(cgImage: cgImage)
        representation.size = pointSize
        let image = NSImage(size: representation.size)
        image.addRepresentation(representation)
        image.cacheMode = .never
        return image
    }
}


// ===== UI/Icon/InputSourceIconMask.swift =====

/// Reduces one input source's icon file to a single-colour mark.
///
/// The status panel draws every row icon in the row's own text colour. Two
/// shapes have to end up readable without their original palette: a logo that
/// is a filled badge with a light mark inside it (the WeChat input method ships
/// a black disc with a white glyph), and ordinary dark line art on a
/// transparent background (the system's own Pinyin icon). Using the file's
/// alpha alone turns the badge into a solid blob and loses the mark inside it,
/// so the mask keeps the icon's *ink*: the pixels that stand out from the tone
/// the icon is drawn on. The icon's own average tone decides which direction
/// that is, so a light-on-dark logo keeps working too.
enum InputSourceIconMask {
    static let defaultMaximumPixelLength = 128

    /// Rasterises `image` to a bounded bitmap and rewrites every pixel as white
    /// with the ink it carries as its alpha.
    ///
    /// The result keeps the source's logical aspect ratio, so the renderer and
    /// ink measurement can use one coordinate space for both the decoded image
    /// and this mask.
    static func make(
        from image: NSImage,
        pixelScale: CGFloat = 4,
        maximumPixelLength: Int = defaultMaximumPixelLength
    ) -> NSImage? {
        let size = image.size
        guard size.width.isFinite, size.height.isFinite,
              size.width > 0, size.height > 0,
              pixelScale.isFinite, pixelScale > 0 else {
            return nil
        }

        let requestedWidthValue = (size.width * pixelScale).rounded()
        let requestedHeightValue = (size.height * pixelScale).rounded()
        guard requestedWidthValue.isFinite, requestedHeightValue.isFinite,
              requestedWidthValue <= CGFloat(Int.max),
              requestedHeightValue <= CGFloat(Int.max) else {
            return nil
        }
        let requestedWidth = Int(requestedWidthValue)
        let requestedHeight = Int(requestedHeightValue)
        let maximumPixelLength = max(1, maximumPixelLength)
        let requestedMaximum = max(requestedWidth, requestedHeight)
        guard requestedMaximum > 0 else { return nil }
        let downsampleScale = min(
            1,
            CGFloat(maximumPixelLength) / CGFloat(requestedMaximum)
        )
        let width = max(1, Int((CGFloat(requestedWidth) * downsampleScale).rounded()))
        let height = max(1, Int((CGFloat(requestedHeight) * downsampleScale).rounded()))
        guard width <= 1024, height <= 1024 else { return nil }

        var source = [UInt8](repeating: 0, count: width * height * 4)
        guard let sourceContext = CGContext(
            data: &source,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        // The context is measured in pixels; the icon keeps drawing in points.
        sourceContext.scaleBy(
            x: CGFloat(width) / size.width,
            y: CGFloat(height) / size.height
        )
        let graphics = NSGraphicsContext(cgContext: sourceContext, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        image.draw(
            in: CGRect(origin: .zero, size: size),
            from: .zero,
            operation: .sourceOver,
            fraction: 1
        )
        NSGraphicsContext.restoreGraphicsState()

        var weightedLuminance = 0.0
        var coverage = 0.0
        for index in stride(from: 0, to: source.count, by: 4) {
            let alpha = Double(source[index + 3]) / 255
            guard alpha > 0.02 else {
                continue
            }
            weightedLuminance += luminance(ofPremultipliedPixelAt: index, in: source) * alpha
            coverage += alpha
        }
        guard coverage > 0 else { return nil }
        let inkIsDark = weightedLuminance / coverage < 0.5

        var mask = [UInt8](repeating: 0, count: source.count)
        for index in stride(from: 0, to: source.count, by: 4) {
            let alpha = Double(source[index + 3]) / 255
            guard alpha > 0.001 else { continue }
            let tone = inkIsDark
                ? 1 - luminance(ofPremultipliedPixelAt: index, in: source)
                : luminance(ofPremultipliedPixelAt: index, in: source)
            let value = UInt8(min(255, max(0, (alpha * tone * 255).rounded())))
            mask[index] = value
            mask[index + 1] = value
            mask[index + 2] = value
            mask[index + 3] = value
        }

        guard let provider = CGDataProvider(data: Data(mask) as CFData),
              let masked = CGImage(
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bitsPerPixel: 32,
                  bytesPerRow: width * 4,
                  space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                  provider: provider,
                  decode: nil,
                  shouldInterpolate: true,
                  intent: .defaultIntent
              ) else {
            return nil
        }

        let representation = NSBitmapImageRep(cgImage: masked)
        representation.size = size
        let result = NSImage(size: size)
        result.addRepresentation(representation)
        result.cacheMode = .never
        result.isTemplate = true
        return result
    }

    /// The luminance of one premultiplied RGBA pixel, in 0...1.
    private static func luminance(ofPremultipliedPixelAt index: Int, in bytes: [UInt8]) -> Double {
        let alpha = Double(bytes[index + 3]) / 255
        guard alpha > 0 else { return 0 }
        let red = Double(bytes[index]) / 255 / alpha
        let green = Double(bytes[index + 1]) / 255 / alpha
        let blue = Double(bytes[index + 2]) / 255 / alpha
        return 0.2126 * red + 0.7152 * green + 0.0722 * blue
    }

}


// ===== UI/Icon/StatusIconGeometry.swift =====

enum StatusIconGeometry {
    static let canvas = CGRect(x: 0, y: 0, width: 120, height: 120)

    /// The x coordinate every element of the icon is centred on.
    ///
    /// This is deliberately **not** `canvas.midX`. The artwork is drawn on a
    /// 119-unit-wide box: `status-menubar.svg` runs the battery arc from
    /// `x = 15.5` to `x = 103.5`, so `(15.5 + 103.5) / 2 = 59.5`. The canvas is
    /// 120 wide, making `canvas.midX = 60.0`. Anchoring anything to the canvas
    /// midpoint instead of this constant shifts it half a unit right of all the
    /// hand-drawn art, which is what shipped in 1.3.x and is issue #30.
    static let artworkCenterX: CGFloat = 59.5

    // Derived from the SVG battery endpoints and radius.
    private static let batteryRadius: CGFloat = 51.5
    /// Vertical centre of the battery ring. The centre slot shares it so the
    /// glyph sits on the circle's centre instead of slightly below it.
    static let batteryCenterY: CGFloat = 61.48715261785473
    private static let batteryCenter = CGPoint(x: artworkCenterX, y: batteryCenterY)
    private static let batteryStart: CGFloat = 148.69008689281117 * .pi / 180
    private static let batterySweep: CGFloat = 242.6198262143777 * .pi / 180
    static let batteryValueTopGapWidth: CGFloat = 64
    static let batteryChargingBoltTopGapWidth: CGFloat = 50

    /// Horizontal clearance between the top-gap value text's ink and the ring
    /// arc's centreline. It includes half of the default 8-unit stroke so the
    /// visible inner edge of the arc still clears the glyphs, not just the path.
    static let batteryValueTopGapClearance: CGFloat = 6

    static let batteryValueBaseFontSize: CGFloat = 20
    static let batteryChargingBoltCalibration: CGFloat = 220.0 / 180.0

    /// SF Symbol drawn in the top gap when the battery is connected to power
    /// without charging.
    static var batteryPlugSymbolName: String { SymbolFallback.name("powerplug.portrait.fill", "powerplug.fill", "bolt.fill") }

    /// Optical size of the plug relative to the bolt. The plug's strokes are
    /// thinner than the bolt's solid body, so it is drawn slightly taller to
    /// carry the same visual weight in the gap.
    static let batteryPlugHeightScale: CGFloat = 1.2

    /// Rendering uses a flipped context (logical y grows toward the image
    /// bottom), so lifting the plug means subtracting from its y. 5.5 canvas
    /// units ≈ 1 pt at a 24 pt menu-bar icon.
    static let batteryPlugTopLift: CGFloat = 5.5

    /// The top-gap accessory shares the artwork centre axis. Only its vertical
    /// position follows the bolt's scaling; horizontally it is pinned to
    /// `artworkCenterX`, so neither the plug nor a fallback glyph inherits the
    /// bolt's asymmetric bounding box — which sits ~0.05 units left of centre and
    /// would otherwise drift further left as the glyph is scaled up (Issue #30
    /// top accessory: "插头看着偏左").
    static func batteryTopIndicatorCenter(boltScale: CGFloat) -> CGPoint {
        let bolt = batteryChargingBolt().boundingBoxOfPath
        let pivot = batteryChargingBoltPivot
        return CGPoint(
            x: artworkCenterX,
            y: pivot.y + (bolt.midY - pivot.y) * boltScale
        )
    }

    static func batteryValueBaseline(fontSize: CGFloat) -> CGPoint {
        let referenceFontSize: CGFloat = 20
        let referenceBaseline: CGFloat = 17
        let currentFontSize: CGFloat = 32
        let currentBaseline: CGFloat = 24
        let slope = (currentBaseline - referenceBaseline) / (currentFontSize - referenceFontSize)
        return CGPoint(
            x: artworkCenterX,
            y: referenceBaseline + (fontSize - referenceFontSize) * slope
        )
    }

    /// A bolt scaled to `targetHeight` and moved so its ink centre lands on
    /// `target`. The centre slot uses this so the charge glyph sits on the same
    /// optical anchor as the Wi-Fi / input-source glyph it replaces (#253).
    static func batteryChargingBolt(centeredAt target: CGPoint, targetHeight: CGFloat) -> CGPath {
        let base = batteryChargingBolt()
        let bounds = base.boundingBoxOfPath
        guard bounds.height.isFinite, bounds.height > 0,
              targetHeight.isFinite, targetHeight > 0 else { return base }
        let scale = targetHeight / bounds.height
        var transform = CGAffineTransform(
            a: scale,
            b: 0,
            c: 0,
            d: scale,
            tx: target.x - bounds.midX * scale,
            ty: target.y - bounds.midY * scale
        )
        return base.copy(using: &transform) ?? base
    }

    private static let wifiOuterCenter = CGPoint(x: artworkCenterX, y: 78.3)
    private static let wifiOuterRadius: CGFloat = 31
    private static let wifiOuterStart: CGFloat = 227.35 * .pi / 180
    private static let wifiOuterEnd: CGFloat = 312.65 * .pi / 180

    static func batteryPoint(forProgress progress: Double) -> CGPoint {
        let clampedProgress = clampedUnit(progress)
        let angle = batteryStart + batterySweep * CGFloat(clampedProgress)
        return CGPoint(
            x: batteryCenter.x + batteryRadius * cos(angle),
            y: batteryCenter.y + batteryRadius * sin(angle)
        )
    }

    static func batteryTrack(
        hasTopGap: Bool = false,
        topGapWidth: CGFloat = batteryChargingBoltTopGapWidth
    ) -> CGPath {
        batteryArc(
            from: 0,
            to: 1,
            hasTopGap: hasTopGap,
            topGapWidth: topGapWidth
        )
    }

    static func batteryFill(
        progress: Double,
        hasTopGap: Bool = false,
        topGapWidth: CGFloat = batteryChargingBoltTopGapWidth
    ) -> CGPath {
        batteryArc(
            from: 0,
            to: progress,
            hasTopGap: hasTopGap,
            topGapWidth: topGapWidth
        )
    }

    /// A visible segment of the battery's progress-space arc. Progress inside
    /// the top gap is intentionally absent from the returned path.
    static func batteryHighlight(
        from start: Double,
        to end: Double,
        hasTopGap: Bool = false,
        topGapWidth: CGFloat = batteryChargingBoltTopGapWidth
    ) -> CGPath {
        batteryArc(
            from: start,
            to: end,
            hasTopGap: hasTopGap,
            topGapWidth: topGapWidth
        )
    }

    /// Maps battery progress to the normalized length of its visible arc. All
    /// progress values inside a gap share the midpoint because no point there
    /// is visible; round trips are defined on the visible segments.
    static func visibleFraction(
        forProgress progress: Double,
        hasTopGap: Bool,
        topGapWidth: CGFloat = batteryChargingBoltTopGapWidth
    ) -> Double {
        let clampedProgress = clampedUnit(progress)
        guard hasTopGap else { return clampedProgress }

        let gap = batteryGapFraction(topGapWidth: topGapWidth)
        let gapStart = (1 - gap) / 2
        let gapEnd = gapStart + gap
        if clampedProgress <= gapStart {
            return clampedProgress
        }
        if clampedProgress >= gapEnd {
            return clampedProgress - gap
        }
        return gapStart
    }

    /// Maps a normalized visible-arc coordinate back to progress space. At the
    /// exact midpoint, the left edge is selected deterministically.
    static func progress(
        forVisibleFraction fraction: Double,
        hasTopGap: Bool,
        topGapWidth: CGFloat = batteryChargingBoltTopGapWidth
    ) -> Double {
        let clampedFraction = clampedUnit(fraction)
        guard hasTopGap else { return clampedFraction }

        let gap = batteryGapFraction(topGapWidth: topGapWidth)
        let visibleLength = 1 - gap
        guard visibleLength > 0 else { return 0 }

        let visibleCoordinate = min(visibleLength, clampedFraction)
        let gapStart = visibleLength / 2
        if visibleCoordinate <= gapStart {
            return visibleCoordinate
        }
        return visibleCoordinate + gap
    }

    /// Stops the charging-effect endpoint at the left edge if the battery fill
    /// currently ends inside the top gap.
    static func lastVisibleProgress(
        forProgress progress: Double,
        hasTopGap: Bool,
        topGapWidth: CGFloat = batteryChargingBoltTopGapWidth
    ) -> Double {
        let clampedProgress = clampedUnit(progress)
        guard hasTopGap else { return clampedProgress }

        let gap = batteryGapFraction(topGapWidth: topGapWidth)
        let gapStart = (1 - gap) / 2
        let gapEnd = gapStart + gap
        guard clampedProgress > gapStart, clampedProgress < gapEnd else {
            return clampedProgress
        }
        return gapStart
    }

    /// Maps battery progress to the progress-space arc end for a `.split` top
    /// gap (#205). The gap carries no progress, so the visible arc spans the
    /// whole 0–100% scale: the left visible half is 0–50% and the right visible
    /// half is 50–100%. Feeding the result to `batteryFill` fills exactly the
    /// requested fraction of the visible arc, so 51 and 59 no longer look alike.
    static func splitFillProgress(
        forProgress progress: Double,
        hasTopGap: Bool,
        topGapWidth: CGFloat = batteryChargingBoltTopGapWidth
    ) -> Double {
        let clampedProgress = clampedUnit(progress)
        guard hasTopGap else { return clampedProgress }
        let visibleArcLength = visibleFraction(
            forProgress: 1,
            hasTopGap: true,
            topGapWidth: topGapWidth
        )
        return Self.progress(
            forVisibleFraction: clampedProgress * visibleArcLength,
            hasTopGap: true,
            topGapWidth: topGapWidth
        )
    }

    private static func clampedUnit(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return min(1, max(0, value))
    }

    private static func batteryGapFraction(topGapWidth: CGFloat) -> Double {
        guard topGapWidth.isFinite, topGapWidth > 0 else { return 0 }
        let arcLength = batteryRadius * batterySweep
        guard arcLength.isFinite, arcLength > 0 else { return 0 }
        return min(1, max(0, Double(topGapWidth / arcLength)))
    }

    /// Arc-length span of the top gap that just clears value text whose glyph
    /// ink is `inkWidth` wide and centred on `artworkCenterX`.
    ///
    /// The gap is centred on the top of the circle, so each arc end sits
    /// `asin((inkWidth / 2 + clearance) / batteryRadius)` from vertical and the
    /// required arc length is twice that angle times the radius. A three-digit
    /// value such as "100" is wide enough to need a larger gap than the fixed
    /// `batteryValueTopGapWidth`; narrower values keep the historical width.
    static func batteryValueGapWidth(clearingInkWidth inkWidth: CGFloat) -> CGFloat {
        guard inkWidth.isFinite, inkWidth > 0 else { return batteryValueTopGapWidth }
        let halfSpan = inkWidth / 2 + batteryValueTopGapClearance
        let ratio = min(1, max(0, Double(halfSpan / batteryRadius)))
        let required = 2 * batteryRadius * CGFloat(asin(ratio))
        guard required.isFinite else { return batteryValueTopGapWidth }
        return max(batteryValueTopGapWidth, required)
    }

    static func batteryChargingBolt(scale: CGFloat = 1) -> CGPath {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 62.1, y: 2.2))
        path.addQuadCurve(
            to: CGPoint(x: 62.6, y: 3.3),
            control: CGPoint(x: 62.8, y: 2.5)
        )
        path.addLine(to: CGPoint(x: 61.2, y: 7.8))
        path.addLine(to: CGPoint(x: 65.9, y: 7.8))
        path.addQuadCurve(
            to: CGPoint(x: 67.3, y: 8.6),
            control: CGPoint(x: 66.9, y: 7.8)
        )
        path.addQuadCurve(
            to: CGPoint(x: 67, y: 10),
            control: CGPoint(x: 67.6, y: 9.3)
        )
        path.addLine(to: CGPoint(x: 57, y: 21.3))
        path.addQuadCurve(
            to: CGPoint(x: 55.6, y: 21.6),
            control: CGPoint(x: 56.4, y: 22)
        )
        path.addQuadCurve(
            to: CGPoint(x: 55.3, y: 20.5),
            control: CGPoint(x: 55, y: 21.3)
        )
        path.addLine(to: CGPoint(x: 57.4, y: 14.1))
        path.addLine(to: CGPoint(x: 52.9, y: 14.1))
        path.addQuadCurve(
            to: CGPoint(x: 51.6, y: 13.3),
            control: CGPoint(x: 52, y: 14.1)
        )
        path.addQuadCurve(
            to: CGPoint(x: 51.9, y: 12),
            control: CGPoint(x: 51.3, y: 12.6)
        )
        path.addLine(to: CGPoint(x: 61.1, y: 2.7))
        path.addQuadCurve(
            to: CGPoint(x: 62.1, y: 2.2),
            control: CGPoint(x: 61.6, y: 2.1)
        )
        path.closeSubpath()

        guard scale.isFinite, scale > 0, scale != 1 else { return path }
        let pivot = batteryChargingBoltPivot
        var transform = CGAffineTransform(
            a: scale,
            b: 0,
            c: 0,
            d: scale,
            tx: pivot.x * (1 - scale),
            ty: pivot.y * (1 - scale)
        )
        return path.copy(using: &transform) ?? path
    }

    static func batteryChargingBolt(
        basePath: CGPath,
        centeredScale scale: CGFloat,
        fitting canvas: CGRect
    ) -> CGPath {
        guard scale.isFinite, scale > 0, scale != 1 else { return basePath }
        let bounds = basePath.boundingBoxOfPath
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let verticalScale = min(
            scale,
            min(
                (center.y - canvas.minY) / (center.y - bounds.minY),
                (canvas.maxY - center.y) / (bounds.maxY - center.y)
            )
        )
        var transform = CGAffineTransform(
            a: scale,
            b: 0,
            c: 0,
            d: verticalScale,
            tx: center.x * (1 - scale),
            ty: center.y * (1 - verticalScale)
        )
        return basePath.copy(using: &transform) ?? basePath
    }

    static let batteryChargingBoltPivot = CGPoint(x: artworkCenterX, y: 2.1)

    static func wifiOuterArc() -> CGPath {
        arc(
            center: wifiOuterCenter,
            radius: wifiOuterRadius,
            start: wifiOuterStart,
            end: wifiOuterEnd
        )
    }

    static let ethernetStrokeWidth: CGFloat = 4.886659979939819
    static let ethernetDotRadius: CGFloat = 2.4433299899699095

    private static let ethernetSourceBounds = CGRect(
        x: 56.132,
        y: 75.812,
        width: 87.736,
        height: 46.376
    )
    private static let ethernetTargetBounds = CGRect(
        x: 31.5,
        y: 51.19959879638917,
        width: 56,
        height: 29.60080240722166
    )

    static func ethernetChevrons() -> [CGPath] {
        let left = ethernetPolyline([
            CGPoint(x: 79.32, y: 79.64),
            CGPoint(x: 59.96, y: 99),
            CGPoint(x: 79.32, y: 118.36)
        ])
        let right = ethernetPolyline([
            CGPoint(x: 120.68, y: 79.64),
            CGPoint(x: 140.04, y: 99),
            CGPoint(x: 120.68, y: 118.36)
        ])
        return [left, right]
    }

    static func ethernetDots() -> [CGPoint] {
        [
            ethernetPoint(x: 84.688, y: 99),
            ethernetPoint(x: 100, y: 99),
            ethernetPoint(x: 115.312, y: 99)
        ]
    }

    private static func ethernetPolyline(_ points: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        guard let first = points.first else { return path }
        path.move(to: ethernetPoint(x: first.x, y: first.y))
        for point in points.dropFirst() {
            path.addLine(to: ethernetPoint(x: point.x, y: point.y))
        }
        return path
    }

    private static func ethernetPoint(x: CGFloat, y: CGFloat) -> CGPoint {
        let scaleX = ethernetTargetBounds.width / ethernetSourceBounds.width
        let scaleY = ethernetTargetBounds.height / ethernetSourceBounds.height
        return CGPoint(
            x: ethernetTargetBounds.minX + (x - ethernetSourceBounds.minX) * scaleX,
            y: ethernetTargetBounds.minY + (y - ethernetSourceBounds.minY) * scaleY
        )
    }

    static func temporaryWedge() -> CGPath {
        let path = CGMutablePath()
        path.addPath(wifiOuterArc())
        path.addLine(to: CGPoint(x: artworkCenterX, y: 77.45))
        path.closeSubpath()
        return path
    }

    static func temporaryScreenOutline() -> CGPath {
        let path = CGMutablePath()
        path.addRoundedRect(
            in: CGRect(x: 50.5, y: 53.5, width: 18, height: 12),
            cornerWidth: 2.5,
            cornerHeight: 2.5
        )
        return path
    }

    static func temporaryScreenStand() -> CGPath {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 57.5, y: 65.5))
        path.addLine(to: CGPoint(x: 61.5, y: 65.5))
        path.addLine(to: CGPoint(x: 61.5, y: 67.5))
        path.addLine(to: CGPoint(x: 63, y: 67.5))
        path.addLine(to: CGPoint(x: 63, y: 70.5))
        path.addLine(to: CGPoint(x: 56, y: 70.5))
        path.addLine(to: CGPoint(x: 56, y: 67.5))
        path.addLine(to: CGPoint(x: 57.5, y: 67.5))
        path.closeSubpath()
        return path
    }

    static func sharedWedge() -> CGPath {
        temporaryWedge()
    }

    static func sharedArrowCutout() -> CGPath {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: artworkCenterX, y: 51.5))
        path.addLine(to: CGPoint(x: 67.5, y: 59.5))
        path.addLine(to: CGPoint(x: 63, y: 59.5))
        path.addLine(to: CGPoint(x: 63, y: 72.5))
        path.addLine(to: CGPoint(x: 56, y: 72.5))
        path.addLine(to: CGPoint(x: 56, y: 59.5))
        path.addLine(to: CGPoint(x: 51.5, y: 59.5))
        path.closeSubpath()
        return path
    }

    static func volumeDots() -> [CGPoint] {
        [
            CGPoint(x: 33, y: 104.2),
            CGPoint(x: 50.5, y: 111.2),
            CGPoint(x: 68.5, y: 111.7),
            CGPoint(x: 86, y: 105.8)
        ]
    }

    static let volumeDotRadius: CGFloat = 5.5

    static let volumeArcStartAngle: CGFloat = 121.82 * .pi / 180
    static let volumeArcEndAngle: CGFloat = 59.12 * .pi / 180

    static func volumeArcTrack() -> CGPath {
        let path = CGMutablePath()
        path.addArc(
            center: batteryCenter,
            radius: batteryRadius,
            startAngle: volumeArcStartAngle,
            endAngle: volumeArcEndAngle,
            clockwise: true
        )
        return path
    }

    static func volumeArcFill(progress: Double) -> CGPath {
        let clamped = min(1, max(0, progress))
        guard clamped > 0 else { return CGMutablePath() }
        let sweep = volumeArcStartAngle - volumeArcEndAngle
        let end = volumeArcStartAngle - sweep * CGFloat(clamped)
        let path = CGMutablePath()
        path.addArc(
            center: batteryCenter,
            radius: batteryRadius,
            startAngle: volumeArcStartAngle,
            endAngle: end,
            clockwise: true
        )
        return path
    }

    static func batteryArc(
        from start: Double,
        to end: Double,
        hasTopGap: Bool,
        topGapWidth: CGFloat
    ) -> CGPath {
        guard start.isFinite, end.isFinite else { return CGMutablePath() }
        let clampedStart = clampedUnit(start)
        let clampedEnd = clampedUnit(end)
        guard clampedEnd > clampedStart else { return CGMutablePath() }

        let path = CGMutablePath()
        guard hasTopGap else {
            path.addPath(arc(
                center: batteryCenter,
                radius: batteryRadius,
                start: batteryStart + batterySweep * CGFloat(clampedStart),
                end: batteryStart + batterySweep * CGFloat(clampedEnd)
            ))
            return path
        }

        let gapFraction = batteryGapFraction(topGapWidth: topGapWidth)
        let gapStartProgress = (1 - gapFraction) / 2
        let gapEndProgress = gapStartProgress + gapFraction

        let firstSegmentEnd = min(clampedEnd, gapStartProgress)
        if firstSegmentEnd > clampedStart {
            path.addPath(arc(
                center: batteryCenter,
                radius: batteryRadius,
                start: batteryStart + batterySweep * CGFloat(clampedStart),
                end: batteryStart + batterySweep * CGFloat(firstSegmentEnd)
            ))
        }

        let secondSegmentStart = max(clampedStart, gapEndProgress)
        if clampedEnd > secondSegmentStart {
            path.addPath(arc(
                center: batteryCenter,
                radius: batteryRadius,
                start: batteryStart + batterySweep * CGFloat(secondSegmentStart),
                end: batteryStart + batterySweep * CGFloat(clampedEnd)
            ))
        }
        return path
    }

    static let airPodsMinimumGapWidth: CGFloat = 16
    static let airPodsMaximumGapWidth: CGFloat = 24
    static let airPodsGapWidth: CGFloat = 18

    static func airPodsTrack(
        position: RingSegmentPosition,
        gapWidth: CGFloat = airPodsGapWidth,
        topGapWidth: CGFloat? = nil
    ) -> CGPath {
        airPodsArc(position: position, progress: 1, gapWidth: gapWidth, topGapWidth: topGapWidth)
    }

    static func airPodsArc(
        position: RingSegmentPosition,
        progress: Double,
        gapWidth: CGFloat = airPodsGapWidth,
        topGapWidth: CGFloat? = nil
    ) -> CGPath {
        guard progress.isFinite else { return CGMutablePath() }
        let fraction = min(1, max(0, progress))
        guard fraction > 0 else { return CGMutablePath() }

        let safeGap: CGFloat
        if let topGapWidth {
            let maximumArcLength = batteryRadius * batterySweep
            safeGap = topGapWidth.isFinite
                ? min(maximumArcLength, max(0, topGapWidth))
                : 0
        } else {
            safeGap = gapWidth.isFinite
                ? min(airPodsMaximumGapWidth, max(airPodsMinimumGapWidth, gapWidth))
                : 10
        }
        let gapAngle = safeGap / batteryRadius
        let halfSweep = (batterySweep - gapAngle) / 2
        let start: CGFloat
        let end: CGFloat
        switch position {
        case .left:
            start = batteryStart
            end = batteryStart + halfSweep * CGFloat(fraction)
        case .right:
            start = batteryStart + batterySweep
            end = start - halfSweep * CGFloat(fraction)
        }
        return arc(
            center: batteryCenter,
            radius: batteryRadius,
            start: start,
            end: end,
            clockwise: position == .right
        )
    }

    private static func arc(
        center: CGPoint,
        radius: CGFloat,
        start: CGFloat,
        end: CGFloat,
        clockwise: Bool = false
    ) -> CGPath {
        let path = CGMutablePath()
        path.addArc(center: center, radius: radius, startAngle: start, endAngle: end, clockwise: clockwise)
        return path
    }
}


// ===== UI/Icon/StatusIconRenderEnvironment.swift =====

struct StatusIconRenderEnvironment {
    let size: CGFloat
    let scale: CGFloat
    let foreground: CGColor
    let criticalColor: CGColor
    var statusPalette: BatteryStatusColorPalette? = nil
    /// >1 renders onto a larger grid then resamples once to the target pixel
    /// size. Used by the menu-bar path so the SF Symbol does not snap its ink to
    /// the final small pixel grid differently per icon size (#30 residual).
    var supersample: Int = 1
}


// ===== UI/Icon/StatusIconRenderer.swift =====

/// Cache key for the measured ink offset of one SF Symbol configuration.
/// The layout box SF Symbols report is not centred on the glyph ink; the
/// offset lets the renderer anchor what the user sees, not the image's
/// bounding box. Measurement is keyed by every input that changes the shape.
private struct SymbolInkKey: Hashable {
    let name: String
    let variableValue: Double
    let pointSize: Double
}

/// A small locked cache because the renderer is called from animation frames
/// and from background-free previews. Measuring the ink involves a bitmap
/// draw, so it must happen once per distinct symbol configuration.
private final class SymbolInkOffsetCache: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [SymbolInkKey: CGFloat] = [:]
    private var order: [SymbolInkKey] = []

    func offsetX(for key: SymbolInkKey, measure: () -> CGFloat) -> CGFloat {
        lock.lock()
        defer { lock.unlock() }
        if let cached = storage[key] {
            order.removeAll { $0 == key }
            order.append(key)
            return cached
        }
        let measured = measure()
        storage[key] = measured
        order.append(key)
        if order.count > 256 { storage[order.removeFirst()] = nil }
        return measured
    }

    func reset() {
        lock.lock()
        defer { lock.unlock() }
        storage.removeAll(keepingCapacity: false)
        order.removeAll(keepingCapacity: false)
    }
}

/// The same ink measurement for an input source's own icon file, which is a
/// bitmap or PDF whose visible ink is not centred in the box `NSImage.size`
/// reports. The normalized pixel dimensions are part of the key because the
/// same file can be decoded at more than one bounded size; ink measured in one
/// pixel space must never be reused for another.
private final class ImageInkOffsetCache: @unchecked Sendable {
    private struct Key: Hashable {
        let url: URL
        let pixelWidth: Int
        let pixelHeight: Int
    }

    private struct Entry {
        weak var image: NSImage?
        let offsetX: CGFloat
    }

    private let lock = NSLock()
    private var storage: [Key: Entry] = [:]
    private var order: [Key] = []
    private let maximumEntries = 64

    func reset() {
        lock.lock()
        defer { lock.unlock() }
        storage.removeAll(keepingCapacity: false)
        order.removeAll(keepingCapacity: false)
    }

    func offsetX(
        for url: URL,
        image: NSImage,
        pixelWidth: Int,
        pixelHeight: Int,
        measure: () -> CGFloat
    ) -> CGFloat {
        let key = Key(url: url, pixelWidth: pixelWidth, pixelHeight: pixelHeight)
        lock.lock()
        defer { lock.unlock() }
        if let cached = storage[key], cached.image === image {
            touch(key)
            return cached.offsetX
        }
        let measured = measure()
        storage[key] = Entry(image: image, offsetX: measured)
        order.append(key)
        while order.count > maximumEntries {
            storage[order.removeFirst()] = nil
        }
        return measured
    }

    private func touch(_ key: Key) {
        order.removeAll { $0 == key }
        order.append(key)
    }
}

enum StatusIconRenderer {
    private static let symbolInkOffsetCache = SymbolInkOffsetCache()
    private static let imageInkOffsetCache = ImageInkOffsetCache()

    static let centerSymbolBasePointSize: CGFloat = 38
    /// The centre slot's numeric/label text is drawn slightly smaller than a
    /// symbol at the same scale, so a percentage does not read heavier than the
    /// network or Bluetooth glyph it replaces.
    static let centerTextBaselineFactor: CGFloat = 0.9
    private static let defaultBatteryValueTextScale = 1.8

    /// Anchored to the artwork's centre, not the canvas midpoint: the vector
    /// art is drawn on a 119-unit box centred at 59.5, so `canvas.midX` (60.0)
    /// puts every SF Symbol half a unit right of it. The symbol's ink is then
    /// measured and compensated separately; see issue #30 and
    /// `drawOfficialSymbol`.
    static let centerAnchor = CGPoint(
        x: StatusIconGeometry.artworkCenterX,
        y: StatusIconGeometry.batteryCenterY
    )
    private static let wifiSymbolCenter = centerAnchor

    /// Unified optical alpha for all inactive tracks (battery groove, Wi-Fi muted signal, volume hidden dots).
    private static let inactiveTrackAlpha: CGFloat = 0.22
    private static let bluetoothBlueOnLightBackground = CGColor(
        red: 0,
        green: 102.0 / 255.0,
        blue: 204.0 / 255.0,
        alpha: 1
    )
    private static let bluetoothBlueOnDarkBackground = CGColor(
        red: 77.0 / 255.0,
        green: 163.0 / 255.0,
        blue: 1,
        alpha: 1
    )




    /// Creates a transparent, correctly sized image to reserve the status-item
    /// button footprint while a Core Animation layer draws over it.
    @MainActor
    static func transparentMenuBarImage(size: CGFloat, scale: CGFloat) -> NSImage? {
        guard size.isFinite, scale.isFinite, size > 0, scale > 0 else { return nil }

        let pixelLength = (size * scale).rounded(.up)
        guard pixelLength.isFinite,
              let pixelDimension = Int(exactly: pixelLength),
              pixelDimension > 0,
              pixelDimension <= Int.max / 4
        else {
            return nil
        }

        guard let context = CGContext(
            data: nil,
            width: pixelDimension,
            height: pixelDimension,
            bitsPerComponent: 8,
            bytesPerRow: pixelDimension * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        context.clear(CGRect(x: 0, y: 0, width: pixelDimension, height: pixelDimension))
        guard let cgImage = context.makeImage() else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: size, height: size))
    }

    /// Draws the status glyph into an existing context, using the renderer's
    /// canvas coordinates. Avoids the intermediate bitmap that `render` creates.






    private static func drawChargingEffect(
        _ frame: ChargingEffectFrame,
        highlightColor: CGColor,
        lineWidth: CGFloat,
        hasTopGap: Bool,
        topGapWidth: CGFloat,
        in context: CGContext
    ) {
        if let tailRange = frame.tailRange {
            let tailPath = StatusIconGeometry.batteryHighlight(
                from: tailRange.lowerBound,
                to: tailRange.upperBound,
                hasTopGap: hasTopGap,
                topGapWidth: topGapWidth
            )
            let strokedTail = tailPath.copy(
                strokingWithWidth: lineWidth,
                lineCap: .round,
                lineJoin: .round,
                miterLimit: 10
            )
            let transparent = highlightColor.copy(alpha: 0) ?? highlightColor
            let bright = highlightColor.copy(alpha: min(1, max(0, frame.tailAlpha)) * highlightColor.alpha) ?? highlightColor
            if let gradient = CGGradient(
                colorsSpace: CGColorSpaceCreateDeviceRGB(),
                colors: [transparent, bright, transparent] as CFArray,
                locations: [0, 0.82, 1]
            ) {
                context.saveGState()
                context.addPath(strokedTail)
                context.clip()
                context.drawLinearGradient(
                    gradient,
                    start: StatusIconGeometry.batteryPoint(forProgress: tailRange.lowerBound),
                    end: StatusIconGeometry.batteryPoint(forProgress: tailRange.upperBound),
                    options: []
                )
                context.restoreGState()
            }
        }

        if frame.headIsVisible, frame.beadAlpha > 0 {
            let center = StatusIconGeometry.batteryPoint(forProgress: frame.headProgress)
            let radius = lineWidth * 0.5 * 1.18
            context.setFillColor(highlightColor.copy(alpha: min(1, frame.beadAlpha) * highlightColor.alpha) ?? highlightColor)
            context.fillEllipse(in: CGRect(
                x: center.x - radius,
                y: center.y - radius,
                width: radius * 2,
                height: radius * 2
            ))
        }

        if frame.headIsVisible, frame.heartbeatAlpha > 0 {
            let center = StatusIconGeometry.batteryPoint(forProgress: frame.headProgress)
            let radius = lineWidth * 0.95 * frame.heartbeatScale
            context.setFillColor(highlightColor.copy(alpha: min(1, frame.heartbeatAlpha) * highlightColor.alpha) ?? highlightColor)
            context.fillEllipse(in: CGRect(
                x: center.x - radius,
                y: center.y - radius,
                width: radius * 2,
                height: radius * 2
            ))
        }
    }

    /// Draws the plug at the bolt's optical size and center, so the arc's top
    /// gap reads the same whichever indicator is showing.
    private static func drawBatteryPlug(
        boltScale: CGFloat,
        foreground: CGColor,
        in context: CGContext
    ) {
        let boltHeight = StatusIconGeometry.batteryChargingBolt().boundingBoxOfPath.height
        let targetHeight = boltHeight * boltScale * StatusIconGeometry.batteryPlugHeightScale
        var center = StatusIconGeometry.batteryTopIndicatorCenter(boltScale: boltScale)
        // The plug is drawn from a portrait symbol whose ink extends lower
        // than the bolt path. Nudge it up so it keeps clear of a tall centre
        // glyph (the input-source "拼" label).
        center.y -= StatusIconGeometry.batteryPlugTopLift
        drawBatteryPlug(
            targetHeight: targetHeight,
            center: center,
            foreground: foreground,
            in: context
        )
    }

    /// Draws the plug at an explicit optical height around `center`; the centre
    /// slot uses this so the plug matches the bolt it replaces (#253).
    private static func drawBatteryPlug(
        targetHeight: CGFloat,
        center: CGPoint,
        foreground: CGColor,
        in context: CGContext
    ) {
        guard targetHeight.isFinite, targetHeight > 0 else { return }
        drawOfficialSymbol(
            name: StatusIconGeometry.batteryPlugSymbolName,
            pointSize: batteryPlugPointSize(targetHeight: targetHeight),
            center: center,
            foreground: foreground,
            in: context
        )
    }



    private static func usesDarkStatusPalette(foreground: CGColor) -> Bool {
        guard let color = NSColor(cgColor: foreground)?.usingColorSpace(.deviceRGB) else {
            return false
        }
        return color.brightnessComponent < 0.5
    }

    static func bluetoothColor(foreground: CGColor) -> CGColor {
        usesDarkStatusPalette(foreground: foreground)
            ? bluetoothBlueOnLightBackground
            : bluetoothBlueOnDarkBackground
    }



    /// Where a label's visible ink is centred in the middle connection slot.
    ///
    /// Text shares the slot with the Wi-Fi, Ethernet, Bluetooth and input-source
    /// glyphs, so it is centred on the same point they are: the ink centre of
    /// `wifiSymbolCenter`, not a second anchor of its own.
    ///
    /// The historic `y = 87` anchor compensated the renderer's flipped text
    /// matrix with the wrong sign, so the drawn ink centre was
    /// `87 - 2 * bounds.midY` instead of `87`. That cancels only at the default
    /// percentage size: every larger label — a 160 % input-source marker above
    /// all — climbed up into the ring's charging indicator by twice its own
    /// half-height. Anchoring the ink centre itself makes the position
    /// independent of the text's size, which is what a label that follows the
    /// Wi-Fi size control needs.
    // Centre text shares the SF Symbol anchor so a label sits on the same slot
    // centre as the Wi-Fi glyph at every scale (issue #30). The ink-bounds
    // compensation below then keeps it optically centred.
    private static let centerTextInkCenter = wifiSymbolCenter

    /// Uses the middle connection position for a large, label-free percentage.


    private static func batteryValueFontSize(scale: Double) -> CGFloat {
        StatusIconGeometry.batteryValueBaseFontSize * CGFloat(scale)
    }

    static func batteryChargingBoltScale(textScale: Double) -> CGFloat {
        let boltHeight = StatusIconGeometry.batteryChargingBolt().boundingBoxOfPath.height
        let targetHeight = batteryTopIndicatorHeight(textScale: textScale)
        guard boltHeight.isFinite, boltHeight > 0, targetHeight > 0 else {
            return CGFloat(textScale / defaultBatteryValueTextScale)
                * StatusIconGeometry.batteryChargingBoltCalibration
        }
        return targetHeight / boltHeight
    }

    /// Height shared by every top-gap glyph. The bolt is calibrated to match the
    /// percentage numerals, and the plug matches the bolt.
    private static func batteryTopIndicatorHeight(textScale: Double) -> CGFloat {
        let fontSize = batteryValueFontSize(scale: textScale)
        let line = CTLineCreateWithAttributedString(
            NSAttributedString(
                string: "100",
                attributes: [.font: batteryValueFont(size: fontSize)]
            )
        )
        let glyphHeight = CTLineGetBoundsWithOptions(line, [.useGlyphPathBounds]).height
        guard glyphHeight.isFinite, glyphHeight > 0 else {
            return StatusIconGeometry.batteryChargingBolt().boundingBoxOfPath.height
                * CGFloat(textScale / defaultBatteryValueTextScale)
                * StatusIconGeometry.batteryChargingBoltCalibration
        }
        return CGFloat(glyphHeight) * StatusIconGeometry.batteryChargingBoltCalibration
    }

    /// Glyph-path ink width of a top-gap value string at its configured scale,
    /// measured the same way `drawSceneAccessoryText` centres it. Feeds the
    /// ring's top-gap width so three-digit values clear the arc ends.
    private static func accessoryTextInkWidth(_ text: IconTextState) -> CGFloat {
        // A trailing degree glyph rides toward the gap edge by design — the
        // numeric part is what stays centred — so only measure the number.
        let measured = text.text.count > 1 && text.text.hasSuffix("°")
            ? String(text.text.dropLast())
            : text.text
        let line = sceneTextLine(
            measured,
            color: CGColor(gray: 1, alpha: 1),
            fontSize: batteryValueFontSize(scale: text.scale)
        )
        return CTLineGetBoundsWithOptions(line, [.useGlyphPathBounds]).width
    }

    /// Top-gap arc length for a ring. Value text widens the gap to clear its own
    /// glyph ink (a three-digit "100" used to touch the arcs); fixed-width
    /// symbols (bolt, plug) keep the symbolic gap.
    static func ringTopGapWidth(gap: RingGapStyle, accessory: RingAccessoryState?) -> CGFloat {
        switch gap {
        case .indicator:
            return StatusIconGeometry.batteryChargingBoltTopGapWidth
        case .value, .closed:
            if case let .text(text)? = accessory {
                return StatusIconGeometry.batteryValueGapWidth(
                    clearingInkWidth: accessoryTextInkWidth(text)
                )
            }
            return StatusIconGeometry.batteryValueTopGapWidth
        }
    }

    /// Glyph height per point of symbol size, measured once. SF Symbols report
    /// sizes rounded to whole points, so this reference size stays large enough
    /// for the rounding to be negligible. This calibration asks only for the
    /// symbol's layout height; measuring ink here would rasterize a 200-point
    /// glyph at the previous path's 8x sampling and retain millions of bytes
    /// for an offset this path never reads.
    private static let batteryPlugHeightPerPoint: CGFloat = {
        let referencePointSize: CGFloat = 200
        let image = configuredSymbolImage(
            name: StatusIconGeometry.batteryPlugSymbolName,
            pointSize: referencePointSize,
            foreground: .labelColor
        )
        guard let image else { return 1.34 }
        let height = image.size.height
        guard height.isFinite, height > 0 else { return 1.34 }
        return height / referencePointSize
    }()

    private static func batteryPlugPointSize(targetHeight: CGFloat) -> CGFloat {
        let fallbackPointSize: CGFloat = 38
        let pointSize = targetHeight / batteryPlugHeightPerPoint
        return pointSize.isFinite && pointSize > 0 ? pointSize : fallbackPointSize
    }

    static var defaultCriticalColor: CGColor {
        CGColor(red: 255.0 / 255.0, green: 59.0 / 255.0, blue: 48.0 / 255.0, alpha: 1)
    }

    private static func batteryValueFont(size: CGFloat) -> NSFont {
        let fallback = NSFont.systemFont(ofSize: size, weight: .bold)
        guard let descriptor = fallback.fontDescriptor.withDesign(.rounded) else {
            return fallback
        }
        return NSFont(descriptor: descriptor, size: size) ?? fallback
    }

    private static func drawEthernet(
        in context: CGContext,
        foreground: CGColor
    ) {
        context.setStrokeColor(foreground)
        context.setLineWidth(StatusIconGeometry.ethernetStrokeWidth)
        for path in StatusIconGeometry.ethernetChevrons() {
            context.addPath(path)
            context.strokePath()
        }

        context.setFillColor(foreground)
        let radius = StatusIconGeometry.ethernetDotRadius
        for point in StatusIconGeometry.ethernetDots() {
            context.fillEllipse(
                in: CGRect(
                    x: point.x - radius,
                    y: point.y - radius,
                    width: radius * 2,
                    height: radius * 2
                )
            )
        }
    }



    static func centerSymbolPointSize(for scale: Double) -> CGFloat {
        guard scale.isFinite, scale > 0 else {
            return centerSymbolBasePointSize
        }
        return centerSymbolBasePointSize * CGFloat(scale)
    }

    static func centerTextPointSize(for scale: Double) -> CGFloat {
        centerSymbolPointSize(for: scale) * centerTextBaselineFactor
    }

    /// Optical height for the centre slot's vector bolt/plug. An SF Symbol's
    /// point size is not its ink height: at the default Wi-Fi scale (1.6) the
    /// Wi-Fi glyph's ink measures ~49.5 canvas units, while the vector bolt only
    /// reached 38 with the old 0.62 factor — visibly smaller than the glyph it
    /// replaces. 0.8 puts its ink back on the Wi-Fi glyph's height.
    static func centerChargingGlyphHeight(for scale: Double) -> CGFloat {
        centerSymbolPointSize(for: scale) * centerChargingGlyphHeightFactor
    }

    private static let centerChargingGlyphHeightFactor: CGFloat = 0.8

    private static func drawTintedImage(
        _ image: NSImage,
        maxDimension: CGFloat,
        center: CGPoint,
        tint: CGColor,
        inkCenterOffsetX: CGFloat = 0,
        in context: CGContext
    ) {
        let sourceSize = image.size
        guard sourceSize.width.isFinite,
              sourceSize.height.isFinite,
              sourceSize.width > 0,
              sourceSize.height > 0 else {
            return
        }

        let scale = min(
            maxDimension / sourceSize.width,
            maxDimension / sourceSize.height
        )
        let size = CGSize(
            width: sourceSize.width * scale,
            height: sourceSize.height * scale
        )
        let targetRect = CGRect(
            x: center.x - size.width / 2 - inkCenterOffsetX * scale,
            y: -(center.y + size.height / 2),
            width: size.width,
            height: size.height
        )

        context.saveGState()
        defer { context.restoreGState() }
        let graphicsContext = NSGraphicsContext(cgContext: context, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = graphicsContext
        context.scaleBy(x: 1, y: -1)
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        image.draw(
            in: targetRect,
            from: .zero,
            operation: .sourceOver,
            fraction: 1
        )
        context.setFillColor(tint)
        context.setBlendMode(.sourceIn)
        context.fill(targetRect)
        context.endTransparencyLayer()
    }



    private static func drawTemporaryConnectionMark(
        wifiScale: Double,
        in context: CGContext,
        foreground: CGColor
    ) {
        context.saveGState()
        defer { context.restoreGState() }
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        defer { context.endTransparencyLayer() }
        applyWiFiScale(wifiScale, in: context)

        context.setFillColor(foreground)
        context.setStrokeColor(foreground)
        context.setLineWidth(7)
        context.addPath(StatusIconGeometry.temporaryWedge())
        context.drawPath(using: .fillStroke)

        context.saveGState()
        context.setBlendMode(.clear)
        context.setLineWidth(2.5)
        context.addPath(StatusIconGeometry.temporaryScreenOutline())
        context.strokePath()
        context.addPath(StatusIconGeometry.temporaryScreenStand())
        context.fillPath()
        context.restoreGState()
    }

    private static func drawSharedConnectionMark(
        wifiScale: Double,
        in context: CGContext,
        foreground: CGColor
    ) {
        context.saveGState()
        defer { context.restoreGState() }
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        defer { context.endTransparencyLayer() }
        applyWiFiScale(wifiScale, in: context)

        context.setFillColor(foreground)
        context.setStrokeColor(foreground)
        context.setLineWidth(7)
        context.addPath(StatusIconGeometry.sharedWedge())
        context.drawPath(using: .fillStroke)

        context.saveGState()
        context.setBlendMode(.clear)
        context.addPath(StatusIconGeometry.sharedArrowCutout())
        context.fillPath()
        context.restoreGState()
    }

    private static func applyWiFiScale(_ wifiScale: Double, in context: CGContext) {
        let scale = CGFloat(wifiScale)
        guard scale.isFinite, scale > 0, scale != 1 else { return }

        let pivot = wifiSymbolCenter
        context.translateBy(x: pivot.x, y: pivot.y)
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -pivot.x, y: -pivot.y)
    }

    /// A Wi-Fi icon at full strength.
    ///
    /// "Use Wi-Fi icon for Ethernet" is a look, not a reading: the link is a
    /// cable, so there is no signal for the icon to report. Borrowing the Wi-Fi
    /// radio's RSSI anyway made the icon answer a question nobody asked — it
    /// went flat and grey with Wi-Fi off, and moved with the Wi-Fi signal beside
    /// a row that was on a cable.




    /// Draws an SF Symbol so its visible ink, not its layout box, lands on
    /// `center`.
    ///
    /// `NSImage`'s symbol box carries side bearings, and the ink is not
    /// symmetric inside it: `wifi` at the default size reports an 81-point box
    /// while its ink bbox centre sits 0.344 points left of the box centre.
    /// Centering the box therefore still leaves the glyph visibly left of the
    /// hand-drawn battery ring, which is the recurrence of #30. Measure and
    /// apply that bearing here, once per symbol configuration.
    private static func drawOfficialSymbol(
        name: String,
        variableValue: Double = 1.0,
        pointSize: CGFloat,
        center: CGPoint = wifiSymbolCenter,
        foreground: CGColor,
        in context: CGContext
    ) {
        guard let symbol = configuredSymbol(
            name: name,
            variableValue: variableValue,
            pointSize: pointSize,
            foreground: NSColor(cgColor: foreground) ?? .labelColor
        ) else { return }

        context.saveGState()
        defer { context.restoreGState() }

        let gc = NSGraphicsContext(cgContext: context, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = gc

        context.scaleBy(x: 1, y: -1)

        let targetRect = CGRect(
            x: center.x - symbol.image.size.width / 2 - symbol.inkCenterOffsetX,
            y: -(center.y + symbol.image.size.height / 2),
            width: symbol.image.size.width,
            height: symbol.image.size.height
        )
        symbol.image.draw(in: targetRect)
    }

    private struct ConfiguredSymbol {
        let image: NSImage
        let inkCenterOffsetX: CGFloat
    }

    private static func configuredSymbol(
        name: String,
        variableValue: Double = 1.0,
        pointSize: CGFloat,
        foreground: NSColor
    ) -> ConfiguredSymbol? {
        guard let image = configuredSymbolImage(
            name: name,
            variableValue: variableValue,
            pointSize: pointSize,
            foreground: foreground
        ) else { return nil }

        let key = SymbolInkKey(
            name: name,
            variableValue: variableValue,
            pointSize: Double(pointSize)
        )
        let offset = symbolInkOffsetCache.offsetX(for: key) {
            measureInkCenterOffsetX(of: image)
        }
        return ConfiguredSymbol(image: image, inkCenterOffsetX: offset)
    }

    private static func configuredSymbolImage(
        name: String,
        variableValue: Double = 1.0,
        pointSize: CGFloat,
        foreground: NSColor
    ) -> NSImage? {
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .semibold)
            .applying(.init(hierarchicalColor: foreground))
        let image: NSImage?
        if #available(macOS 13.0, *) {
            image = NSImage(
                systemSymbolName: name,
                variableValue: variableValue,
                accessibilityDescription: nil
            )
        } else {
            image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
        }
        return image?.withSymbolConfiguration(config)
    }

    /// Horizontal distance from the image's layout-box centre to the centre of
    /// its visible ink. Rasterising at 6x keeps the measurement below the
    /// 0.25-point quantum of the 120-unit icon grid. Imported files cap their
    /// measurement context independently because their logical point size can
    /// be much larger than their bounded decoded bitmap.
    private static func measureInkCenterOffsetX(
        of image: NSImage,
        maximumPixelLength: Int? = nil
    ) -> CGFloat {
        let defaultPixelScale: CGFloat = 6
        let pixelScale: CGFloat
        if let maximumPixelLength {
            let largestLogicalDimension = max(image.size.width, image.size.height)
            guard maximumPixelLength > 0,
                  largestLogicalDimension.isFinite,
                  largestLogicalDimension > 0 else {
                return 0
            }
            pixelScale = min(
                defaultPixelScale,
                CGFloat(maximumPixelLength) / largestLogicalDimension
            )
        } else {
            pixelScale = defaultPixelScale
        }
        let width = Int((image.size.width * pixelScale).rounded(.up))
        let height = Int((image.size.height * pixelScale).rounded(.up))
        guard width > 0, height > 0,
              width <= 16_384, height <= 16_384,
              let context = CGContext(
                  data: nil,
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bytesPerRow: width * 4,
                  space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else {
            return 0
        }

        context.scaleBy(x: pixelScale, y: pixelScale)
        let graphicsContext = NSGraphicsContext(cgContext: context, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphicsContext
        image.draw(in: CGRect(origin: .zero, size: image.size))
        NSGraphicsContext.restoreGraphicsState()

        guard let data = context.data else { return 0 }
        let bytesPerRow = context.bytesPerRow
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        var minX = width
        var maxX = -1
        for y in 0..<height {
            let row = y * bytesPerRow
            for x in 0..<width {
                guard bytes[row + x * 4 + 3] > 0 else { continue }
                minX = min(minX, x)
                maxX = max(maxX, x)
            }
        }
        guard minX <= maxX else { return 0 }

        let inkMidX = (CGFloat(minX) + CGFloat(maxX) + 1) / 2 / pixelScale
        return inkMidX - image.size.width / 2
    }

}

extension StatusIconRenderer {
    /// The two surfaces one menu bar icon is drawn on.
    struct MenuBarLayers {
        /// Template image for every monochrome primitive. The system tints it for
        /// the menu bar's current Space and keeps the tint live while a Space
        /// switch is dragged, and it also reserves the item's footprint.
        let base: NSImage
        /// Custom-colour raster for the primitives that carry a status colour, or
        /// `nil` when the icon is monochrome.
        let overlay: CGImage?

        init(base: NSImage, overlay: CGImage? = nil) {
            self.base = base
            self.overlay = overlay
        }
    }

    /// Splits a scene into the template base and the custom-colour overlay.
    ///
    /// The base carries every monochrome primitive, and the overlay carries the
    /// status colours on top of it, which is the order the renderer already
    /// paints in; compositing them reproduces the scene while letting the system
    /// re-tint the monochrome primitives for the Space that is on top (#112).
    @MainActor
    static func menuBarLayers(
        scene: IconSceneState,
        size: CGFloat,
        scale: CGFloat,
        appearance: NSAppearance?,
        phase: ChargingEffectPhase? = nil
    ) -> MenuBarLayers? {
        guard size.isFinite, scale.isFinite, size > 0, scale > 0 else { return nil }

        let base: NSImage
        if let templateBase = menuBarTemplateBase(
            scene: scene,
            size: size,
            scale: scale,
            appearance: appearance
        ) {
            base = templateBase
        } else if !scene.chromaticRegions.isEmpty,
                  let placeholder = transparentMenuBarImage(size: size, scale: scale) {
            // The monochrome primitives could not be rasterized but the scene
            // still carries status colours: keep the item's footprint so the
            // chromatic overlay is still visible.
            placeholder.isTemplate = true
            base = placeholder
        } else {
            return nil
        }

        return MenuBarLayers(
            base: base,
            overlay: menuBarChromaticImage(
                scene: scene,
                size: size,
                scale: scale,
                appearance: appearance,
                phase: phase
            )
        )
    }

    /// The template base alone: every monochrome primitive, marked so the system
    /// re-tints it for the Space that is on top.
    ///
    /// This is the half of `menuBarLayers` that changes only when the icon state
    /// does, so the animation path can leave it installed across ticks and
    /// rasterize the overlay on its own. `nil` means the primitives could not be
    /// produced; callers keep the icon they are already showing and retry on the
    /// next state change.
    @MainActor
    static func menuBarTemplateBase(
        scene: IconSceneState,
        size: CGFloat,
        scale: CGFloat,
        appearance: NSAppearance?
    ) -> NSImage? {
        guard size.isFinite, scale.isFinite, size > 0, scale > 0 else { return nil }
        guard let image = image(
            scene: scene,
            size: size,
            scale: scale,
            appearance: appearance,
            phase: nil,
            regions: scene.templateRegions,
            supersample: 2
        ) else {
            return nil
        }
        image.isTemplate = true
        return image
    }

    /// The custom-colour half of the same split, or `nil` when the scene draws
    /// with the label colour alone and there is nothing to overlay.
    ///
    /// The animated overlay is built through this entry point so a 20-Hz tick
    /// never re-rasterizes the monochrome primitives.
    @MainActor
    static func menuBarChromaticImage(
        scene: IconSceneState,
        size: CGFloat,
        scale: CGFloat,
        appearance: NSAppearance?,
        phase: ChargingEffectPhase? = nil
    ) -> CGImage? {
        guard size.isFinite, scale.isFinite, size > 0, scale > 0 else { return nil }
        let regions = scene.chromaticRegions
        guard !regions.isEmpty else { return nil }
        return render(
            scene: scene,
            environment: renderEnvironment(size: size, scale: scale, appearance: appearance, supersample: 2),
            phase: phase,
            regions: regions
        )
    }

    /// Applies the menu bar's template rule to an already-rendered image. The
    /// decision is derived only from the scene's colour roles, so it is stable
    /// across appearances and matches the render cache, whose key already includes
    /// the scene.
    static func menuBarTemplateAdjusted(
        _ image: NSImage,
        scene: IconSceneState,
        regions: IconSceneRegion = .all
    ) -> NSImage {
        image.isTemplate = regions.isSubset(of: scene.templateRegions)
        return image
    }

    static func render(
        scene: IconSceneState,
        environment: StatusIconRenderEnvironment,
        phase: ChargingEffectPhase? = nil,
        regions: IconSceneRegion = .all
    ) -> CGImage? {
        let size = environment.size
        let scale = environment.scale
        guard size.isFinite, scale.isFinite, size > 0, scale > 0 else { return nil }

        // Menu-bar output supersamples (environment.supersample > 1): draw onto a
        // larger grid, then resample once to the target pixel size. Rasterising
        // the SF Symbol straight at the final ~12-18 pt size snapped its
        // anti-aliased ink to the pixel grid by up to a physical pixel, varying
        // with icon size (the #30 size-dependent residual). One high-quality
        // downsample removes that per-size snapping and puts the glyph on the
        // same pixel grid as the ring.
        let supersample = max(1, min(4, environment.supersample))
        let workingScale = scale * CGFloat(supersample)
        let pixelLength = (size * workingScale).rounded(.up)
        guard pixelLength.isFinite,
              let pixelDimension = Int(exactly: pixelLength),
              pixelDimension > 0,
              pixelDimension <= Int.max / 4,
              let context = CGContext(
                  data: nil,
                  width: pixelDimension,
                  height: pixelDimension,
                  bitsPerComponent: 8,
                  bytesPerRow: pixelDimension * 4,
                  space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else {
            return nil
        }

        context.scaleBy(x: workingScale, y: workingScale)
        guard draw(
            scene: scene,
            in: context,
            size: size,
            foreground: environment.foreground,
            criticalColor: environment.criticalColor,
            statusPalette: environment.statusPalette,
            phase: phase,
            regions: regions
        ) else {
            return nil
        }
        guard let hiImage = context.makeImage() else { return nil }
        guard supersample > 1 else { return hiImage }

        let finalLength = (size * scale).rounded(.up)
        guard finalLength.isFinite,
              let finalDimension = Int(exactly: finalLength),
              finalDimension > 0,
              finalDimension <= Int.max / 4,
              let finalContext = CGContext(
                  data: nil,
                  width: finalDimension,
                  height: finalDimension,
                  bitsPerComponent: 8,
                  bytesPerRow: finalDimension * 4,
                  space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else {
            return hiImage
        }
        finalContext.interpolationQuality = .high
        finalContext.draw(hiImage, in: CGRect(x: 0, y: 0, width: finalDimension, height: finalDimension))
        return finalContext.makeImage() ?? hiImage
    }

    static func image(
        scene: IconSceneState,
        size: CGFloat,
        scale: CGFloat,
        appearance: NSAppearance? = nil,
        phase: ChargingEffectPhase? = nil,
        regions: IconSceneRegion = .all,
        supersample: Int = 1
    ) -> NSImage? {
        guard size.isFinite, scale.isFinite, size > 0, scale > 0 else { return nil }

        // Validate the scene and dimensions synchronously while keeping an NSImage
        // drawing handler so automatic appearances resolve again on every draw.
        guard render(
            scene: scene,
            environment: renderEnvironment(size: size, scale: scale, appearance: appearance, supersample: supersample),
            phase: phase,
            regions: regions
        ) != nil else {
            return nil
        }

        return NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            var didDraw = false
            let draw = {
                guard let context = NSGraphicsContext.current?.cgContext,
                      let cgImage = render(
                          scene: scene,
                          environment: renderEnvironment(size: size, scale: scale, appearance: nil, supersample: supersample),
                          phase: phase,
                          regions: regions
                      ) else {
                    return
                }
                context.saveGState()
                context.draw(cgImage, in: rect)
                context.restoreGState()
                didDraw = true
            }
            if let appearance {
                appearance.performAsCurrentDrawingAppearance(draw)
            } else {
                draw()
            }
            return didDraw
        }
    }

    static func renderEnvironment(
        size: CGFloat,
        scale: CGFloat,
        appearance: NSAppearance?,
        supersample: Int = 1
    ) -> StatusIconRenderEnvironment {
        let resolvedAppearance = appearance ?? NSAppearance.currentDrawing()
        let match = resolvedAppearance.bestMatch(from: [.aqua, .darkAqua])
        var isDark = match == .darkAqua
        if match == nil {
            // No aqua/darkAqua match (e.g. a vibrant appearance): fall back to
            // the label colour's own brightness so dark bars still get white
            // ink instead of an invisible black.
            var labelBrightness: CGFloat = 0
            resolvedAppearance.performAsCurrentDrawingAppearance {
                labelBrightness = NSColor.labelColor.usingColorSpace(.deviceRGB)?.brightnessComponent ?? 0
            }
            isDark = labelBrightness > 0.5
        }
        let palette = BatteryStatusColorPalette.resolved(appearance: resolvedAppearance)
        return StatusIconRenderEnvironment(
            size: size,
            scale: scale,
            foreground: CGColor(gray: isDark ? 1 : 0, alpha: 1),
            criticalColor: palette.critical,
            statusPalette: palette,
            supersample: supersample
        )
    }

    /// Draws only the resolved visual state. The current renderer supports the
    /// one continuous ring produced by the mapper; empty or segmented ring
    /// arrays return false so unsupported scenes cannot masquerade as blank or
    /// partial output.
    @discardableResult
    static func draw(
        scene: IconSceneState,
        in context: CGContext,
        size: CGFloat,
        foreground: CGColor,
        criticalColor: CGColor,
        statusPalette: BatteryStatusColorPalette? = nil,
        phase: ChargingEffectPhase? = nil,
        regions: IconSceneRegion = .all
    ) -> Bool {
        guard size.isFinite, size > 0, supports(scene) else { return false }
        let darkInk = (NSColor(cgColor: foreground)?.usingColorSpace(.deviceRGB)?.brightnessComponent ?? 0) >= 0.5
        let palette = (statusPalette ?? .inferred(foreground: foreground, critical: criticalColor))
            .applying(scene.statusColors, darkAppearance: darkInk)
            .applying(
                bluetoothIcon: scene.bluetoothIconColor,
                foreground: foreground,
                darkAppearance: darkInk
            )

        context.saveGState()
        defer { context.restoreGState() }

        let scale = size / StatusIconGeometry.canvas.width
        context.translateBy(x: 0, y: size)
        context.scaleBy(x: scale, y: -scale)
        context.setLineCap(.round)
        context.setLineJoin(.round)

        if let ring = scene.outerRing {
            drawSceneRing(
                ring,
                in: context,
                foreground: foreground,
                statusPalette: palette,
                phase: phase,
                regions: regions
            )
        }
        if let center = scene.center, regions.contains(.center) {
            drawSceneCenter(center, in: context, foreground: foreground, statusPalette: palette)
        }
        if let footer = scene.footer {
            drawSceneFooter(
                footer,
                in: context,
                foreground: foreground,
                statusPalette: palette,
                regions: regions
            )
        }
        return true
    }

    private static func supports(_ scene: IconSceneState) -> Bool {
        if let ring = scene.outerRing {
            switch ring.layout {
            case .standard:
                guard ring.segments.count == 1 else { return false }
            case .leftRight:
                let positions = ring.segments.compactMap(\.position)
                guard ring.segments.count == 2,
                      positions.count == 2,
                      Set(positions) == Set([.left, .right]) else { return false }
            }
        }
        if case let .dots(dots) = scene.footer,
           dots.count > StatusIconGeometry.volumeDots().count {
            return false
        }
        return true
    }

    private static func drawAirPodsRing(
        _ ring: OuterRingState,
        in context: CGContext,
        foreground: CGColor,
        statusPalette: BatteryStatusColorPalette,
        regions: IconSceneRegion
    ) {
        // The dual layout used to size its gap from the value-text width even
        // for a bolt or plug, which left a wide hole between the arc ends.
        let sharedTopGapWidth: CGFloat? = ring.accessory == nil
            ? nil
            : StatusIconRenderer.ringTopGapWidth(gap: ring.gap, accessory: ring.accessory)
                * CGFloat(ring.gapWidthScale)
        let lineWidth = min(12, 8 * CGFloat(ring.strokeScale))
        if regions.contains(.ringTrack) {
            context.setLineWidth(lineWidth)
            context.setStrokeColor(sceneColor(for: ring.inactiveColor, foreground: foreground, statusPalette: statusPalette))
            for position in [RingSegmentPosition.left, .right] {
                context.addPath(StatusIconGeometry.airPodsTrack(position: position, topGapWidth: sharedTopGapWidth))
            }
            context.strokePath()
        }
        if regions.contains(.ringFill) {
            for segment in ring.segments {
                guard let position = segment.position else { continue }
                context.setLineWidth(lineWidth)
                context.setStrokeColor(sceneColor(for: segment.color, foreground: foreground, statusPalette: statusPalette))
                context.addPath(StatusIconGeometry.airPodsArc(
                    position: position,
                    progress: segment.progress,
                    topGapWidth: sharedTopGapWidth
                ))
                context.strokePath()
            }
        }
    }

    private static func resolvedCenterSymbolName(name: String, fallback: String?, color: IconColorRole) -> String {
        if availableSymbol(name) { return name }
        if let fallback, availableSymbol(fallback) { return fallback }
        return color == .bluetooth ? BluetoothDeviceRowIcon.genericSymbol : "wifi"
    }

    private static let airPodsTopSymbolHeightsPerPoint: [String: CGFloat] = {
        ["airpods", "headphones"].reduce(into: [:]) { heights, name in
            let referencePointSize: CGFloat = 200
            if let height = configuredSymbol(
                name: name, pointSize: referencePointSize, foreground: .labelColor
            )?.image.size.height, height.isFinite, height > 0 {
                heights[name] = height / referencePointSize
            }
        }
    }()

    private static func airPodsTopSymbolPointSize(name: String, targetHeight: CGFloat) -> CGFloat {
        let heightPerPoint = airPodsTopSymbolHeightsPerPoint[name] ?? 1.34
        let pointSize = targetHeight / heightPerPoint
        return pointSize.isFinite && pointSize > 0 ? pointSize : 18
    }

    private static func drawAirPodsTopSymbol(
        _ symbol: IconSymbolState,
        foreground: CGColor,
        statusPalette: BatteryStatusColorPalette,
        in context: CGContext
    ) {
        switch symbol.source {
        case let .symbol(name, variableValue, fallback):
            let resolvedName = resolvedCenterSymbolName(name: name, fallback: fallback, color: symbol.color)
            let usesFallback = !availableSymbol(name)
            let indicatorTextScale = symbol.scale
            let center = StatusIconGeometry.batteryTopIndicatorCenter(
                boltScale: batteryChargingBoltScale(textScale: indicatorTextScale)
            )
            let calibratedHeight = batteryTopIndicatorHeight(textScale: indicatorTextScale)
            let availableHeight = max(1, center.y * 2 - 2)
            let pointSize = airPodsTopSymbolPointSize(
                name: resolvedName,
                targetHeight: min(calibratedHeight, availableHeight)
            )
            drawOfficialSymbol(
                name: resolvedName,
                variableValue: usesFallback ? 1 : (variableValue ?? 1),
                pointSize: pointSize,
                center: center,
                foreground: sceneColor(for: symbol.color, foreground: foreground, statusPalette: statusPalette),
                in: context
            )
        case .primitive(.bolt):
            // #361: the dual (left/right) ring's top marker can be a hardware
            // ring's charging bolt, which is a primitive rather than a symbol —
            // draw it with the same battery geometry the single ring uses.
            let indicatorScale = batteryChargingBoltScale(textScale: symbol.scale)
            let bolt = StatusIconGeometry.batteryChargingBolt(scale: indicatorScale)
            context.setFillColor(
                sceneColor(for: symbol.color, foreground: foreground, statusPalette: statusPalette)
            )
            context.addPath(bolt)
            context.fillPath()
        case .primitive(.plug):
            drawBatteryPlug(
                boltScale: batteryChargingBoltScale(textScale: symbol.scale),
                foreground: sceneColor(for: symbol.color, foreground: foreground, statusPalette: statusPalette),
                in: context
            )
        case .primitive:
            // The other primitives (wired port, screen/arrow wedges) are centre
            // artwork, not top markers; nothing to draw in the accessory slot.
            return
        case .image:
            return
        }
    }

    private static func drawSceneRing(
        _ ring: OuterRingState,
        in context: CGContext,
        foreground: CGColor,
        statusPalette: BatteryStatusColorPalette,
        phase: ChargingEffectPhase?,
        regions: IconSceneRegion
    ) {
        let drawsRing = !regions.isDisjoint(with: [.ringTrack, .ringFill, .ringEffect])
        let drawsAccessory = regions.contains(.ringAccessory) && ring.accessory != nil
        guard drawsRing || drawsAccessory else { return }

        if ring.layout == .leftRight {
            drawAirPodsRing(ring, in: context, foreground: foreground, statusPalette: statusPalette, regions: regions)
            if regions.contains(.ringAccessory), let accessory = ring.accessory {
                context.saveGState()
                context.setShadow(
                    offset: CGSize(width: 0, height: 0.75),
                    blur: 0.75,
                    color: CGColor(gray: 0, alpha: 0.38)
                )
                switch accessory {
                case let .symbol(symbol):
                    drawAirPodsTopSymbol(symbol, foreground: foreground, statusPalette: statusPalette, in: context)
                case let .text(text):
                    let fontSize = batteryValueFontSize(scale: text.scale)
                    drawSceneAccessoryText(
                        text.text,
                        color: sceneColor(for: text.color, foreground: foreground, statusPalette: statusPalette),
                        fontSize: fontSize,
                        baseline: StatusIconGeometry.batteryValueBaseline(fontSize: fontSize),
                        in: context
                    )
                }
                context.restoreGState()
            }
            return
        }

        guard let segment = ring.segments.first else { return }
        let hasTopGap = ring.gap != .closed
        let topGapWidth = ringTopGapWidth(gap: ring.gap, accessory: ring.accessory)
            * CGFloat(ring.gapWidthScale)
        let lineWidth = 8 * CGFloat(ring.strokeScale)

        // In `.split` mode the top gap carries no progress, so the arc and its
        // charging effect follow a progress-space head that fills the visible
        // arc evenly (left half 0–50%, right half 50–100%, #205).
        let drawProgress = ring.gapProgressMode == .split
            ? StatusIconGeometry.splitFillProgress(
                forProgress: segment.progress,
                hasTopGap: hasTopGap,
                topGapWidth: topGapWidth
            )
            : segment.progress

        let arcColor = sceneColor(for: segment.color, foreground: foreground, statusPalette: statusPalette)
        let effectFrame = ring.effect.flatMap { _ in
            phase.flatMap {
                ChargingEffectPolicy.frame(
                    progress: drawProgress,
                    phase: $0,
                    hasTopGap: hasTopGap,
                    topGapWidth: topGapWidth
                )
            }
        }
        let effectHighlight = effectFrame.map { _ in ChargingEffectPalette.automaticHighlight(for: arcColor) }

        if regions.contains(.ringTrack) {
            context.setLineWidth(lineWidth)
            context.setStrokeColor(sceneColor(for: ring.inactiveColor, foreground: foreground, statusPalette: statusPalette))
            context.addPath(StatusIconGeometry.batteryTrack(hasTopGap: hasTopGap, topGapWidth: topGapWidth))
            context.strokePath()
        }

        if regions.contains(.ringFill) {
            context.setLineWidth(lineWidth)
            context.setStrokeColor(arcColor)
            context.addPath(StatusIconGeometry.batteryFill(
                progress: drawProgress,
                hasTopGap: hasTopGap,
                topGapWidth: topGapWidth
            ))
            context.strokePath()
        }

        if regions.contains(.ringEffect), let effectFrame, let effectHighlight {
            drawChargingEffect(
                effectFrame,
                highlightColor: effectHighlight,
                lineWidth: lineWidth,
                hasTopGap: hasTopGap,
                topGapWidth: topGapWidth,
                in: context
            )
        }

        guard regions.contains(.ringAccessory), let accessory = ring.accessory else { return }
        context.saveGState()
        context.setShadow(
            offset: CGSize(width: 0, height: 0.75),
            blur: 0.75,
            color: CGColor(gray: 0, alpha: 0.38)
        )
        defer { context.restoreGState() }

        switch accessory {
        case let .text(text):
            drawSceneAccessoryText(
                text.text,
                color: sceneColor(for: text.color, foreground: foreground, statusPalette: statusPalette),
                fontSize: batteryValueFontSize(scale: text.scale),
                baseline: StatusIconGeometry.batteryValueBaseline(fontSize: batteryValueFontSize(scale: text.scale)),
                in: context
            )
        case let .symbol(symbol):
            if case .primitive(.bolt) = symbol.source {
                let baseColor = sceneColor(for: symbol.color, foreground: foreground, statusPalette: statusPalette)
                let indicatorScale = batteryChargingBoltScale(textScale: symbol.scale)
                let heartbeatFrame = ring.effect?.pulsesAccessory == true ? effectFrame : nil
                let bolt = heartbeatFrame.map { frame in
                    StatusIconGeometry.batteryChargingBolt(
                        basePath: StatusIconGeometry.batteryChargingBolt(scale: indicatorScale),
                        centeredScale: CGFloat(frame.boltScale),
                        fitting: StatusIconGeometry.canvas
                    )
                } ?? StatusIconGeometry.batteryChargingBolt(scale: indicatorScale)
                var boltColor = baseColor
                if let heartbeatFrame {
                    let highlight = ring.effect?.tintsAccessory == true
                        ? ChargingEffectPalette.chargingBoltHighlight(for: arcColor, using: effectHighlight ?? arcColor)
                        : baseColor
                    boltColor = ChargingEffectPalette.blend(
                        baseColor,
                        with: highlight,
                        amount: heartbeatFrame.boltArcColorAmount
                    )
                }
                context.setFillColor(boltColor)
                context.addPath(bolt)
                context.fillPath()
            } else if case .primitive(.plug) = symbol.source {
                drawBatteryPlug(
                    boltScale: batteryChargingBoltScale(textScale: symbol.scale),
                    foreground: sceneColor(for: symbol.color, foreground: foreground, statusPalette: statusPalette),
                    in: context
                )
            } else {
                drawSceneSymbol(
                    symbol,
                    center: StatusIconGeometry.batteryTopIndicatorCenter(
                        boltScale: batteryChargingBoltScale(textScale: symbol.scale)
                    ),
                    foreground: foreground,
                    statusPalette: statusPalette,
                    in: context
                )
            }
        }
    }

    private static func drawSceneCenter(
        _ center: CenterState,
        in context: CGContext,
        foreground: CGColor,
        statusPalette: BatteryStatusColorPalette
    ) {
        switch center {
        case let .text(text):
            let fontSize = centerTextPointSize(for: centerScale(of: text.scale, normalized: text.normalizedSizePercentage))
            let color = sceneColor(for: text.color, foreground: foreground, statusPalette: statusPalette)
            if text.text.count > 1, text.text.hasSuffix("°") {
                // Keep the number optically centred and let the degree symbol sit
                // to its right without shifting the digits left.
                let numberLine = sceneTextLine(String(text.text.dropLast()), color: color, fontSize: fontSize)
                let numberBounds = CTLineGetBoundsWithOptions(numberLine, [.useGlyphPathBounds])
                drawSceneAccessoryText(
                    text.text,
                    color: color,
                    fontSize: fontSize,
                    baseline: CGPoint(
                        x: centerTextInkCenter.x,
                        y: centerTextInkCenter.y + numberBounds.midY
                    ),
                    degreeLift: -fontSize * 0.42,
                    in: context
                )
                return
            }
            let line = sceneTextLine(text.text, color: color, fontSize: fontSize)
            let bounds = CTLineGetBoundsWithOptions(line, [.useGlyphPathBounds])
            context.setFillColor(color)
            // CoreText measures ink y-up while the text matrix flips glyphs, so
            // the baseline sits *below* the target by the bounds' own midY.
            // Subtracting it here is what pushed larger labels upwards.
            context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
            context.textPosition = CGPoint(
                x: centerTextInkCenter.x - bounds.midX,
                y: centerTextInkCenter.y + bounds.midY
            )
            CTLineDraw(line, context)
        case let .symbol(symbol):
            drawSceneSymbol(
                symbol,
                center: wifiSymbolCenter,
                foreground: foreground,
                statusPalette: statusPalette,
                in: context,
                normalizedSizePercentage: symbol.normalizedSizePercentage
            )
        }
    }

    /// Applies the V1 explicit visible-size percentage when present.
    ///
    /// The scale arriving here is already the final one: `IconPaletteResolver`
    /// multiplied it by the appearance's centre factor. Only an explicit
    /// `normalizedSizePercentage` replaces it (that is an absolute visible-ink
    /// height), so the legacy path must not scale again.
    private static func centerScale(of scale: Double, normalized: Double?) -> Double {
        guard let normalized else { return scale }
        return IconCenterSizingPolicy.drawingMultiplier(
            percentage: normalized,
            referenceVisibleHeight: IconCenterSizingPolicy.baselineVisibleHeight
        )
    }

    private static func drawSceneSymbol(
        _ symbol: IconSymbolState,
        center: CGPoint,
        foreground: CGColor,
        statusPalette: BatteryStatusColorPalette,
        in context: CGContext,
        normalizedSizePercentage: Double? = nil
    ) {
        let tint = sceneColor(for: symbol.color, foreground: foreground, statusPalette: statusPalette)
        let pointSize = centerSymbolPointSize(
            for: centerScale(of: symbol.scale, normalized: normalizedSizePercentage)
        )
        switch symbol.source {
        case let .primitive(primitive):
            switch primitive {
            case .wiredPort:
                drawEthernet(in: context, foreground: tint)
            case .screenWedge:
                drawTemporaryConnectionMark(wifiScale: symbol.scale, in: context, foreground: tint)
            case .arrowWedge:
                drawSharedConnectionMark(wifiScale: symbol.scale, in: context, foreground: tint)
            case .bolt:
                // The charge glyphs are vector art authored for the top gap, so
                // the centre slot sizes them from its own point budget and moves
                // their ink centre onto the slot anchor (#253).
                let path = StatusIconGeometry.batteryChargingBolt(
                    centeredAt: center,
                    targetHeight: centerChargingGlyphHeight(for: symbol.scale)
                )
                context.setFillColor(tint)
                context.addPath(path)
                context.fillPath()
            case .plug:
                // The plug's strokes are thinner than the bolt's solid body, so
                // it is drawn 20% taller for the same visual weight — the same
                // rule the top gap uses.
                drawBatteryPlug(
                    targetHeight: centerChargingGlyphHeight(for: symbol.scale)
                        * StatusIconGeometry.batteryPlugHeightScale,
                    center: center,
                    foreground: tint,
                    in: context
                )
            case let .batteryVertical(level, charging):
                // Vertical battery shell in plain ink, filled from the bottom
                // by the current level. While charging a bigger yellow bolt
                // with a black edge sits inside it.
                let totalHeight = pointSize * 0.78
                let width = pointSize * 0.42
                let capHeight = pointSize * 0.07
                let capWidth = width * 0.38
                let corner = width * 0.16
                let stroke = max(1, pointSize * 0.045)
                let bodyHeight = totalHeight - capHeight
                let bodyRect = CGRect(
                    x: center.x - width / 2,
                    y: center.y - totalHeight / 2,
                    width: width,
                    height: bodyHeight
                )
                let capRect = CGRect(
                    x: center.x - capWidth / 2,
                    y: bodyRect.maxY,
                    width: capWidth,
                    height: capHeight
                )
                context.setFillColor(tint)
                context.addPath(CGPath(rect: capRect, transform: nil))
                context.fillPath()

                let outline = CGPath(
                    roundedRect: bodyRect.insetBy(dx: stroke / 2, dy: stroke / 2),
                    cornerWidth: corner,
                    cornerHeight: corner,
                    transform: nil
                )
                context.setStrokeColor(tint)
                context.setLineWidth(stroke)
                context.addPath(outline)
                context.strokePath()

                let clamped = min(max(level, 0), 1)
                if clamped > 0 {
                    let inset = stroke * 1.4
                    let inner = bodyRect.insetBy(dx: inset, dy: inset)
                    let fillRect = CGRect(
                        x: inner.minX,
                        y: inner.minY,
                        width: inner.width,
                        height: inner.height * CGFloat(clamped)
                    )
                    context.setFillColor(tint)
                    context.addPath(CGPath(
                        roundedRect: fillRect,
                        cornerWidth: max(0, corner - inset),
                        cornerHeight: max(0, corner - inset),
                        transform: nil
                    ))
                    context.fillPath()
                }

                if charging {
                    let boltHeight = pointSize * 0.48
                    let bolt = StatusIconGeometry.batteryChargingBolt(
                        centeredAt: center, targetHeight: boltHeight
                    )
                    context.setFillColor(NSColor.systemYellow.cgColor)
                    context.addPath(bolt)
                    context.fillPath()
                    context.setStrokeColor(NSColor.black.cgColor)
                    context.setLineWidth(max(1, pointSize * 0.05))
                    context.addPath(bolt)
                    context.strokePath()
                }
            }
        case let .symbol(name, variableValue, fallback):
            let chosen = availableSymbol(name) ? name : fallback.flatMap { availableSymbol($0) ? $0 : nil }
            let resolved = chosen ?? (symbol.color == .bluetooth ? BluetoothDeviceRowIcon.genericSymbol : "wifi")
            drawOfficialSymbol(
                name: resolved,
                variableValue: chosen == nil ? 1 : (variableValue ?? 1),
                pointSize: pointSize,
                center: center,
                foreground: tint,
                in: context
            )
        case let .image(url, fallbackSymbol):
            if let image = IconImageDecodeCache.shared.decodedImage(for: url) {
                guard let representation = image.representations.first else { return }
                let inkOffsetX = imageInkOffsetCache.offsetX(
                    for: url,
                    image: image,
                    pixelWidth: representation.pixelsWide,
                    pixelHeight: representation.pixelsHigh
                ) {
                    measureInkCenterOffsetX(
                        of: image,
                        maximumPixelLength: 1024
                    )
                }
                drawTintedImage(image,
                                maxDimension: 42 * (pointSize / centerSymbolBasePointSize),
                                center: center,
                                tint: tint,
                                inkCenterOffsetX: inkOffsetX,
                                in: context)
            } else {
                let fallback = availableSymbol(fallbackSymbol)
                    ? fallbackSymbol
                    : BluetoothDeviceRowIcon.genericSymbol
                drawOfficialSymbol(name: fallback, pointSize: pointSize, center: center,
                                   foreground: tint, in: context)
            }
        }
    }

    private static func availableSymbol(_ name: String) -> Bool {
        NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil
    }

    private static func drawSceneFooter(
        _ footer: FooterState,
        in context: CGContext,
        foreground: CGColor,
        statusPalette: BatteryStatusColorPalette,
        regions: IconSceneRegion
    ) {
        guard !regions.isDisjoint(with: [.footerTrack, .footerFill]) else { return }

        switch footer {
        case let .dots(dots):
            let points = StatusIconGeometry.volumeDots()
            let dotRadiusScale = 1 + (dots.strokeScale - 1) * 0.5
            let radius = StatusIconGeometry.volumeDotRadius * CGFloat(dotRadiusScale)
            let active = sceneColor(for: dots.color, foreground: foreground, statusPalette: statusPalette)
            let inactive = sceneColor(for: dots.inactiveColor, foreground: foreground, statusPalette: statusPalette)
            for (index, point) in points.prefix(dots.count).enumerated() {
                let isActive = index < dots.activeCount
                guard isActive ? regions.contains(.footerFill) : regions.contains(.footerTrack) else {
                    continue
                }
                context.setFillColor(isActive ? active : inactive)
                context.fillEllipse(in: CGRect(
                    x: point.x - radius,
                    y: point.y - radius,
                    width: radius * 2,
                    height: radius * 2
                ))
            }
        case let .arc(arc):
            let hidden = sceneColor(for: arc.inactiveColor, foreground: foreground, statusPalette: statusPalette)
            let active = sceneColor(for: arc.color, foreground: foreground, statusPalette: statusPalette)
            // Stats keeps the bottom arc at the same stroke width as the
            // left/right ring. Trio ships a slightly thinner 7pt footer arc;
            // here both use the 8pt ring baseline so one appearance setting
            // produces one visible thickness.
            if regions.contains(.footerTrack) {
                context.setLineWidth(8 * CGFloat(arc.strokeScale))
                context.setLineCap(.round)
                context.setStrokeColor(hidden)
                context.addPath(StatusIconGeometry.volumeArcTrack())
                context.strokePath()
            }
            guard regions.contains(.footerFill), arc.progress > 0 else { return }
            context.setLineWidth(8 * CGFloat(arc.strokeScale))
            context.setLineCap(.round)
            context.setStrokeColor(active)
            context.addPath(StatusIconGeometry.volumeArcFill(progress: arc.progress))
            context.strokePath()
        }
    }

    private static func sceneColor(
        for role: IconColorRole,
        foreground: CGColor,
        statusPalette: BatteryStatusColorPalette
    ) -> CGColor {
        switch role {
        case .primary:
            foreground
        case .discharging:
            statusPalette.dischargingIsSystem ? foreground : statusPalette.discharging
        case .inactive:
            foreground.copy(alpha: inactiveTrackAlpha) ?? foreground
        case .critical:
            statusPalette.critical
        case .lowPower:
            statusPalette.lowPower
        case .highPower:
            statusPalette.highPower
        case .powered:
            statusPalette.charging
        case .connected:
            statusPalette.connected
        case .bluetooth:
            bluetoothColor(foreground: foreground)
        case .bluetoothIcon:
            statusPalette.bluetoothIcon
        case .custom(let rgba):
            CGColor(
                red: rgba.normalized().red,
                green: rgba.normalized().green,
                blue: rgba.normalized().blue,
                alpha: rgba.normalized().alpha
            )
        }
    }

    private static func drawSceneText(
        _ text: String,
        color: CGColor,
        fontSize: CGFloat,
        baseline: CGPoint,
        in context: CGContext
    ) {
        let line = sceneTextLine(text, color: color, fontSize: fontSize)
        // Centre the *visible ink*, not the typographic advance box. The advance
        // width includes the first glyph's left bearing and the last glyph's
        // trailing bearing plus the negative `.kern`, so centring on it made each
        // percentage value drift by its own amount — "50" further than "8" and
        // "100" (measurements in RingAccessoryAlignmentTests). The glyph-path
        // bounds give the actual ink extent, so 1/2/3 digit values share one
        // centre on the artwork axis.
        let inkBounds = CTLineGetBoundsWithOptions(line, [.useGlyphPathBounds])
        context.setFillColor(color)
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        context.textPosition = CGPoint(x: baseline.x - inkBounds.midX, y: baseline.y)
        CTLineDraw(line, context)
    }

    /// Draws a top-gap accessory value. A trailing degree glyph is split off so
    /// the numeric part stays optically centred on the artwork axis and the "°"
    /// sits to its right (it may run slightly toward the gap edge by design).
    /// Any other string falls back to the ordinary centred draw.
    private static func drawSceneAccessoryText(
        _ text: String,
        color: CGColor,
        fontSize: CGFloat,
        baseline: CGPoint,
        degreeLift: CGFloat = 0,
        in context: CGContext
    ) {
        guard text.count > 1, text.hasSuffix("°") else {
            drawSceneText(text, color: color, fontSize: fontSize, baseline: baseline, in: context)
            return
        }
        let number = String(text.dropLast())
        let numberLine = sceneTextLine(number, color: color, fontSize: fontSize)
        let numberInk = CTLineGetBoundsWithOptions(numberLine, [.useGlyphPathBounds])
        context.setFillColor(color)
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        let numberX = baseline.x - numberInk.midX
        context.textPosition = CGPoint(x: numberX, y: baseline.y)
        CTLineDraw(numberLine, context)

        let degreeFont = fontSize * 0.72
        let degreeLine = sceneTextLine("°", color: color, fontSize: degreeFont)
        let degreeInk = CTLineGetBoundsWithOptions(degreeLine, [.useGlyphPathBounds])
        let gap = fontSize * 0.06
        let degreeX = numberX + numberInk.maxX + gap - degreeInk.minX
        context.textPosition = CGPoint(x: degreeX, y: baseline.y + degreeLift)
        CTLineDraw(degreeLine, context)
    }

    private static func sceneTextLine(_ text: String, color: CGColor, fontSize: CGFloat) -> CTLine {
        let font = batteryValueFont(size: fontSize)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .kern: -fontSize * 0.04,
            .foregroundColor: NSColor(cgColor: color) ?? .white
        ]
        return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
    }
}


// ===== UI/SymbolFallback.swift =====

/// Resolves SF Symbols against the running macOS release.
///
/// Several symbols used by the app were introduced after Ventura. A missing
/// symbol is not a rendering failure on a newer host, so every call site that
/// can draw a dynamic or versioned glyph goes through this resolver.
enum SymbolFallback {
    static func name(_ preferred: String, _ fallbacks: String...) -> String {
        name(preferred, fallbacks)
    }

    static func name(_ preferred: String, _ fallbacks: [String]) -> String {
        name(preferred, fallbacks, isAvailable: isAvailable)
    }

    static func name(
        _ preferred: String,
        _ fallbacks: [String],
        isAvailable: (String) -> Bool
    ) -> String {
        let candidates = [preferred] + fallbacks
        return candidates.first(where: isAvailable) ?? candidates.last ?? "questionmark.circle"
    }

    static func isAvailable(_ name: String) -> Bool {
        NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil
    }
}


// MARK: - Public bridge for Stats' combined menu-bar gauge
/// Plain-value inputs for the ported Status Trio renderer. This mirrors the
/// fields of Trio's `IconPresentationInputs` / `IconPresentationConfiguration`
/// that Stats can supply, so the scene can be assembled here with the exact
/// same rules as Trio's `IconPresentationMapper`.
/// Trio's "Apple-Silicon cool glass" identity palette for the hardware ring.
///
/// Each metric keeps a fixed colour so a CPU arc never looks like a battery or
/// a GPU arc, and so reading the ring does not require reading a label. The
/// battery keeps the status palette instead (green while charging, red at the
/// critical level, …).
enum TrioMetricPalette {
    static let cpu = IconRGBA(red: 0.262745, green: 0.788235, blue: 0.478431, alpha: 1)       // #43C97A
    static let gpu = IconRGBA(red: 0.290196, green: 0.564706, blue: 1.000000, alpha: 1)       // #4A90FF
    static let memory = IconRGBA(red: 0.643137, green: 0.466667, blue: 0.960784, alpha: 1)    // #A477F5
    static let disk = IconRGBA(red: 0.666667, green: 0.709804, blue: 0.784314, alpha: 1)      // #AAB5C8
    static let cpuTemperature = IconRGBA(red: 0.207843, green: 0.749020, blue: 0.811765, alpha: 1) // #35BFCF
    static let batteryTemperature = IconRGBA(red: 0.211765, green: 0.678431, blue: 0.643137, alpha: 1) // #36ADA4
    static let fan = IconRGBA(red: 0.545098, green: 0.643137, blue: 0.764706, alpha: 1)       // #8BA4C3
    static let volume = IconRGBA(red: 0.462745, green: 0.560784, blue: 1.000000, alpha: 1)    // #768FFF
    static let wifi = IconRGBA(red: 0.203922, green: 0.780392, blue: 0.349020, alpha: 1)      // #34C759
    /// Headphones / Bluetooth devices share Trio's GPU blue.
    static let bluetooth = IconRGBA(red: 0.290196, green: 0.564706, blue: 1.000000, alpha: 1) // #4A90FF

    static func role(for key: String) -> IconColorRole {
        switch key {
        case "cpu": return .custom(cpu)
        case "gpu": return .custom(gpu)
        case "ram": return .custom(memory)
        case "disk": return .custom(disk)
        case "cpuTemp": return .custom(cpuTemperature)
        case "batteryTemp": return .custom(batteryTemperature)
        case "fan": return .custom(fan)
        case "volume": return .custom(volume)
        case "wifi": return .custom(wifi)
        case "bluetooth", "airpods": return .custom(bluetooth)
        default: return .primary
        }
    }
}

public struct TrioIconSceneInputs {
    public init() {}

    public var size: CGFloat = 24
    public var scale: CGFloat = 2

    /// Battery level in 0...1, or nil on a Mac without a battery.
    public var batteryLevel: Double? = nil
    public var batteryPresent: Bool = false
    public var batteryCharging: Bool = false
    public var batteryConnected: Bool = false

    /// Ring source: battery | cpu | gpu | ram | disk.
    public var ringSource: String = "battery"
    /// Progress of the selected custom metric in 0...1.
    public var ringMetric: Double? = nil
    /// Whether the arc is drawn at all.
    public var ringEnabled: Bool = true
    /// standard | dual (left and right arcs with their own content).
    public var ringLayout: String = "standard"
    /// Right-arc source for the dual layout: battery | cpu | gpu | ram | disk.
    public var secondarySource: String = "cpu"
    public var secondaryMetric: Double? = nil
    /// What the gap prints: battery | cpu | gpu | ram | disk.
    public var topContent: String = "battery"
    public var topMetric: Double? = nil
    /// Top marker: value | charging | hidden.
    public var topMarker: String = "value"
    public var showValue: Bool = true
    public var topScale: Double = 1
    /// Which glyph the charging top marker draws: bolt | plug | hidden.
    public var chargingMarker: String = "bolt"
    /// Centre battery charging glyph: auto | inline | bolt | plug.
    /// `auto` picks a plug on battery-less Macs and inline charging elsewhere.
    public var centerBatteryChargingIcon: String = "auto"
    /// Trio's "use black and white while charging / connected": the arc keeps
    /// the menu-bar ink for those two states, low power and critical keep their
    /// own colours.
    public var monochromeCharging: Bool = false
    /// Low Power Mode is on, which gives the arc Trio's yellow low-power role.
    public var lowPowerMode: Bool = false
    /// Pre-formatted gap reading (temperature, RPM, …). Falls back to the
    /// percentage of `topValue` when nil.
    public var topText: String? = nil
    public var criticalThreshold: Double = 20
    /// Battery level of the Bluetooth / headphone arc's device, 0...1. Nil (or
    /// `bluetoothUnknown`) means the device does not report a level, and the
    /// arc is drawn full in the device colour.
    public var bluetoothLevel: Double? = nil
    /// Level for the right-hand segment when the left arc also mirrors a
    /// Bluetooth device. Both sides can now be picked independently.
    public var bluetoothSecondaryLevel: Double? = nil
    /// Below this percentage a Bluetooth arc turns red (0 = never).
    public var bluetoothThreshold: Double = 0
    public var statusColors: Bool = false
    public var splitGap: Bool = false
    public var strokeScale: Double = 1

    /// center source: network | bluetooth | battery | power | inputSource.
    /// `battery` covers the percentage and charging-state variants in one icon.
    public var centerSource: String = "network"
    public var centerScale: Double = 1
    /// Trio's Bluetooth centre glyph: the connected device's own symbol
    /// (headphones, keyboard, …) instead of a generic Bluetooth radio.
    public var centerSymbolName: String? = nil
    /// Trio's current input-source marker: the source's icon when it ships one,
    /// otherwise its 1–2 grapheme short label ("拼", "A", "あ", …).
    public var centerInputIconURL: URL? = nil
    public var centerInputLabel: String? = nil
    public var rssi: Int = 0
    /// Whole-machine power draw in watts, used by Trio's "power" centre mode.
    public var powerWatts: Int? = nil

    /// footer source: volume | wifi | battery | metric | hidden.
    public var footerSource: String = "volume"
    /// Metric behind `footerSource == "metric"`, so the footer can reuse the
    /// same identity colour mapping as the arcs and top marker.
    public var footerMetric: String = "cpu"
    public var footerValue: Double? = nil
    public var footerStyle: String = "arc"
}

public enum TrioIconBridge {
    /// Assembles an `IconSceneState` with Trio's mapping rules and renders it.
    public static func render(_ inputs: TrioIconSceneInputs) -> NSImage? {
        let scene = scene(from: inputs)
        guard let image = StatusIconRenderer.image(
            scene: scene,
            size: inputs.size,
            scale: inputs.scale,
            supersample: 2
        ) else { return nil }
        // Trio hands a template image to the system whenever every role is
        // monochrome, so the menu bar can re-tint it for each Space.
        image.isTemplate = scene.usesOnlyMonochromeRoles
        return image
    }

    private static func scene(from i: TrioIconSceneInputs) -> IconSceneState {
        // --- Outer ring ---------------------------------------------------
        // A Mac without a battery still gets the decorative full ring, as in
        // Trio's mapper: the level is never shown as a placeholder 100%.
        func isBluetoothSource(_ key: String) -> Bool {
            key == "bluetooth" || key == "airpods"
        }
        let usesBattery = !isBluetoothSource(i.ringSource) && i.ringSource == "battery"
        let progress: Double = {
            if isBluetoothSource(i.ringSource) {
                // No reading: Trio keeps the arc full in the device colour.
                return i.bluetoothLevel ?? 1
            }
            if usesBattery {
                return i.batteryLevel ?? (i.batteryPresent ? 0 : 1)
            }
            return i.ringMetric ?? 0
        }()

        let secondaryUsesBattery = i.secondarySource == "battery"
        let secondaryProgress: Double = {
            if isBluetoothSource(i.secondarySource) {
                return i.bluetoothSecondaryLevel ?? 1
            }
            return secondaryUsesBattery ? (i.batteryLevel ?? 0) : (i.secondaryMetric ?? 0)
        }()

        // Trio's default palette, applied verbatim: on-battery is the menu-bar
        // ink, charging and connected are green, Low Power Mode is yellow and
        // the critical level is red. "Monochrome while charging" overrides the
        // first two with the ink, leaving low power and critical coloured.
        func resolveRole(usesBatteryForRole: Bool, level: Double?) -> IconColorRole {
            if i.batteryCharging || i.batteryConnected {
                return i.monochromeCharging ? .primary : (i.statusColors
                    ? (i.batteryCharging ? .powered : .connected)
                    : .primary)
            }
            guard i.statusColors else { return .primary }
            // Low Power Mode and the critical level describe the battery, so a
            // hardware arc keeps its plain ink.
            if usesBatteryForRole, i.lowPowerMode { return .lowPower }
            if usesBatteryForRole, let level, level * 100 <= i.criticalThreshold { return .critical }
            return .discharging
        }
        // Trio gives every hardware ring metric its own identity colour, while
        // the battery keeps the status palette.
        func arcRole(for source: String, level: Double?) -> IconColorRole {
            if isBluetoothSource(source) {
                if let level, i.bluetoothThreshold > 0, level * 100 <= i.bluetoothThreshold {
                    return .critical
                }
                return .custom(TrioMetricPalette.bluetooth)
            }
            if source == "battery" { return resolveRole(usesBatteryForRole: true, level: i.batteryLevel) }
            return TrioMetricPalette.role(for: source)
        }
        let role = arcRole(for: i.ringSource, level: i.bluetoothLevel)
        let secondaryRole = arcRole(for: i.secondarySource, level: i.bluetoothSecondaryLevel)

        // Trio lets the top reading differ from the arc, so it resolves on its
        // own content instead of reusing the arc progress.
        let topValue: Double
        switch i.topContent {
        case "battery": topValue = i.batteryLevel ?? progress
        default: topValue = i.topMetric ?? progress
        }

        // Top marker follows Trio's `batteryGapContent`: a bolt or plug while
        // charging / connected, the numeric value when chosen, else a closed
        // ring. Split progress only applies when a top gap exists.
        var gap: RingGapStyle = .closed
        var accessory: RingAccessoryState? = nil
        var splitsProgress = false
        // A top battery percentage is redundant whenever any other battery
        // indicator is already present: either side arc, the footer, or the
        // centre icon. The top charging indicator competes with the CENTRE
        // battery alone and never hides for an arc or the footer.
        let topIsBattery = i.topContent == "battery"
        let topDuplicatesRing = topIsBattery && (i.ringSource == "battery" || i.secondarySource == "battery")
        let topDuplicatesFooter = topIsBattery && i.footerSource == "battery"
        let topDuplicatesCenter = topIsBattery && i.centerSource == "battery"
        let centerShowsBattery = i.centerSource == "battery"
        if !centerShowsBattery, i.ringEnabled, i.topMarker == "charging" && (i.batteryCharging || i.batteryConnected) {
            // The charging marker is a choice, not a hard-coded bolt: Trio lets
            // each power state carry the bolt, the plug or nothing.
            switch i.chargingMarker {
            case "hidden":
                gap = .closed
            case "plug":
                gap = .indicator
                accessory = .symbol(IconSymbolState(
                    source: .primitive(.plug), color: .primary, scale: i.topScale
                ))
            case "bolt":
                gap = .indicator
                accessory = .symbol(IconSymbolState(
                    source: .primitive(.bolt), color: .primary, scale: i.topScale
                ))
            default:
                // Auto: mains-only Macs get the plug, battery Macs the bolt.
                // The manual bolt/plug choices above remain available.
                gap = .indicator
                accessory = .symbol(IconSymbolState(
                    source: .primitive(i.batteryPresent ? .bolt : .plug),
                    color: .primary,
                    scale: i.topScale
                ))
            }
            splitsProgress = i.splitGap
        } else if !topDuplicatesRing && !topDuplicatesFooter && !topDuplicatesCenter, i.ringEnabled, i.topMarker == "value" && i.showValue {
            gap = .value
            let text = i.topText ?? "\(Int((topValue * 100).rounded()))"
            // The gap reading uses the same identity colour as an arc showing
            // that source, so a CPU value is green, GPU blue, memory purple…
            // Battery keeps its power-state palette.
            accessory = .text(IconTextState(text: text, color: arcRole(for: i.topContent, level: i.bluetoothLevel), scale: i.topScale))
            splitsProgress = i.splitGap
        }

        let effect: RingEffectState? = i.batteryCharging && i.batteryPresent
            ? RingEffectState(pulsesAccessory: false, tintsAccessory: false)
            : nil

        // With the arc switched off the scene keeps only the centre and footer;
        // the renderer skips the ring when it has no segment.
        let dual = i.ringEnabled && i.ringLayout == "dual"
        var segments: [RingSegmentState] = []
        if i.ringEnabled {
            if dual {
                segments = [
                    RingSegmentState(progress: progress, color: role, position: .left),
                    RingSegmentState(progress: secondaryProgress, color: secondaryRole, position: .right)
                ]
            } else {
                segments = [RingSegmentState(progress: progress, color: role)]
            }
        }

        let ring = OuterRingState(
            segments: segments,
            gap: gap,
            layout: dual ? .leftRight : .standard,
            accessory: accessory,
            effect: effect,
            strokeScale: i.strokeScale,
            gapProgressMode: splitsProgress ? .split : .absorbed,
            // A bolt or plug is much narrower than a number: pull the arc ends
            // in so the icon does not float in a wide hole.
            gapWidthScale: gap == .indicator ? 0.9 : 1
        )

        // --- Center --------------------------------------------------------
        // Trio's mapper never leaves the slot blank: an unavailable source
        // always falls back to the network glyph at the same size control.
        // `rssiValue()` reports 0 (or a small negative) when Wi-Fi is off or
        // unassociated, and those values are greater than every threshold, so
        // anything above -20 dBm means "no signal" rather than "full bars".
        let bars: Int = i.rssi <= -20
            ? (i.rssi >= -55 ? 3 : i.rssi >= -67 ? 2 : i.rssi >= -80 ? 1 : 0)
            : 0
        // Off / no association keeps the full glyph but painted inactive, so it
        // reads as a grey Wi-Fi icon instead of a faint dot.
        let variable: Double = bars == 0 ? 1.0 : [0.0, 0.33, 0.66, 1.0][bars]
        let networkCenter = CenterState.symbol(IconSymbolState(
            source: .symbol(name: "wifi", variableValue: variable, fallback: nil),
            color: bars == 0 ? .inactive : .primary,
            scale: i.centerScale
        ))
        let percentage = i.batteryLevel.map { Int(($0 * 100).rounded()) }
        // The centre battery stays in plain menu-bar ink (white on a dark bar)
        // for every power state. Only the inline charging bolt is yellow; the
        // plug and standalone bolt use the same white as the battery shell.
        let batteryCenterRole: IconColorRole = .primary
        let center: CenterState
        switch i.centerSource {
        case "battery":
            let chargingIcon = i.centerBatteryChargingIcon
            let level = i.batteryLevel ?? (i.batteryConnected ? 1 : 0)
            let plainBattery: IconSymbolSource = .primitive(.batteryVertical(level: level, charging: false))
            let inlineBattery: IconSymbolSource = .primitive(.batteryVertical(level: level, charging: true))
            // A desktop on mains has no internal battery that can charge, but
            // being on AC power is still an active state for the chosen glyph.
            let glyphCharging = i.batteryCharging || (!i.batteryPresent && i.batteryConnected)
            let source: IconSymbolSource
            switch chargingIcon {
            case "bolt":
                source = glyphCharging ? .primitive(.bolt) : plainBattery
            case "plug":
                source = glyphCharging ? .primitive(.plug) : plainBattery
            case "inline":
                source = glyphCharging ? inlineBattery : plainBattery
            default:
                // Automatic is the ONLY mode that infers from the machine: a
                // battery-less Mac shows the plug, a battery Mac shows inline
                // charging while charging and a plain battery otherwise.
                if !i.batteryPresent {
                    source = .primitive(.plug)
                } else if i.batteryCharging {
                    source = inlineBattery
                } else {
                    source = plainBattery
                }
            }
            center = .symbol(IconSymbolState(source: source, color: batteryCenterRole, scale: i.centerScale))
        case "power":
            // Trio's power mode shows integer watts, not a bolt. When no live
            // watt sample exists it keeps a percentage on battery, "--" else.
            let watts = i.powerWatts.map({ "\($0)" })
            let fallback = i.batteryPresent ? percentage.map({ "\($0)" }) : nil
            let text = watts ?? fallback ?? "--"
            center = .text(IconTextState(text: text, color: .primary, scale: i.centerScale))
        case "inputSource":
            // Trio's order: the source's own icon, then its short label, then
            // a neutral keyboard. Stats reads the same TIS properties before
            // building the scene, so this is no longer a fixed keyboard glyph.
            if let url = i.centerInputIconURL, FileManager.default.fileExists(atPath: url.path) {
                // TIS icons ship with a lot of transparent padding, so at the
                // centre slider's 100%+ they read much larger than the text
                // fallback ("拼" / "A"). Trim the image scale to match.
                center = .symbol(IconSymbolState(
                    source: .image(url: url, fallbackSymbol: "keyboard"),
                    color: .primary, scale: i.centerScale * 0.82
                ))
            } else if let label = i.centerInputLabel, !label.isEmpty {
                // A single Latin letter ("A") reads a touch larger than the
                // CJK marker ("拼") at the same point size, so ease it back
                // slightly while keeping the CJK label enlarged.
                let labelScale = label.utf8.count == 1 ? i.centerScale * 1.12 : i.centerScale * 1.2
                center = .text(IconTextState(text: label, color: .primary, scale: labelScale))
            } else {
                center = .symbol(IconSymbolState(
                    source: .symbol(name: "keyboard", variableValue: nil, fallback: nil),
                    color: .primary, scale: i.centerScale
                ))
            }
        case "bluetooth":
            // The centre slot uses the selected device's SF Symbol in Trio's
            // Bluetooth hue; an unknown class falls back to headphones.
            let preferred = i.centerSymbolName ?? "headphones"
            let name = NSImage(systemSymbolName: preferred, accessibilityDescription: nil) != nil
                ? preferred : "headphones"
            center = .symbol(IconSymbolState(
                source: .symbol(name: name, variableValue: nil, fallback: "headphones"),
                color: .bluetooth, scale: i.centerScale
            ))
        default:
            center = networkCenter
        }

        // --- Footer --------------------------------------------------------
        // The bottom indicator follows the same palette as the left/right arcs
        // and the top marker: each hardware metric has an identity colour, the
        // battery uses the charging/critical status palette, and Bluetooth can
        // turn red below its device threshold.
        let footerRole: IconColorRole = {
            switch i.footerSource {
            case "volume": return .custom(TrioMetricPalette.volume)
            case "wifi": return .custom(TrioMetricPalette.wifi)
            case "battery": return arcRole(for: "battery", level: i.batteryLevel)
            // Hardware metrics are now first-class footer sources; fall through
            // to the same identity palette the arcs and top marker use.
            case "metric": return arcRole(for: i.footerMetric, level: i.footerValue)
            default: return arcRole(for: i.footerSource, level: i.footerValue)
            }
        }()
        let footer: FooterState?
        if i.footerSource == "hidden" {
            footer = nil
        } else if let fv = i.footerValue {
            if i.footerStyle == "dots" {
                footer = .dots(DotsState(
                    count: 4, activeCount: Int((fv * 4).rounded()),
                    color: footerRole, strokeScale: i.strokeScale
                ))
            } else {
                footer = .arc(ArcState(progress: fv, color: footerRole, strokeScale: i.strokeScale))
            }
        } else {
            footer = nil
        }

        // `supports()` rejects a ring with no segments, which made the whole
        // icon vanish. With the arc switched off there is simply no ring.
        return IconSceneState(
            outerRing: i.ringEnabled ? ring : nil,
            center: center,
            footer: footer
        )
    }
}
