//
//  AppSettings.swift
//  Stats
//
//  Created by Serhiy Mytrovtsiy on 15/04/2020.
//  Using Swift 5.0.
//  Running on macOS 10.15.
//
//  Copyright © 2020 Serhiy Mytrovtsiy. All rights reserved.
//

import Cocoa
import Kit

/// Trio's picture-card option, rebuilt in AppKit with the same anatomy:
/// a 42pt picture surface with a hairline border, a caption underneath, and a
/// 2.5pt accent ring drawn 2.5pt outside the card when selected.
/// Metrics come from Trio `SettingsMetrics.visualChoiceCard*` and
/// `selectionRing(_:cornerRadius:)` so the selectors read like the source app.
private final class TrioOptionCard: NSView {
    let value: String
    let index: Int
    private let content = NSView()
    private let surface = NSView()
    private let picture = NSImageView()
    private let caption: NSTextField
    private let clickButton: NSButton
    private var selected = false

    /// Trio draws the ring 5pt outside the card: 2.5 gap + 2.5 stroke.
    private static let ringInset: CGFloat = 5
    private static let previewHeight: CGFloat = 42
    /// Trio `visualChoiceCardWidth`: pickers keep this width, tab strips stretch.
    static let preferredWidth: CGFloat = 82
    /// caption(2 lines) + 5 + preview + 5 + 5 ring inset on both sides.
    static let preferredHeight: CGFloat = 72

    init(value: String, title: String, image: NSImage?, index: Int, target: Any?, action: Selector) {
        self.value = value
        self.index = index
        self.caption = NSTextField(labelWithString: title)
        self.clickButton = NSButton(title: "", target: target, action: action)
        super.init(frame: .zero)

        self.translatesAutoresizingMaskIntoConstraints = false
        self.wantsLayer = true
        self.layer?.cornerRadius = 6 + Self.ringInset/2 + Self.ringInset/2
        self.layer?.borderWidth = 0

        self.content.translatesAutoresizingMaskIntoConstraints = false
        self.addSubview(self.content)

        self.surface.wantsLayer = true
        self.surface.layer?.cornerRadius = 6
        self.surface.layer?.borderWidth = 1
        self.surface.translatesAutoresizingMaskIntoConstraints = false
        self.content.addSubview(self.surface)

        self.picture.image = image
        self.picture.imageScaling = .scaleProportionallyUpOrDown
        self.picture.translatesAutoresizingMaskIntoConstraints = false
        self.surface.addSubview(self.picture)

        self.caption.font = NSFont.systemFont(ofSize: 11.5, weight: .regular)
        self.caption.alignment = .center
        self.caption.textColor = .secondaryLabelColor
        self.caption.lineBreakMode = .byTruncatingTail
        self.caption.maximumNumberOfLines = 2
        self.caption.translatesAutoresizingMaskIntoConstraints = false
        self.content.addSubview(self.caption)

        self.clickButton.tag = index
        self.clickButton.bezelStyle = .regularSquare
        self.clickButton.isBordered = false
        self.clickButton.title = ""
        self.clickButton.translatesAutoresizingMaskIntoConstraints = false
        self.addSubview(self.clickButton)

        // The width is only a preferred size: `fillEqually` strips must be able
        // to stretch the card across the row, so the constant yields to the
        // stack's required equal-width constraints.
        let preferredWidthConstraint = self.widthAnchor.constraint(equalToConstant: Self.preferredWidth)
        preferredWidthConstraint.priority = .defaultHigh
        NSLayoutConstraint.activate([
            preferredWidthConstraint,
            self.content.topAnchor.constraint(equalTo: self.topAnchor, constant: Self.ringInset),
            self.content.leadingAnchor.constraint(equalTo: self.leadingAnchor, constant: Self.ringInset),
            self.content.trailingAnchor.constraint(equalTo: self.trailingAnchor, constant: -Self.ringInset),
            self.content.bottomAnchor.constraint(equalTo: self.bottomAnchor, constant: -Self.ringInset),
            self.surface.topAnchor.constraint(equalTo: self.content.topAnchor),
            self.surface.leadingAnchor.constraint(equalTo: self.content.leadingAnchor),
            self.surface.trailingAnchor.constraint(equalTo: self.content.trailingAnchor),
            self.surface.heightAnchor.constraint(equalToConstant: Self.previewHeight),
            self.picture.centerXAnchor.constraint(equalTo: self.surface.centerXAnchor),
            self.picture.centerYAnchor.constraint(equalTo: self.surface.centerYAnchor),
            // Fill the preview surface: the stroke-width cards are only
            // distinguishable when the ring is drawn as large as the card.
            self.picture.leadingAnchor.constraint(equalTo: self.surface.leadingAnchor, constant: 4),
            self.picture.trailingAnchor.constraint(equalTo: self.surface.trailingAnchor, constant: -4),
            self.picture.topAnchor.constraint(equalTo: self.surface.topAnchor, constant: 4),
            self.picture.bottomAnchor.constraint(equalTo: self.surface.bottomAnchor, constant: -4),
            self.caption.topAnchor.constraint(equalTo: self.surface.bottomAnchor, constant: 5),
            self.caption.leadingAnchor.constraint(equalTo: self.content.leadingAnchor),
            self.caption.trailingAnchor.constraint(equalTo: self.content.trailingAnchor),
            self.caption.bottomAnchor.constraint(equalTo: self.content.bottomAnchor),
            self.clickButton.leadingAnchor.constraint(equalTo: self.leadingAnchor),
            self.clickButton.trailingAnchor.constraint(equalTo: self.trailingAnchor),
            self.clickButton.topAnchor.constraint(equalTo: self.topAnchor),
            self.clickButton.bottomAnchor.constraint(equalTo: self.bottomAnchor),
        ])
        self.setSelected(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setSelected(_ value: Bool) {
        self.selected = value
        // Only the ring marks selection; the picture keeps its own hairline.
        self.layer?.borderWidth = value ? Self.ringInset/2 : 0
        self.layer?.borderColor = NSColor.controlAccentColor.cgColor
        // Trio's previews carry their own artwork; our tab glyphs are symbols on
        // an empty surface, so a faint fill keeps the card readable as a card.
        self.surface.layer?.backgroundColor = NSColor.quaternaryLabelColor.withAlphaComponent(0.06).cgColor
        self.surface.layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.12).cgColor
        self.caption.textColor = value ? .labelColor : .secondaryLabelColor
        self.caption.font = NSFont.systemFont(ofSize: 11.5, weight: value ? .semibold : .regular)
        self.picture.contentTintColor = value ? .labelColor : .secondaryLabelColor
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        self.setSelected(self.selected)
    }
}

/// A row of picture cards. Tab strips stretch the cards equally across the row
/// (the four sub-pages must fill one line); pickers keep Trio's 82pt card width
/// and left-align the row, so a two-option choice does not spread over the pane.
private final class TrioOptionStrip: NSView {
    private(set) var cards: [TrioOptionCard] = []

    init(values: [(String, String, NSImage?)], target: Any?, action: Selector,
         fillsWidth: Bool = true) {
        super.init(frame: .zero)
        self.translatesAutoresizingMaskIntoConstraints = false
        let stack = NSStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .horizontal
        stack.distribution = fillsWidth ? .fillEqually : .fill
        stack.alignment = .top
        stack.spacing = 8
        self.addSubview(stack)
        // No explicit height: the cards define it (42pt preview + caption), so
        // the strip can grow with a wrapped caption and never fights the row's
        // own padding.
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: self.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: self.trailingAnchor),
            stack.topAnchor.constraint(equalTo: self.topAnchor),
            stack.bottomAnchor.constraint(equalTo: self.bottomAnchor),
        ])
        // A picker keeps Trio's fixed card width instead of stretching; the
        // strip then takes exactly the width its cards need.
        if !fillsWidth {
            let count = CGFloat(values.count)
            let width = count * TrioOptionCard.preferredWidth
                + max(0, count - 1) * 8
            self.widthAnchor.constraint(equalToConstant: width).isActive = true
        }
        for (i, item) in values.enumerated() {
            let card = TrioOptionCard(value: item.0, title: item.1, image: item.2, index: i,
                                      target: target, action: action)
            stack.addArrangedSubview(card)
            self.cards.append(card)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func select(value: String) {
        self.cards.forEach { $0.setSelected($0.value == value) }
    }
    func select(index: Int) {
        self.cards.forEach { $0.setSelected($0.index == index) }
    }
}

/// Text-only tab row for the merged-icon settings. The four pages used to be
/// picture cards with a glyph; a plain row of labels reads faster and keeps the
/// block below it as the only card, matching the rest of the settings page.
private final class TrioTextTabs: NSView {
    private var items: [(container: NSView, label: NSTextField)] = []
    private var selectedIndex: Int = 0

    init(values: [(String, String)], target: Any?, action: Selector) {
        super.init(frame: .zero)
        self.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.distribution = .fillEqually
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        self.addSubview(stack)

        for (index, item) in values.enumerated() {
            let container = NSView()
            container.wantsLayer = true
            container.layer?.cornerRadius = 6
            container.translatesAutoresizingMaskIntoConstraints = false

            let label = NSTextField(labelWithString: item.1)
            label.alignment = .center
            label.font = NSFont.systemFont(ofSize: 12, weight: .regular)
            label.textColor = .secondaryLabelColor
            label.translatesAutoresizingMaskIntoConstraints = false

            let button = NSButton(title: "", target: target, action: action)
            button.tag = index
            button.isBordered = false
            button.title = ""
            button.translatesAutoresizingMaskIntoConstraints = false

            container.addSubview(label)
            container.addSubview(button)
            NSLayoutConstraint.activate([
                // Without an explicit height the container collapses to zero
                // inside a centre-aligned stack and the label is never drawn.
                container.heightAnchor.constraint(equalToConstant: 28),
                label.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 4),
                label.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -4),
                label.centerYAnchor.constraint(equalTo: container.centerYAnchor),
                button.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                button.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                button.topAnchor.constraint(equalTo: container.topAnchor),
                button.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            ])
            stack.addArrangedSubview(container)
            self.items.append((container, label))
        }

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: self.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: self.trailingAnchor),
            stack.topAnchor.constraint(equalTo: self.topAnchor),
            stack.bottomAnchor.constraint(equalTo: self.bottomAnchor),
            self.heightAnchor.constraint(equalToConstant: 28),
        ])
        self.select(index: 0)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func select(index: Int) {
        self.selectedIndex = index
        for (i, item) in self.items.enumerated() {
            let selected = i == index
            item.container.layer?.backgroundColor = selected
                ? NSColor.controlAccentColor.withAlphaComponent(0.16).cgColor
                : NSColor.clear.cgColor
            item.label.textColor = selected ? .labelColor : .secondaryLabelColor
            item.label.font = NSFont.systemFont(ofSize: 12, weight: selected ? .semibold : .regular)
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        // The accent-tinted fill has to be rebuilt for the new appearance.
        self.select(index: self.selectedIndex)
    }
}

/// NSSlider plus a readout that updates on every drag, matching Trio's
/// inline percentage/point sliders.
private final class TrioSliderControl: NSView {
    private let valueField: NSTextField
    private let slider: NSSlider
    private let format: (Int) -> String

    init(value: Int, min: Int, max: Int, format: @escaping (Int) -> String, target: Any?, action: Selector) {
        self.format = format
        self.valueField = NSTextField(labelWithString: format(value))
        self.slider = NSSlider(value: Double(value), minValue: Double(min), maxValue: Double(max),
                               target: target, action: action)
        super.init(frame: .zero)
        self.valueField.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        self.valueField.textColor = .secondaryLabelColor
        self.valueField.alignment = .right
        // A label created with `labelWithString:` keeps its autoresizing mask
        // on: without this the constraints below were ignored and the readout
        // was drawn on top of the slider track.
        self.valueField.translatesAutoresizingMaskIntoConstraints = false
        // 130 slider + 8 gap + 42 readout = the 180pt every slider shares.
        self.valueField.widthAnchor.constraint(equalToConstant: 42).isActive = true
        self.slider.translatesAutoresizingMaskIntoConstraints = false
        self.slider.controlSize = .small
        self.slider.isContinuous = true
        self.addSubview(self.slider)
        self.addSubview(self.valueField)
        NSLayoutConstraint.activate([
            self.heightAnchor.constraint(equalToConstant: 24),
            // One length for every slider in these pages. A fixed width keeps
            // them short and identical instead of stretching to the row width.
            self.widthAnchor.constraint(equalToConstant: 180),
            self.slider.centerYAnchor.constraint(equalTo: self.centerYAnchor),
            self.slider.leadingAnchor.constraint(equalTo: self.leadingAnchor),
            self.slider.widthAnchor.constraint(equalToConstant: 130),
            self.valueField.centerYAnchor.constraint(equalTo: self.centerYAnchor),
            self.valueField.leadingAnchor.constraint(equalTo: self.slider.trailingAnchor, constant: 8),
            self.valueField.trailingAnchor.constraint(equalTo: self.trailingAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func currentValue(_ sender: NSSlider) -> Int { Int(sender.intValue) }
    func update(_ value: Int) { self.valueField.stringValue = self.format(value) }
}

// MARK: - Trio settings chrome (AppKit port of SettingsGroup / SettingsRow)
//
// Trio lays its settings out with a titled rounded card and rows of
// "13pt title / 11pt subtitle + trailing control" at 14/10 padding. The tinted
// icon tiles are left out on request, but the original Stats section dividers
// between rows are kept.

private enum TrioSettingsMetrics {
    static let groupSpacing: CGFloat = 7
    static let cardCorner: CGFloat = Constants.Settings.margin
    static let rowPaddingH: CGFloat = 14
    // Same vertical rhythm as PreferencesRow / PreferencesSection.
    static let rowPaddingTop: CGFloat = Constants.Settings.margin / 2
    static let rowPaddingBottom: CGFloat = Constants.Settings.margin / 2 - 1
    static let cardInsetV: CGFloat = Constants.Settings.margin / 1.25
    static let rowSpacing: CGFloat = Constants.Settings.margin / 1.25
}

/// One settings row: title, optional subtitle and a trailing control.
private final class TrioSettingsRow: NSView {
    init(title: String, subtitle: String? = nil, control: NSView) {
        super.init(frame: .zero)
        self.translatesAutoresizingMaskIntoConstraints = false
        self.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let titleField = NSTextField(labelWithString: title)
        titleField.font = NSFont.systemFont(ofSize: 13, weight: .regular)
        titleField.textColor = .labelColor
        titleField.lineBreakMode = .byTruncatingTail

        let text = NSStackView()
        text.orientation = .vertical
        text.alignment = .leading
        text.distribution = .fill
        text.spacing = 2
        text.translatesAutoresizingMaskIntoConstraints = false
        text.addArrangedSubview(titleField)

        if let subtitle {
            let subtitleField = NSTextField(wrappingLabelWithString: subtitle)
            subtitleField.font = NSFont.systemFont(ofSize: 11, weight: .regular)
            subtitleField.textColor = .secondaryLabelColor
            subtitleField.maximumNumberOfLines = 0
            subtitleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            text.addArrangedSubview(subtitleField)
        }
        text.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        control.translatesAutoresizingMaskIntoConstraints = false
        control.setContentHuggingPriority(.required, for: .horizontal)
        control.setContentCompressionResistancePriority(.required, for: .horizontal)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        spacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.distribution = .fill
        row.spacing = 12
        row.edgeInsets = NSEdgeInsets(
            top: TrioSettingsMetrics.rowPaddingTop,
            left: TrioSettingsMetrics.rowPaddingH,
            bottom: TrioSettingsMetrics.rowPaddingBottom,
            right: TrioSettingsMetrics.rowPaddingH
        )
        row.translatesAutoresizingMaskIntoConstraints = false
        row.addArrangedSubview(text)
        row.addArrangedSubview(spacer)
        row.addArrangedSubview(control)
        self.addSubview(row)

        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: self.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: self.trailingAnchor),
            row.topAnchor.constraint(equalTo: self.topAnchor),
            row.bottomAnchor.constraint(equalTo: self.bottomAnchor),
            // Stack insets are softer than a required control height: without
            // these the picture-card rows collapsed to exactly the cards' height
            // and lost their 10pt padding.
            control.topAnchor.constraint(greaterThanOrEqualTo: row.topAnchor, constant: TrioSettingsMetrics.rowPaddingTop),
            control.bottomAnchor.constraint(lessThanOrEqualTo: row.bottomAnchor, constant: -TrioSettingsMetrics.rowPaddingBottom),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// A titled rounded card of rows, matching Trio's `SettingsGroup`. The title is
/// optional: a group that owns a whole settings page (our four icon tabs) drops
/// it the same way Trio does on its dedicated pages.
private final class TrioSettingsGroup: NSView {
    private let card = NSStackView()

    init(title: String? = nil) {
        super.init(frame: .zero)
        self.translatesAutoresizingMaskIntoConstraints = false
        self.setContentHuggingPriority(.defaultLow, for: .horizontal)

        self.card.orientation = .vertical
        self.card.alignment = .width
        // Exactly the spacing/insets of PreferencesSection's container.
        self.card.spacing = TrioSettingsMetrics.rowSpacing
        self.card.edgeInsets = NSEdgeInsets(
            top: TrioSettingsMetrics.cardInsetV, left: 0,
            bottom: TrioSettingsMetrics.cardInsetV, right: 0
        )
        self.card.wantsLayer = true
        self.card.layer?.cornerRadius = Constants.Settings.margin
        self.card.layer?.borderWidth = 0
        self.card.setContentHuggingPriority(.defaultLow, for: .horizontal)
        self.card.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .width
        stack.spacing = TrioSettingsMetrics.groupSpacing
        stack.translatesAutoresizingMaskIntoConstraints = false

        if let title {
            let titleField = NSTextField(labelWithString: title)
            titleField.font = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
            titleField.textColor = .secondaryLabelColor
            titleField.translatesAutoresizingMaskIntoConstraints = false
            let titleHolder = NSView()
            titleHolder.translatesAutoresizingMaskIntoConstraints = false
            titleHolder.addSubview(titleField)
            NSLayoutConstraint.activate([
                titleField.leadingAnchor.constraint(equalTo: titleHolder.leadingAnchor, constant: 2),
                titleField.topAnchor.constraint(equalTo: titleHolder.topAnchor),
                titleField.bottomAnchor.constraint(equalTo: titleHolder.bottomAnchor),
                titleField.trailingAnchor.constraint(lessThanOrEqualTo: titleHolder.trailingAnchor),
            ])
            stack.addArrangedSubview(titleHolder)
        }

        stack.addArrangedSubview(self.card)
        self.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: self.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: self.trailingAnchor),
            stack.topAnchor.constraint(equalTo: self.topAnchor),
            stack.bottomAnchor.constraint(equalTo: self.bottomAnchor),
        ])
        self.applyAppearance()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Removes every row so a page can be rebuilt for a different set of
    /// choices (Trio hides rows a choice makes irrelevant).
    func reset() {
        for view in self.card.arrangedSubviews {
            self.card.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
    }

    func add(_ row: NSView) {
        row.setContentHuggingPriority(.defaultLow, for: .horizontal)
        if !self.card.arrangedSubviews.isEmpty {
            let separator = PreferencesSeparator()
            self.card.addArrangedSubview(separator)
            separator.widthAnchor.constraint(equalTo: self.card.widthAnchor).isActive = true
        }
        self.card.addArrangedSubview(row)
        // A row whose content already has a fitting width would not stretch
        // from the stack's `.width` alignment alone, so pin it explicitly.
        NSLayoutConstraint.activate([
            row.widthAnchor.constraint(equalTo: self.card.widthAnchor)
        ])
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        self.applyAppearance()
    }

    private func applyAppearance() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Same fill as `PreferencesSection`, so the merged-icon block reads as
        // one more settings block rather than a custom panel.
        self.card.layer?.backgroundColor = NSColor.quaternaryLabelColor.withAlphaComponent(0.025).cgColor
        CATransaction.commit()
    }
}

class ApplicationSettings: NSStackView {
    private var updateIntervalValue: String {
        Store.shared.string(key: "update-interval", defaultValue: AppUpdateInterval.silent.rawValue)
    }
    
    private var temperatureUnitsValue: String {
        get { Store.shared.string(key: "temperature_units", defaultValue: "system") }
        set { Store.shared.set(key: "temperature_units", value: newValue) }
    }
    
    private var combinedModulesState: Bool {
        get { Store.shared.bool(key: "CombinedModules", defaultValue: false) }
        set { Store.shared.set(key: "CombinedModules", value: newValue) }
    }
    private var combinedModulesSpacing: String {
        get { Store.shared.string(key: "CombinedModules_spacing", defaultValue: "none") }
        set { Store.shared.set(key: "CombinedModules_spacing", value: newValue) }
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

    // MARK: - merged menu bar widgets / icons (ported from Status Trio)
    private func trioString(_ key: String, _ fallback: String) -> String {
        Store.shared.string(key: "TrioArc_\(key)", defaultValue: fallback)
    }
    private func trioBool(_ key: String, _ fallback: Bool) -> Bool {
        Store.shared.bool(key: "TrioArc_\(key)", defaultValue: fallback)
    }
    private func trioInt(_ key: String, _ fallback: Int) -> Int {
        Store.shared.int(key: "TrioArc_\(key)", defaultValue: fallback)
    }
    private func setTrio(_ key: String, _ value: Any) {
        switch value {
        case let v as Bool:
            Store.shared.set(key: "TrioArc_\(key)", value: v)
        case let v as Int:
            Store.shared.set(key: "TrioArc_\(key)", value: v)
        case let v as String:
            Store.shared.set(key: "TrioArc_\(key)", value: v)
        default:
            break
        }
        NotificationCenter.default.post(name: .moduleRearrange, object: nil, userInfo: nil)
    }

    /// Trio keeps every pop-up menu in settings at one width so the trailing
    /// column of a group lines up row to row.
    private func trioSelect(action: Selector, items: [KeyValue_p], selected: String) -> NSPopUpButton {
        let popup = self.selectView(action: action, items: items, selected: selected)
        popup.translatesAutoresizingMaskIntoConstraints = false
        popup.widthAnchor.constraint(equalToConstant: 160).isActive = true
        return popup
    }

    /// The Bluetooth device menu prints its level in a right-aligned tab stop,
    /// so percentages line up even when device names have different lengths.
    private func trioDeviceSelect(action: Selector, items: [(key: String, name: String, level: String?, symbol: String?)], selected: String) -> NSPopUpButton {
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 4, width: 160, height: 28))
        popup.target = self
        popup.action = action

        let menu = NSMenu()
        let font = NSFont.systemFont(ofSize: 13)
        // A fixed tab column breaks as soon as a device name is wider than the
        // stop: AppKit silently falls through to the next default tab and the
        // level ends up glued to the name. Put the stop past the longest name.
        let widestName = items.map { ($0.name as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        let levelColumn = ceil(widestName + 48)
        menu.minimumWidth = levelColumn + 48
        for item in items {
            let title = item.level.map({ "\(item.name)\t\($0)" }) ?? item.name
            let menuItem = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            menuItem.representedObject = item.key
            if let symbol = item.symbol,
               let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)) {
                menuItem.image = image
            }
            let attributed = NSMutableAttributedString(string: title, attributes: [.font: font])
            let paragraph = NSMutableParagraphStyle()
            paragraph.tabStops = [NSTextTab(textAlignment: .right, location: levelColumn, options: [:])]
            paragraph.alignment = .left
            paragraph.lineBreakMode = .byTruncatingTail
            attributed.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: attributed.length))
            menuItem.attributedTitle = attributed
            if selected == item.key { menuItem.state = .on }
            menu.addItem(menuItem)
        }
        popup.menu = menu
        popup.translatesAutoresizingMaskIntoConstraints = false
        popup.widthAnchor.constraint(equalToConstant: 160).isActive = true
        return popup
    }

    private var trioRingSource: String { trioString("ringSource", "battery") }
    private var trioTopMarker: String { trioString("topMarker", "value") }
    private var trioTopScale: Int { trioInt("topScale", 100) }
    private var trioSplitGap: Bool { trioBool("splitGap", false) }
    /// Trio's palette is the default; the switch only overrides it.
    private var trioStatusColors: Bool { trioBool("statusColors", true) }
    private var trioCriticalThreshold: Int { trioInt("criticalThreshold", 20) }
    private var trioCenterSource: String {
        let source = trioString("centerSource", "network")
        // The old percentage / charging-status choices are folded into the
        // single battery option so existing configurations keep working.
        return source == "batteryPercentage" || source == "chargingStatus" ? "battery" : source
    }
    private var trioCenterBatteryChargingIcon: String { trioString("centerBatteryChargingIcon", "auto") }
    private var trioCenterSize: Int { trioInt("centerSize", 100) }
    private var trioBottomSource: String { trioString("bottomSource", "volume") }
    private var trioBottomStyle: String { trioString("bottomStyle", "arc") }
    private var trioIconSize: Int { trioInt("iconSize", 24) }
    private var trioRingStroke: String { trioString("ringStroke", "regular") }
    private var trioRingEnabled: Bool { trioBool("ringEnabled", true) }
    private var trioRingLayout: String { trioString("ringLayout", "standard") }
    private var trioRingSecondary: String { trioString("ringSecondary", "cpu") }
    /// Metrics that no longer belong in the top-marker list. They remain
    /// available for the arcs themselves.
    private static let excludedTopContent = Set(["disk", "batteryTemp", "wifi", "fan"])
    private var trioTopContent: String {
        let stored = trioString("topContent", "battery")
        return Self.excludedTopContent.contains(stored) ? "battery" : stored
    }
    private var trioChargingMarker: String { trioString("chargingMarker", "auto") }
    private var trioBluetoothThreshold: Int { trioInt("bluetoothThreshold", 20) }
    private var trioMonochromeCharging: Bool { trioBool("monochromeCharging", false) }
    private var mergeComponentsState: Bool {
        get { Store.shared.bool(key: "CombinedModules_mergeComponents", defaultValue: true) }
        set { Store.shared.set(key: "CombinedModules_mergeComponents", value: newValue) }
    }
    private var mergeIconsState: Bool {
        get { Store.shared.bool(key: "CombinedModules_mergeIcons", defaultValue: true) }
        set { Store.shared.set(key: "CombinedModules_mergeIcons", value: newValue) }
    }
    private var trioTab: Int = 0
    private var trioTabSelector: TrioTextTabs? = nil
    private var trioPanelRef: NSStackView? = nil
    private var trioTopSection: TrioSettingsGroup? = nil
    private var trioRingSection: TrioSettingsGroup? = nil
    private var trioMiddleSection: TrioSettingsGroup? = nil
    private var trioBottomSection: TrioSettingsGroup? = nil
    private var trioAppearanceSection: TrioSettingsGroup? = nil
    private var trioIconSizeSlider: TrioSliderControl? = nil
    private var trioCenterSizeSlider: TrioSliderControl? = nil
    private var trioTopScaleSlider: TrioSliderControl? = nil
    private var trioCriticalSlider: TrioSliderControl? = nil
    private var trioBluetoothThresholdSlider: TrioSliderControl? = nil
    private var trioStrokeStrip: TrioOptionStrip? = nil
    private var trioBottomStyleStrip: TrioOptionStrip? = nil

    private let topMarkerItems: [KeyValue_t] = [
        KeyValue_t(key: "value", value: "Percentage"),
        KeyValue_t(key: "charging", value: "Charging indicator"),
        KeyValue_t(key: "hidden", value: "Hidden")
    ]
    private let centerSourceItems: [KeyValue_t] = [
        KeyValue_t(key: "network", value: "Network"),
        KeyValue_t(key: "bluetooth", value: "Bluetooth device"),
        KeyValue_t(key: "battery", value: "Battery"),
        KeyValue_t(key: "power", value: "Power (W)"),
        KeyValue_t(key: "inputSource", value: "Input source")
    ]
    /// Bottom display content. Hardware metrics live alongside the fixed
    /// sources so there is no separate "custom metric" step any more.
    private let bottomSourceItems: [KeyValue_t] = [
        KeyValue_t(key: "volume", value: "Volume"),
        KeyValue_t(key: "wifi", value: "Wi-Fi"),
        KeyValue_t(key: "battery", value: "Battery"),
        KeyValue_t(key: "cpu", value: "CPU"),
        KeyValue_t(key: "gpu", value: "GPU"),
        KeyValue_t(key: "ram", value: "RAM"),
        KeyValue_t(key: "disk", value: "SSD"),
        KeyValue_t(key: "hidden", value: "Hidden")
    ]
    private let ringLayoutItems: [KeyValue_t] = [
        KeyValue_t(key: "standard", value: "Single arc"),
        KeyValue_t(key: "dual", value: "Dual arc")
    ]
    /// Trio's arc / top-marker metric list (its "Other" group plus the CPU and
    /// GPU groups). Only readings Stats can actually sample are offered here.
    private let arcMetricItems: [KeyValue_t] = [
        KeyValue_t(key: "battery", value: "Battery level"),
        KeyValue_t(key: "cpu", value: "CPU usage"),
        KeyValue_t(key: "gpu", value: "GPU usage"),
        KeyValue_t(key: "ram", value: "Memory"),
        KeyValue_t(key: "cpuTemp", value: "CPU temperature"),
        KeyValue_t(key: "batteryTemp", value: "Battery temperature"),
        KeyValue_t(key: "fan", value: "Fan speed"),
        KeyValue_t(key: "disk", value: "SSD"),
        KeyValue_t(key: "volume", value: "Volume"),
        KeyValue_t(key: "wifi", value: "Wi-Fi signal"),
        KeyValue_t(key: "airpods", value: "Headphones"),
        KeyValue_t(key: "bluetooth", value: "Bluetooth device")
    ]
    /// The top gap only offers readings that fit in a short number: no disk,
    /// battery temperature, Wi-Fi signal or fan speed.
    private var topContentItems: [KeyValue_t] {
        self.arcMetricItems.filter { !Self.excludedTopContent.contains($0.key) }
    }
    private let chargingMarkerItems: [KeyValue_t] = [
        KeyValue_t(key: "auto", value: "Automatic"),
        KeyValue_t(key: "bolt", value: "Bolt"),
        KeyValue_t(key: "plug", value: "Plug")
    ]
    /// Charging glyph for the battery centre icon. The inline choice paints a
    /// small amber bolt inside the battery; bolt/plug are standalone symbols.
    private let centerBatteryChargingIconItems: [KeyValue_t] = [
        KeyValue_t(key: "inline", value: "Battery charging icon (inline)"),
        KeyValue_t(key: "bolt", value: "Bolt"),
        KeyValue_t(key: "plug", value: "Plug"),
        KeyValue_t(key: "auto", value: "Automatic")
    ]
    
    private var systemWidgetsUpdatesState: Bool {
        get {
            let userDefaults = UserDefaults(suiteName: "\(Bundle.main.object(forInfoDictionaryKey: "TeamId") as! String).eu.exelban.Stats.widgets")
            return userDefaults?.bool(forKey: "systemWidgetsUpdates_state") ?? false
        }
        set {
            let userDefaults = UserDefaults(suiteName: "\(Bundle.main.object(forInfoDictionaryKey: "TeamId") as! String).eu.exelban.Stats.widgets")
            userDefaults?.set(newValue, forKey: "systemWidgetsUpdates_state")
        }
    }
    
    private var keepMenuBarPosition: Bool {
        get { Store.shared.bool(key: "keep_menubar_positions", defaultValue: false) }
        set { Store.shared.set(key: "keep_menubar_positions", value: newValue) }
    }
    
    private var updateSelector: NSPopUpButton?
    private var startAtLoginBtn: NSSwitch?
    private var remoteControlBtn: NSSwitch?
    private var remoteUpdatesBtn: NSSwitch?
    
    private var combinedModulesView: PreferencesSection?
    private weak var combinedPopupSwitch: NSSwitch?
    private var fanHelperView: PreferencesSection?
    private var remoteView: PreferencesSection?
    
    private var updateWindow: UpdateWindow?
    private let moduleSelector: ModuleSelectorView = ModuleSelectorView()
    
    private var CPUeButton: NSButton?
    private var CPUpButton: NSButton?
    private var CPUsButton: NSButton?
    private var GPUButton: NSButton?
    
    private var CPUeTest: CPUStressTest = CPUStressTest(type: .efficiency)
    private var CPUpTest: CPUStressTest = CPUStressTest(type: .performance)
    private var CPUsTest: CPUStressTest = CPUStressTest(type: .super)
    private var GPUTest: GPUStressTest? = GPUStressTest()
    
    private var planField: NSTextField?
    
    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: Constants.Settings.width, height: Constants.Settings.height))
        self.translatesAutoresizingMaskIntoConstraints = false
        // A settings page has to fill the whole content pane. NSStackView is
        // horizontal by default, which left the scroll view at its fitting
        // width (450pt) inside a 546pt pane: the page looked narrow and the
        // right side of the window stayed empty. A vertical stack with
        // `.width` alignment stretches the scroll view to the full width.
        self.orientation = .vertical
        self.alignment = .width
        self.distribution = .fill
        self.spacing = 0
        
        let scrollView = ScrollableStackView(orientation: .vertical)
        scrollView.stackView.edgeInsets = NSEdgeInsets(
            top: 0,
            left: Constants.Settings.margin,
            bottom: Constants.Settings.margin,
            right: Constants.Settings.margin
        )
        scrollView.stackView.spacing = Constants.Settings.margin
        
        scrollView.stackView.addArrangedSubview(self.informationView())
        
        self.updateSelector = self.selectView(
            action: #selector(self.toggleUpdateInterval),
            items: AppUpdateIntervals,
            selected: self.updateIntervalValue
        )
        self.startAtLoginBtn = self.switchView(
            action: #selector(self.toggleLaunchAtLogin),
            state: LaunchAtLogin.isEnabled
        )
        
        scrollView.stackView.addArrangedSubview(PreferencesSection([
            PreferencesRow(localizedString("Check for updates"), component: self.updateSelector!),
            PreferencesRow(localizedString("Temperature"), component: self.selectView(
                action: #selector(self.toggleTemperatureUnits),
                items: TemperatureUnits,
                selected: self.temperatureUnitsValue
            )),
            PreferencesRow(localizedString("Show icon in dock"), component: self.switchView(
                action: #selector(self.toggleDock),
                state: Store.shared.bool(key: "dockIcon", defaultValue: false)
            )),
            PreferencesRow(localizedString("Start at login"), component: self.startAtLoginBtn!),
            PreferencesRow(localizedString("Keep the menubar items position"), component: self.switchView(
                action: #selector(self.toggleMenuBarPosition),
                state: self.keepMenuBarPosition
            )),
            PreferencesRow("macOS widgets", component: self.switchView(
                action: #selector(self.toggleSystemWidgetsUpdatesState),
                state: self.systemWidgetsUpdatesState
            ))
        ]))
        
        // The merged-details switch is forced on (and disabled) outside the
        // widgets menu-bar mode, so keep a reference to grey it out.
        let popupSwitch = self.switchView(
            action: #selector(self.toggleCombinedModulesPopup),
            state: self.combinedModulesPopup
        )
        self.combinedPopupSwitch = popupSwitch

        self.combinedModulesView = PreferencesSection([
            PreferencesRow(localizedString("Combined modules"), component: self.switchView(
                action: #selector(self.toggleCombinedModules),
                state: self.combinedModulesState
            )),
            PreferencesRow(localizedString("Menu bar"), component: self.selectView(
                action: #selector(self.toggleCombinedModulesWidget),
                items: CombinedModulesWidget.all,
                selected: CombinedModulesWidget.current.rawValue
            )),
            PreferencesRow(component: self.moduleSelector),
            PreferencesRow(localizedString("Spacing"), component: self.selectView(
                action: #selector(self.toggleCombinedModulesSpacing),
                items: CombinedModulesSpacings,
                selected: self.combinedModulesSpacing
            )),
            PreferencesRow(localizedString("Combined details"), component: popupSwitch),
            PreferencesRow(localizedString("Alternate details on click"), component: self.switchView(
                action: #selector(self.toggleCombinedModulesAlternateDetails),
                state: self.combinedModulesAlternateDetails
            )),
            PreferencesRow(localizedString("Keyboard shortcut"), localizedString("Hold Option or Shift, or both."), component: KeyboardShartcutView(
                callback: self.setCombinedModulesModifierKeys,
                value: self.combinedModulesModifierKeys,
                modifierKeys: [58, 60]
            )),
            PreferencesRow(localizedString("Merge components"), localizedString("Merge components description"), component: self.switchView(
                action: #selector(self.toggleMergeComponents),
                state: self.mergeComponentsState
            )),
            PreferencesRow(localizedString("Merge icons"), localizedString("Merge icons description"), component: self.switchView(
                action: #selector(self.toggleMergeIcons),
                state: self.mergeIconsState
            )),
        ])
        scrollView.stackView.addArrangedSubview(self.combinedModulesView!)

        // Status Trio "App Icon" settings. The four equal-width tabs are the
        // only switcher; each tab owns one section directly beneath it.
        // Order: Icon appearance, Top arc, Middle icon, Bottom display.
        self.trioIconSizeSlider = TrioSliderControl(
            value: self.trioIconSize, min: 16, max: 36,
            format: { "\($0) pt" }, target: self, action: #selector(self.toggleTrioIconSize(_:))
        )
        self.trioCenterSizeSlider = TrioSliderControl(
            value: self.trioCenterSize, min: 100, max: 180,
            format: { "\($0)%" }, target: self, action: #selector(self.toggleTrioCenterSize(_:))
        )
        self.trioStrokeStrip = TrioOptionStrip(
            values: [
                ("light", localizedString("Light"), self.trioPreview(stroke: 0.8, style: "arc")),
                ("regular", localizedString("Regular"), self.trioPreview(stroke: 1.0, style: "arc")),
                ("bold", localizedString("Bold"), self.trioPreview(stroke: 1.2, style: "arc"))
            ],
            target: self, action: #selector(self.toggleTrioRingStroke(_:)), fillsWidth: false
        )
        self.trioBottomStyleStrip = TrioOptionStrip(
            values: [
                ("dots", localizedString("Four dots"), self.trioPreview(stroke: 1.0, style: "dots")),
                ("arc", localizedString("Continuous arc"), self.trioPreview(stroke: 1.0, style: "arc"))
            ],
            target: self, action: #selector(self.toggleTrioBottomStyle(_:)), fillsWidth: false
        )

        self.trioAppearanceSection = TrioSettingsGroup()
        self.trioAppearanceSection?.add(TrioSettingsRow(
            title: localizedString("Icon size"),
            subtitle: localizedString("Icon size description"),
            control: self.trioIconSizeSlider!
        ))
        self.trioAppearanceSection?.add(TrioSettingsRow(
            title: localizedString("Ring stroke style"),
            subtitle: localizedString("Ring stroke style description"),
            control: self.trioStrokeStrip!
        ))

        // These three cards all depend on the current icon choices, so they
        // are rebuilt together whenever one of them changes.
        self.trioTopSection = TrioSettingsGroup()
        self.trioRingSection = TrioSettingsGroup()
        self.trioMiddleSection = TrioSettingsGroup()
        self.rebuildTrioRingSections()

        self.trioBottomSection = TrioSettingsGroup()
        self.trioBottomSection?.add(TrioSettingsRow(
            title: localizedString("Bottom indicator source"),
            subtitle: localizedString("Bottom display description"),
            control: self.trioSelect(action: #selector(self.toggleTrioBottomSource), items: self.bottomSourceItems, selected: self.trioBottomSource)
        ))
        self.trioBottomSection?.add(TrioSettingsRow(
            title: localizedString("Indicator style"),
            subtitle: localizedString("Indicator style description"),
            control: self.trioBottomStyleStrip!
        ))

        self.trioTabSelector = TrioTextTabs(
            values: [
                ("appearance", localizedString("Icon appearance")),
                ("ring", localizedString("Top arc")),
                ("middle", localizedString("Middle icon")),
                ("bottom", localizedString("Bottom display"))
            ],
            target: self, action: #selector(self.selectTrioArcTab(_:))
        )
        // Tab cards and their settings live in one tight container so the rows
        // connect directly to the tabs above (no big gap between sections).
        let trioPanel = NSStackView()
        trioPanel.orientation = .vertical
        trioPanel.spacing = 8
        trioPanel.alignment = .leading
        trioPanel.translatesAutoresizingMaskIntoConstraints = false
        trioPanel.addArrangedSubview(self.trioTabSelector!)
        [self.trioAppearanceSection!, self.trioTopSection!, self.trioRingSection!, self.trioMiddleSection!, self.trioBottomSection!].forEach {
            $0.setContentHuggingPriority(.defaultLow, for: .horizontal)
            trioPanel.addArrangedSubview($0)
        }
        scrollView.stackView.addArrangedSubview(trioPanel)
        self.trioPanelRef = trioPanel
        // Pin the Trio panel and every row inside it to the full available
        // width. `.width` stack alignment alone only right-aligns views whose
        // horizontal hugging priority is required, which shrank the whole
        // settings page. Explicit width constraints keep the page full width.
        // They must be activated AFTER the panel joins the stack: a constraint
        // between views without a common ancestor throws and the whole
        // settings window then fails to open.
        NSLayoutConstraint.activate([
            trioPanel.widthAnchor.constraint(equalTo: scrollView.stackView.widthAnchor, constant: -2*Constants.Settings.margin)
        ])
        for view in trioPanel.arrangedSubviews {
            NSLayoutConstraint.activate([
                view.widthAnchor.constraint(equalTo: trioPanel.widthAnchor)
            ])
        }
        self.updateCombinedModulesSettings()
        
        self.remoteControlBtn = self.switchView(
            action: #selector(self.toggleRemoteControlState),
            state: SystemStats.shared.control
        )
        self.remoteUpdatesBtn = self.switchView(
            action: #selector(self.toggleRemoteUpdateState),
            state: SystemStats.shared.update
        )
        self.planField = self.textView(SystemStats.shared.plan?.rawValue.capitalized ?? "Free")
        self.remoteView = PreferencesSection(title: "System Stats", [
            PreferencesRow(localizedString("Authorization"), component: self.buttonView(#selector(self.loginToRemote), text: localizedString("Sign in"))),
            PreferencesRow(localizedString("Identificator"), component: self.textView(SystemStats.shared.id.uuidString)),
            PreferencesRow(localizedString("Plan"), component: self.planField!),
            PreferencesRow(localizedString("Monitoring"), component: self.switchView(
                action: #selector(self.toggleRemoteMonitoringState),
                state: SystemStats.shared.monitoring
            )),
            PreferencesRow(id: "monitoring_modules", component: self.buttonView(
                #selector(self.selectRemoteMonitoringModules), text: localizedString("Modules")
            )),
            PreferencesRow(localizedString("Control"), component: self.remoteControlBtn!),
            PreferencesRow(localizedString("Update"), component: self.remoteUpdatesBtn!),
            PreferencesRow(component: self.buttonView(#selector(self.logoutFromRemote), text: localizedString("Sign out"))),
            PreferencesRow(component: self.buttonView(#selector(self.deregisterFromRemote), text: localizedString("Deregister")))
        ])
        scrollView.stackView.addArrangedSubview(self.remoteView!)
        for row in 1...8 {
            self.remoteView?.setRowVisibility(row, newState: false)
        }
        
        scrollView.stackView.addArrangedSubview(PreferencesSection(title: localizedString("Settings"), [
            PreferencesRow(
                localizedString("Export settings"),
                component: self.buttonView(#selector(self.exportSettings), text: localizedString("Save"))
            ),
            PreferencesRow(
                localizedString("Import settings"),
                component: self.buttonView(#selector(self.importSettings), text: localizedString("Choose file"))
            ),
            PreferencesRow(
                localizedString("Reset settings"),
                component: self.buttonView(#selector(self.resetSettings), text: localizedString("Reset"))
            )
        ]))
        
        self.fanHelperView = PreferencesSection([
            PreferencesRow(
                localizedString("Uninstall fan helper"),
                component: self.buttonView(#selector(self.uninstallHelper(_:)), text: localizedString("Uninstall"))
            )
        ])
        scrollView.stackView.addArrangedSubview(self.fanHelperView!)
        
        self.addArrangedSubview(scrollView)
        // `.width` stack alignment alone did not stretch a plain NSView without
        // an intrinsic width, so the page stayed 450pt wide and was centered.
        // Pin it explicitly: the scroll view must always match the pane width.
        NSLayoutConstraint.activate([
            scrollView.widthAnchor.constraint(equalTo: self.widthAnchor)
        ])
        
        let CPUeButton = self.buttonView(#selector(self.toggleCPUeStressTest), text: localizedString("Run"))
        let CPUpButton = self.buttonView(#selector(self.toggleCPUpStressTest), text: localizedString("Run"))
        let CPUsButton = self.buttonView(#selector(self.toggleCPUsStressTest), text: localizedString("Run"))
        let GPUButton = self.buttonView(#selector(self.toggleGPUStressTest), text: localizedString("Run"))
        
        self.CPUeButton = CPUeButton
        self.CPUpButton = CPUpButton
        self.CPUsButton = CPUsButton
        self.GPUButton = GPUButton
        
        let cpu = SystemKit.shared.device.info.cpu
        var tests: [PreferencesRow] = []
        if (cpu?.eCores ?? 0) > 0 {
            tests.append(PreferencesRow(localizedString("Efficiency cores"), component: CPUeButton))
        }
        if (cpu?.pCores ?? 1) > 0 {
            tests.append(PreferencesRow(localizedString("Performance cores"), component: CPUpButton))
        }
        if (cpu?.sCores ?? 0) > 0 {
            tests.append(PreferencesRow(localizedString("Super cores"), component: CPUsButton))
        }
        if self.GPUTest != nil {
            tests.append(PreferencesRow(localizedString("GPU"), component: GPUButton))
        }
        
        #if arch(arm64)
        scrollView.stackView.addArrangedSubview(PreferencesSection(title: localizedString("Stress tests"), tests))
        #endif

        // Every section must span the scroll view's full width. The default
        // vertical stack alignment (`.centerX`) plus `PreferencesSection`'s
        // required horizontal hugging priority leaves each card at intrinsic
        // width, which is what made the settings page look narrow.
        scrollView.stackView.alignment = .width
        for view in scrollView.stackView.arrangedSubviews where view !== self.trioPanelRef {
            view.setContentHuggingPriority(.defaultLow, for: .horizontal)
            NSLayoutConstraint.activate([
                view.widthAnchor.constraint(equalTo: scrollView.stackView.widthAnchor, constant: -2*Constants.Settings.margin)
            ])
        }

        NotificationCenter.default.addObserver(self, selector: #selector(self.toggleUninstallHelperButton), name: .fanHelperState, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(self.handleRemoteState), name: .remoteState, object: nil)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    deinit {
        NotificationCenter.default.removeObserver(self, name: .fanHelperState, object: nil)
        NotificationCenter.default.removeObserver(self, name: .remoteState, object: nil)
    }
    
    internal func viewWillAppear() {
        self.startAtLoginBtn?.state = LaunchAtLogin.isEnabled ? .on : .off
        self.remoteControlBtn?.state = SystemStats.shared.control ? .on : .off
        
        self.planField?.stringValue = SystemStats.shared.plan?.rawValue.capitalized ?? "Free"
        self.setRemoteSettings(SystemStats.shared.isAuthorized)
        
        var idx = self.updateSelector?.indexOfSelectedItem ?? 0
        if let items = self.updateSelector?.menu?.items {
            for (i, item) in items.enumerated() {
                if let obj = item.representedObject as? String, obj == self.updateIntervalValue {
                    idx = i
                }
            }
        }
        self.updateSelector?.selectItem(at: idx)
    }
    
    private func informationView() -> NSView {
        let view = NSStackView()
        view.heightAnchor.constraint(equalToConstant: 220).isActive = true
        view.orientation = .vertical
        view.distribution = .fill
        view.alignment = .centerY
        view.spacing = 0
        
        let container: NSGridView = NSGridView()
        container.heightAnchor.constraint(equalToConstant: 180).isActive = true
        container.rowSpacing = 0
        container.yPlacement = .center
        container.xPlacement = .center
        
        let iconView: NSImageView = NSImageView(image: NSImage(named: NSImage.Name("Stats"))!)
        
        let statsName: NSTextField = TextView(frame: NSRect(x: 0, y: 0, width: view.frame.width, height: 22))
        statsName.alignment = .center
        statsName.font = NSFont.systemFont(ofSize: 20, weight: .regular)
        statsName.stringValue = "Stats"
        statsName.isSelectable = true
        
        let versionNumber = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as! String
        let buildNumber = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as! String
        
        let statsVersion: NSTextField = TextView(frame: NSRect(x: 0, y: 0, width: view.frame.width, height: 16))
        statsVersion.alignment = .center
        statsVersion.font = NSFont.systemFont(ofSize: 12, weight: .regular)
        statsVersion.stringValue = "\(localizedString("Version")) \(versionNumber)"
        statsVersion.isSelectable = true
        statsVersion.toolTip = "\(localizedString("Build number")) \(buildNumber)"
        
        let updateButton: NSButton = NSButton()
        updateButton.title = localizedString("Check for update")
        updateButton.bezelStyle = .rounded
        updateButton.target = self
        updateButton.action = #selector(self.updateAction)
        
        container.addRow(with: [iconView])
        container.addRow(with: [statsName])
        container.addRow(with: [statsVersion])
        container.addRow(with: [updateButton])
        
        container.row(at: 1).height = 22
        container.row(at: 2).height = 20
        container.row(at: 3).height = 30
        
        view.addArrangedSubview(container)
        
        return view
    }
    
    // MARK: - actions
    
    @objc private func updateAction() {
        updater.check(force: true, completion: { result, error in
            if error != nil {
                debug("error updater.check(): \(error!.localizedDescription)")
                return
            }
            
            guard let version: version_s = result else {
                debug("download error(): no version found")
                return
            }
            
            DispatchQueue.main.async(execute: {
                if self.updateWindow == nil {
                    let w = UpdateWindow()
                    w.onClose = { [weak self = self] in self?.updateWindow = nil }
                    self.updateWindow = w
                }
                self.updateWindow?.open(version, settingButton: true)
                return
            })
        })
    }
    
    @objc private func toggleUpdateInterval(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        Store.shared.set(key: "update-interval", value: key)
    }
    
    @objc private func toggleTemperatureUnits(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        self.temperatureUnitsValue = key
    }
    
    @objc private func toggleDock(_ sender: NSButton) {
        let state = sender.state
        Store.shared.set(key: "dockIcon", value: state == NSControl.StateValue.on)
        NSApp.updateWindows()
        if state == .off {
            NSApplication.shared.activate(ignoringOtherApps: true)
        }
    }
    
    @objc private func toggleLaunchAtLogin(_ sender: NSButton) {
        LaunchAtLogin.isEnabled = sender.state == NSControl.StateValue.on
        if !Store.shared.exist(key: "runAtLoginInitialized") {
            Store.shared.set(key: "runAtLoginInitialized", value: true)
        }
    }
    
    @objc private func toggleCombinedModules(_ sender: NSButton) {
        self.combinedModulesState = sender.state == NSControl.StateValue.on
        self.updateCombinedModulesSettings()
        NotificationCenter.default.post(name: .toggleOneView, object: nil, userInfo: nil)
    }
    
    private func updateCombinedModulesSettings() {
        self.combinedModulesView?.setRowVisibility(1, newState: self.combinedModulesState)
        self.combinedModulesView?.setRowVisibility(2, newState: self.combinedModulesState && CombinedModulesWidget.current != .icon)
        // The "Separator" row was removed; indices shifted down by one.
        for row in 3...5 {
            self.combinedModulesView?.setRowVisibility(row, newState: self.combinedModulesState && CombinedModulesWidget.current == .widgets)
        }
        self.combinedModulesView?.setRowVisibility(6, newState: self.combinedModulesState && CombinedModulesWidget.current == .widgets && self.combinedModulesAlternateDetails)
        self.combinedModulesView?.setRowVisibility(7, newState: self.combinedModulesState)
        self.combinedModulesView?.setRowVisibility(8, newState: self.combinedModulesState)

        let merged = self.combinedModulesState && self.mergeIconsState && CombinedModulesWidget.current == .widgets
        self.trioAppearanceSection?.isHidden = !merged || self.trioTab != 0
        self.trioTopSection?.isHidden = !merged || self.trioTab != 1
        self.trioRingSection?.isHidden = !merged || self.trioTab != 1
        self.trioMiddleSection?.isHidden = !merged || self.trioTab != 2
        self.trioBottomSection?.isHidden = !merged || self.trioTab != 3
        self.trioTabSelector?.select(index: self.trioTab)
        self.trioTabSelector?.isHidden = !merged
        self.trioPanelRef?.isHidden = !merged
        self.trioStrokeStrip?.select(value: self.trioRingStroke)
        self.trioBottomStyleStrip?.select(value: self.trioBottomStyle)
        // Outside the widgets mode the menu bar is a single summary icon, so
        // merged details is mandatory: turn it on and grey the switch out.
        let widgetsMode = CombinedModulesWidget.current == .widgets
        if !widgetsMode && !self.combinedModulesPopup {
            self.combinedModulesPopup = true
            self.combinedPopupSwitch?.state = .on
            NotificationCenter.default.post(name: .combinedModulesPopup, object: nil, userInfo: nil)
        }
        self.combinedPopupSwitch?.isEnabled = widgetsMode
        self.combinedPopupSwitch?.alphaValue = widgetsMode ? 1 : 0.45
        // The preview strip lives above these switches: it must follow every
        // one of them, including the master toggle and the menu-bar mode.
        self.moduleSelector.rebuild()
    }
    
    /// Whether either arc mirrors a Bluetooth device (the manual picker and the
    /// low-battery threshold only make sense then).
    private static func isBluetoothSource(_ key: String) -> Bool {
        key == "bluetooth" || key == "airpods"
    }
    private var trioArcUsesBluetooth: Bool {
        Self.isBluetoothSource(self.trioRingSource)
            || (self.trioRingLayout == "dual" && Self.isBluetoothSource(self.trioRingSecondary))
    }

    /// Device name + level pairs for the picker. Keeping the two apart lets the
    /// menu right-align the percentage instead of appending it to the name.
    private var trioBluetoothDeviceRows: [(key: String, name: String, level: String?, symbol: String?)] {
        let devices = BluetoothBatteryMonitor.shared.snapshot.devices
        guard !devices.isEmpty else {
            return [(key: "", name: localizedString("No connected devices"), level: nil, symbol: nil)]
        }
        return devices.map { device in
            (key: device.address, name: device.name,
             level: device.level.map { "\(Int(($0 * 100).rounded()))%" },
             symbol: device.symbol)
        }
    }

    /// Whether the ring currently draws the Mac's battery (single arc, or
    /// either side of the dual layout).
    private var trioArcUsesBattery: Bool {
        if self.trioRingLayout == "dual" {
            return self.trioRingSource == "battery" || self.trioRingSecondary == "battery"
        }
        return self.trioRingSource == "battery"
    }

    /// Rebuilds the top-indicator and arc cards for the current choices,
    /// following Trio's order: 顶部标识 (what sits in the gap, which reading it
    /// prints, its size), then 圆弧 (visibility, layout, per-side content, gap
    /// behaviour, colours).
    private func rebuildTrioRingSections() {
        guard let top = self.trioTopSection, let arc = self.trioRingSection else { return }
        top.reset()
        arc.reset()

        // A top battery percentage hides whenever any other battery indicator
        // is present. The top charging indicator only competes with the centre.
        let topIsBattery = self.trioTopContent == "battery"
        let topValueDuplicates = topIsBattery && (
            self.trioRingSource == "battery" || self.trioRingSecondary == "battery" ||
            self.trioBottomSource == "battery" || self.trioCenterSource == "battery"
        )
        let valueHint = topValueDuplicates ? " \(localizedString("Top marker duplicated description"))" : ""
        let chargingHint = self.trioCenterSource == "battery" ? " \(localizedString("Top charging hidden by center description"))" : ""

        top.add(TrioSettingsRow(
            title: localizedString("Top indicator"),
            subtitle: localizedString("Top indicator description"),
            control: self.trioSelect(action: #selector(self.toggleTrioTopMarker), items: self.topMarkerItems, selected: self.trioTopMarker)
        ))
        if self.trioTopMarker == "value" {
            top.add(TrioSettingsRow(
                title: localizedString("Top marker"),
                subtitle: localizedString("Top marker description") + valueHint,
                control: self.trioSelect(action: #selector(self.toggleTrioTopContent), items: self.topContentItems, selected: self.trioTopContent)
            ))
        }
        if self.trioTopMarker == "charging" {
            // Automatic by default (plug on mains-only Macs, bolt on battery
            // Macs); bolt / plug / hidden stay available as manual overrides.
            top.add(TrioSettingsRow(
                title: localizedString("Top icon"),
                subtitle: localizedString("Top icon description") + chargingHint,
                control: self.trioSelect(action: #selector(self.toggleTrioChargingMarker), items: self.chargingMarkerItems, selected: self.trioChargingMarker)
            ))
        }
        if self.trioTopMarker != "hidden" {
            let topScale = TrioSliderControl(
                value: self.trioTopScale, min: 100, max: 180,
                format: { "\($0)%" }, target: self, action: #selector(self.toggleTrioTopScale(_:))
            )
            self.trioTopScaleSlider = topScale
            top.add(TrioSettingsRow(
                title: localizedString("Top marker scale"),
                subtitle: localizedString("Top marker scale description"),
                control: topScale
            ))
        }
        if self.trioTopMarker != "hidden" {
            // The gap split belongs to the battery marker, so it lives here
            // rather than among the arc options.
            top.add(TrioSettingsRow(
                title: localizedString("Split gap progress"),
                subtitle: localizedString("Split gap progress description"),
                control: self.switchView(action: #selector(self.toggleTrioSplitGap), state: self.trioSplitGap)
            ))
        }
        arc.add(TrioSettingsRow(
            title: localizedString("Show arc"),
            subtitle: localizedString("Show arc description"),
            control: self.switchView(action: #selector(self.toggleTrioRingEnabled), state: self.trioRingEnabled)
        ))
        guard self.trioRingEnabled else { return }

        arc.add(TrioSettingsRow(
            title: localizedString("Arc layout"),
            subtitle: localizedString("Arc layout description"),
            control: self.trioSelect(action: #selector(self.toggleTrioRingLayout), items: self.ringLayoutItems, selected: self.trioRingLayout)
        ))
        let sourceRow = { (title: String, description: String, action: Selector, selected: String) in
            TrioSettingsRow(
                title: localizedString(title),
                subtitle: localizedString(description),
                control: self.trioSelect(action: action, items: self.arcMetricItems, selected: selected)
            )
        }
        if self.trioRingLayout == "dual" {
            arc.add(sourceRow("Left arc content", "Left arc content description", #selector(self.toggleTrioRingSource), self.trioRingSource))
            arc.add(sourceRow("Right arc content", "Right arc content description", #selector(self.toggleTrioRingSecondary), self.trioRingSecondary))
        } else {
            arc.add(sourceRow("Arc content", "Arc content description", #selector(self.toggleTrioRingSource), self.trioRingSource))
        }
        // Battery-only and Bluetooth-only options are independent: dual arcs
        // can both read a Bluetooth device, so an early `return` here used to
        // hide the device picker entirely.
        if self.trioArcUsesBattery {
            arc.add(TrioSettingsRow(
                title: localizedString("Monochrome while charging"),
                subtitle: localizedString("Monochrome while charging description"),
                control: self.switchView(action: #selector(self.toggleTrioMonochromeCharging), state: self.trioMonochromeCharging)
            ))
            arc.add(TrioSettingsRow(
                title: localizedString("Status colors"),
                subtitle: localizedString("Status colors description"),
                control: self.switchView(action: #selector(self.toggleTrioStatusColors), state: self.trioStatusColors)
            ))
            if self.trioStatusColors {
                let critical = TrioSliderControl(
                    value: self.trioCriticalThreshold, min: 5, max: 50,
                    format: { "\($0)%" }, target: self, action: #selector(self.toggleTrioCriticalThreshold(_:))
                )
                self.trioCriticalSlider = critical
                arc.add(TrioSettingsRow(
                    title: localizedString("Critical threshold"),
                    subtitle: localizedString("Critical threshold description"),
                    control: critical
                ))
            }
        }
        if self.trioArcUsesBluetooth {
            let leftIsBluetooth = Self.isBluetoothSource(self.trioRingSource)
            let rightIsBluetooth = self.trioRingLayout == "dual" && Self.isBluetoothSource(self.trioRingSecondary)
            if leftIsBluetooth {
                arc.add(TrioSettingsRow(
                    title: localizedString(rightIsBluetooth ? "Left arc device" : "Select device"),
                    subtitle: localizedString(rightIsBluetooth ? "Left arc device description" : "Select device description"),
                    control: self.trioDeviceSelect(
                        action: #selector(self.toggleTrioBluetoothDevice),
                        items: self.trioBluetoothDeviceRows,
                        selected: Store.shared.string(key: "TrioArc_bluetoothDevice", defaultValue: "")
                    )
                ))
            }
            if rightIsBluetooth {
                arc.add(TrioSettingsRow(
                    title: localizedString("Right arc device"),
                    subtitle: localizedString("Right arc device description"),
                    control: self.trioDeviceSelect(
                        action: #selector(self.toggleTrioBluetoothDeviceSecondary),
                        items: self.trioBluetoothDeviceRows,
                        selected: Store.shared.string(key: "TrioArc_bluetoothDeviceSecondary", defaultValue: "")
                    )
                ))
            }
            let deviceThreshold = TrioSliderControl(
                value: self.trioBluetoothThreshold, min: 5, max: 50,
                format: { "\($0)%" }, target: self, action: #selector(self.toggleTrioBluetoothThreshold(_:))
            )
            self.trioBluetoothThresholdSlider = deviceThreshold
            arc.add(TrioSettingsRow(
                title: localizedString("Device low battery threshold"),
                subtitle: localizedString("Device low battery threshold description"),
                control: deviceThreshold
            ))
        }

        if let middle = self.trioMiddleSection, let sizeSlider = self.trioCenterSizeSlider {
            middle.reset()
            middle.add(TrioSettingsRow(
                title: localizedString("Middle icon"),
                subtitle: localizedString("Middle icon description"),
                control: self.trioSelect(action: #selector(self.toggleTrioCenterSource), items: self.centerSourceItems, selected: self.trioCenterSource)
            ))
            if self.trioCenterSource == "bluetooth" {
                middle.add(TrioSettingsRow(
                    title: localizedString("Center bluetooth device"),
                    subtitle: localizedString("Center bluetooth device description"),
                    control: self.trioDeviceSelect(
                        action: #selector(self.toggleTrioCenterBluetoothDevice),
                        items: self.trioBluetoothDeviceRows,
                        selected: Store.shared.string(key: "TrioArc_centerBluetoothDevice", defaultValue: "")
                    )
                ))
            }
            if self.trioCenterSource == "battery" {
                middle.add(TrioSettingsRow(
                    title: localizedString("Battery charging icon"),
                    subtitle: localizedString("Battery charging icon description"),
                    control: self.trioSelect(
                        action: #selector(self.toggleTrioCenterBatteryChargingIcon),
                        items: self.centerBatteryChargingIconItems,
                        selected: self.trioCenterBatteryChargingIcon
                    )
                ))
            }
            middle.add(TrioSettingsRow(
                title: localizedString("Middle icon size"),
                subtitle: localizedString("Middle icon size description"),
                control: sizeSlider
            ))
        }
    }

    @objc private func toggleCombinedModulesWidget(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String, let widget = CombinedModulesWidget(rawValue: key) else { return }
        CombinedModulesWidget.current = widget
        self.updateCombinedModulesSettings()
        self.moduleSelector.rebuild()
        NotificationCenter.default.post(name: .moduleRearrange, object: nil, userInfo: nil)
    }
    
    @objc private func toggleCombinedModulesSpacing(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        self.combinedModulesSpacing = key
        NotificationCenter.default.post(name: .moduleRearrange, object: nil, userInfo: nil)
    }
    
    @objc private func toggleCombinedModulesPopup(_ sender: NSButton) {
        self.combinedModulesPopup = sender.state == NSControl.StateValue.on
        NotificationCenter.default.post(name: .combinedModulesPopup, object: nil, userInfo: nil)
    }
    
    @objc private func toggleCombinedModulesAlternateDetails(_ sender: NSButton) {
        self.combinedModulesAlternateDetails = sender.state == NSControl.StateValue.on
        self.updateCombinedModulesSettings()
    }

    @objc private func toggleMergeComponents(_ sender: NSButton) {
        self.mergeComponentsState = sender.state == .on
        self.moduleSelector.rebuild()
        NotificationCenter.default.post(name: .moduleRearrange, object: nil, userInfo: nil)
    }

    @objc private func toggleMergeIcons(_ sender: NSButton) {
        self.mergeIconsState = sender.state == .on
        self.updateCombinedModulesSettings()
        self.moduleSelector.rebuild()
        NotificationCenter.default.post(name: .moduleRearrange, object: nil, userInfo: nil)
    }

    /// Renders a tiny real Trio icon for picture option previews, so the
    /// selector shows exactly what the renderer will draw.
    private func trioPreview(stroke: Double, style: String) -> NSImage? {
        var input = TrioIconSceneInputs()
        input.size = 26
        input.scale = 2
        input.batteryLevel = 0.68
        input.batteryPresent = true
        input.topMarker = "value"
        input.strokeScale = stroke
        input.footerStyle = style
        input.footerValue = 0.6
        return TrioIconBridge.render(input)
    }

    @objc private func selectTrioArcTab(_ sender: NSButton) {
        self.trioTab = sender.tag
        self.updateCombinedModulesSettings()
    }

    private func applyTrioSelection(_ sender: NSMenuItem, setter: (String) -> Void) {
        guard let key = sender.representedObject as? String else { return }
        setter(key)
        NotificationCenter.default.post(name: .moduleRearrange, object: nil, userInfo: nil)
    }

    @objc private func toggleTrioRingSource(_ sender: NSMenuItem) {
        self.applyTrioSelection(sender) { self.setTrio("ringSource", $0) }
        self.rebuildTrioRingSections()
    }
    @objc private func toggleTrioTopMarker(_ sender: NSMenuItem) {
        self.applyTrioSelection(sender) { self.setTrio("topMarker", $0) }
        self.rebuildTrioRingSections()
    }
    @objc private func toggleTrioTopContent(_ sender: NSMenuItem) {
        self.applyTrioSelection(sender) { self.setTrio("topContent", $0) }
    }
    @objc private func toggleTrioChargingMarker(_ sender: NSMenuItem) {
        self.applyTrioSelection(sender) { self.setTrio("chargingMarker", $0) }
    }
    @objc private func toggleTrioMonochromeCharging(_ sender: NSSwitch) {
        self.setTrio("monochromeCharging", sender.state == .on)
    }
    @objc private func toggleTrioRingLayout(_ sender: NSMenuItem) {
        self.applyTrioSelection(sender) { self.setTrio("ringLayout", $0) }
        self.rebuildTrioRingSections()
    }
    @objc private func toggleTrioRingSecondary(_ sender: NSMenuItem) {
        self.applyTrioSelection(sender) { self.setTrio("ringSecondary", $0) }
        self.rebuildTrioRingSections()
    }
    @objc private func toggleTrioRingEnabled(_ sender: NSSwitch) {
        self.setTrio("ringEnabled", sender.state == .on)
        self.rebuildTrioRingSections()
    }
    @objc private func toggleTrioCenterSource(_ sender: NSMenuItem) {
        self.applyTrioSelection(sender) { self.setTrio("centerSource", $0) }
        self.rebuildTrioRingSections()
    }
    @objc private func toggleTrioCenterBatteryChargingIcon(_ sender: NSMenuItem) {
        self.applyTrioSelection(sender) { self.setTrio("centerBatteryChargingIcon", $0) }
        self.rebuildTrioRingSections()
    }
    @objc private func toggleTrioBottomSource(_ sender: NSMenuItem) {
        self.applyTrioSelection(sender) { self.setTrio("bottomSource", $0) }
        // The bottom arc's battery source can make the top battery marker
        // redundant, so refresh the top-section hint.
        self.rebuildTrioRingSections()
    }
    @objc private func toggleTrioSplitGap(_ sender: NSButton) {
        self.setTrio("splitGap", sender.state == .on)
    }
    @objc private func toggleTrioBluetoothDevice(_ sender: NSMenuItem) {
        guard let address = sender.representedObject as? String else { return }
        Store.shared.set(key: "TrioArc_bluetoothDevice", value: address)
        NotificationCenter.default.post(name: .moduleRearrange, object: nil, userInfo: nil)
    }
    @objc private func toggleTrioBluetoothDeviceSecondary(_ sender: NSMenuItem) {
        guard let address = sender.representedObject as? String else { return }
        Store.shared.set(key: "TrioArc_bluetoothDeviceSecondary", value: address)
        NotificationCenter.default.post(name: .moduleRearrange, object: nil, userInfo: nil)
    }
    @objc private func toggleTrioCenterBluetoothDevice(_ sender: NSMenuItem) {
        guard let address = sender.representedObject as? String else { return }
        Store.shared.set(key: "TrioArc_centerBluetoothDevice", value: address)
        NotificationCenter.default.post(name: .moduleRearrange, object: nil, userInfo: nil)
    }
    @objc private func toggleTrioBluetoothThreshold(_ sender: NSSlider) {
        let value = Int(sender.intValue)
        self.trioBluetoothThresholdSlider?.update(value)
        self.setTrio("bluetoothThreshold", value)
    }
    @objc private func toggleTrioStatusColors(_ sender: NSButton) {
        self.setTrio("statusColors", sender.state == .on)
        self.rebuildTrioRingSections()
    }
    @objc private func toggleTrioTopScale(_ sender: NSSlider) {
        let value = Int(sender.intValue)
        self.trioTopScaleSlider?.update(value)
        self.setTrio("topScale", value)
    }
    @objc private func toggleTrioCenterSize(_ sender: NSSlider) {
        let value = Int(sender.intValue)
        self.trioCenterSizeSlider?.update(value)
        self.setTrio("centerSize", value)
    }
    @objc private func toggleTrioCriticalThreshold(_ sender: NSSlider) {
        let value = Int(sender.intValue)
        self.trioCriticalSlider?.update(value)
        self.setTrio("criticalThreshold", value)
    }
    @objc private func toggleTrioIconSize(_ sender: NSSlider) {
        let value = Int(sender.intValue)
        self.trioIconSizeSlider?.update(value)
        self.setTrio("iconSize", value)
    }
    @objc private func toggleTrioRingStroke(_ sender: NSButton) {
        guard self.trioStrokeStrip?.cards.indices.contains(sender.tag) == true else { return }
        let value = self.trioStrokeStrip!.cards[sender.tag].value
        self.setTrio("ringStroke", value)
        self.trioStrokeStrip?.select(value: value)
    }
    @objc private func toggleTrioBottomStyle(_ sender: NSButton) {
        guard self.trioBottomStyleStrip?.cards.indices.contains(sender.tag) == true else { return }
        let value = self.trioBottomStyleStrip!.cards[sender.tag].value
        self.setTrio("bottomStyle", value)
        self.trioBottomStyleStrip?.select(value: value)
    }
    
    private func setCombinedModulesModifierKeys(_ binding: [UInt16]) {
        self.combinedModulesModifierKeys = binding
    }
    
    @objc private func toggleMenuBarPosition(_ sender: NSButton) {
        self.keepMenuBarPosition = sender.state == NSControl.StateValue.on
    }
    
    @objc private func importSettings() {
        let panel = NSOpenPanel()
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.modalPanelWindow)))
        panel.begin { (result) in
            guard result.rawValue == NSApplication.ModalResponse.OK.rawValue else { return }
            if let url = panel.url {
                Store.shared.import(from: url)
            }
        }
    }
    
    @objc private func exportSettings() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Stats.plist"
        panel.showsTagField = false
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.modalPanelWindow)))
        panel.begin { (result) in
            guard result.rawValue == NSApplication.ModalResponse.OK.rawValue else { return }
            if let url = panel.url {
                Store.shared.export(to: url)
            }
        }
    }
    
    @objc private func resetSettings() {
        let alert = NSAlert()
        alert.messageText = localizedString("Reset settings")
        alert.informativeText = localizedString("Reset settings text")
        alert.alertStyle = .warning
        alert.addButton(withTitle: localizedString("Yes"))
        alert.addButton(withTitle: localizedString("No"))
        
        if alert.runModal() == .alertFirstButtonReturn {
            Store.shared.reset()
            restartApp(self)
        }
    }
    
    @objc private func toggleUninstallHelperButton(_ notification: Notification) {
        guard let state = notification.userInfo?["state"] as? Bool, let v = self.fanHelperView else {
            return
        }
        v.isHidden = !state
    }
    
    @objc private func uninstallHelper(_ sender: NSButton) {
        sender.isEnabled = false
        sender.title = localizedString("Uninstalling…")
        var cancelled = false
        SMCHelper.shared.uninstall(confirmRemoval: {
            guard #available(macOS 13, *) else { return false }
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = localizedString("Could not confirm automatic fan control")
            alert.informativeText = localizedString("Fans may still be in manual mode. Remove the fan helper anyway?")
            alert.addButton(withTitle: localizedString("Cancel"))
            alert.addButton(withTitle: localizedString("Uninstall"))
            cancelled = alert.runModal() != .alertSecondButtonReturn
            return !cancelled
        }, completion: { success in
            sender.title = localizedString("Uninstall")
            sender.isEnabled = true
            if !success && !cancelled {
                showAlert(localizedString("Could not uninstall fan helper"), nil, .warning)
            }
        })
    }
    
    @objc private func toggleCPUeStressTest() {
        if self.CPUeTest.isRunning {
            self.CPUeTest.stop()
            self.CPUeButton?.title = localizedString("Run")
        } else {
            self.CPUeTest.start()
            self.CPUeButton?.title = localizedString("Stop")
        }
    }
    
    @objc private func toggleCPUpStressTest() {
        if self.CPUpTest.isRunning {
            self.CPUpTest.stop()
            self.CPUpButton?.title = localizedString("Run")
        } else {
            self.CPUpTest.start()
            self.CPUpButton?.title = localizedString("Stop")
        }
    }
    
    @objc private func toggleCPUsStressTest() {
        if self.CPUsTest.isRunning {
            self.CPUsTest.stop()
            self.CPUsButton?.title = localizedString("Run")
        } else {
            self.CPUsTest.start()
            self.CPUsButton?.title = localizedString("Stop")
        }
    }
    
    @objc private func toggleGPUStressTest() {
        guard let test = self.GPUTest else { return }
        
        if test.isRunning {
            test.stop()
            self.GPUButton?.title = localizedString("Run")
        } else {
            test.start()
            self.GPUButton?.title = localizedString("Stop")
        }
    }
    
    @objc private func toggleRemoteMonitoringState(_ sender: NSButton) {
        SystemStats.shared.monitoring = sender.state == NSControl.StateValue.on
        self.remoteView?.setRowVisibility("monitoring_modules", newState: SystemStats.shared.monitoring)
    }
    @objc private func selectRemoteMonitoringModules(_ sender: NSButton) {
        let supported = [ModuleType.CPU, .GPU, .RAM, .disk, .sensors, .network, .battery].map { $0.stringValue }
        let list = modules.filter { $0.available && $0.enabled && supported.contains($0.name) }
        let menu = NSMenu()
        menu.autoenablesItems = false
        
        list.forEach { module in
            let item = NSMenuItem(title: localizedString(module.name), action: #selector(self.toggleRemoteMonitoringModule), keyEquivalent: "")
            item.target = self
            item.representedObject = module.name
            item.state = SystemStats.shared.isMonitoringEnabled(for: module.name) ? .on : .off
            menu.addItem(item)
        }
        if list.isEmpty {
            let item = NSMenuItem(title: localizedString("None"), action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }
        
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height), in: sender)
    }
    @objc private func toggleRemoteMonitoringModule(_ sender: NSMenuItem) {
        guard let module = sender.representedObject as? String else { return }
        let enabled = sender.state != .on
        SystemStats.shared.setMonitoring(enabled, for: module)
        sender.state = enabled ? .on : .off
    }
    @objc private func toggleRemoteControlState(_ sender: NSButton) {
        if sender.state == .on {
            let alert = NSAlert()
            alert.messageText = localizedString("Warning")
            alert.informativeText = localizedString("It is not recommended to enable remote control unless you know what you are doing.")
            alert.alertStyle = .warning
            alert.addButton(withTitle: localizedString("Enable"))
            alert.addButton(withTitle: localizedString("Cancel"))
            let response = alert.runModal()
            if response == .alertFirstButtonReturn {
                SystemStats.shared.control = true
            } else {
                sender.state = .off
            }
        } else {
            SystemStats.shared.control = false
        }
    }
    @objc private func toggleRemoteUpdateState(_ sender: NSButton) {
        SystemStats.shared.update = sender.state == NSControl.StateValue.on
    }
    
    @objc private func handleRemoteState(_ notification: Notification) {
        guard let auth = notification.userInfo?["auth"] as? Bool else { return }
        self.setRemoteSettings(auth)
    }
    
    @objc private func loginToRemote() {
        SystemStats.shared.login()
    }
    
    @objc private func logoutFromRemote() {
        SystemStats.shared.logout()
    }
    
    @objc private func deregisterFromRemote() {
        let alert = NSAlert()
        alert.messageText = localizedString("Deregister")
        alert.informativeText = localizedString("Deregister text")
        alert.alertStyle = .warning
        alert.addButton(withTitle: localizedString("Yes"))
        alert.addButton(withTitle: localizedString("No"))
        
        if alert.runModal() == .alertFirstButtonReturn {
            SystemStats.shared.deregister()
        }
    }
    
    private func setRemoteSettings(_ auth: Bool) {
        DispatchQueue.main.async {
            for row in 1...8 {
                self.remoteView?.setRowVisibility(row, newState: auth)
            }
            self.remoteView?.setRowVisibility(0, newState: !auth)
            self.remoteView?.setRowVisibility("monitoring_modules", newState: auth && SystemStats.shared.monitoring)
        }
    }
    
    @objc private func toggleSystemWidgetsUpdatesState(_ sender: NSButton) {
        self.systemWidgetsUpdatesState = sender.state == NSControl.StateValue.on
    }
}

private class ModuleSelectorView: NSStackView {
    private let background = NSVisualEffectView(frame: .zero)
    private var widthConstraint: NSLayoutConstraint! = nil

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 0, height: Constants.Widget.height + (Constants.Settings.margin*2)))
        
        self.translatesAutoresizingMaskIntoConstraints = false
        self.edgeInsets = NSEdgeInsets(
            top: Constants.Settings.margin,
            left: Constants.Settings.margin,
            bottom: Constants.Settings.margin,
            right: Constants.Settings.margin
        )
        self.spacing = Constants.Settings.margin
        
        self.background.blendingMode = .withinWindow
        self.background.material = .contentBackground
        self.background.state = .active
        self.background.wantsLayer = true
        self.background.layer?.cornerRadius = 5
        self.addSubview(self.background, positioned: .below, relativeTo: .none)
        self.widthConstraint = self.widthAnchor.constraint(equalToConstant: 20)
        self.widthConstraint.isActive = true
        self.heightAnchor.constraint(equalToConstant: self.frame.height).isActive = true
        self.rebuild()
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// The strip is a preview of the menu bar, so it must reflect the merge
    /// switches instead of always showing every module's original icon.
    fileprivate func rebuild() {
        self.arrangedSubviews.forEach { $0.removeFromSuperview() }

        let widgetsMode = CombinedModulesWidget.current == .widgets
        let combined = Store.shared.bool(key: "CombinedModules", defaultValue: false)
        let mergeIcons = combined && widgetsMode && Store.shared.bool(key: "CombinedModules_mergeIcons", defaultValue: true)
        let mergeComponents = combined && widgetsMode && Store.shared.bool(key: "CombinedModules_mergeComponents", defaultValue: true)
        let iconModules = ["Battery", "Network", "Bluetooth", "Audio"]
        let numericModules = ["CPU", "GPU", "RAM", "Disk"]

        var addedIcons = false
        var addedNumbers = false
        var w = self.spacing
        for m in modules.filter({ $0.available }).sorted(by: { $0.combinedPosition < $1.combinedPosition }) {
            if mergeIcons && iconModules.contains(m.name) {
                if !addedIcons {
                    let view = ModulePreview(id: "Trio merged icons", icon: Self.mergedIconPreview())
                    self.addArrangedSubview(view)
                    w += view.frame.width + self.spacing
                    addedIcons = true
                }
                continue
            }
            if mergeComponents && numericModules.contains(m.name) {
                if !addedNumbers && !m.menuBar.activeWidgets.isEmpty {
                    let title = m.name == "Disk" ? "SSD" : m.name
                    let view = CompactMetricsPreview(title: title)
                    self.addArrangedSubview(view)
                    w += view.frame.width + self.spacing
                    addedNumbers = true
                }
                continue
            }
            let view = ModulePreview(id: m.name, icon: m.config.icon)
            self.addArrangedSubview(view)
            w += view.frame.width + self.spacing
        }

        w = max(20, w)
        self.setFrameSize(NSSize(width: w, height: self.frame.height))
        self.background.setFrameSize(NSSize(width: w, height: self.frame.height))
        self.widthConstraint.constant = w
    }

    private static func mergedIconPreview() -> NSImage? {
        var input = TrioIconSceneInputs()
        input.size = 24
        input.scale = 2
        input.batteryLevel = 0.72
        input.batteryPresent = true
        input.topMarker = "value"
        input.topContent = "battery"
        input.footerValue = 0.6
        return TrioIconBridge.render(input)
    }
    
    override func mouseDown(with event: NSEvent) {
        let location = self.convert(event.locationInWindow, from: nil)
        guard let targetIdx = self.views.firstIndex(where: { $0.hitTest(location) != nil }),
              let window = self.window, self.views[targetIdx].identifier != nil else {
            super.mouseDragged(with: event)
            return
        }
        
        let view = self.views[targetIdx]
        let copy = ViewCopy(view)
        copy.zPosition = 2
        copy.transform = CATransform3DMakeScale(0.9, 0.9, 1)
        
        // hide the original view, show the copy
        view.subviews.forEach({ $0.isHidden = true })
        self.layer?.addSublayer(copy)
        
        // hide the copy view, show the original
        defer {
            copy.removeFromSuperlayer()
            view.subviews.forEach({ $0.isHidden = false })
        }
        
        var newIdx = -1
        let originCenter = view.frame.midX
        let originX = view.frame.origin.x
        let p0 = self.convert(event.locationInWindow, from: nil).x
        
        window.trackEvents(matching: [.leftMouseDragged, .leftMouseUp], timeout: 1e6, mode: .eventTracking) { event, stop in
            guard let event = event else {
                stop.pointee = true
                return
            }
            
            if event.type == .leftMouseDragged {
                let p1 = self.convert(event.locationInWindow, from: nil).x
                let diff = p1 - p0
                
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                copy.frame.origin.x = originX + diff
                CATransaction.commit()
                
                let reordered = self.views.map{
                    (view: $0, x: $0 !== view ? $0.frame.midX : originCenter + diff)
                }.sorted{ $0.x < $1.x }.map { $0.view }
                
                guard let nextIndex = reordered.firstIndex(of: view),
                      let prevIndex = self.views.firstIndex(of: view) else {
                    stop.pointee = true
                    return
                }
                
                if nextIndex != prevIndex {
                    newIdx = nextIndex
                    view.removeFromSuperviewWithoutNeedingDisplay()
                    self.insertArrangedSubview(view, at: newIdx)
                    self.layoutSubtreeIfNeeded()
                    
                    for (i, v) in self.views(in: .leading).compactMap({$0 as? ModulePreview}).enumerated() {
                        if let m = modules.first(where: { $0.name == v.identifier?.rawValue }) {
                            m.combinedPosition = i
                        }
                    }
                }
            } else {
                if newIdx != -1, let view = self.views[newIdx] as? ModulePreview, let id = view.identifier?.rawValue {
                    NotificationCenter.default.post(name: .moduleRearrange, object: nil, userInfo: ["id": id])
                }
                view.mouseUp(with: event)
                stop.pointee = true
            }
        }
    }
}

/// Two-line stand-in for the merged CPU/GPU/RAM/SSD readout, using the same
/// footprint as a normal module icon so the preview strip stays aligned.
private final class CompactMetricsPreview: NSStackView {
    init(title: String) {
        let width = Constants.Widget.height + (Constants.Widget.spacing * 2)
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: Constants.Widget.height))
        self.orientation = .vertical
        self.alignment = .centerX
        self.distribution = .fillEqually
        self.spacing = 0
        self.wantsLayer = true
        self.layer?.cornerRadius = 2
        self.layer?.borderWidth = 1
        self.layer?.borderColor = NSColor(red: 221/255, green: 221/255, blue: 221/255, alpha: 1).cgColor
        self.layer?.backgroundColor = NSColor.white.cgColor

        let name = NSTextField(labelWithString: title)
        name.font = NSFont.systemFont(ofSize: 7, weight: .medium)
        name.alignment = .center
        name.textColor = .secondaryLabelColor
        let value = NSTextField(labelWithString: "42")
        value.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        value.alignment = .center
        value.textColor = .labelColor
        self.addArrangedSubview(name)
        self.addArrangedSubview(value)

        self.widthAnchor.constraint(equalToConstant: width).isActive = true
        self.heightAnchor.constraint(equalToConstant: Constants.Widget.height).isActive = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

private class ModulePreview: NSStackView {
    private let imageView: NSImageView
    
    fileprivate init(id: String, icon: NSImage?) {
        self.imageView = NSImageView(frame: NSRect(origin: .zero, size: NSSize(width: Constants.Widget.height, height: Constants.Widget.height)))
        
        let size: CGSize = CGSize(width: Constants.Widget.height + (Constants.Widget.spacing * 2), height: Constants.Widget.height)
        super.init(frame: NSRect(x: 0, y: 0, width: size.width, height: size.height))
        
        self.wantsLayer = true
        self.layer?.cornerRadius = 2
        self.layer?.borderColor = NSColor(red: 221/255, green: 221/255, blue: 221/255, alpha: 1).cgColor
        self.layer?.borderWidth = 1
        self.layer?.backgroundColor = NSColor.white.cgColor
        
        self.identifier = NSUserInterfaceItemIdentifier(rawValue: id)
        self.setAccessibilityElement(true)
        self.toolTip = id
        
        self.orientation = .vertical
        self.distribution = .fill
        self.alignment = .centerY
        self.spacing = 0
        
        self.imageView.image = icon
        self.imageView.contentTintColor = self.isDarkMode ? .textBackgroundColor : .textColor
        
        self.addArrangedSubview(self.imageView)
        
        self.addTrackingArea(NSTrackingArea(
            rect: NSRect(x: 0, y: 0, width: size.width, height: size.height),
            options: [NSTrackingArea.Options.activeAlways, NSTrackingArea.Options.mouseEnteredAndExited, NSTrackingArea.Options.activeInActiveApp],
            owner: self,
            userInfo: nil
        ))
        
        NSLayoutConstraint.activate([
            self.widthAnchor.constraint(equalToConstant: size.width),
            self.heightAnchor.constraint(equalToConstant: size.height)
        ])
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override func updateLayer() {
        self.imageView.contentTintColor = self.isDarkMode ? .textBackgroundColor : .textColor
    }
    
    override func mouseEntered(with: NSEvent) {
        NSCursor.pointingHand.set()
    }
    
    override func mouseExited(with: NSEvent) {
        NSCursor.arrow.set()
    }
}
