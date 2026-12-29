//
//  MonitorNativeShared.swift
//  MachineStatusView
//
//  Shared CoreGraphics renderers and formatting helpers used by both the
//  pure AppKit (`MonitorNativeMac`) and pure UIKit (`MonitorNativeIOS`)
//  monitor cards, with zero `SwiftUI` imports.
//

import CoreGraphics
import Foundation
import MachineStatus
import TamioDesign

enum MonitorNativeDraw {
    struct Segment {
        let fraction: Double
        let color: CGColor
        let outline: CGColor?

        init(fraction: Double, color: CGColor, outline: CGColor? = nil) {
            self.fraction = max(0, fraction)
            self.color = color
            self.outline = outline
        }
    }

    static func capsuleBar(
        in ctx: CGContext,
        bounds: CGRect,
        segments: [Segment],
        trackColor: CGColor,
        splitGap: CGFloat = 0,
        normalize: Bool = false
    ) {
        guard bounds.width > 1, bounds.height > 1 else { return }
        let radius = bounds.height * 0.5
        let clip = CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius, transform: nil)
        ctx.saveGState()
        ctx.addPath(clip)
        ctx.clip()

        ctx.setFillColor(trackColor)
        ctx.fill(bounds)

        let total = normalize ? max(0.0001, segments.reduce(0) { $0 + $1.fraction }) : 1.0
        var x: CGFloat = 0
        for (idx, seg) in segments.enumerated() where seg.fraction > 0.001 {
            let ratio = seg.fraction / total
            let segW = max(2, bounds.width * CGFloat(ratio) - (idx > 0 ? splitGap : 0))
            let rect = CGRect(x: x, y: 0, width: min(bounds.width - x, segW), height: bounds.height)
            ctx.setFillColor(seg.color)
            ctx.fill(rect)
            if let outline = seg.outline {
                ctx.setStrokeColor(outline)
                ctx.setLineWidth(1)
                ctx.stroke(rect.insetBy(dx: 0.5, dy: 0.5))
            }
            x += segW + splitGap
            if x >= bounds.width { break }
        }
        ctx.restoreGState()
    }

    static func ringGauge(
        in ctx: CGContext,
        bounds: CGRect,
        fraction: Double,
        color: CGColor,
        trackColor: CGColor,
        lineWidth: CGFloat = 4.5
    ) {
        let clamped = max(0, min(1, fraction))
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let radius = max(1, min(bounds.width, bounds.height) * 0.5 - lineWidth * 0.5)
        ctx.setLineWidth(lineWidth)
        ctx.setStrokeColor(trackColor)
        ctx.addArc(center: center, radius: radius, startAngle: 0, endAngle: .pi * 2, clockwise: false)
        ctx.strokePath()

        if clamped > 0.005 {
            let start = -CGFloat.pi / 2
            let end = start + CGFloat.pi * 2 * CGFloat(max(0.02, clamped))
            ctx.setStrokeColor(color)
            ctx.setLineCap(.round)
            ctx.addArc(center: center, radius: radius, startAngle: start, endAngle: end, clockwise: false)
            ctx.strokePath()
        }
    }

    static func sparkline(
        in ctx: CGContext,
        bounds: CGRect,
        samples: [Double],
        lineColor: CGColor,
        fillTop: CGColor,
        fillBottom: CGColor,
        baselineColor: CGColor,
        hoveredIndex: Int?,
        flipped: Bool
    ) {
        let w = bounds.width
        let h = bounds.height
        guard w > 4, h > 4 else { return }

        let baseY = flipped ? h - 1 : 1
        ctx.setStrokeColor(baselineColor)
        ctx.setLineWidth(0.5)
        ctx.move(to: CGPoint(x: 0, y: baseY))
        ctx.addLine(to: CGPoint(x: w, y: baseY))
        ctx.strokePath()

        guard samples.count >= 2 else { return }
        let maxVal = max(1.0, samples.max() ?? 1.0)
        let pad: CGFloat = 4
        let usableH = max(1, h - pad * 2)
        let stepX = (w - 4) / CGFloat(max(1, samples.count - 1))

        func point(for idx: Int) -> CGPoint {
            let norm = CGFloat(max(0, min(1, samples[idx] / maxVal)))
            let x = CGFloat(idx) * stepX
            let y = flipped ? (h - pad - norm * usableH) : (pad + norm * usableH)
            return CGPoint(x: x, y: y)
        }

        let line = CGMutablePath()
        let area = CGMutablePath()
        var last = point(for: 0)
        line.move(to: last)
        area.move(to: CGPoint(x: last.x, y: baseY))
        area.addLine(to: last)

        for i in 1 ..< samples.count {
            let p = point(for: i)
            let midX = (last.x + p.x) * 0.5
            line.addCurve(to: p, control1: CGPoint(x: midX, y: last.y), control2: CGPoint(x: midX, y: p.y))
            area.addCurve(to: p, control1: CGPoint(x: midX, y: last.y), control2: CGPoint(x: midX, y: p.y))
            last = p
        }
        area.addLine(to: CGPoint(x: last.x, y: baseY))
        area.closeSubpath()

        ctx.saveGState()
        ctx.addPath(area)
        ctx.clip()
        if let grad = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: [fillTop, fillBottom] as CFArray,
            locations: [0, 1]
        ) {
            let topY: CGFloat = flipped ? pad : h - pad
            ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: topY), end: CGPoint(x: 0, y: baseY), options: [])
        }
        ctx.restoreGState()

        ctx.addPath(line)
        ctx.setStrokeColor(lineColor)
        ctx.setLineWidth(1.6)
        ctx.setLineJoin(.round)
        ctx.setLineCap(.round)
        ctx.strokePath()

        let dotIndex = hoveredIndex.flatMap { samples.indices.contains($0) ? $0 : nil } ?? (samples.count - 1)
        let dotPt = point(for: dotIndex)
        if hoveredIndex != nil {
            ctx.setStrokeColor(lineColor.copy(alpha: 0.35) ?? lineColor)
            ctx.setLineWidth(1)
            ctx.move(to: CGPoint(x: dotPt.x, y: pad))
            ctx.addLine(to: CGPoint(x: dotPt.x, y: baseY))
            ctx.strokePath()
        }
        ctx.setFillColor(lineColor)
        ctx.fillEllipse(in: CGRect(x: dotPt.x - 3, y: dotPt.y - 3, width: 6, height: 6))
    }

    static func kBString(_ value: Double) -> String {
        RXFormat.bytesString(value * 1024)
    }

    static func loadState(for status: ServerStatus) -> (label: String, ratio: Double, level: Int) {
        let cores = Double(max(1, status.cores))
        let ratio = Double(status.system.load1) / cores
        if ratio >= 1.0 { return (String(localized: "High Load"), ratio, 2) }
        if ratio >= 0.7 { return (String(localized: "Busy"), ratio, 1) }
        return (String(localized: "Healthy"), ratio, 0)
    }
}
