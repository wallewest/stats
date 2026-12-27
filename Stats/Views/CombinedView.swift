//
//  CombinedView.swift
//  Stats
//
//  Created by Serhiy Mytrovtsiy on 09/01/2023
//  Using Swift 5.0
//  Running on macOS 13.1
//
//  Copyright © 2023 Serhiy Mytrovtsiy. All rights reserved.
//

import Cocoa
import Carbon
import CoreWLAN
import CoreLocation
import SystemConfiguration
import IOKit.ps
import IOBluetooth
import Kit

// IOBluetooth power preference C functions (present in the IOBluetooth
// framework binary but no longer declared in the modern SDK headers).
@_silgen_name("IOBluetoothPreferenceGetControllerPowerState")
private func IOBluetoothPreferenceGetControllerPowerState() -> Bool

@_silgen_name("IOBluetoothPreferenceSetControllerPowerState")
private func IOBluetoothPreferenceSetControllerPowerState(_ state: Bool)

internal class CombinedView: NSObject, NSGestureRecognizerDelegate, NSPopoverDelegate {
    static private let detailPopoverPadding: CGFloat = 14
    static private let detailContentWidth: CGFloat = 2 * Constants.Popup.width - 60
    /// Gap between two merged pieces (the merged icon and the merged readouts),
    /// matching what two separate status items look like in the menu bar.
    static private let mergedItemGap: CGFloat = 12

    private var menuBarItem: NSStatusItem? = nil
    private var view: NSView = NSView(frame: NSRect(x: 0, y: 0, width: 0, height: Constants.Widget.height))
    private var popover: NSPopover? = nil
    private var content: Popup? = nil
    private var popoverOpen: Bool = false
    private var popoverClosedAt: Date? = nil
    private var popupMonitors: [Any]? = nil
    private var clickMonitor: Any? = nil
    private let summary: CombinedSummaryWidget = CombinedSummaryWidget()
    private var compactMetrics: CompactMetricsView? = nil
    private var mergedGauge: MergedIconGaugeView? = nil
    /// MenuBar adds widgets asynchronously after `recalculate()` runs, so a
    /// hidden widget can arrive a tick later. Re-apply visibility once the
    /// pending adds have landed.
    private var widgetVisibilityWorkItem: DispatchWorkItem?

    private var mergeComponents: Bool {
        Store.shared.bool(key: "CombinedModules_mergeComponents", defaultValue: true)
    }
    private var mergeIcons: Bool {
        Store.shared.bool(key: "CombinedModules_mergeIcons", defaultValue: true)
    }
    
    private var status: Bool {
        Store.shared.bool(key: "CombinedModules", defaultValue: false) && !Store.shared.bool(key: "pause", defaultValue: false)
    }
    private var spacing: CGFloat {
        CGFloat(Int(Store.shared.string(key: "CombinedModules_spacing", defaultValue: "")) ?? 0)
    }
    /// When merged details is off the strip is no longer one click target, so
    /// the widgets must keep the usual gap between menu bar items instead of
    /// being packed together by the merge spacing.
    private var layoutSpacing: CGFloat {
        return self.combinedModulesPopup ? self.spacing : max(self.spacing, 6)
    }
    private var activeModules: [Module] {
        modules.filter({ $0.enabled }).sorted(by: { $0.combinedPosition < $1.combinedPosition })
    }
    
    private var combinedModulesPopup: Bool {
        get { Store.shared.bool(key: "CombinedModules_popup", defaultValue: true) }
        set { Store.shared.set(key: "CombinedModules_popup", value: newValue) }
    }
    private var combinedModulesAlternateDetails: Bool {
        get { Store.shared.bool(key: "CombinedModules_alternateDetails", defaultValue: true) }
        set { Store.shared.set(key: "CombinedModules_alternateDetails", value: newValue) }
    }
    private var combinedModulesModifierKeys: [UInt16] {
        get { Store.shared.array(key: "CombinedModules_modifierKeys", defaultValue: [58]) as? [UInt16] ?? [58] }
        set { Store.shared.set(key: "CombinedModules_modifierKeys", value: newValue) }
    }
    
    override init() {
        super.init()
        
        modules.forEach { (m: Module) in
            m.menuBar.callback = { [weak self] in
                if let s = self?.status, s {
                    DispatchQueue.main.async(execute: {
                        self?.recalculate()
                    })
                }
            }
            m.summaryCallback = { [weak self] module, value in
                guard let self else { return }
                self.summary.setValue(for: module, with: value)
                self.compactMetrics?.setValue(for: module, with: value)
                self.mergedGauge?.setValue(for: module, with: value)
                // The Sensor cell shows system wattage rather than a 0-100%
                // value; refresh it alongside every other summary callback.
                if let compact = self.compactMetrics {
                    let watts = Self.readSystemPowerWatts()
                    compact.setText(watts.map({ "\($0)W" }), for: .sensors)
                }
                guard self.status, CombinedModulesWidget.current.isSummaryWidget else { return }
                self.updateSummary()
            }
        }
        
        if self.status {
            self.enable()
        }
        
        self.clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] event in
            guard let self else { return event }
            return self.handleAlternateClick(event)
        }
        
        NotificationCenter.default.addObserver(self, selector: #selector(self.listenForStateChange), name: .toggleOneView, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(self.listenForStateChange), name: .pause, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(self.listenForModuleRearrrange), name: .moduleRearrange, object: nil)
    }
    
    deinit {
        self.widgetVisibilityWorkItem?.cancel()
        if let monitor = self.clickMonitor {
            NSEvent.removeMonitor(monitor)
        }
        NotificationCenter.default.removeObserver(self, name: .toggleOneView, object: nil)
        NotificationCenter.default.removeObserver(self, name: .pause, object: nil)
        NotificationCenter.default.removeObserver(self, name: .moduleRearrange, object: nil)
    }
    
    public func enable() {
        guard self.menuBarItem == nil else { return }
        
        self.menuBarItem = NSStatusBar.system.statusItem(withLength: 0)
        DispatchQueue.main.async(execute: {
            self.menuBarItem?.autosaveName = "CombinedModules"
        })
        self.menuBarItem?.button?.addSubview(self.view)
        self.menuBarItem?.button?.image = NSImage()
        self.menuBarItem?.button?.toolTip = localizedString("Combined modules")
        
        self.menuBarItem?.button?.target = self
        self.menuBarItem?.button?.action = #selector(self.handleClick)
        self.menuBarItem?.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
        
        DispatchQueue.main.async(execute: {
            self.recalculate()
        })
    }
    
    public func disable() {
        self.popoverOpen = false
        self.popover?.performClose(nil)
        if let item = self.menuBarItem {
            NSStatusBar.system.removeStatusItem(item)
        }
        self.menuBarItem = nil
    }
    
    /// Widgets that are replaced by the merged panel. The classification lives
    /// on `widget_t.family` / `.mergedGaugeIcon` so a new widget is categorised
    /// once and cannot accidentally survive (or vanish from) either merge mode.
    private func hiddenWidgetTypes(for module: Module) -> Set<widget_t> {
        guard CombinedModulesWidget.current == .widgets else { return [] }
        var hidden: Set<widget_t> = []
        // Merge icons: only the glyphs the Trio gauge itself draws disappear.
        // Numeric widgets such as network speed stay on the menu bar.
        if self.mergeIcons {
            for widget in module.menuBar.activeWidgets where widget.type.mergedGaugeIcon {
                hidden.insert(widget.type)
            }
        }
        // Merge components: the Sensors widgets fold into the compact strip as
        // a single `Sensor` readout, so hide both the fan glyph and its numeric
        // widgets. The full readings stay available in the Sensors detail panel.
        if self.mergeComponents && module.name == "Sensors" {
            for widget in module.menuBar.activeWidgets where widget.type.family == .readout || widget.type == .icon {
                hidden.insert(widget.type)
            }
        }
        return hidden
    }

    private func applyWidgetVisibility(for module: Module) {
        let hidden = self.hiddenWidgetTypes(for: module)
        for type in hidden {
            module.menuBar.view.removeWidget(type: type)
        }
        for widget in module.menuBar.activeWidgets where !hidden.contains(widget.type) && widget.item.superview == nil {
            module.menuBar.view.addWidget(widget.item)
        }
        let shown = module.menuBar.activeWidgets.filter({ !hidden.contains($0.type) })
        module.menuBar.view.recalculate(shown.map({ $0.type }))
    }

    private func scheduleWidgetVisibilityReapply() {
        self.widgetVisibilityWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.status, CombinedModulesWidget.current == .widgets else { return }
            modules.filter({ $0.enabled }).forEach({ self.applyWidgetVisibility(for: $0) })
        }
        self.widgetVisibilityWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    /// System power in watts: adapter first (IOPS / external details), then the
    /// SMC PSTR sensor used by the Sensors module on desktops.
    static private func readSystemPowerWatts() -> Int? {
        let info = IOPSCopyPowerSourcesInfo().takeRetainedValue()
        let list = IOPSCopyPowerSourcesList(info).takeRetainedValue() as [CFTypeRef]
        let descriptions = list.compactMap {
            IOPSGetPowerSourceDescription(info, $0).takeUnretainedValue() as? [String: Any]
        }
        var watts = descriptions.compactMap({ $0[kIOPSPowerAdapterWattsKey] as? Int }).first
        if watts == nil,
           let adapter = IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any] {
            watts = adapter[kIOPSPowerAdapterWattsKey] as? Int
        }
        if watts == nil, let system = SMC.shared.getValue("PSTR"), system > 0 {
            watts = Int(system.rounded())
        }
        return watts
    }

    private func displayedWidth(for module: Module) -> CGFloat {
        let hidden = self.hiddenWidgetTypes(for: module)
        let widgets = module.menuBar.activeWidgets.filter({ !hidden.contains($0.type) })
        guard !widgets.isEmpty else { return 0 }
        return widgets.map({ $0.item.frame.width }).reduce(0, +)
            + CGFloat(widgets.count - 1) * Constants.Widget.spacing
            + Constants.Widget.spacing * 2
    }

    private func recalculate() {
        guard self.status, self.menuBarItem != nil else { return }
        self.view.subviews.forEach({ $0.removeFromSuperview() })
        self.menuBarItem?.button?.toolTip = localizedString("Combined modules")
        self.menuBarItem?.button?.setAccessibilityLabel(localizedString("Combined modules"))
        
        let h = Constants.Widget.height
        var w: CGFloat = 0
        var visibleModules = self.activeModules.filter({ !$0.menuBar.activeWidgets.isEmpty })

        // Numeric modules folded into the compact strip. Sensors is included:
        // its mini widget is a numeric reading. Defined up front so the
        // "everything hidden" filter below can keep them around for the strip.
        let mergedNumericModules: [ModuleType: String] = [
            .CPU: "CPU", .GPU: "GPU", .RAM: "RAM", .disk: "SSD", .sensors: "Sensor"
        ]
        let mergeComponentsActive = CombinedModulesWidget.current == .widgets && self.mergeComponents

        // "Merge icons" folds only the icon widgets (battery / Wi-Fi /
        // Bluetooth / volume) into one Trio-style gauge. Every text/number
        // widget keeps its normal menu bar appearance and stays in the row —
        // turning the switch on must not put them into the merged state.
        // The merged gauge is created here but placed last, on the far right
        // of the strip. All other widgets (network speed, merged readouts,
        // ...) keep their menu-bar order to its left.
        var gauge: MergedIconGaugeView? = nil
        if CombinedModulesWidget.current == .widgets && self.mergeIcons {
            let merged = self.mergedGauge ?? MergedIconGaugeView()
            self.mergedGauge = merged
            merged.refresh()
            gauge = merged
            // Widget-level hiding is handled by `hiddenWidgetTypes` below. Do
            // NOT filter whole modules here: Network also owns the numeric
            // speed widget, Battery the percentage, and removing the module
            // would take those readouts with the icon.
        } else {
            self.mergedGauge = nil
        }

        // If every active widget of a module has been folded away (the fan
        // glyph by compact metrics, the Wi-Fi/BT/battery/volume glyphs by the
        // gauge), the module has nothing left to draw in the strip.
        if self.mergeComponents || self.mergeIcons {
            visibleModules = visibleModules.filter({ module in
                // A numeric module belongs to the compact strip even though
                // all its widgets were just hidden — never drop it here.
                if mergeComponentsActive && mergedNumericModules.keys.contains(module.moduleType) {
                    return true
                }
                let active = module.menuBar.activeWidgets
                let hidden = self.hiddenWidgetTypes(for: module)
                return !active.allSatisfy({ hidden.contains($0.type) })
            })
        }
        visibleModules.forEach({ self.applyWidgetVisibility(for: $0) })
        if visibleModules.contains(where: { !self.hiddenWidgetTypes(for: $0).isEmpty }) {
            self.scheduleWidgetVisibilityReapply()
        }

        // "Merge components" folds the numeric readout widgets of the metric
        // modules into a compact strip. The order follows the menu bar's
        // left-to-right widget order, not a fixed CPU/GPU/RAM/SSD list, so
        // rearranging widgets is reflected in the merged panel too.
        // Collect from activeModules: a numeric module's widgets may already
        // be hidden at this point, so visibleModules is not a reliable source.
        var ordered: [(module: Module, position: Int)] = []
        // Only modules the user actually has a menu bar widget enabled for:
        // a module that is on but has all of its widgets switched off must not
        // leave a permanent "--" cell in the merged strip (e.g. Sensors).
        for module in self.activeModules
        where mergedNumericModules.keys.contains(module.moduleType) && !module.menuBar.activeWidgets.isEmpty {
            let position = module.menuBar.activeWidgets.map({ $0.position }).min() ?? 0
            ordered.append((module, position))
        }
        ordered.sort { lhs, rhs in
            if lhs.module.combinedPosition != rhs.module.combinedPosition {
                return lhs.module.combinedPosition < rhs.module.combinedPosition
            }
            return lhs.position < rhs.position
        }
        let numericCells: [(ModuleType, String)] = ordered.compactMap { entry in
            guard let title = mergedNumericModules[entry.module.moduleType] else { return nil }
            return (entry.module.moduleType, title)
        }
        // Filter by the real ModuleType, never by the display title: "SSD" is
        // only the label for the "Disk" module, so matching on the title left
        // the native Disk widget on the bar next to the merged SSD cell.
        let activeNumericTypes = Set(ordered.map({ $0.module.moduleType }))
        let metricKey = numericCells.map({ $0.1 }).joined(separator: ",")
        let metrics: CompactMetricsView?
        if CombinedModulesWidget.current == .widgets && self.mergeComponents && !numericCells.isEmpty {
            if let existing = self.compactMetrics, existing.cellKey == metricKey {
                metrics = existing
            } else {
                metrics = CompactMetricsView(cells: numericCells)
            }
        } else {
            metrics = nil
        }
        self.compactMetrics = metrics
        if let metrics {
            // The strip width follows the measured clusters, so re-lay out the
            // menu bar item whenever a readout grows (7 % → 12 %).
            metrics.widthCallback = { [weak self] in
                self?.recalculate()
            }
        }

        if CombinedModulesWidget.current.isSummaryWidget {
            self.updateSummary()
            return
        }
        
        if CombinedModulesWidget.current == .icon {
            self.view.addSubview(AppIcon())
            self.view.setFrameSize(NSSize(width: AppIcon.size.width, height: self.view.frame.height))
            self.menuBarItem?.length = AppIcon.size.width
            return
        }
        
        if metrics != nil {
            visibleModules = visibleModules.filter({ !activeNumericTypes.contains($0.moduleType) })
        }
        // Left to right: the plain widgets that were not folded (network
        // speed, clock, ...) keep their menu-bar order first, then the merged
        // Trio icon, and the merged numeric readouts sit to its right.
        visibleModules.enumerated().forEach { (i, m) in
            if i != 0 || w > 0 {
                w += self.layoutSpacing
            }
            let moduleWidth = self.displayedWidth(for: m)
            self.view.addSubview(m.menuBar.view)
            m.menuBar.view.setFrameSize(NSSize(width: moduleWidth, height: h))
            m.menuBar.view.setFrameOrigin(NSPoint(x: w, y: 0))
            w += moduleWidth
        }
        if let gauge {
            // Centre the Trio icon vertically without scaling: the renderer
            // already produced the exact requested point size. The 22pt bar is
            // shorter than the 24pt artwork, so nudge it down half a point.
            let gaugeY = (h - gauge.frame.height) / 2 - 0.5
            let gap: CGFloat = w > 0 ? Self.mergedItemGap : 0
            gauge.frame = NSRect(
                x: w + gap, y: gaugeY, width: gauge.frame.width, height: gauge.frame.height
            )
            self.view.addSubview(gauge)
            w = gauge.frame.maxX
        }
        if let metrics {
            // The merged readouts are a separate item from the merged icon:
            // keep the same gap two independent status items would have.
            let gap: CGFloat = w > 0 ? Self.mergedItemGap : 0
            metrics.frame = NSRect(x: w + gap, y: 0, width: metrics.frame.width, height: h)
            self.view.addSubview(metrics)
            w = metrics.frame.maxX
        }
        self.view.setFrameSize(NSSize(width: w, height: self.view.frame.height))
        self.menuBarItem?.length = w
    }
    
    private func updateSummary() {
        guard self.menuBarItem != nil else { return }
        let list = self.activeModules.filter({ $0.config.hasSummary })
        
        if list.isEmpty {
            self.view.subviews.forEach({ $0.removeFromSuperview() })
            self.view.addSubview(AppIcon())
            self.view.setFrameSize(NSSize(width: AppIcon.size.width, height: self.view.frame.height))
            self.menuBarItem?.length = AppIcon.size.width
            self.menuBarItem?.button?.toolTip = localizedString("Combined modules")
            self.menuBarItem?.button?.setAccessibilityLabel(localizedString("Combined modules"))
            return
        }
        
        if self.summary.superview == nil {
            self.view.subviews.forEach({ $0.removeFromSuperview() })
            self.view.addSubview(self.summary)
        }
        
        self.summary.update(list)
        self.view.setFrameSize(self.summary.frame.size)
        self.menuBarItem?.length = self.summary.frame.width
        
        self.menuBarItem?.button?.toolTip = self.summary.toolTip
        self.menuBarItem?.button?.setAccessibilityLabel(self.summary.toolTip)
    }
    
    // call when popup appear/disappear
    private func visibilityCallback(_ state: Bool) {}
    
    @objc private func handleClick() {
        if CombinedModulesWidget.current != .widgets || self.combinedModulesPopup {
            self.togglePopup()
            return
        }
        // Merged details is off, so the strip is not one trigger anymore:
        // only the merged Trio icon opens the combined panel, while the merged
        // readouts (merge components) are an independent, inert readout.
        let location = self.clickLocation()
        if let location, self.mergeIcons, let gauge = self.mergedGauge, gauge.frame.contains(location) {
            self.togglePopup()
            return
        }
        if let metrics = self.compactMetrics, let location, metrics.frame.contains(location) {
            return
        }
        self.openModulePopup()
    }

    /// The click position in `self.view` coordinates (nil outside the button).
    private func clickLocation() -> NSPoint? {
        guard let window = self.menuBarItem?.button?.window else { return nil }
        return self.view.convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
    }
    
    private func handleAlternateClick(_ event: NSEvent) -> NSEvent? {
        guard let window = self.menuBarItem?.button?.window, event.window == window,
              CombinedModulesWidget.current == .widgets, self.combinedModulesAlternateDetails else { return event }
        
        let flags = CGEventSource.flagsState(.combinedSessionState)
        guard flags.isDisjoint(with: [.maskControl, .maskCommand]) else { return event }
        
        let keys = self.combinedModulesModifierKeys
        let matches = !keys.isEmpty && keys.allSatisfy { key in
            switch key {
            case 60: return flags.contains(.maskShift)
            case 58: return flags.contains(.maskAlternate)
            default: return false
            }
        }
        guard matches else { return event }
        
        if self.combinedModulesPopup {
            self.openModulePopup()
        } else {
            self.togglePopup()
        }
        return nil
    }
    
    /// With merged icons on, the Trio gauge replaces the icon widgets. When
    /// the combined detail panel is off, a click on that gauge must therefore
    /// open the detail of whatever the centre glyph represents (CPU, GPU, …),
    /// not fall through to the first remaining text module.
    private func centerDetailModule() -> Module? {
        let stored = Store.shared.string(key: "TrioArc_centerSource", defaultValue: "network")
        let source = stored == "batteryPercentage" || stored == "chargingStatus" ? "battery" : stored
        let name: String?
        switch source {
        case "cpu": name = "CPU"
        case "gpu": name = "GPU"
        case "ram": name = "RAM"
        case "disk", "ssd": name = "Disk"
        case "fan": name = "Sensors"
        case "bluetooth": name = "Bluetooth"
        case "battery", "power": name = "Battery"
        case "network", "wifi": name = "Network"
        case "volume", "audio": name = "Audio"
        default: name = nil
        }
        guard let name else { return nil }
        return modules.first(where: { $0.name == name && $0.enabled })
    }

    private func openModulePopup() {
        guard let window = self.menuBarItem?.button?.window else { return }
        let location = self.view.convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
        let visibleModules = self.activeModules.filter({ !$0.menuBar.activeWidgets.isEmpty })
        var module: Module? = visibleModules.last(where: { $0.menuBar.view.frame.minX <= location.x }) ?? visibleModules.first
        if self.mergeIcons, !self.combinedModulesPopup,
           let gauge = self.mergedGauge,
           location.x >= gauge.frame.minX && location.x <= gauge.frame.maxX {
            module = self.centerDetailModule() ?? module
        }
        guard let module else { return }
        
        var userInfo: [String: Any] = [
            "module": module.name,
            "origin": window.frame.origin,
            "center": window.frame.width/2
        ]
        let widgetLocation = module.menuBar.view.convert(location, from: self.view)
        let widgets = module.menuBar.activeWidgets
        if let widget = widgets.last(where: { $0.item.frame.minX <= widgetLocation.x }) ?? widgets.first {
            userInfo["widget"] = widget.type
        }
        NotificationCenter.default.post(name: .togglePopup, object: nil, userInfo: userInfo)
    }
    
    // used by SelfTest
    internal func debugOpenPopup() {
        guard self.menuBarItem != nil else {
            SelfTest.log("debugOpenPopup: menuBarItem missing")
            return
        }
        SelfTest.log("debugOpenPopup: opening")
        self.togglePopup()
        SelfTest.log("debugOpenPopup: shown=\(self.popover?.isShown ?? false)")
    }

    internal func debugPopupWindow() -> NSWindow? {
        return self.popover?.contentViewController?.view.window
    }

    // used by SelfTest: the width of the combined status item
    internal func debugStatusItemWidth() -> CGFloat {
        return self.menuBarItem?.button?.frame.width ?? 0
    }

    // used by SelfTest: draws the merged metric strip on its own, so the two
    // rows of a pair can be compared without a screen capture
    internal func debugMetricsSnapshot(
        cells: [(ModuleType, String)],
        values: [ModuleType: Double],
        name: String
    ) -> Bool {
        let strip = CompactMetricsView(cells: cells)
        for (module, value) in values {
            strip.setValue(for: module, with: value)
        }
        strip.frame = NSRect(x: 0, y: 0, width: strip.frame.width, height: Constants.Widget.height)
        return SelfTest.debugDump(strip, name: name)
    }

    // The detail panel is presented in a plain NSPopover, exactly like the
    // Status Trio panel: the system's own popover material provides the
    // frosted-glass transparency, no extra layers on top of it.
    private func togglePopup() {
        if self.popoverOpen {
            // the click that lands just after this close only meant to close it
            self.popoverClosedAt = Date()
            self.popover?.performClose(nil)
            return
        }
        guard let item = self.menuBarItem, let button = item.button else { return }
        // a click that arrives just after a dismissal only meant to close it
        if let closedAt = self.popoverClosedAt, Date().timeIntervalSince(closedAt) < 0.3 { return }

        let popup: Popup
        if let existing = self.content {
            popup = existing
        } else {
            popup = Popup()
            self.content = popup
            popup.sizeCallback = { [weak self] size in
                self?.updatePreferredContentSize(size)
            }
        }

        // a fresh popover per show: a popover that is still closing refuses a
        // new show, which made the second click open nothing
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self

        // own backdrop with a fixed material: keeps the panel opacity the
        // same in every state (freshly opened, after a click, while resizing).
        // it stays a sibling BEHIND the content: wrapping the content into the
        // effect view would hide the controls in PDF captures and vibrancy
        let container = NSView()
        let backdrop = NSVisualEffectView()
        backdrop.material = .popover
        backdrop.state = .active
        backdrop.blendingMode = .behindWindow
        backdrop.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(backdrop)
        popup.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(popup)
        NSLayoutConstraint.activate([
            backdrop.topAnchor.constraint(equalTo: container.topAnchor),
            backdrop.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            backdrop.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            backdrop.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            popup.topAnchor.constraint(equalTo: container.topAnchor, constant: Self.detailPopoverPadding),
            popup.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -Self.detailPopoverPadding),
            popup.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: Self.detailPopoverPadding),
            popup.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -Self.detailPopoverPadding),
            // Keep the panel at its designed width. Without this the popover
            // took the content's fitting width instead: a long hint line made
            // the whole panel widen (and cards stretch) on one opening, then
            // shrink back on the next — the "zooming" panel.
            popup.widthAnchor.constraint(equalToConstant: Self.detailContentWidth),
        ])
        let controller = NSViewController()
        controller.view = container
        popover.contentViewController = controller
        self.popover = popover

        popup.appear()
        self.updatePreferredContentSize(NSSize(width: Self.detailContentWidth, height: popup.fittingSize.height.rounded(.up)))
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        self.popoverOpen = true
        self.installPopupMonitors()
    }

    // the system closes a transient popover only on some clicks: monitors make
    // "click anywhere outside the panel" reliable
    private func installPopupMonitors() {
        guard self.popupMonitors == nil else { return }
        self.popupMonitors = [
            NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
                self?.closePopoverForOutsideClick()
            },
            NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
                guard let self, self.popoverOpen, let window = event.window else { return event }
                let isPopover = window == self.popover?.contentViewController?.view.window
                // status item clicks go through the button action (toggle)
                let isStatusBar = window.className == "NSStatusBarWindow"
                if !isPopover && !isStatusBar {
                    self.closePopoverForOutsideClick()
                }
                return event
            },
        ]
    }

    private func closePopoverForOutsideClick() {
        guard self.popoverOpen, let popover = self.popover, popover.isShown else { return }
        self.popoverClosedAt = nil  // this close is intentional, the next click may reopen
        popover.performClose(nil)
    }

    private func updatePreferredContentSize(_ size: NSSize) {
        self.popover?.contentViewController?.preferredContentSize = NSSize(
            width: size.width + Self.detailPopoverPadding*2,
            height: size.height + Self.detailPopoverPadding*2
        )
    }

    func popoverDidClose(_ notification: Notification) {
        self.popoverOpen = false
        self.popover = nil
        // popoverClosedAt is NOT stamped here: a dismissal (click outside or
        // transient close) must leave the very next status-item click free to
        // reopen the panel. Only the button's own toggle stamps the debounce.
        self.content?.disappear()
        // The panel owns the whole detail UI (charts, the Wi-Fi panel, device
        // rows) and kept ~60 MB resident for the rest of the session after the
        // first open. Release it once the close animation is over and rebuild
        // it on the next open. The instance is captured so a reopen that lands
        // inside this window can never lose the panel it just created.
        let closing = self.content
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self, weak closing] in
            guard let self, let closing, !self.popoverOpen, self.content === closing else { return }
            closing.removeFromSuperview()
            self.content = nil
        }
    }

    @objc private func listenForStateChange(_ notification: Notification) {
        guard notification.userInfo?["module"] == nil else { return }
        
        if self.status {
            self.enable()
        } else {
            self.disable()
        }
    }
    
    @objc private func listenForModuleRearrrange() {
        self.recalculate()
    }
}

private class CombinedSummaryWidget: NSView {
    private var values: [(ModuleType, Double?)] = []
    
    private var color: NSColor { self.isDarkMode ? .white : .black }
    
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        
        switch CombinedModulesWidget.current {
        case .rings: self.drawRings()
        case .dial: self.drawDial()
        default: self.drawBars()
        }
    }
    
    private func color(for value: Double?, moduleType: ModuleType) -> NSColor {
        guard let value else { return self.color }
        return (moduleType == .battery ? value < 0.1 : value > 0.9) ? .systemRed : self.color
    }
    
    private func drawBars() {
        let height: CGFloat = min(16, self.bounds.height - 4)
        let width = CGFloat(self.values.count) * 6 - 2
        let origin = ((self.bounds.width - width) / 2).rounded()
        let y = ((self.bounds.height - height) / 2).rounded()
        
        for (i, (module, value)) in self.values.enumerated() {
            let color = self.color(for: value, moduleType: module)
            let rect = NSRect(x: origin + CGFloat(i) * 6, y: y, width: 4, height: height)
            let track = NSBezierPath(roundedRect: rect, xRadius: 1, yRadius: 1)
            color.withAlphaComponent(0.25).setFill()
            track.fill()
            
            if let value, value > 0 {
                let fill = NSRect(x: rect.minX, y: rect.minY, width: rect.width, height: height * CGFloat(value))
                NSGraphicsContext.saveGraphicsState()
                track.addClip()
                color.setFill()
                NSBezierPath(rect: fill).fill()
                NSGraphicsContext.restoreGraphicsState()
            }
        }
    }
    
    private func drawRings() {
        guard !self.values.isEmpty else { return }
        let diameter = min(20, self.bounds.height - 2)
        let spacing = min(3, diameter / (CGFloat(self.values.count) * 2))
        let lineWidth = spacing - 0.5
        let center = NSPoint(x: self.bounds.midX, y: self.bounds.midY)
        
        for (i, (module, value)) in self.values.enumerated() {
            let color = self.color(for: value, moduleType: module)
            let radius = (diameter - lineWidth) / 2 - CGFloat(i) * spacing
            let track = NSBezierPath(ovalIn: NSRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
            track.lineWidth = lineWidth
            color.withAlphaComponent(0.25).setStroke()
            track.stroke()
            
            if let value, value > 0 {
                color.setStroke()
                if value == 1 {
                    track.stroke()
                } else {
                    let fill = NSBezierPath()
                    fill.lineWidth = lineWidth
                    fill.lineCapStyle = .round
                    fill.appendArc(withCenter: center, radius: radius, startAngle: 90, endAngle: 90 - CGFloat(value) * 360, clockwise: true)
                    fill.stroke()
                }
            }
        }
    }
    
    private func drawDial() {
        guard !self.values.isEmpty else { return }
        let lineWidth: CGFloat = 2.5
        let radius = (min(20, self.bounds.height - 2) - lineWidth) / 2
        let center = NSPoint(x: self.bounds.midX, y: self.bounds.midY)
        let segment = 360 / CGFloat(self.values.count)
        let gap: CGFloat = self.values.count > 1 ? 32 : 0
        
        for (i, (module, value)) in self.values.enumerated() {
            let color = self.color(for: value, moduleType: module)
            let start = 90 - CGFloat(i) * segment - gap / 2
            let length = segment - gap
            let track = NSBezierPath()
            track.lineWidth = lineWidth
            track.lineCapStyle = .round
            track.appendArc(withCenter: center, radius: radius, startAngle: start, endAngle: start - length, clockwise: true)
            color.withAlphaComponent(0.25).setStroke()
            track.stroke()
            
            if let value, value > 0 {
                let fill = NSBezierPath()
                fill.lineWidth = lineWidth
                fill.lineCapStyle = .round
                fill.appendArc(withCenter: center, radius: radius, startAngle: start, endAngle: start - length * CGFloat(value), clockwise: true)
                color.setStroke()
                fill.stroke()
            }
        }
    }
    
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        self.needsDisplay = true
    }
    
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    
    fileprivate func setValue(for module: ModuleType, with value: Double?) {
        let value = value.flatMap({ $0.isFinite ? min(max($0, 0), 1) : nil })
        if let index = self.values.firstIndex(where: { $0.0 == module }) {
            self.values[index].1 = value
        } else {
            self.values.append((module, value))
        }
    }
    
    fileprivate func update(_ list: [Module]) {
        self.values = list.map { module in
            (module.moduleType, self.values.first(where: { $0.0 == module.moduleType })?.1)
        }
        let width: CGFloat = CombinedModulesWidget.current == .bars ? max(22, CGFloat(self.values.count) * 6 + 2) : 22
        self.setFrameSize(NSSize(width: width, height: Constants.Widget.height))
        self.toolTip = list.map { module in
            let value = self.values.first(where: { $0.0 == module.moduleType })?.1.map({ "\(Int($0 * 100))%" }) ?? localizedString("Unknown")
            return "\(localizedString(module.name)): \(value)"
        }.joined(separator: "\n")
        self.needsDisplay = true
    }
}

/// Two-line compact readouts: a small module label above a large usage value.
/// CPU/GPU sit next to each other, then RAM/SSD, with a small group gap.
private final class CompactMetricsView: NSView {
    /// Cells are supplied in the same left-to-right order as the menu bar.
    /// They merge in pairs: each pair is one component with two rows
    /// (`CPU 19%` / `GPU 65%`). An odd trailing cell becomes its own component.
    private let cells: [(ModuleType, String)]
    /// Title / readout widths measured from the *current* text. A fixed column
    /// width (or one reserved for "100%") left a wide empty band after short
    /// numbers, so every cluster spans exactly what it draws.
    private var columns: [(title: CGFloat, value: CGFloat)] = []
    private let clusterGap: CGFloat = 2
    private let columnPadding: CGFloat = 1
    private let groupGap: CGFloat = 4
    private var values: [ModuleType: Double] = [:]
    /// Readouts that aren't a percentage of 100 (e.g. Sensor wattage) arrive
    /// as ready-made text and take priority over `values` when present.
    private var texts: [ModuleType: String] = [:]
    /// Called when the measured width changes so the strip can re-lay out.
    fileprivate var widthCallback: (() -> Void)? = nil
    /// Widest frame this view ever needed. Keeping it monotonic stops the
    /// menu bar icons from jumping as the readings oscillate.
    private var stableWidth: CGFloat = 0

    private static let titleFont = NSFont.systemFont(ofSize: 8, weight: .medium)
    private static let valueFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold)

    init(cells: [(ModuleType, String)]) {
        self.cells = cells
        self.columns = Self.measure(cells: cells, texts: [:], values: [:])
        let width = Self.totalWidth(columns: self.columns, groupGap: 4)
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: Constants.Widget.height))
        self.stableWidth = width
        self.wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private static func readout(for cell: (ModuleType, String), texts: [ModuleType: String], values: [ModuleType: Double]) -> String {
        if let text = texts[cell.0] { return text }
        return values[cell.0].map({ "\(Int(($0 * 100).rounded()))%" }) ?? "--"
    }

    private static func measure(
        cells: [(ModuleType, String)],
        texts: [ModuleType: String],
        values: [ModuleType: Double]
    ) -> [(title: CGFloat, value: CGFloat)] {
        // Two digits is the common case for a percentage, so reserving it keeps
        // the column width constant while the value ticks (7 % ↔ 72 %). Only a
        // three-digit 100 % is wider, and the monotonic width below absorbs it.
        let minimumValue = ("00%" as NSString).size(withAttributes: [.font: Self.valueFont]).width
        var columns = cells.map { cell in
            let title = (cell.1 as NSString).size(withAttributes: [.font: Self.titleFont]).width
            let value = max(
                minimumValue,
                (Self.readout(for: cell, texts: texts, values: values) as NSString)
                    .size(withAttributes: [.font: Self.valueFont]).width
            )
            return (title: title, value: value)
        }
        // Both rows of a pair share one title column and one value column:
        // "RAM" is wider than "SSD", and drawing the readout right after each
        // row's own title started the two numbers at different x positions.
        var index = 0
        while index < columns.count {
            let count = min(2, columns.count - index)
            let title = (0..<count).map({ columns[index + $0].title }).max() ?? 0
            let value = (0..<count).map({ columns[index + $0].value }).max() ?? 0
            for offset in 0..<count {
                columns[index + offset] = (title: title, value: value)
            }
            index += 2
        }
        return columns
    }

    private static func columnWidth(_ column: (title: CGFloat, value: CGFloat)) -> CGFloat {
        return column.title + 2 + column.value + 2 * 1
    }

    private static func groupWidth(columns: [(title: CGFloat, value: CGFloat)], start: Int, count: Int) -> CGFloat {
        var width: CGFloat = 0
        for offset in 0..<count {
            width = max(width, columnWidth(columns[start + offset]))
        }
        return width
    }

    private static func totalWidth(columns: [(title: CGFloat, value: CGFloat)], groupGap: CGFloat) -> CGFloat {
        var width: CGFloat = 0
        var index = 0
        while index < columns.count {
            if index > 0 { width += groupGap }
            width += groupWidth(columns: columns, start: index, count: min(2, columns.count - index))
            index += 2
        }
        return width
    }

    fileprivate var cellKey: String { self.cells.map({ $0.1 }).joined(separator: ",") }

    fileprivate func setValue(for module: ModuleType?, with value: Double?) {
        guard let module else { return }
        self.values[module] = value.flatMap { $0.isFinite ? min(max($0, 0), 1) : nil }
        self.refreshLayout()
        self.needsDisplay = true
    }

    /// Free-form readout for a cell (for example `5W` for the Sensor row).
    /// Passing nil clears it and falls back to the percentage value.
    fileprivate func setText(_ text: String?, for module: ModuleType) {
        self.texts[module] = text
        self.refreshLayout()
        self.needsDisplay = true
    }

    /// Re-measures every cluster. The view never shrinks during a session: a
    /// number that grows (9 % → 100 %) widens the strip once, and going back
    /// to one digit keeps the wider frame so the whole menu bar cannot dance
    /// up and down on every refresh.
    private func refreshLayout() {
        let columns = Self.measure(cells: self.cells, texts: self.texts, values: self.values)
        self.columns = columns
        let width = max(
            Self.totalWidth(columns: columns, groupGap: self.groupGap),
            self.stableWidth
        )
        self.stableWidth = width
        guard abs(width - self.frame.width) > 0.5 else { return }
        self.setFrameSize(NSSize(width: width, height: Constants.Widget.height))
        self.widthCallback?()
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let foreground = self.isDarkMode ? NSColor.white : NSColor.black
        let titleFont = Self.titleFont
        let valueFont = Self.valueFont
        let rowHeight = self.bounds.height / 2

        var index = 0
        var x: CGFloat = 0
        while index < self.cells.count {
            let count = min(2, self.cells.count - index)
            let width = Self.groupWidth(columns: self.columns, start: index, count: count)
            let rowY: [CGFloat] = count == 2
                ? [self.bounds.height - rowHeight, 0]
                : [(self.bounds.height - rowHeight) / 2]

            for offset in 0..<count {
                let cell = self.cells[index + offset]
                let column = self.columns[index + offset]
                let y = rowY[offset]

                let value = self.values[cell.0]
                let readout = Self.readout(for: cell, texts: self.texts, values: self.values) as NSString

                // Both rows share the title column, and the readouts are
                // right aligned inside the shared value column, so "77%" and
                // "29%" end on the same x whether the title is RAM or SSD.
                // "SSD" is a little narrower than "RAM"; the extra tracking
                // stretches the shorter title to the same width, so the two
                // rows form one block instead of a ragged left label column.
                let natural = (cell.1 as NSString).size(withAttributes: [.font: titleFont]).width
                let extra = max(0, column.title - natural)
                let kern = extra > 0 && cell.1.count > 1 ? extra / CGFloat(cell.1.count) : 0
                NSAttributedString(string: cell.1, attributes: [
                    .font: titleFont,
                    .foregroundColor: foreground.withAlphaComponent(0.7),
                    .kern: kern,
                ]).draw(at: NSPoint(x: x + self.columnPadding, y: y + (rowHeight - 9) / 2))
                let readoutWidth = readout.size(withAttributes: [.font: valueFont]).width
                readout.draw(
                    at: NSPoint(
                        x: x + self.columnPadding + column.title + self.clusterGap + (column.value - readoutWidth),
                        y: y + (rowHeight - 11) / 2
                    ),
                    withAttributes: [.font: valueFont, .foregroundColor: (value ?? 0) > 0.9 ? NSColor.systemRed : foreground]
                )
            }
            x += width + (index + count < self.cells.count ? self.groupGap : 0)
            index += 2
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        self.needsDisplay = true
    }
}

/// A single Trio-style arc gauge: outer arc (battery or chosen metric), a
/// center glyph drawn with the Trio menu bar runes, and a bottom volume/Wi-Fi
/// indicator. All values come from the same sources as the rest of Stats.
/// Trio-style arc gauge. Renders through Status Trio's own renderer so the
/// ring geometry, top gap, centre glyph and bottom indicator are pixel-faithful.
/// All values still come from Stats' readers; only the drawing is ported.
private final class MergedIconGaugeView: NSView {
    private var battery: Double?
    private var batteryPresent = false
    private var charging = false
    private var connected = false
    private var metrics: [ModuleType: Double] = [:]
    private var rssi: Int = 0
    private var powerWatts: Int? = nil
    private var cpuTemp: Double? = nil
    private var batteryTemp: Double? = nil
    private var fanRPM: Double? = nil
    private var fanMax: Double? = nil
    private var volumeToken: NSObjectProtocol?
    private var inputSourceTokens: [NSObjectProtocol] = []
    private var inputSourceLocalTokens: [NSObjectProtocol] = []
    /// Trio's controller follows the two TIS notifications and confirms once
    /// shortly after each one (80 ms) in case the Carbon state lands a beat
    /// later than the notification. Keep the same shape here instead of
    /// waiting out a long poll. A very short tick remains only as a safety net
    /// for agent apps whose local notification delivery is unreliable.
    private var inputSourcePollTimer: Timer?
    private var inputSourceConfirmWorkItem: DispatchWorkItem?
    private var inputMarker: (id: String, label: String?, iconURL: URL?)?
    private var timer: Timer?
    private let imageView = NSImageView()

    private func string(_ key: String, _ fallback: String) -> String {
        Store.shared.string(key: "TrioArc_\(key)", defaultValue: fallback)
    }
    private func bool(_ key: String, _ fallback: Bool) -> Bool {
        Store.shared.bool(key: "TrioArc_\(key)", defaultValue: fallback)
    }
    private func number(_ key: String, _ fallback: Int) -> Int {
        Store.shared.int(key: "TrioArc_\(key)", defaultValue: fallback)
    }

    init() {
        let size = Self.renderSize()
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        self.imageView.imageScaling = .scaleProportionallyDown
        self.imageView.translatesAutoresizingMaskIntoConstraints = false
        self.addSubview(self.imageView)
        NSLayoutConstraint.activate([
            self.imageView.centerXAnchor.constraint(equalTo: self.centerXAnchor),
            self.imageView.centerYAnchor.constraint(equalTo: self.centerYAnchor),
            self.imageView.widthAnchor.constraint(equalToConstant: size),
            self.imageView.heightAnchor.constraint(equalToConstant: size),
        ])
        self.start()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        if let token = self.volumeToken { SystemVolumeMonitor.shared.removeObserver(token) }
        for token in self.inputSourceTokens {
            DistributedNotificationCenter.default().removeObserver(token)
        }
        for token in self.inputSourceLocalTokens {
            NotificationCenter.default.removeObserver(token)
        }
        self.inputSourcePollTimer?.invalidate()
        self.inputSourceConfirmWorkItem?.cancel()
        self.timer?.invalidate()
    }

    private static func renderSize() -> CGFloat {
        CGFloat(max(16, min(36, Store.shared.int(key: "TrioArc_iconSize", defaultValue: 24))))
    }

    private func start() {
        if self.volumeToken == nil {
            self.volumeToken = SystemVolumeMonitor.shared.observe({ [weak self] in
                self?.render()
            })
        }
        if self.timer == nil {
            self.timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true, block: { [weak self] _ in
                self?.refreshLive()
            })
        }
        if self.inputSourceTokens.isEmpty {
            // Same two TIS signals Trio observes. Delivery through both
            // centres covers agent apps; the 80 ms confirmation mirrors Trio's
            // `confirmationInterval` for the case where TIS publishes before
            // its own properties settle.
            let names = [
                Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
                Notification.Name(kTISNotifyEnabledKeyboardInputSourcesChanged as String)
            ]
            for name in names {
                self.inputSourceTokens.append(
                    DistributedNotificationCenter.default().addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                        self?.handleInputSourceChange()
                    }
                )
                self.inputSourceLocalTokens.append(
                    NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                        self?.handleInputSourceChange()
                    }
                )
            }
            self.inputSourcePollTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true, block: { [weak self] _ in
                self?.refreshInputSource()
            })
        }
        self.refreshInputSource(force: true)
        self.refreshLive()
    }

    private func handleInputSourceChange() {
        self.refreshInputSource()
        self.inputSourceConfirmWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.refreshInputSource()
        }
        self.inputSourceConfirmWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: work)
    }

    private func refreshInputSource(force: Bool = false) {
        guard self.string("centerSource", "network") == "inputSource" else { return }
        let marker = TrioInputSourceMarker.current()
        guard force || marker.id != self.inputMarker?.id else { return }
        self.inputMarker = marker
        self.render()
    }

    fileprivate func refresh() {
        self.start()
        self.resizeIfNeeded()
        self.render()
    }

    private func resizeIfNeeded() {
        let size = Self.renderSize()
        if self.frame.width != size || self.frame.height != size {
            self.setFrameSize(NSSize(width: size, height: size))
            for c in self.imageView.constraints where c.firstAttribute == .width || c.firstAttribute == .height {
                c.constant = size
            }
        }
    }

    /// Reads the same IOKit power-source data Trio's BatteryStatus uses, so
    /// charging / connected-to-power markers match the real system state.
    private func refreshLive() {
        // `powerOn()` separates "Wi-Fi off" from "weak signal": a powered-down
        // interface still reports 0 dBm, which every threshold would read as
        // full strength.
        let wifi = CWWiFiClient.shared().interface()
        self.rssi = (wifi?.powerOn() ?? false) ? Int(wifi?.rssiValue() ?? 0) : 0
        // Same sources Trio samples for its "Other" arc metrics. SMC reads are
        // cheap, and a missing key simply hides that choice's reading.
        self.cpuTemp = Self.firstTemperature(["Tp09", "Tp05", "Tp01", "Te05", "TC0P", "TC0D", "TC0F"])
        self.batteryTemp = Self.firstTemperature(["TB0T", "TB1T", "TB2T"])
        if let rpm = SMC.shared.getValue("F0Ac"), rpm >= 0 {
            self.fanRPM = rpm
            self.fanMax = SMC.shared.getValue("F0Mx")
        }
        let info = IOPSCopyPowerSourcesInfo().takeRetainedValue()
        let list = IOPSCopyPowerSourcesList(info).takeRetainedValue() as [CFTypeRef]
        // IOPSGetPowerSourceDescription follows the get rule: takeUnretainedValue
        // is required, the old retained call was an over-release.
        let descriptions = list.compactMap { IOPSGetPowerSourceDescription(info, $0).takeUnretainedValue() as? [String: Any] }
        var watts = descriptions.compactMap({ $0[kIOPSPowerAdapterWattsKey] as? Int }).first
        if watts == nil, let adapter = IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any] {
            watts = adapter[kIOPSPowerAdapterWattsKey] as? Int
        }
        // A desktop Mac has no battery power-source row. Trio's system-power
        // reader uses the SMC PSTR sensor, which Stats already exposes as
        // "System Total" in its Sensors module.
        if watts == nil, let system = SMC.shared.getValue("PSTR"), system > 0 {
            watts = Int(system.rounded())
        }
        self.powerWatts = watts
        let batterySource = descriptions.first(where: { $0[kIOPSTypeKey] as? String == kIOPSInternalBatteryType })
        self.batteryPresent = batterySource != nil
        if let source = batterySource {
            let current = Double(source[kIOPSCurrentCapacityKey] as? Int ?? 0)
            let max = Double(source[kIOPSMaxCapacityKey] as? Int ?? 100)
            self.battery = max > 0 ? min(1, current / max) : nil
        } else {
            self.battery = nil
        }
        // Power source state: "Battery Power" means running on battery.
        let onBattery = descriptions.contains { source in
            (source[kIOPSPowerSourceStateKey] as? String) == "Battery Power"
        }
        self.connected = !onBattery
        self.charging = descriptions.contains { source in
            source[kIOPSIsChargingKey] as? Bool ?? false
        }
        self.render()
    }

    fileprivate func setValue(for module: ModuleType?, with value: Double?) {
        guard let module else { return }
        let clamped = value.flatMap { $0.isFinite ? min(max($0, 0), 1) : nil }
        // `self.battery` is the internal battery read from IOKit in
        // refreshLive(). A Bluetooth device also reports through the battery
        // module, so never let that callback overwrite the Mac's own level.
        self.metrics[module] = clamped
        self.render()
    }

    /// The Bluetooth device whose level the ring mirrors: the one chosen in
    /// settings, else the headphones (for the "headphones" source) or the first
    /// device that reports a level.
    private func bluetoothDevice(preferHeadphones: Bool, key: String = "TrioArc_bluetoothDevice") -> BluetoothDeviceInfo? {
        let devices = BluetoothBatteryMonitor.shared.snapshot.devices
        let stored = Store.shared.string(key: key, defaultValue: "")
        if !stored.isEmpty, let match = devices.first(where: { $0.address == stored }) {
            return match
        }
        if preferHeadphones,
           let headphones = devices.first(where: {
               $0.symbol.localizedCaseInsensitiveContains("airpods")
                   || $0.name.localizedCaseInsensitiveContains("airpods")
                   || $0.name.localizedCaseInsensitiveContains("headphone")
           }) {
            return headphones
        }
        return devices.first(where: { $0.level != nil }) ?? devices.first
    }

    private static func firstTemperature(_ keys: [String]) -> Double? {
        for key in keys {
            if let value = SMC.shared.getValue(key), value >= 10, value <= 120 { return value }
        }
        return nil
    }

    /// One reading of a selectable metric: a 0...1 progress for the arc and,
    /// when the value is not a plain percentage, the text Trio prints in the
    /// top marker (45°, 1200, …).
    private func reading(_ key: String) -> (value: Double?, text: String?) {
        switch key {
        case "cpu": return (self.metrics[.CPU], nil)
        case "gpu": return (self.metrics[.GPU], nil)
        case "ram": return (self.metrics[.RAM], nil)
        case "disk": return (self.metrics[.disk], nil)
        case "cpuTemp":
            guard let temp = self.cpuTemp else { return (nil, nil) }
            return (min(max((temp - 30) / 70, 0), 1), "\(Int(temp.rounded()))°")
        case "batteryTemp":
            guard let temp = self.batteryTemp else { return (nil, nil) }
            return (min(max((temp - 20) / 40, 0), 1), "\(Int(temp.rounded()))°")
        case "fan":
            guard let rpm = self.fanRPM else { return (nil, nil) }
            let maxRPM = (self.fanMax ?? 0) > 1 ? self.fanMax! : 6000
            return (min(max(rpm / maxRPM, 0), 1), "\(Int(rpm.rounded()))")
        case "volume":
            return (SystemVolumeMonitor.shared.value.level, nil)
        case "airpods":
            let device = self.bluetoothDevice(preferHeadphones: true)
            return (device?.level, device?.level.map { "\(Int(($0 * 100).rounded()))" })
        case "bluetooth":
            let device = self.bluetoothDevice(preferHeadphones: false)
            return (device?.level, device?.level.map { "\(Int(($0 * 100).rounded()))" })
        case "wifi":
            let level: Double = self.rssi <= -20
                ? (self.rssi >= -55 ? 1 : self.rssi >= -67 ? 0.66 : self.rssi >= -80 ? 0.33 : 0)
                : 0
            return (level, nil)
        default: return (self.battery, nil)
        }
    }

    private func metricValue(_ key: String) -> Double? { self.reading(key).value }

    /// Build a Trio scene from current Stats values and render it.
    private func render() {
        let size = Self.renderSize()
        let scale = max(1, NSScreen.main?.backingScaleFactor ?? 2)
        let stroke = self.strokeScale()
        let centerSize = self.centerScale()
        let ringSource = self.string("ringSource", "battery")
        let bottomSource = self.string("bottomSource", "volume")
        let bottomMetric = self.string("bottomMetric", "cpu")

        let footerValue: Double?
        switch bottomSource {
        case "wifi":
            // 0 dBm means "off / not associated", never a full signal.
            footerValue = self.rssi <= -20
                ? (self.rssi >= -55 ? 1 : self.rssi >= -67 ? 0.66 : self.rssi >= -80 ? 0.33 : 0)
                : 0
        case "battery":
            // A desktop / battery-less Mac still has a meaningful power state:
            // on AC power keep the bottom arc full instead of dropping it.
            footerValue = self.battery ?? (self.connected ? 1 : 0)
        case "cpu", "gpu", "ram", "disk": footerValue = self.metricValue(bottomSource)
        case "metric": footerValue = self.metricValue(bottomMetric) // legacy stored value
        case "hidden": footerValue = nil
        default: footerValue = SystemVolumeMonitor.shared.value.level
        }

        var input = TrioIconSceneInputs()
        input.size = size
        input.scale = scale
        input.batteryLevel = self.battery
        input.batteryPresent = self.batteryPresent
        input.batteryCharging = self.charging
        input.batteryConnected = self.connected
        input.ringSource = ringSource
        input.ringMetric = self.metricValue(ringSource)
        input.ringEnabled = self.bool("ringEnabled", true)
        input.ringLayout = self.string("ringLayout", "standard")
        let secondarySource = self.string("ringSecondary", "cpu")
        input.secondarySource = secondarySource
        input.secondaryMetric = self.metricValue(secondarySource)
        let topContent = self.string("topContent", "battery")
        input.topContent = topContent
        input.topMetric = topContent == "battery" ? nil : self.metricValue(topContent)
        input.topText = topContent == "battery" ? nil : self.reading(topContent).text
        input.topMarker = self.string("topMarker", "value")
        let topIsBluetooth = topContent == "bluetooth" || topContent == "airpods"
        input.showValue = self.bool("showValue", true)
            && !(topIsBluetooth && self.reading(topContent).value == nil)
        input.topScale = self.topMarkerScale()
        input.criticalThreshold = Double(max(1, min(50, self.number("criticalThreshold", 20))))
        // Trio's default palette is applied as-is; the switches below only let
        // it be overridden.
        input.statusColors = self.bool("statusColors", true)
        input.monochromeCharging = self.bool("monochromeCharging", false)
        input.chargingMarker = self.string("chargingMarker", "auto")
        input.centerBatteryChargingIcon = self.string("centerBatteryChargingIcon", "auto")
        input.lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        input.splitGap = self.bool("splitGap", false)
        input.strokeScale = stroke
        let storedCenter = self.string("centerSource", "network")
        input.centerSource = storedCenter == "batteryPercentage" || storedCenter == "chargingStatus" ? "battery" : storedCenter
        input.centerScale = centerSize
        if input.centerSource == "bluetooth" {
            input.centerSymbolName = self.bluetoothDevice(
                preferHeadphones: false, key: "TrioArc_centerBluetoothDevice"
            )?.symbol
        } else if input.centerSource == "inputSource" {
            input.centerInputLabel = self.inputMarker?.label
            input.centerInputIconURL = self.inputMarker?.iconURL
        }
        input.rssi = self.rssi
        input.powerWatts = self.powerWatts
        // Each Bluetooth arc mirrors its own device; an unreadable level keeps
        // that arc full in the device colour.
        func isBluetooth(_ key: String) -> Bool { key == "bluetooth" || key == "airpods" }
        if isBluetooth(ringSource) {
            input.bluetoothLevel = self.bluetoothDevice(
                preferHeadphones: ringSource == "airpods", key: "TrioArc_bluetoothDevice"
            )?.level
        }
        if isBluetooth(secondarySource) {
            input.bluetoothSecondaryLevel = self.bluetoothDevice(
                preferHeadphones: secondarySource == "airpods", key: "TrioArc_bluetoothDeviceSecondary"
            )?.level
        }
        input.bluetoothThreshold = Double(max(0, min(90, self.number("bluetoothThreshold", 20))))

        input.footerSource = bottomSource
        input.footerMetric = bottomMetric
        input.footerValue = footerValue
        input.footerStyle = self.string("bottomStyle", "arc")
        self.imageView.image = TrioIconBridge.render(input)
    }


    private func strokeScale() -> Double {
        switch self.string("ringStroke", "regular") {
        case "light": return 0.8
        case "bold": return 1.2
        default: return 1.0
        }
    }

    private func centerScale() -> Double {
        // Trio's middle-icon slider is a percentage of the shared visible
        // height (1.0...1.8). Store the slider as whole percent 100...180 so
        // the right-hand readout matches what the renderer draws.
        let percent = Double(max(100, min(180, self.number("centerSize", 100))))
        return percent / 100.0
    }

    private func topMarkerScale() -> Double {
        let percent = Double(max(100, min(180, self.number("topScale", 100))))
        return percent / 100.0
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        self.render()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}


private class Popup: NSStackView, Popup_p, CLLocationManagerDelegate {
    fileprivate var keyboardShortcut: [UInt16] = []
    fileprivate var sizeCallback: ((NSSize) -> Void)? = nil
    
    // the detail panel is narrower than two popup widths: keep in sync with
    // CombinedView.detailContentWidth, the size callback reports THIS value
    static private let contentWidth: CGFloat = 2 * Constants.Popup.width - 60
    static private let sectionSpacing: CGFloat = 12
    static private let columnSpacing: CGFloat = 6
    static private let popoverPadding: CGFloat = 14
    
    private var batteryRow: NSStackView? = nil
    private var batteryField: NSTextField? = nil
    private var batterySource: CFRunLoopSource? = nil
    
    private var wifiPowerButton: NSButton? = nil
    private var wifiStatusField: NSTextField? = nil
    private var wifiSpinner: NSProgressIndicator? = nil
    private var wifiRefreshButton: NSButton? = nil
    private var wifiList: NSStackView? = nil
    private var wifiPowered: Bool = true
    private var wifiWorkItem: DispatchWorkItem? = nil
    private var lastScan: WiFiScan? = nil
    // Wi-Fi SSIDs need location permission on macOS 14+. Watch for the user
    // granting it in System Settings so the list refreshes without another
    // click on the refresh button.
    private var wifiLocationManager: CLLocationManager? = nil
    private var wifiLocationAuthorized: Bool? = nil
    // CoreWLAN's scanForNetworks is a blocking active scan (1-3s+ on macOS).
    // Cache the nearby-network list with a timestamp so opening the panel or
    // hitting refresh can render instantly from cache while a fresh scan runs.
    private static var scanCache: (at: Date, networks: [(name: String?, rssi: Int)])? = nil
    private static var scanInFlight: Bool = false
    private var wifiGlyphView: NSImageView? = nil
    private var vpnGlyphView: NSImageView? = nil
    private var vpnField: NSTextField? = nil
    private var vpnWorkItem: DispatchWorkItem? = nil
    
    private var bluetoothPowerButton: NSButton? = nil
    private var bluetoothList: NSStackView? = nil
    private var bluetoothNameField: NSTextField? = nil
    /// Cached local Bluetooth adapter name (read off the main thread).
    private var localBluetoothName: String? = nil

    private var volumeSlider: NSSlider? = nil
    private var volumeField: NSTextField? = nil
    private var volumeBatteryField: NSTextField? = nil
    private var volumeBatteryGlyph: NSImageView? = nil
    private var volumeBatteryGroup: NSStackView? = nil
    private var fanField: NSTextField? = nil
    private var fanGroup: NSStackView? = nil
    private var voltageField: NSTextField? = nil
    private var powerField: NSTextField? = nil
    private var volumeVAColumn: NSStackView? = nil
    private var plugGroup: NSStackView? = nil
    private var batteryFanTimer: Timer? = nil
    private var volumeObserver: NSObjectProtocol? = nil
    private var bluetoothObserver: NSObjectProtocol? = nil
    
    init() {
        self.keyboardShortcut = Store.shared.array(key: "CombinedModules_popup_keyboardShortcut", defaultValue: []) as? [UInt16] ?? []
        
        super.init(frame: NSRect(x: 0, y: 0, width: Self.contentWidth, height: 0))
        
        self.orientation = .vertical
        self.distribution = .fill
        self.alignment = .width
        self.spacing = Constants.Popup.spacing*3
        
        self.reinit()
        
        NotificationCenter.default.addObserver(self, selector: #selector(self.rebuildDetail), name: .toggleModule, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(self.rebuildDetail), name: .combinedDetailVisibilityChanged, object: nil)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    deinit {
        NotificationCenter.default.removeObserver(self, name: .toggleModule, object: nil)
        NotificationCenter.default.removeObserver(self, name: .combinedDetailVisibilityChanged, object: nil)
        self.removeBatteryNotification()
        self.wifiWorkItem?.cancel()
        self.wifiLocationManager?.delegate = nil
    }
    
    /// Rebuild the merged panel after a module switch changes the visible set,
    /// then repopulate the live cards (the old views were discarded by reinit).
    @objc private func rebuildDetail() {
        self.reinit()
        self.refreshWiFi()
        self.refreshBluetooth()
        self.refreshVPN()
        self.updateVolumeUI()
    }
    
    fileprivate func settings() -> NSView? { return nil }
    
    fileprivate func appear() {
        self.updateBattery()
        self.installBatteryNotification()
        self.observeWiFiAuthorization()
        self.refreshWiFi()
        self.refreshBluetooth()
        self.refreshVPN()
        // the fan speed and the battery voltage/power change continuously,
        // so refresh every second to keep the readout live
        if self.batteryFanTimer == nil {
            self.batteryFanTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true, block: { [weak self] _ in
                self?.updateBattery()
            })
        }
        if self.volumeObserver == nil {
            self.volumeObserver = SystemVolumeMonitor.shared.observe({ [weak self] in self?.updateVolumeUI() })
        }
        if self.bluetoothObserver == nil {
            self.bluetoothObserver = NotificationCenter.default.addObserver(
                forName: BluetoothBatteryMonitor.updated, object: nil, queue: .main
            ) { [weak self] _ in self?.renderBluetooth() }
        }
    }

    fileprivate func disappear() {
        self.removeBatteryNotification()
        self.batteryFanTimer?.invalidate()
        self.batteryFanTimer = nil
        self.wifiWorkItem?.cancel()
        self.wifiWorkItem = nil
        self.wifiLocationManager?.delegate = nil
        self.wifiLocationAuthorized = nil
        if let observer = self.volumeObserver {
            SystemVolumeMonitor.shared.removeObserver(observer)
            self.volumeObserver = nil
        }
        if let observer = self.bluetoothObserver {
            NotificationCenter.default.removeObserver(observer)
            self.bluetoothObserver = nil
        }
    }
    
    fileprivate func setKeyboardShortcut(_ binding: [UInt16]) {
        self.keyboardShortcut = binding
        Store.shared.set(key: "CombinedModules_popup_keyboardShortcut", value: binding)
    }
    
    // MARK: - layout
    
    @objc private func reinit() {
        self.arrangedSubviews.forEach { self.removeArrangedSubview($0) }
        self.subviews.forEach { $0.removeFromSuperview() }

        // top battery line (trio style: tile + title + trailing value)
        let batteryField = NSTextField(labelWithString: "--%")
        batteryField.font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        batteryField.textColor = .labelColor

        if let batteryRow = self.sectionHeader(symbol: "battery.100", title: localizedString("Battery"), tileColor: .systemGreen, trailing: batteryField) {
            self.addArrangedSubview(batteryRow)
            batteryRow.widthAnchor.constraint(equalTo: self.widthAnchor).isActive = true
            self.batteryRow = batteryRow
            self.batteryField = batteryField
            self.setCustomSpacing(Self.sectionSpacing, after: batteryRow)
        }

        // The grid follows the settings sidebar order and is rebuilt from the
        // set of enabled modules. Disabling a module (either the sidebar master
        // switch or its own "show in combined details" switch) removes its card
        // and every later card shifts up to fill the gap. Each group keeps its
        // own two-column flow: large cards first, then the compact ones.
        let largeOrder: [ModuleType] = [.CPU, .GPU, .RAM, .disk, .network, .bluetooth]
        var largeCells: [NSView] = []
        for type in largeOrder {
            if let m = modules.first(where: { $0.moduleType == type }), let card = self.combinedCard(for: m) {
                largeCells.append(card)
            }
            // Wi-Fi has its own switch. It is intentionally independent of the
            // Network module's master switch and its combined-details switch.
            if type == .network && Store.shared.bool(key: "Net_showWiFiInCombinedDetail", defaultValue: true) {
                largeCells.append(self.wifiCard())
            }
        }
        self.addCardGrid(largeCells, compact: false)

        let smallOrder: [ModuleType] = [.sensors, .audio, .clock, .remote]
        let smallCells = smallOrder.compactMap { type -> NSView? in
            guard let m = modules.first(where: { $0.moduleType == type }) else { return nil }
            return self.combinedCard(for: m)
        }
        self.addCardGrid(smallCells, compact: true)

        // footer: settings + version (trio style)
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] ?? ""
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] ?? ""
        let versionField = NSTextField(labelWithString: "\(version) (\(build))")
        versionField.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        versionField.textColor = panelLabelColor

        let settingsButton = NSButton(title: localizedString("Settings..."), target: self, action: #selector(self.openSettingsPanel))
        settingsButton.isBordered = false
        settingsButton.bezelStyle = .inline
        settingsButton.font = NSFont.systemFont(ofSize: 12, weight: .regular)

        let footer = NSStackView(views: [settingsButton, NSView(), versionField])
        footer.orientation = .horizontal
        footer.spacing = Self.columnSpacing
        footer.heightAnchor.constraint(equalToConstant: 22).isActive = true
        self.addArrangedSubview(footer)
        footer.widthAnchor.constraint(equalTo: self.widthAnchor).isActive = true
        self.setCustomSpacing(10, after: footer)

        self.updateBattery()
        self.resize()
    }

    @objc private func openSettingsPanel() {
        NotificationCenter.default.post(name: .toggleSettings, object: nil, userInfo: ["module": "Dashboard"])
    }

    /// Builds one detail card for a module, or `nil` when the module is hidden.
    /// A module is hidden when it is off, unavailable, or its own "show in
    /// combined details" switch is off. Modules without a dedicated portal get
    /// a simple labelled card for now; the real designs can be dropped into
    /// `placeholderCard` later without touching the layout code.
    private func combinedCard(for module: Module) -> NSView? {
        guard module.available, module.enabled, module.showInCombinedDetail else { return nil }
        
        switch module.moduleType {
        case .CPU, .GPU, .RAM, .disk, .network, .battery:
            guard let portal = module.portal else { return self.placeholderCard(for: module) }
            return self.portalCell(portal)
        case .bluetooth:
            return self.bluetoothCard()
        case .sensors:
            return self.sensorsCard()
        case .audio:
            return self.volumeRow()
        case .clock, .remote:
            // Clock and Remote have no portal in the merged panel today. Show a
            // compact labelled card so the grid still follows the menu order.
            return self.placeholderCard(for: module)
        case .combined:
            return nil
        }
    }
    
    /// Two-column flow. Each pair of cards becomes one row; if the count is odd
    /// the last card keeps its half-width and the other half stays blank.
    private func addCardGrid(_ cards: [NSView], compact: Bool) {
        guard !cards.isEmpty else { return }
        var index = 0
        var previous: NSView? = nil
        while index < cards.count {
            let pair = Array(cards[index..<min(index + 2, cards.count)])
            let row = self.topAlignedRow(pair, halfWidth: pair.count == 1, compact: compact)
            self.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: self.widthAnchor).isActive = true
            if let previous {
                self.setCustomSpacing(Self.sectionSpacing, after: previous)
            }
            previous = row
            index += 2
        }
    }
    
    private func placeholderCard(for module: Module) -> NSView {
        let card = NSView()
        let glyph: TrioGlyphSource = .symbol(self.symbol(for: module.moduleType))
        let header = self.sectionHeader(trio: glyph, title: localizedString(module.name), trailing: nil) ?? NSView()
        header.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(header)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: card.topAnchor),
            header.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 6),
            header.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -6),
            header.heightAnchor.constraint(equalToConstant: 30),
            card.bottomAnchor.constraint(equalTo: header.bottomAnchor, constant: 6)
        ])
        return card
    }
    
    private func symbol(for type: ModuleType) -> String {
        switch type {
        case .CPU: return "cpu"
        case .GPU: return "display"
        case .RAM: return "memorychip"
        case .disk: return "internaldrive"
        case .network: return "globe"
        case .battery: return "battery.100"
        case .bluetooth: return "bluetooth"
        case .sensors: return "thermometer"
        case .audio: return "speaker.wave.2"
        case .clock: return "clock"
        case .remote: return "network"
        case .combined: return "square.grid.2x2"
        }
    }
    
    private func sensorsCard() -> NSView {
        let card = NSView()
        let glyph = self.trioGlyph(.sensors)
        glyph.translatesAutoresizingMaskIntoConstraints = false
        let title = NSTextField(labelWithString: localizedString("Sensors"))
        title.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        title.textColor = .labelColor
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        
        let fanGlyph = NSImageView()
        fanGlyph.image = NSImage(systemSymbolName: "fanblades.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 12, weight: .regular))
        fanGlyph.contentTintColor = .labelColor
        let fanField = NSTextField(labelWithString: "--%")
        fanField.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        fanField.textColor = .labelColor
        let fanGroup = NSStackView(views: [fanGlyph, fanField])
        fanGroup.orientation = .horizontal
        fanGroup.spacing = 4
        fanGroup.identifier = NSUserInterfaceItemIdentifier("fanGroup")
        self.fanField = fanField
        self.fanGroup = fanGroup
        
        // battery voltage / power stay attached to the sensors card so the
        // existing 1s refresh keeps feeding them, independent of the Audio card
        let batteryGlyph = NSImageView()
        batteryGlyph.contentTintColor = .labelColor
        let batteryField = NSTextField(labelWithString: "--%")
        batteryField.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        batteryField.textColor = .labelColor
        let voltageField = NSTextField(labelWithString: "-- V")
        voltageField.font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        voltageField.textColor = .labelColor
        let powerField = NSTextField(labelWithString: "-- W")
        powerField.font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        powerField.textColor = .labelColor
        // Voltage and power sit side by side on one line. Stacking them
        // vertically inside the 16pt reading row squeezed the two glyphs into
        // each other; a single horizontal row keeps the sensor card readable
        // and within the 42pt compact row budget.
        let vaColumn = NSStackView(views: [voltageField, powerField])
        vaColumn.orientation = .horizontal
        vaColumn.alignment = .centerY
        vaColumn.spacing = 6
        vaColumn.identifier = NSUserInterfaceItemIdentifier("volumeVA")
        let batteryGroup = NSStackView(views: [batteryGlyph, batteryField])
        batteryGroup.orientation = .horizontal
        batteryGroup.spacing = 3
        batteryGroup.identifier = NSUserInterfaceItemIdentifier("volumeBatteryGroup")
        
        let plugGlyph = NSImageView()
        if let base = NSImage(systemSymbolName: "powerplug.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 12, weight: .regular)) {
            let rotated = NSImage(size: NSSize(width: base.size.height, height: base.size.width))
            rotated.lockFocus()
            let transform = NSAffineTransform()
            transform.translateX(by: rotated.size.width/2, yBy: rotated.size.height/2)
            transform.rotate(byDegrees: 90)
            transform.translateX(by: -base.size.width/2, yBy: -base.size.height/2)
            transform.concat()
            base.draw(at: .zero, from: .zero, operation: .sourceOver, fraction: 1)
            rotated.unlockFocus()
            rotated.isTemplate = true
            plugGlyph.image = rotated
        }
        plugGlyph.contentTintColor = .labelColor
        let plugGroup = NSStackView(views: [plugGlyph, vaColumn])
        plugGroup.orientation = .horizontal
        plugGroup.alignment = .centerY
        plugGroup.spacing = 4
        plugGroup.identifier = NSUserInterfaceItemIdentifier("plugGroup")
        plugGroup.isHidden = true
        
        // Keep the readouts packed against the left edge. The default `.fill`
        // distribution stretched the three groups across the whole card, so the
        // fan percentage drifted into the middle of the panel.
        for group in [fanGroup, batteryGroup, plugGroup] {
            group.setContentHuggingPriority(.required, for: .horizontal)
            group.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        let readings = NSStackView(views: [fanGroup, batteryGroup, plugGroup])
        readings.orientation = .horizontal
        readings.alignment = .centerY
        readings.spacing = 8
        readings.setContentHuggingPriority(.required, for: .horizontal)
        readings.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        readings.translatesAutoresizingMaskIntoConstraints = false

        // One single line, exactly like the Audio card: glyph + name first (so
        // the icon and title line up with the cards above), then the fan and
        // power readings right after the name — never underneath it.
        let header = NSStackView(views: [glyph, title])
        header.orientation = .horizontal
        header.spacing = 6
        header.alignment = .centerY
        header.setContentHuggingPriority(.required, for: .horizontal)
        header.translatesAutoresizingMaskIntoConstraints = false

        let trailingSpace = NSView()
        trailingSpace.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let stack = NSStackView(views: [header, readings, trailingSpace])
        stack.orientation = .horizontal
        stack.spacing = 10
        stack.alignment = .centerY
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: card.topAnchor),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 6),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -6),
            card.heightAnchor.constraint(equalToConstant: 30),
            glyph.widthAnchor.constraint(equalToConstant: 20),
            glyph.heightAnchor.constraint(equalToConstant: 20),
        ])
        
        self.volumeBatteryField = batteryField
        self.volumeBatteryGlyph = batteryGlyph
        self.volumeBatteryGroup = batteryGroup
        self.voltageField = voltageField
        self.powerField = powerField
        self.volumeVAColumn = vaColumn
        self.plugGroup = plugGroup
        return card
    }

    // a horizontal row of cells pinned to the same top edge: NSStackView's .top
    // alignment drifted when a cell's height changed while the panel was open
    // (the bluetooth card slid up over the card above it), so the tops are
    // constrained explicitly instead
    private func topAlignedRow(_ cells: [NSView], halfWidth: Bool = false, compact: Bool = false) -> NSView {
        let container = NSView()
        var previous: NSView? = nil
        for cell in cells {
            cell.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(cell)
            NSLayoutConstraint.activate([
                cell.topAnchor.constraint(equalTo: container.topAnchor),
                cell.bottomAnchor.constraint(lessThanOrEqualTo: container.bottomAnchor),
                cell.leadingAnchor.constraint(
                    equalTo: previous?.trailingAnchor ?? container.leadingAnchor,
                    constant: previous != nil ? Self.columnSpacing : 0
                ),
            ])
            previous = cell
        }
        if let last = cells.last {
            if halfWidth {
                // keep the single card at half width so the other half stays blank
                last.widthAnchor.constraint(
                    equalTo: container.widthAnchor, multiplier: 0.5, constant: -Self.columnSpacing/2
                ).isActive = true
            } else {
                last.trailingAnchor.constraint(equalTo: container.trailingAnchor).isActive = true
            }
        }
        if cells.count == 2 {
            cells[0].widthAnchor.constraint(equalTo: cells[1].widthAnchor).isActive = true
        }
        if compact {
            container.heightAnchor.constraint(equalToConstant: 42).isActive = true
            for cell in cells {
                cell.heightAnchor.constraint(lessThanOrEqualToConstant: 42).isActive = true
            }
        }
        return container
    }

    private func portalCell(_ p: Portal_p) -> NSView {
        let cell = NSView()
        let view = p as NSView
        view.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: cell.topAnchor, constant: 4),
            view.bottomAnchor.constraint(equalTo: cell.bottomAnchor, constant: -4),
            view.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
            view.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
        ])
        return cell
    }

    // trio style: blue rounded tile with white glyph + title + trailing control
    private func tile(_ symbol: String, color: NSColor, side: CGFloat = 22) -> NSView {
        let container = NSView()
        container.wantsLayer = true
        container.layer?.backgroundColor = color.withAlphaComponent(0.85).cgColor
        container.layer?.cornerRadius = 6

        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: side * 0.5, weight: .medium))
        icon.contentTintColor = .white
        icon.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(icon)
        NSLayoutConstraint.activate([
            icon.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            container.widthAnchor.constraint(equalToConstant: side),
            container.heightAnchor.constraint(equalToConstant: side),
        ])
        return container
    }

    private func sectionHeader(symbol: String, title: String, tileColor: NSColor, trailing: NSView?) -> NSStackView? {
        return self.sectionHeader(tile: self.tile(symbol, color: tileColor), title: title, trailing: trailing)
    }

    // the Status Trio panel header style: a plain 24x24 tinted glyph in front
    // of the title, no colored tile around it
    private func trioGlyph(_ source: TrioGlyphSource) -> NSView {
        let view = NSImageView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.image = source.image()
        view.contentTintColor = .labelColor
        NSLayoutConstraint.activate([
            view.widthAnchor.constraint(equalToConstant: 20),
            view.heightAnchor.constraint(equalToConstant: 20),
        ])
        return view
    }

    private func sectionHeader(trio source: TrioGlyphSource, title: String, trailing: NSView?) -> NSStackView? {
        let row = NSStackView()
        row.orientation = .horizontal
        row.spacing = 10
        let label = NSTextField(labelWithString: title)
        label.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        row.addArrangedSubview(self.trioGlyph(source))
        row.addArrangedSubview(label)
        row.addArrangedSubview(NSView())
        if let trailing {
            row.addArrangedSubview(trailing)
        }
        row.heightAnchor.constraint(equalToConstant: 26).isActive = true
        return row
    }

    private func sectionHeader(tile: NSView, title: String, trailing: NSView?) -> NSStackView? {
        let row = NSStackView()
        row.orientation = .horizontal
        row.spacing = 8
        let label = NSTextField(labelWithString: title)
        label.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        row.addArrangedSubview(tile)
        row.addArrangedSubview(label)
        row.addArrangedSubview(NSView())
        if let trailing {
            row.addArrangedSubview(trailing)
        }
        row.heightAnchor.constraint(equalToConstant: 26).isActive = true
        return row
    }

    /// The Audio detail card: a compact header with the volume slider. The fan
    /// and power readouts now live in the Sensors card so each module owns its
    /// own detail content and can be toggled independently.
    private func volumeRow() -> NSView {
        let row = VolumeRowView()
        row.adjustCallback = { [weak self] in self?.updateVolumeUI() }
        row.orientation = .horizontal
        row.spacing = 8

        let slider = NSSlider(value: Double(SystemVolumeMonitor.shared.value.level * 100), minValue: 0, maxValue: 100, target: self, action: #selector(self.changeVolume(_:)))
        slider.controlSize = .small
        let value = NSTextField(labelWithString: "--%")
        value.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        value.textColor = .labelColor

        let speaker = self.trioGlyph(.symbol("speaker.wave.2.fill"))
        let title = NSTextField(labelWithString: localizedString("Audio"))
        title.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        title.textColor = .labelColor
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let header = NSStackView(views: [speaker, title])
        header.orientation = .horizontal
        header.spacing = 6
        header.alignment = .centerY
        header.translatesAutoresizingMaskIntoConstraints = false
        slider.translatesAutoresizingMaskIntoConstraints = false
        value.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(header)
        row.addSubview(slider)
        row.addSubview(value)
        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 6),
            header.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            speaker.widthAnchor.constraint(equalToConstant: 20),
            speaker.heightAnchor.constraint(equalToConstant: 20),
            slider.leadingAnchor.constraint(equalTo: header.trailingAnchor, constant: 8),
            slider.trailingAnchor.constraint(equalTo: value.leadingAnchor, constant: -8),
            slider.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            slider.widthAnchor.constraint(greaterThanOrEqualToConstant: 40),
            value.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -6),
            value.centerYAnchor.constraint(equalTo: row.centerYAnchor),
        ])
        row.heightAnchor.constraint(equalToConstant: 30).isActive = true

        self.volumeSlider = slider
        self.volumeField = value
        self.updateVolumeUI()
        return row
    }

    private func updateVolumeUI() {
        let value = SystemVolumeMonitor.shared.value
        self.volumeSlider?.doubleValue = value.level * 100
        self.volumeSlider?.isEnabled = !value.muted
        self.volumeField?.stringValue = value.muted ? localizedString("Muted") : "\(Int((value.level * 100).rounded()))%"
    }

    @objc private func changeVolume(_ sender: NSSlider) {
        SystemVolumeMonitor.shared.setLevel(sender.doubleValue / 100)
        VolumeFeedbackPlayer.shared.playIfEnabled()
    }

    // the plain 24x24 icon button the Status Trio panel puts at the trailing
    // edge of a section header (power, refresh, settings)
    private func iconButton(_ symbol: String, action: Selector, help: String, id: String? = nil) -> NSButton {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: help)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)) ?? NSImage()
        let button = NSButton(image: image, target: self, action: action)
        button.isBordered = false
        button.contentTintColor = .secondaryLabelColor
        button.toolTip = help
        button.setAccessibilityLabel(help)
        if let id {
            button.identifier = NSUserInterfaceItemIdentifier(id)
        }
        button.translatesAutoresizingMaskIntoConstraints = false
        button.widthAnchor.constraint(equalToConstant: 24).isActive = true
        button.heightAnchor.constraint(equalToConstant: 24).isActive = true
        return button
    }

    private func trailingControls(_ buttons: [NSView]) -> NSView {
        let row = NSStackView(views: buttons)
        row.orientation = .horizontal
        row.spacing = 2
        row.alignment = .centerY
        return row
    }

    private func wifiCard() -> NSView {
        let content = NSStackView()
        content.orientation = .vertical
        content.alignment = .width
        content.spacing = 6

        let power = self.iconButton("power", action: #selector(self.toggleWiFiPower(_:)), help: localizedString("Wi-Fi power"))
        let refresh = self.iconButton("arrow.clockwise", action: #selector(self.refreshWiFiPanel(_:)), help: localizedString("Refresh"))
        let settings = self.iconButton("gearshape", action: #selector(self.openWiFiPanelSettings(_:)), help: localizedString("Open Wi-Fi settings"))
        // Trio shows a small spinner while the active scan runs and disables the
        // refresh button, so a click never looks ignored.
        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.isHidden = true
        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.widthAnchor.constraint(equalToConstant: 14).isActive = true
        spinner.heightAnchor.constraint(equalToConstant: 14).isActive = true
        self.wifiSpinner = spinner
        self.wifiRefreshButton = refresh
        let header = self.sectionHeader(trio: .wifi(signal: nil), title: localizedString("Wi-Fi"), trailing: self.trailingControls([spinner, power, refresh, settings])) ?? NSView()
        content.addArrangedSubview(header)
        self.wifiGlyphView = header.subviews.compactMap({ $0 as? NSImageView }).first

        // the second line: VPN on the left, the connected network on the right
        let vpnGlyph = NSImageView()
        vpnGlyph.contentTintColor = .labelColor
        let vpnField = NSTextField(labelWithString: "")
        vpnField.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        vpnField.textColor = .labelColor
        vpnField.lineBreakMode = .byTruncatingTail

        let status = NSTextField(labelWithString: "")
        status.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        status.textColor = .labelColor
        status.lineBreakMode = .byTruncatingTail
        let statusRow = NSStackView(views: [vpnGlyph, vpnField, NSView(), status])
        statusRow.orientation = .horizontal
        statusRow.spacing = 6
        statusRow.alignment = .centerY
        statusRow.heightAnchor.constraint(equalToConstant: 16).isActive = true
        content.addArrangedSubview(statusRow)

        let list = NSStackView()
        list.orientation = .vertical
        list.alignment = .width
        list.spacing = 4
        content.addArrangedSubview(list)
        list.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true

        self.wifiPowerButton = power
        self.wifiStatusField = status
        self.wifiList = list
        self.vpnGlyphView = vpnGlyph
        self.vpnField = vpnField

        let cell = NSView()
        self.embed(content, in: cell)
        return cell
    }

    private func bluetoothCard() -> NSView {
        // the card is the only place that shows live Bluetooth state, so the
        // monitor is started from here: it polls every 2s, subscribes to the
        // IOBluetooth notifications, and owns the permission request. It used
        // to be started only by the ring widget, which this menu bar style
        // does not use, so the card showed whatever the last manual refresh
        // left behind and macOS was never asked for the permission.
        BluetoothBatteryMonitor.shared.start()
        let content = NSStackView()
        content.orientation = .vertical
        content.alignment = .width
        content.spacing = 6

        let power = self.iconButton("power", action: #selector(self.toggleBluetoothPower(_:)), help: localizedString("Bluetooth power"), id: "btPower")
        let refresh = self.iconButton("arrow.clockwise", action: #selector(self.refreshBluetoothPanel(_:)), help: localizedString("Refresh"))
        let settings = self.iconButton("gearshape", action: #selector(self.openBluetoothPanelSettings(_:)), help: localizedString("Open Bluetooth settings"))
        let header = self.sectionHeader(trio: .bluetooth, title: localizedString("Bluetooth"), trailing: self.trailingControls([power, refresh, settings])) ?? NSView()
        content.addArrangedSubview(header)

        // second line: this Mac's own Bluetooth name (the name other devices see)
        let nameGlyph = NSImageView()
        nameGlyph.image = NSImage(systemSymbolName: "antenna.radiowaves.left.and.right", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 11, weight: .regular))
        nameGlyph.contentTintColor = .labelColor
        let nameField = NSTextField(labelWithString: "")
        nameField.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        nameField.textColor = .labelColor
        nameField.lineBreakMode = .byTruncatingTail
        nameField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let nameRow = NSStackView(views: [nameGlyph, nameField, NSView()])
        nameRow.orientation = .horizontal
        nameRow.spacing = 6
        nameRow.alignment = .centerY
        nameRow.heightAnchor.constraint(equalToConstant: 16).isActive = true
        content.addArrangedSubview(nameRow)

        let list = NSStackView()
        list.orientation = .vertical
        list.alignment = .width
        list.spacing = 4
        content.addArrangedSubview(list)

        self.bluetoothPowerButton = power
        self.bluetoothList = list
        self.bluetoothNameField = nameField

        let cell = NSView()
        self.embed(content, in: cell)
        return cell
    }
    
    private func embed(_ view: NSView, in card: NSView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: card.topAnchor, constant: 6),
            view.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -6),
            view.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 8),
            view.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -8),
        ])
    }

    /// `opensSettings` mirrors Trio: a network row is a button that opens the
    /// system Wi-Fi pane, where macOS can prompt for the password.
    private func listRow(symbol: String, name: String, detail: String?, signal: Int? = nil, connected: Bool = false, opensSettings: Bool = false) -> NSView {
        // Manual constraints instead of NSStackView: its gravity-area
        // distribution handed spare width to the tile on some rows, so nearby
        // networks drifted right and the rows slid around on each rescan.
        // The tile is pinned left, signal/dBm pinned right, only the name
        // truncates in between.
        let row = NSView()
        row.heightAnchor.constraint(equalToConstant: 24).isActive = true

        let badge = self.tile(symbol, color: .systemBlue, side: 20)
        badge.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(badge)
        NSLayoutConstraint.activate([
            badge.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            badge.centerYAnchor.constraint(equalTo: row.centerYAnchor),
        ])

        let label = NSTextField(labelWithString: name)
        label.font = NSFont.systemFont(ofSize: 12, weight: connected ? .semibold : .regular)
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: badge.trailingAnchor, constant: 8),
            label.centerYAnchor.constraint(equalTo: row.centerYAnchor),
        ])

        var trailing: [NSView] = []
        if signal != nil {
            if connected { trailing.append(CheckmarkView()) }
            trailing.append(SignalBarsView(level: signal ?? 1))
        }
        if let detail {
            let field = NSTextField(labelWithString: detail)
            field.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            field.textColor = .labelColor
            trailing.append(field)
        }

        var rightAnchor = row.trailingAnchor
        var gap: CGFloat = 0
        for view in trailing.reversed() {
            view.translatesAutoresizingMaskIntoConstraints = false
            view.setContentHuggingPriority(.required, for: .horizontal)
            view.setContentCompressionResistancePriority(.required, for: .horizontal)
            row.addSubview(view)
            NSLayoutConstraint.activate([
                view.trailingAnchor.constraint(equalTo: rightAnchor, constant: -gap),
                view.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            ])
            rightAnchor = view.leadingAnchor
            gap = 8
        }
        label.trailingAnchor.constraint(lessThanOrEqualTo: rightAnchor, constant: -8).isActive = true

        guard opensSettings else { return row }

        let container = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(row)
        let hit = NSButton(title: "", target: self, action: #selector(self.openWiFiPanelSettings(_:)))
        hit.isBordered = false
        hit.title = ""
        hit.toolTip = localizedString("Open Wi-Fi settings")
        hit.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(hit)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            row.topAnchor.constraint(equalTo: container.topAnchor),
            row.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            hit.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            hit.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            hit.topAnchor.constraint(equalTo: container.topAnchor),
            hit.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            container.heightAnchor.constraint(equalToConstant: 24),
        ])
        return container
    }
    
    private func clearList(_ list: NSStackView) {
        list.arrangedSubviews.forEach { list.removeArrangedSubview($0) }
        list.subviews.forEach { $0.removeFromSuperview() }
    }

    /// Stack `.width` alignment alone leaves plain NSViews (our Wi-Fi rows)
    /// centred at their intrinsic width. Pin each row to the list width so the
    /// tile always starts at the card's leading edge.
    private func addWiFiListRow(_ view: NSView, to list: NSStackView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        list.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: list.widthAnchor).isActive = true
    }
    
    private func resize() {
        self.layoutSubtreeIfNeeded()
        let h = self.fittingSize.height.rounded(.up)
        // The popover animates on every size callback. Several cards call
        // resize() from timers and observers, so skip callbacks when nothing
        // actually changed; otherwise the Wi-Fi list appears to slide.
        guard abs(h - self.frame.height) > 0.5 else { return }
        self.setFrameSize(NSSize(width: Self.contentWidth, height: h))
        self.sizeCallback?(NSSize(width: Self.contentWidth, height: h))
    }
    
    // MARK: - battery
    
    private func updateBattery() {
        let value = Self.readBattery()
        let va = Self.readBatteryVoltageCurrent()
        let fans = Self.readFanPercentages()

        self.batteryRow?.isHidden = value == nil
        self.volumeBatteryGroup?.isHidden = value == nil
        self.volumeVAColumn?.isHidden = va == nil
        self.plugGroup?.isHidden = value != nil
        self.fanGroup?.isHidden = fans.isEmpty
        // the voltage/current readout sits right of the battery percentage when
        // there is a battery, and below the plug glyph when there is not
        if let column = self.volumeVAColumn, va != nil {
            let target = value != nil ? self.volumeBatteryGroup : self.plugGroup
            if let owner = column.superview as? NSStackView, owner !== target {
                owner.removeArrangedSubview(column)
                column.removeFromSuperview()
                target?.addArrangedSubview(column)
            }
        }
        if let value = value {
            self.batteryField?.stringValue = "\(value.level)%\(value.charging ? " ⚡" : "")"
            self.volumeBatteryField?.stringValue = "\(value.level)%"
            if let glyph = self.volumeBatteryGlyph {
                let name = value.charging ? "battery.100.bolt" :
                    (value.level >= 90 ? "battery.100" : value.level >= 65 ? "battery.75" : value.level >= 35 ? "battery.50" : "battery.25")
                glyph.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                    .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 11, weight: .regular))
            }
        }
        if let va {
            self.voltageField?.stringValue = "\(va.voltage.roundTo(decimalPlaces: 2)) V"
            // power (W) = voltage (V) x current (A). Both the smart-battery and
            // the SMC DC-In readings are normalized to V/A by readBatteryVoltageCurrent.
            // A negative current just means the battery is discharging.
            let power = abs(va.voltage * va.current)
            self.powerField?.stringValue = "\(power.roundTo(decimalPlaces: 2)) W"
        }
        if let fan = fans.first, let field = self.fanField {
            field.stringValue = "\(fan)%"
        }
        self.resize()
    }

    // the battery voltage and current: first the smart battery registry (the
    // same interface the battery details use), then the SMC "DC In" rail —
    // the exact sensors the Sensors module lists as DC In voltage (VD0R) and
    // DC In current (ID0R), which is where desktops get their readings
    static private func readBatteryVoltageCurrent() -> (voltage: Double, current: Double)? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        if service != 0 {
            defer { IOObjectRelease(service) }
            if let voltage = IORegistryEntryCreateCFProperty(service, "Voltage" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Int,
               let amperage = IORegistryEntryCreateCFProperty(service, "Amperage" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Int,
               voltage > 0 {
                return (Double(voltage) / 1000.0, Double(amperage) / 1000.0)
            }
        }
        guard let voltage = SMC.shared.getValue("VD0R"), voltage > 0 else { return nil }
        return (voltage, SMC.shared.getValue("ID0R") ?? 0)
    }

    // fan percentages straight from SMC, the same keys the sensors reader uses
    static private func readFanPercentages() -> [Int] {
        guard let count = SMC.shared.getValue("FNum"), count > 0 else { return [] }
        var result: [Int] = []
        for i in 0..<Int(count) {
            guard let value = SMC.shared.getValue("F\(i)Ac"),
                  let maxSpeed = SMC.shared.getValue("F\(i)Mx"), maxSpeed > 1 else { continue }
            result.append(min(100, max(0, Int(100 * value / maxSpeed))))
        }
        return result
    }
    
    static private func readBattery() -> (level: Int, charging: Bool)? {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in sources {
            if let description = IOPSGetPowerSourceDescription(snapshot, source)?.takeUnretainedValue() as? [String: Any],
               description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType {
                return (description[kIOPSCurrentCapacityKey] as? Int ?? 0, description[kIOPSIsChargingKey] as? Bool ?? false)
            }
        }
        return nil
    }
    
    private func installBatteryNotification() {
        guard self.batterySource == nil else { return }
        let opaque = Unmanaged.passUnretained(self).toOpaque()
        let callback: IOPowerSourceCallbackType = { ref in
            guard let ref = ref else { return }
            let popup = Unmanaged<Popup>.fromOpaque(ref).takeUnretainedValue()
            DispatchQueue.main.async { popup.updateBattery() }
        }
        if let source = IOPSNotificationCreateRunLoopSource(callback, opaque)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
            self.batterySource = source
        }
    }
    
    private func removeBatteryNotification() {
        guard let source = self.batterySource else { return }
        CFRunLoopSourceInvalidate(source)
        CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .defaultMode)
        self.batterySource = nil
    }
    
    // MARK: - wifi
    
    @objc private func toggleWiFiPower(_ sender: NSButton) {
        let on = !self.wifiPowered
        self.wifiPowered = on
        self.wifiPowerButton?.contentTintColor = on ? .controlAccentColor : .secondaryLabelColor
        Task.detached {
            guard let iface = CWWiFiClient.shared().interface() else { return }
            try? await iface.setPower(on)
        }
        self.scheduleWiFiRefresh()
    }

    @objc private func refreshWiFiPanel(_ sender: NSButton) {
        // an explicit refresh bypasses the TTL, but the in-flight guard still
        // applies so repeated clicks can't stack up blocking scans
        self.refreshWiFi(force: true)
    }

    private func openSettingsURL(_ targets: [String]) {
        for target in targets {
            if let url = URL(string: "x-apple.systempreferences:\(target)"), NSWorkspace.shared.open(url) {
                return
            }
        }
    }

    @objc private func openWiFiPanelSettings(_ sender: NSButton) {
        self.openSettingsURL(["com.apple.wifi-settings-extension", "com.apple.Network-Settings.extension?Wi-Fi"])
    }

    /// Watch the location permission that gates SSIDs on macOS 14+. A change
    /// from denied to allowed must refresh the list on its own, with the same
    /// spinner feedback a manual refresh gets.
    private func observeWiFiAuthorization() {
        if self.wifiLocationManager == nil {
            let manager = CLLocationManager()
            manager.delegate = self
            self.wifiLocationManager = manager
        }
        guard let manager = self.wifiLocationManager else { return }
        self.wifiLocationAuthorized = Self.wifiAuthorized(manager.authorizationStatus)
    }

    private static func wifiAuthorized(_ status: CLAuthorizationStatus) -> Bool {
        switch status {
        case .authorizedAlways, .authorizedWhenInUse: return true
        default: return false
        }
    }

    @objc func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let authorized = Self.wifiAuthorized(manager.authorizationStatus)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let wasDenied = self.wifiLocationAuthorized == false
            self.wifiLocationAuthorized = authorized
            guard wasDenied, authorized else { return }
            self.lastScan = nil
            self.refreshWiFi(force: true)
        }
    }

    private func scheduleWiFiRefresh() {
        self.wifiWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.refreshWiFi() }
        self.wifiWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: item)
    }
    
    // the Status Trio VPN row: tunnel interfaces, system VPN services and the
    // system-wide proxy, read away from the main thread
    private func refreshVPN() {
        self.vpnWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            let status = VPNInfo.read()
            DispatchQueue.main.async { self?.renderVPN(status) }
        }
        self.vpnWorkItem = item
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.3, execute: item)
    }

    private func renderVPN(_ vpn: VPNInfo) {
        guard let field = self.vpnField else { return }
        let glyph = self.vpnGlyphView
        if vpn.isTunnelConnected {
            field.stringValue = vpn.serviceName ?? localizedString("Connected")
            glyph?.image = NSImage(systemSymbolName: "lock.shield.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 12, weight: .regular))
            glyph?.contentTintColor = .systemGreen
        } else if vpn.proxyEndpoint != nil {
            field.stringValue = "\(localizedString("System proxy")): \(vpn.proxyEndpoint ?? "")"
            glyph?.image = NSImage(systemSymbolName: "lock.shield.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 12, weight: .regular))
            glyph?.contentTintColor = .systemOrange
        } else {
            field.stringValue = localizedString("Disconnected")
            glyph?.image = NSImage(systemSymbolName: "lock.shield", accessibilityDescription: nil)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 12, weight: .regular))
            glyph?.contentTintColor = .labelColor
        }
        self.resize()
    }

    /// Mirrors Trio's `isScanning`: spinner visible, refresh disabled.
    private func setWiFiRefreshing(_ refreshing: Bool) {
        guard let spinner = self.wifiSpinner else { return }
        spinner.isHidden = !refreshing
        if refreshing {
            spinner.startAnimation(nil)
        } else {
            spinner.stopAnimation(nil)
        }
        self.wifiRefreshButton?.isEnabled = !refreshing
    }

    private func refreshWiFi(force: Bool = false) {
        // CoreWLAN talks to the Wi-Fi daemon: keep every call off the main thread
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            guard let iface = CWWiFiClient.shared().interface() else {
                DispatchQueue.main.async { self.renderWiFiScan(.unavailable) }
                return
            }
            let powered = iface.powerOn()
            // macOS 14+ gates SSID behind location permission: fall back to the
            // interface data and the system summary
            var ssid: String? = iface.ssid()
            if ssid == nil, let data = iface.ssidData() {
                ssid = String(data: data, encoding: .utf8)
            }
            let rssi = Int(iface.rssiValue())
            let signal = WiFiIconWidget.signalLevel(rssi: rssi)
            let gated = UserDefaults.standard.bool(forKey: "debug_simWifiGated")

            // The connected-network readout needs no scan at all. Show it plus
            // the last nearby list IMMEDIATELY, so opening the panel never waits
            // for the slow active scan. Cache is process-wide, so it survives
            // closing/reopening the popover.
            let connected = gated ? nil : ssid
            let nearbyLimit = connected != nil ? 3 : 4
            // Cache keeps the full scan for fallback, but the immediate render
            // must use the same 4-row cap as the fresh scan. Otherwise opening
            // the panel flashes every cached network before the capped result
            // lands a second later.
            let cachedNetworks = Self.wifiVisibleNetworks(
                Self.scanCache?.networks ?? [], connectedName: connected, limit: nearbyLimit
            )
            let quick = WiFiScan(
                powered: powered,
                connectedName: connected,
                connectedRssi: rssi,
                connectedSignal: signal,
                interfaceName: iface.interfaceName,
                networks: cachedNetworks,
                namesHidden: gated || (powered && ssid == nil)
            )
            DispatchQueue.main.async { self.renderWiFiScan(quick) }

            // A fresh nearby list requires CoreWLAN's blocking active scan (1-3s+).
            // Skip it when a scan is already running or the cache is still fresh:
            // the visible list is already correct from the cache above.
            let cacheAge = Self.scanCache.map({ Date().timeIntervalSince($0.at) }) ?? .infinity
            guard powered, !Self.scanInFlight, (force || cacheAge > 4) else {
                DispatchQueue.main.async { self.setWiFiRefreshing(false) }
                return
            }

            Self.scanInFlight = true
            defer { Self.scanInFlight = false }
            // Show feedback for every real active scan, including the one
            // triggered by a freshly granted location permission.
            DispatchQueue.main.async { self.setWiFiRefreshing(true) }

            var networks: [(name: String?, rssi: Int)] = []
            if let result = try? iface.scanForNetworks(withSSID: nil) {
                var seen: Set<String> = []
                for network in result.sorted(by: { $0.rssiValue > $1.rssiValue }) {
                    let name = network.ssid
                    if let name {
                        guard !seen.contains(name) else { continue }
                        seen.insert(name)
                    }
                    networks.append((name, Int(network.rssiValue)))
                }
            }
            // names hidden: macOS only tells them to apps with location access.
            // with the permission revoked the SSID of the connected network is
            // nil AND the scan comes back empty or nameless — both mean the
            // permission hint (self-test hook: force with debug_simWifiGated)
            let namesHidden = gated || (powered && ssid == nil && (networks.isEmpty || networks.allSatisfy({ $0.name == nil })))
            // an empty scan is a cache flush, not an empty ether: keep the
            // previous rows instead of blanking the list
            if networks.isEmpty {
                networks = cachedNetworks
            } else if !namesHidden {
                Self.scanCache = (Date(), networks)
            }
            // the connected network takes one of the four visible rows
            let scan = WiFiScan(
                powered: powered,
                connectedName: connected,
                connectedRssi: rssi,
                connectedSignal: signal,
                interfaceName: iface.interfaceName,
                networks: Self.wifiVisibleNetworks(networks, connectedName: connected, limit: nearbyLimit),
                namesHidden: namesHidden
            )
            DispatchQueue.main.async {
                self.renderWiFiScan(scan)
                self.setWiFiRefreshing(false)
            }
        }
    }

    private func renderWiFiScan(_ scan: WiFiScan) {
        // identical data: skip the rebuild, a clear+re-add cycles the layout
        // and made the card above slide around
        if let last = self.lastScan, last == scan { return }
        self.lastScan = scan

        // header line: the connected network (or the interface) and the icon
        let status: String
        if scan == .unavailable {
            status = localizedString("Unavailable")
        } else if !scan.powered {
            status = localizedString("Off")
        } else {
            status = "\(localizedString("Network")): \(scan.connectedName ?? scan.interfaceName ?? "-")"
        }
        self.wifiPowered = scan.powered
        self.wifiPowerButton?.contentTintColor = scan.powered ? .controlAccentColor : .secondaryLabelColor
        self.wifiStatusField?.stringValue = status
        if let view = self.wifiGlyphView {
            view.image = TrioGlyphSource.wifi(signal: scan.powered ? scan.connectedSignal : 0).image()
            view.contentTintColor = .labelColor
        }

        guard let list = self.wifiList else { return }
        self.clearList(list)

        if scan == .unavailable {
            self.addWiFiListRow(self.hintRow(localizedString("Unavailable")), to: list)
        } else if !scan.powered {
            self.addWiFiListRow(self.hintRow(localizedString("Off")), to: list)
        } else if scan.namesHidden {
            self.addWiFiListRow(self.permissionHint(
                message: localizedString("Network names are hidden by macOS, grant location access to Stats"),
                action: localizedString("Open Location Settings"),
                target: "com.apple.preference.security?Privacy_LocationServices"
            ), to: list)
        } else {
            // the connected network on top, with a hand-drawn check before its
            // bars; the bars use the same 4-level scale as every other row
            if let name = scan.connectedName {
                self.addWiFiListRow(self.listRow(
                    symbol: "wifi", name: name, detail: "\(scan.connectedRssi) dBm",
                    signal: Self.signalLevel(scan.connectedRssi), connected: true, opensSettings: true
                ), to: list)
            }
            // four rows total: the connected one above plus at most three here
            scan.networks.prefix(scan.connectedName == nil ? 4 : 3).forEach { network in
                guard let name = network.name else { return }
                self.addWiFiListRow(self.listRow(
                    symbol: "wifi", name: name, detail: "\(network.rssi) dBm",
                    signal: Self.signalLevel(network.rssi), opensSettings: true
                ), to: list)
            }
        }
        self.resize()
    }

    static private func signalLevel(_ rssi: Int) -> Int {
        rssi > -50 ? 4 : rssi > -65 ? 3 : rssi > -75 ? 2 : 1
    }

    // one row per SSID, strongest first, with the connected network excluded
    // and the list capped so the cached quick render and the fresh scan always
    // show the same number of rows
    fileprivate static func wifiVisibleNetworks(
        _ networks: [(name: String?, rssi: Int)], connectedName: String?, limit: Int
    ) -> [(name: String?, rssi: Int)] {
        var seen: Set<String> = []
        return networks.filter { network in
            guard let name = network.name, name != connectedName, !seen.contains(name) else { return false }
            seen.insert(name)
            return true
        }.prefix(limit).map { $0 }
    }

    // one reading of the Wi-Fi card: the connected network and the nearby ones
    fileprivate struct WiFiScan: Equatable {
        static let unavailable = WiFiScan(powered: false, connectedName: nil, connectedRssi: 0, connectedSignal: 0, interfaceName: nil, networks: [], namesHidden: false)

        var powered: Bool
        var connectedName: String?
        var connectedRssi: Int
        var connectedSignal: Int
        var interfaceName: String?
        var networks: [(name: String?, rssi: Int)]
        var namesHidden: Bool

        static func == (lhs: WiFiScan, rhs: WiFiScan) -> Bool {
            lhs.powered == rhs.powered && lhs.connectedName == rhs.connectedName && lhs.connectedRssi == rhs.connectedRssi
                && lhs.connectedSignal == rhs.connectedSignal && lhs.interfaceName == rhs.interfaceName
                && lhs.namesHidden == rhs.namesHidden
                && lhs.networks.map({ "\($0.name ?? "-")|\($0.rssi)" }) == rhs.networks.map({ "\($0.name ?? "-")|\($0.rssi)" })
        }
    }

    // a plain hint line without an icon: used when the card has nothing to show
    private func hintRow(_ text: String) -> NSView {
        let field = NSTextField(labelWithString: text)
        field.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        field.textColor = panelLabelColor
        field.alignment = .center
        field.heightAnchor.constraint(equalToConstant: 24).isActive = true
        return field
    }

    // text + a button that opens a System Settings pane, in place of the list
    private func permissionHint(message: String, action: String, target: String) -> NSView {
        self.permissionHint(message: message, action: action,
                            selector: #selector(self.openSettingsPane(_:)), identifier: target)
    }

    // same block, but the button runs an in-app action (asking macOS for the
    // permission itself, instead of sending the user to System Settings). An
    // optional second button covers the case where the request brings no alert.
    private func permissionHint(message: String, action: String, selector: Selector, identifier: String,
                                secondary: (title: String, target: String)? = nil) -> NSView {
        // A single-line label reports its full text width, which stretched the
        // whole panel. A wrapping label capped at the panel's inner width keeps
        // the hint inside the card.
        let field = NSTextField(wrappingLabelWithString: message)
        field.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        field.textColor = panelLabelColor
        field.alignment = .center
        field.lineBreakMode = .byWordWrapping
        field.isSelectable = false
        field.maximumNumberOfLines = 0
        // The hint used to be clipped because compression resistance was low:
        // Auto Layout squeezed the wrapping label below its layout width and
        // NSTextField fell back to truncating the tail. Keep its intrinsic
        // width and let the localized strings carry an explicit line break.
        field.preferredMaxLayoutWidth = 320
        field.setContentCompressionResistancePriority(.required, for: .horizontal)

        // A bordered rounded button does not show up inside this popover's
        // vibrant material, so the action is a tinted text link, the same
        // style as the footer's "Settings..." button.
        let button = NSButton(title: action, target: self, action: selector)
        button.isBordered = false
        button.bezelStyle = .inline
        button.attributedTitle = NSAttributedString(string: action, attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.controlAccentColor,
        ])
        button.identifier = NSUserInterfaceItemIdentifier(identifier)
        button.setContentHuggingPriority(.required, for: .horizontal)

        var arranged: [NSView] = [field, button]
        if let secondary {
            let fallback = NSButton(title: secondary.title, target: self, action: #selector(self.openSettingsPane(_:)))
            fallback.isBordered = false
            fallback.bezelStyle = .inline
            fallback.attributedTitle = NSAttributedString(string: secondary.title, attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: .regular),
                .foregroundColor: panelLabelColor,
            ])
            fallback.identifier = NSUserInterfaceItemIdentifier(secondary.target)
            fallback.setContentHuggingPriority(.required, for: .horizontal)
            arranged.append(fallback)
        }

        // One vertical stack only: nesting the buttons in a horizontal stack
        // left it without an intrinsic width, and both buttons disappeared
        // from the card.
        let stack = NSStackView(views: arranged)
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 6
        return stack
    }

    @objc private func openSettingsPane(_ sender: NSButton) {
        guard let target = sender.identifier?.rawValue, let url = URL(string: "x-apple.systempreferences:\(target)") else { return }
        NSWorkspace.shared.open(url)
    }
    
    // MARK: - bluetooth

    @objc private func toggleBluetoothPower(_ sender: NSButton) {
        let on = !BluetoothBatteryMonitor.shared.snapshot.powered
        self.bluetoothPowerButton?.contentTintColor = on ? .controlAccentColor : .secondaryLabelColor
        // IOBluetooth waits for the Bluetooth daemon: never called on the main thread
        DispatchQueue.global(qos: .userInitiated).async {
            IOBluetoothPreferenceSetControllerPowerState(on)
            DispatchQueue.main.async { [weak self] in
                BluetoothBatteryMonitor.shared.refresh()
            }
        }
    }

    @objc private func refreshBluetoothPanel(_ sender: NSButton) {
        self.refreshBluetooth()
    }

    // macOS only raises the Bluetooth alert while the app has never asked; the
    // button exists so the panel never depends on the alert having been seen
    @objc private func requestBluetoothPermission(_ sender: NSButton) {
        BluetoothBatteryMonitor.shared.syncAuthorization(requestIfNeeded: true)
        self.refreshBluetooth()
    }

    @objc private func openBluetoothPanelSettings(_ sender: NSButton) {
        // the anchors Trio verified: `open` succeeds even for a wrong pane, so
        // the first candidate must be the one that navigates
        self.openSettingsURL(["com.apple.BluetoothSettings", "com.apple.preference.bluetooth"])
    }

    private func refreshBluetooth() {
        BluetoothBatteryMonitor.shared.refresh()
        self.renderBluetooth()
    }

    private func renderBluetooth() {
        let monitor = BluetoothBatteryMonitor.shared
        // re-read the permission before painting: a grant the user just made in
        // System Settings has to show up without relaunching Stats
        monitor.syncAuthorization()
        let snapshot = monitor.snapshot
        // self-test hooks: render the two "cannot read" states without
        // touching the real permission
        let denied = UserDefaults.standard.bool(forKey: "debug_simBtDenied") || monitor.isDenied
        let undetermined = !denied && (UserDefaults.standard.bool(forKey: "debug_simBtRequest") || monitor.isUndetermined)
        // Bluetooth tasks need the permission even for the radio switch
        self.bluetoothPowerButton?.contentTintColor = snapshot.powered ? .controlAccentColor : .secondaryLabelColor
        self.bluetoothPowerButton?.isEnabled = !denied && !undetermined
        // The local Bluetooth name is what other devices see for this Mac.
        // `IOBluetoothHostController.default()` asks the Bluetooth daemon and
        // can sit there for seconds when the app has no Bluetooth permission
        // or the daemon is busy; on the main thread that read the panel apart.
        // Read it once off the main thread, cache it, fall back to the
        // computer name meanwhile.
        if let field = self.bluetoothNameField {
            let fallback = Host.current().localizedName ?? ""
            field.stringValue = self.localBluetoothName ?? fallback
            if self.localBluetoothName == nil {
                DispatchQueue.global(qos: .utility).async { [weak self] in
                    let name = IOBluetoothHostController.default()?.nameAsString()
                    guard let name, !name.isEmpty else { return }
                    DispatchQueue.main.async {
                        self?.localBluetoothName = name
                        self?.bluetoothNameField?.stringValue = name
                    }
                }
            }
        }
        guard let list = self.bluetoothList else { return }
        self.clearList(list)

        if denied {
            // macOS does not reject a denied app: every query simply returns
            // nothing, so the card must say why instead of showing an empty list
            list.addArrangedSubview(self.permissionHint(
                message: localizedString("Bluetooth access is not granted, devices cannot be read"),
                action: localizedString("Open Bluetooth settings"),
                target: "com.apple.preference.security?Privacy_Bluetooth"
            ))
            self.resize()
            return
        }

        if undetermined {
            list.addArrangedSubview(self.permissionHint(
                message: localizedString("Bluetooth access was never requested, battery levels stay empty"),
                action: localizedString("Request access"),
                selector: #selector(self.requestBluetoothPermission(_:)),
                identifier: "btRequestPermission",
                secondary: (localizedString("Open Bluetooth settings"), "com.apple.preference.security?Privacy_Bluetooth")
            ))
        }

        // Without the permission the power state is a false "off" (the daemon
        // answers nothing), so the card only claims Bluetooth is off once it
        // is allowed to ask.
        if !snapshot.powered {
            if !undetermined {
                list.addArrangedSubview(self.hintRow(localizedString("Bluetooth is off")))
            }
        } else if snapshot.devices.isEmpty {
            // only claim "nothing is connected" when the permission would have
            // allowed an answer in the first place
            if !undetermined {
                list.addArrangedSubview(self.hintRow(localizedString("No connected devices")))
            }
        } else {
            snapshot.devices.prefix(4).forEach { device in
                list.addArrangedSubview(self.deviceRow(address: device.address, symbol: device.symbol, name: device.name, level: device.level))
            }
        }
        self.resize()
    }

    // connected device row with its battery: the Status Trio panel layout
    private func deviceRow(address: String, symbol: String, name: String, level: Double?) -> NSView {
        // Manual constraints instead of NSStackView: its `.fill` distribution
        // handed spare width to the badge too, so shorter names drifted to the
        // right. The badge and name stay pinned left; battery and disconnect
        // stay pinned right, and only the name truncates in between.
        let row = NSView()
        row.heightAnchor.constraint(equalToConstant: 26).isActive = true

        let badge = DeviceBadgeView(frame: NSRect(x: 0, y: 0, width: 24, height: 24))
        badge.update(symbol: symbol, connected: true)
        badge.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(badge)

        let label = NSTextField(labelWithString: name)
        label.font = NSFont.systemFont(ofSize: 12, weight: .regular)
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(label)

        NSLayoutConstraint.activate([
            badge.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            badge.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            badge.widthAnchor.constraint(equalToConstant: 24),
            badge.heightAnchor.constraint(equalToConstant: 24),
            label.leadingAnchor.constraint(equalTo: badge.trailingAnchor, constant: 8),
            label.centerYAnchor.constraint(equalTo: row.centerYAnchor),
        ])

        let action = NSButton(title: localizedString("Disconnect"), target: self, action: #selector(self.disconnectDevice(_:)))
        action.bezelStyle = .rounded
        action.controlSize = .small
        action.font = NSFont.systemFont(ofSize: 10, weight: .regular)
        action.identifier = NSUserInterfaceItemIdentifier(address)
        action.toolTip = localizedString("Disconnect")
        action.setContentHuggingPriority(.required, for: .horizontal)
        action.setContentCompressionResistancePriority(.required, for: .horizontal)
        action.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(action)
        NSLayoutConstraint.activate([
            action.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            action.centerYAnchor.constraint(equalTo: row.centerYAnchor),
        ])

        var leftNeighbor: NSLayoutXAxisAnchor = action.leadingAnchor
        if let level {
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
            leftNeighbor = field.leadingAnchor
        }
        NSLayoutConstraint.activate([
            label.trailingAnchor.constraint(lessThanOrEqualTo: leftNeighbor, constant: -8),
        ])
        return row
    }

    @objc private func disconnectDevice(_ sender: NSButton) {
        guard let address = sender.identifier?.rawValue else { return }
        sender.isEnabled = false
        sender.title = localizedString("Processing")
        BluetoothBatteryMonitor.shared.disconnect(address: address) { [weak self] _ in
            sender.isEnabled = true
            sender.title = localizedString("Disconnect")
            BluetoothBatteryMonitor.shared.refresh()
            self?.renderBluetooth()
        }
    }
}

/// Port of Trio's `SystemInputSourceReader` + `InputSourceShortLabel`: the
/// centre slot draws the live input source, not a fixed keyboard glyph.
private enum TrioInputSourceMarker {
    static func current() -> (id: String, label: String?, iconURL: URL?) {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else {
            return (id: "", label: nil, iconURL: nil)
        }
        func property(_ key: CFString) -> AnyObject? {
            guard let raw = TISGetInputSourceProperty(source, key) else { return nil }
            return Unmanaged<AnyObject>.fromOpaque(raw).takeUnretainedValue()
        }
        let id = (property(kTISPropertyInputSourceID) as? String) ?? ""
        let name = (property(kTISPropertyLocalizedName) as? String) ?? ""
        let languages = (property(kTISPropertyInputSourceLanguages) as? [String]) ?? []
        let url = property(kTISPropertyIconImageURL) as? URL
        return (
            id: id,
            label: shortLabel(id: id, name: name, languages: languages),
            iconURL: url?.isFileURL == true ? url : nil
        )
    }

    private static func shortLabel(id: String, name: String, languages: [String]) -> String? {
        let normalizedID = id.lowercased()
        if let layout = appleLayoutLabel(normalizedID) { return layout }
        if normalizedID.contains("pinyin") || name.contains("拼音") { return "拼" }
        if normalizedID.contains("zhuyin") || name.contains("注音") { return "注" }
        if normalizedID.contains("japanese") || languages.contains("ja")
            || normalizedID.hasPrefix("com.apple.inputmethod.kotoeri") { return "あ" }
        if normalizedID.contains("korean") || languages.contains("ko") { return "한" }
        if normalizedID.contains("wubi") || name.contains("五笔") { return "五" }
        if normalizedID.contains("cangjie") || name.contains("倉頡") || name.contains("仓颉") { return "倉" }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first, !first.isWhitespace else { return nil }
        return String(first)
    }

    private static func appleLayoutLabel(_ normalizedID: String) -> String? {
        let prefix = "com.apple.keylayout."
        guard normalizedID.hasPrefix(prefix) else { return nil }
        let suffix = String(normalizedID.dropFirst(prefix.count))
        if ["abc", "us", "usextended"].contains(suffix) { return "A" }
        guard let first = suffix.first(where: { $0.isASCII && $0.isLetter }) else { return nil }
        return String(first).uppercased()
    }
}

/// Four-bar signal strength indicator (1...4).
private class SignalBarsView: NSView {
    private let level: Int

    init(level: Int) {
        self.level = max(1, min(4, level))
        super.init(frame: NSRect(x: 0, y: 0, width: 18, height: 12))
        self.widthAnchor.constraint(equalToConstant: 18).isActive = true
        self.heightAnchor.constraint(equalToConstant: 12).isActive = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ dirtyRect: NSRect) {
        let barWidth: CGFloat = 3
        let gap: CGFloat = 1.5
        for i in 0..<4 {
            let height = 3 + CGFloat(i) * 3
            let rect = NSRect(x: CGFloat(i) * (barWidth + gap), y: 0, width: barWidth, height: height)
            let path = NSBezierPath(roundedRect: rect, xRadius: 1, yRadius: 1)
            let on = i < self.level
            (on ? NSColor.labelColor : NSColor.labelColor.withAlphaComponent(0.22)).setFill()
            path.fill()
        }
    }
}

/// The simple gray hand-drawn check that marks the connected Wi-Fi network.
private class CheckmarkView: NSView {
    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 13, height: 12))
        self.widthAnchor.constraint(equalToConstant: 13).isActive = true
        self.heightAnchor.constraint(equalToConstant: 12).isActive = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath()
        path.move(to: NSPoint(x: 2, y: 6))
        path.line(to: NSPoint(x: 5.5, y: 2.5))
        path.line(to: NSPoint(x: 11, y: 9.5))
        path.lineWidth = 1.5
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        NSColor.systemGray.setStroke()
        path.stroke()
    }
}

// the volume row: scrolling over it adjusts the output volume (only this row,
// not the whole panel) when "Scroll to adjust volume" is enabled in the Audio module
private class VolumeRowView: NSStackView {
    var adjustCallback: (() -> Void)? = nil

    override func scrollWheel(with event: NSEvent) {
        guard Store.shared.bool(key: "Audio_scrollAdjust", defaultValue: true) else {
            super.scrollWheel(with: event)
            return
        }
        let delta: Double
        if event.hasPreciseScrollingDeltas {
            // trackpad: pixels, a gentle touch moves a fraction of a percent
            delta = Double(event.scrollingDeltaY) * 0.004
        } else {
            // classic mouse wheel: one notch is a few percent
            delta = Double(event.deltaY > 0 ? 1 : -1) * 0.03
        }
        guard delta != 0 else {
            super.scrollWheel(with: event)
            return
        }
        let clamped = min(max(delta, -0.03), 0.03)
        let volume = SystemVolumeMonitor.shared.value.level
        let target = min(max(volume + clamped, 0), 1)
        guard abs(target - volume) > 0.0005 else { return }
        SystemVolumeMonitor.shared.setLevel(target)
        VolumeFeedbackPlayer.shared.playIfEnabled()
        self.adjustCallback?()
    }
}

// One reading of the three VPN signals the Status Trio row reports:
// tunnel interfaces with a routable address, the connected system VPN
// service, and the active system-wide proxy. Must run off the main thread.
struct VPNInfo {
    var tunnelInterfaces: [String] = []
    var serviceName: String? = nil
    var proxyEndpoint: String? = nil

    var isTunnelConnected: Bool { !self.tunnelInterfaces.isEmpty || self.serviceName != nil }

    static func read() -> VPNInfo {
        var info = VPNInfo()
        info.tunnelInterfaces = Self.tunnels()
        info.serviceName = Self.connectedService()
        info.proxyEndpoint = Self.proxy()
        return info
    }

    // utun/ppp/... interfaces that are up AND carry a routable IPv4 address:
    // the address is what separates a tunnel carrying traffic from macOS's
    // own always-present utun devices
    static private func tunnels() -> [String] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }

        let prefixes = ["utun", "ppp", "ipsec", "tap", "tun"]
        var names: [String] = []
        var up: [String: Bool] = [:]
        var addresses: [String: [String]] = [:]
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let node = cursor?.pointee {
            cursor = node.ifa_next
            guard let name = String(validatingCString: node.ifa_name) else { continue }
            if prefixes.contains(where: { name.hasPrefix($0) }) {
                if up[name] == nil { names.append(name) }
                up[name] = node.ifa_flags & UInt32(IFF_UP) != 0
                if let addr = node.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) {
                    var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                        let text = String(cString: host)
                        if !text.hasPrefix("169.254.") {
                            addresses[name, default: []].append(text)
                        }
                    }
                }
            }
        }
        return names.filter { up[$0] == true && !(addresses[$0] ?? []).isEmpty }
    }

    // the system VPN services configured in System Settings (scutil --nc list
    // is the same query): PPP, IPSec and L2TP
    static private func connectedService() -> String? {
        guard let preferences = SCPreferencesCreate(nil, "Stats.VPN" as CFString, nil),
              let services = SCNetworkServiceCopyAll(preferences) as? [SCNetworkService] else {
            return nil
        }
        let vpnTypes: Set<String> = [
            kSCNetworkInterfaceTypePPP as String,
            kSCNetworkInterfaceTypeIPSec as String,
            kSCNetworkInterfaceTypeL2TP as String,
        ]
        for service in services {
            guard let interface = SCNetworkServiceGetInterface(service),
                  let type = SCNetworkInterfaceGetInterfaceType(interface) as String?,
                  vpnTypes.contains(type),
                  let serviceID = SCNetworkServiceGetServiceID(service),
                  let connection = SCNetworkConnectionCreateWithServiceID(nil, serviceID, nil, nil) else {
                continue
            }
            if SCNetworkConnectionGetStatus(connection).rawValue == SCNetworkConnectionStatus.connected.rawValue {
                return (SCNetworkServiceGetName(service) as String?) ?? nil
            }
        }
        return nil
    }

    // the active system-wide proxy (HTTP, HTTPS, SOCKS or PAC)
    static private func proxy() -> String? {
        guard let store = SCDynamicStoreCreate(nil, "Stats.VPN" as CFString, nil, nil),
              let value = SCDynamicStoreCopyValue(store, "State:/Network/Global/Proxies" as CFString) as? [String: Any] else {
            return nil
        }
        func enabled(_ key: String) -> Bool { (value[key] as? NSNumber)?.boolValue ?? false }
        func endpoint(_ hostKey: String, _ portKey: String) -> String? {
            guard let host = value[hostKey] as? String, !host.isEmpty else { return nil }
            if let port = value[portKey] as? NSNumber { return "\(host):\(port.intValue)" }
            return host
        }
        if enabled("HTTPSEnable"), let e = endpoint("HTTPSProxy", "HTTPSPort") { return e }
        if enabled("HTTPEnable"), let e = endpoint("HTTPProxy", "HTTPPort") { return e }
        if enabled("SOCKSEnable"), let e = endpoint("SOCKSProxy", "SOCKSPort") { return e }
        if enabled("ProxyAutoConfigEnable"), let url = value["ProxyAutoConfigURLString"] as? String { return url }
        return nil
    }
}
