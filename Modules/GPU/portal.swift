//
//  portal.swift
//  GPU
//
//  Created by Serhiy Mytrovtsiy on 18/02/2023
//  Using Swift 5.0
//  Running on macOS 13.2
//
//  Copyright © 2023 Serhiy Mytrovtsiy. All rights reserved.
//

import Cocoa
import Kit

public class Portal: PortalWrapper {
    private var circle: PieChartView = PieChartView(drawValue: true)
    private var historyChart: LineChartView? = nil

    private var usageField: NSTextField? = nil
    private var renderField: NSTextField? = nil
    private var tilerField: NSTextField? = nil
    private var aneField: NSTextField? = nil
    private var fpsField: NSTextField? = nil

    private var initialized: Bool = false

    public override func load() {
        // Same structure as the CPU portal: a horizontal row with the ring and
        // the five readings on top, and the utilization history chart below it.
        // The portal height is 120 (like CPU) so the chart has real space.
        self.body.orientation = .vertical
        self.body.distribution = .fill

        let container = NSStackView()
        container.orientation = .horizontal
        container.distribution = .fillEqually
        container.spacing = Constants.Popup.spacing*2

        container.addArrangedSubview(self.circleView())
        container.addArrangedSubview(self.detailsView())
        self.body.addArrangedSubview(container)

        let chart = LineChartView(scale: .none, fixedScale: 1)
        chart.toolTip = localizedString("GPU utilization")
        self.historyChart = chart
        self.body.addArrangedSubview(chart)
    }

    private func circleView() -> NSView {
        let view = NSStackView()

        view.heightAnchor.constraint(equalToConstant: 80).isActive = true
        view.edgeInsets = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)

        view.addArrangedSubview(self.circle)

        return view
    }

    private func detailsView() -> NSView {
        let view = NSStackView()
        view.orientation = .vertical
        view.distribution = .fillEqually
        view.spacing = 2

        (_, self.usageField, _) = portalRow(view, title: "\(localizedString("Usage")):")
        (_, self.renderField, _) = portalRow(view, title: "Render:")
        (_, self.tilerField, _) = portalRow(view, title: "Tiler:")
        (_, self.aneField, _) = portalRow(view, title: "ANE:")
        (_, self.fpsField, _) = portalRow(view, title: "FPS:")

        return view
    }

    internal func callback(_ value: GPU_Info) {
        DispatchQueue.main.async(execute: {
            // The combined panel embeds this portal with no window, so the old
            // window visibility gate froze it after the first update.
            if let usage = value.utilization {
                self.usageField?.stringValue = "\(Int(usage*100))%"
                self.circle.toolTip = "\(localizedString("GPU utilization")): \(Int(usage*100))%"
                self.circle.setValue(usage)
                self.historyChart?.addValue(usage * 100)
                // the embedded chart has no window, so addValue skips its own
                // redraw; ask it to draw explicitly
                self.historyChart?.display()
            }
            self.renderField?.stringValue = value.renderUtilization.map { "\(Int($0*100))%" } ?? "n/a"
            self.tilerField?.stringValue = value.tilerUtilization.map { "\(Int($0*100))%" } ?? "n/a"
            self.aneField?.stringValue = value.aneUtilization.map { "\(Int($0*100))%" } ?? "n/a"
            self.fpsField?.stringValue = value.fps.map { "\(Int($0.rounded()))" } ?? "n/a"

            self.initialized = true
        })
    }
}
