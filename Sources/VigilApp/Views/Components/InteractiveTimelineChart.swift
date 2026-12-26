import VigilCore
import SwiftUI

struct TimelineChartPoint: Identifiable, Hashable {
    let timestamp: Date
    let primary: Double
    let secondary: Double?

    var id: TimeInterval { timestamp.timeIntervalSince1970 }
}

/// High-performance interactive time-series chart supporting click-to-inspect and drag-to-select-range.
struct InteractiveTimelineChart: View {
    let points: [TimelineChartPoint]
    let domainStart: Date
    let domainEnd: Date
    let primaryLabel: String
    var secondaryLabel: String? = nil
    var primaryColor: Color = .blue
    var secondaryColor: Color = .orange
    var fixedMaxValue: Double? = nil
    var valueFormatter: (Double) -> String
    var selectedRange: ClosedRange<Date>?
    var clickRadiusSeconds: TimeInterval = 30
    var expectedStepSeconds: TimeInterval = 5.0
    var onSelectRange: ((ClosedRange<Date>?) -> Void)? = nil

    @State private var hoverLocationX: CGFloat?
    @State private var dragStartX: CGFloat?
    @State private var dragCurrentX: CGFloat?

    private let leftAxisWidth: CGFloat = 58
    private let bottomAxisHeight: CGFloat = 20
    private let topPadding: CGFloat = 8
    private let rightPadding: CGFloat = 10

    var body: some View {
        GeometryReader { geo in
            let plotRect = CGRect(
                x: leftAxisWidth,
                y: topPadding,
                width: max(10, geo.size.width - leftAxisWidth - rightPadding),
                height: max(10, geo.size.height - topPadding - bottomAxisHeight)
            )
            let maxVal = computeMaxValue()
            let domainSpan = max(1, domainEnd.timeIntervalSince(domainStart))

            ZStack(alignment: .topLeading) {
                Canvas { context, size in
                    drawAxesAndGrid(context: context, plotRect: plotRect, maxVal: maxVal, span: domainSpan)
                    drawUnrecordedGaps(context: context, plotRect: plotRect, span: domainSpan)
                    drawSelectionOverlay(context: context, plotRect: plotRect, span: domainSpan)
                    drawSeries(context: context, plotRect: plotRect, maxVal: maxVal, span: domainSpan)
                    drawHoverCrosshair(context: context, plotRect: plotRect, maxVal: maxVal, span: domainSpan)
                }

                // Hover tooltip
                if let hoverX = hoverLocationX,
                   hoverX >= plotRect.minX,
                   hoverX <= plotRect.maxX
                {
                    let hoveredDate = date(forX: hoverX, in: plotRect, span: domainSpan)
                    if let nearest = nearestRecordedPoint(atX: hoverX, in: plotRect, span: domainSpan) {
                        hoverTooltip(for: nearest)
                            .position(
                                x: clampTooltipX(hoverX, totalWidth: geo.size.width),
                                y: max(26, topPadding + 22)
                            )
                            .allowsHitTesting(false)
                    } else {
                        unrecordedHoverTooltip(at: hoveredDate)
                            .position(
                                x: clampTooltipX(hoverX, totalWidth: geo.size.width),
                                y: max(26, topPadding + 22)
                            )
                            .allowsHitTesting(false)
                    }
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let loc):
                    hoverLocationX = loc.x
                case .ended:
                    hoverLocationX = nil
                }
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard onSelectRange != nil else { return }
                        let startX = clampX(value.startLocation.x, in: plotRect)
                        let curX = clampX(value.location.x, in: plotRect)
                        dragStartX = startX
                        dragCurrentX = curX
                        hoverLocationX = curX
                    }
                    .onEnded { value in
                        defer {
                            dragStartX = nil
                            dragCurrentX = nil
                        }
                        guard let onSelectRange else { return }
                        let startX = clampX(value.startLocation.x, in: plotRect)
                        let endX = clampX(value.location.x, in: plotRect)
                        let distance = abs(endX - startX)
                        if distance < 6 {
                            // Single click: select a focused window around the clicked timestamp.
                            let clickedDate = date(forX: endX, in: plotRect, span: domainSpan)
                            let low = max(domainStart, clickedDate.addingTimeInterval(-clickRadiusSeconds))
                            let high = min(domainEnd, clickedDate.addingTimeInterval(clickRadiusSeconds))
                            onSelectRange(low...max(low.addingTimeInterval(1), high))
                        } else {
                            let d1 = date(forX: min(startX, endX), in: plotRect, span: domainSpan)
                            let d2 = date(forX: max(startX, endX), in: plotRect, span: domainSpan)
                            onSelectRange(d1...max(d1.addingTimeInterval(1), d2))
                        }
                    }
            )
            .onTapGesture(count: 2) {
                onSelectRange?(nil)
            }
        }
    }

    private func computeMaxValue() -> Double {
        if let fixed = fixedMaxValue, fixed > 0 {
            return fixed
        }
        let rawMax = points.reduce(0.0) { acc, pt in
            max(acc, max(pt.primary, pt.secondary ?? 0))
        }
        if rawMax <= 0 {
            return 1.0
        }
        return rawMax * 1.15
    }

    private func clampX(_ x: CGFloat, in rect: CGRect) -> CGFloat {
        min(rect.maxX, max(rect.minX, x))
    }

    private func xPosition(for date: Date, in rect: CGRect, span: TimeInterval) -> CGFloat {
        let ratio = date.timeIntervalSince(domainStart) / span
        return rect.minX + CGFloat(min(1.0, max(0.0, ratio))) * rect.width
    }

    private func date(forX x: CGFloat, in rect: CGRect, span: TimeInterval) -> Date {
        let ratio = Double((x - rect.minX) / max(1, rect.width))
        return domainStart.addingTimeInterval(min(1.0, max(0.0, ratio)) * span)
    }

    private func gapThreshold(for span: TimeInterval) -> TimeInterval {
        max(expectedStepSeconds * 3.5, (span / 300.0) * 3.5, 10.0)
    }

    private func splitIntoSegments(span: TimeInterval) -> [[TimelineChartPoint]] {
        guard !points.isEmpty else { return [] }
        let threshold = gapThreshold(for: span)
        var segments: [[TimelineChartPoint]] = []
        var current: [TimelineChartPoint] = [points[0]]
        for idx in 1..<points.count {
            let prev = points[idx - 1]
            let cur = points[idx]
            if cur.timestamp.timeIntervalSince(prev.timestamp) > threshold {
                segments.append(current)
                current = [cur]
            } else {
                current.append(cur)
            }
        }
        segments.append(current)
        return segments
    }

    private func unrecordedGapRanges(in plotRect: CGRect, span: TimeInterval) -> [(CGFloat, CGFloat)] {
        guard !points.isEmpty else {
            return [(plotRect.minX, plotRect.maxX)]
        }

        let threshold = gapThreshold(for: span)
        var gaps: [(CGFloat, CGFloat)] = []

        if let first = points.first, first.timestamp.timeIntervalSince(domainStart) > threshold {
            let xEnd = xPosition(for: first.timestamp, in: plotRect, span: span)
            if xEnd - plotRect.minX > 2 {
                gaps.append((plotRect.minX, xEnd))
            }
        }

        if points.count >= 2 {
            for idx in 1..<points.count {
                let prev = points[idx - 1]
                let cur = points[idx]
                if cur.timestamp.timeIntervalSince(prev.timestamp) > threshold {
                    let x1 = xPosition(for: prev.timestamp, in: plotRect, span: span)
                    let x2 = xPosition(for: cur.timestamp, in: plotRect, span: span)
                    if x2 - x1 > 2 {
                        gaps.append((x1, x2))
                    }
                }
            }
        }

        if let last = points.last, domainEnd.timeIntervalSince(last.timestamp) > threshold {
            let xStart = xPosition(for: last.timestamp, in: plotRect, span: span)
            if plotRect.maxX - xStart > 2 {
                gaps.append((xStart, plotRect.maxX))
            }
        }

        return gaps
    }

    private func nearestRecordedPoint(atX x: CGFloat, in rect: CGRect, span: TimeInterval) -> TimelineChartPoint? {
        guard !points.isEmpty else { return nil }
        let targetDate = date(forX: x, in: rect, span: span)
        let targetTs = targetDate.timeIntervalSince1970
        var low = 0
        var high = points.count - 1
        while low < high {
            let mid = (low + high) / 2
            if points[mid].timestamp.timeIntervalSince1970 < targetTs {
                low = mid + 1
            } else {
                high = mid
            }
        }
        let candidate: TimelineChartPoint
        if low > 0 {
            let prev = points[low - 1]
            let cur = points[low]
            candidate = abs(prev.timestamp.timeIntervalSince1970 - targetTs) < abs(cur.timestamp.timeIntervalSince1970 - targetTs)
                ? prev : cur
        } else {
            candidate = points[low]
        }

        let threshold = gapThreshold(for: span)
        guard abs(candidate.timestamp.timeIntervalSince1970 - targetTs) <= threshold else {
            return nil
        }
        return candidate
    }

    private func clampTooltipX(_ x: CGFloat, totalWidth: CGFloat) -> CGFloat {
        let halfW: CGFloat = 95
        return min(max(x, leftAxisWidth + halfW), max(leftAxisWidth + halfW, totalWidth - halfW - 6))
    }

    @ViewBuilder
    private func hoverTooltip(for pt: TimelineChartPoint) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(VigilFormat.mediumDateTime(pt.timestamp))
                .font(.caption2.monospacedDigit().weight(.semibold))
                .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    Circle().fill(primaryColor).frame(width: 6, height: 6)
                    Text("\(primaryLabel): \(valueFormatter(pt.primary))")
                        .font(.caption2.monospacedDigit().weight(.medium))
                }
                if let sec = pt.secondary, let secLabel = secondaryLabel {
                    HStack(spacing: 4) {
                        Circle().fill(secondaryColor).frame(width: 6, height: 6)
                        Text("\(secLabel): \(valueFormatter(sec))")
                            .font(.caption2.monospacedDigit().weight(.medium))
                    }
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(.separator.opacity(0.6), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
    }

    @ViewBuilder
    private func unrecordedHoverTooltip(at timestamp: Date) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(VigilFormat.mediumDateTime(timestamp))
                .font(.caption2.monospacedDigit().weight(.semibold))
                .foregroundStyle(.secondary)
            Text("기록 없음")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(.separator.opacity(0.45), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
    }

    // MARK: - Canvas Drawing

    private func drawAxesAndGrid(context: GraphicsContext, plotRect: CGRect, maxVal: Double, span: TimeInterval) {
        let gridFractions: [Double] = [0.0, 0.25, 0.5, 0.75, 1.0]
        for frac in gridFractions {
            let y = plotRect.maxY - CGFloat(frac) * plotRect.height
            var path = Path()
            path.move(to: CGPoint(x: plotRect.minX, y: y))
            path.addLine(to: CGPoint(x: plotRect.maxX, y: y))
            context.stroke(
                path,
                with: .color(.secondary.opacity(frac == 0 ? 0.35 : 0.14)),
                lineWidth: frac == 0 ? 1 : 0.7
            )

            let labelText = valueFormatter(maxVal * frac)
            let resolved = context.resolve(
                Text(labelText)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
            )
            context.draw(resolved, at: CGPoint(x: leftAxisWidth - 6, y: y), anchor: .trailing)
        }

        // X-axis time ticks (5 ticks across plot)
        let tickCount = 5
        for i in 0..<tickCount {
            let frac = Double(i) / Double(tickCount - 1)
            let x = plotRect.minX + CGFloat(frac) * plotRect.width
            let tickDate = domainStart.addingTimeInterval(span * frac)
            let label = VigilFormat.axisLabel(tickDate, spanSeconds: span)
            let anchor: UnitPoint = i == 0 ? .leading : (i == tickCount - 1 ? .trailing : .center)
            let resolved = context.resolve(
                Text(label)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
            )
            context.draw(resolved, at: CGPoint(x: x, y: plotRect.maxY + 11), anchor: anchor)
        }
    }

    private func drawUnrecordedGaps(context: GraphicsContext, plotRect: CGRect, span: TimeInterval) {
        let gaps = unrecordedGapRanges(in: plotRect, span: span)
        guard !gaps.isEmpty else { return }

        let baselineY = plotRect.maxY - 1.5
        let dashStyle = StrokeStyle(lineWidth: 1.4, lineCap: .round, dash: [4, 4])

        for (startX, endX) in gaps {
            let bandRect = CGRect(
                x: startX,
                y: plotRect.minY,
                width: max(0, endX - startX),
                height: plotRect.height
            )
            context.fill(Path(bandRect), with: .color(.secondary.opacity(0.045)))

            var dashedLine = Path()
            dashedLine.move(to: CGPoint(x: startX, y: baselineY))
            dashedLine.addLine(to: CGPoint(x: endX, y: baselineY))
            context.stroke(dashedLine, with: .color(.secondary.opacity(0.45)), style: dashStyle)
        }
    }

    private func drawSelectionOverlay(context: GraphicsContext, plotRect: CGRect, span: TimeInterval) {
        let activeRect: CGRect?
        if let s = dragStartX, let c = dragCurrentX, abs(c - s) >= 4 {
            let minX = min(s, c)
            let width = abs(c - s)
            activeRect = CGRect(x: minX, y: plotRect.minY, width: width, height: plotRect.height)
        } else if let range = selectedRange {
            let x1 = xPosition(for: range.lowerBound, in: plotRect, span: span)
            let x2 = xPosition(for: range.upperBound, in: plotRect, span: span)
            activeRect = CGRect(x: min(x1, x2), y: plotRect.minY, width: max(3, abs(x2 - x1)), height: plotRect.height)
        } else {
            activeRect = nil
        }

        if let rect = activeRect {
            context.fill(Path(rect), with: .color(Color.accentColor.opacity(0.16)))
            var leftEdge = Path()
            leftEdge.move(to: CGPoint(x: rect.minX, y: rect.minY))
            leftEdge.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            var rightEdge = Path()
            rightEdge.move(to: CGPoint(x: rect.maxX, y: rect.minY))
            rightEdge.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            context.stroke(leftEdge, with: .color(Color.accentColor.opacity(0.8)), lineWidth: 1.5)
            context.stroke(rightEdge, with: .color(Color.accentColor.opacity(0.8)), lineWidth: 1.5)
        }
    }

    private func drawSeries(context: GraphicsContext, plotRect: CGRect, maxVal: Double, span: TimeInterval) {
        guard !points.isEmpty else {
            let empty = context.resolve(
                Text("기록된 데이터가 아직 없습니다. 백그라운드 수집이 진행 중입니다...")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            )
            context.draw(empty, at: CGPoint(x: plotRect.midX, y: plotRect.midY), anchor: .center)
            return
        }

        drawSingleSeries(
            context: context,
            plotRect: plotRect,
            maxVal: maxVal,
            span: span,
            color: primaryColor,
            fillAlpha: 0.24
        ) { $0.primary }

        if secondaryLabel != nil {
            drawSingleSeries(
                context: context,
                plotRect: plotRect,
                maxVal: maxVal,
                span: span,
                color: secondaryColor,
                fillAlpha: 0.16
            ) { $0.secondary ?? 0 }
        }
    }

    private func drawSingleSeries(
        context: GraphicsContext,
        plotRect: CGRect,
        maxVal: Double,
        span: TimeInterval,
        color: Color,
        fillAlpha: Double,
        extractor: (TimelineChartPoint) -> Double
    ) {
        let segments = splitIntoSegments(span: span)
        let grad = Gradient(colors: [color.opacity(fillAlpha), color.opacity(0.02)])

        for segment in segments {
            if segment.count == 1, let only = segment.first {
                let x = xPosition(for: only.timestamp, in: plotRect, span: span)
                let norm = min(1.0, max(0.0, extractor(only) / maxVal))
                let y = plotRect.maxY - CGFloat(norm) * plotRect.height
                var stem = Path()
                stem.move(to: CGPoint(x: x, y: plotRect.maxY))
                stem.addLine(to: CGPoint(x: x, y: y))
                context.stroke(stem, with: .color(color.opacity(0.35)), lineWidth: 1.2)
                let dot = Path(ellipseIn: CGRect(x: x - 3, y: y - 3, width: 6, height: 6))
                context.fill(dot, with: .color(color))
                continue
            }

            var linePath = Path()
            var areaPath = Path()
            var started = false
            var lastX = plotRect.minX

            for pt in segment {
                let x = xPosition(for: pt.timestamp, in: plotRect, span: span)
                let norm = min(1.0, max(0.0, extractor(pt) / maxVal))
                let y = plotRect.maxY - CGFloat(norm) * plotRect.height
                let cgPt = CGPoint(x: x, y: y)
                if !started {
                    linePath.move(to: cgPt)
                    areaPath.move(to: CGPoint(x: x, y: plotRect.maxY))
                    areaPath.addLine(to: cgPt)
                    started = true
                } else {
                    linePath.addLine(to: cgPt)
                    areaPath.addLine(to: cgPt)
                }
                lastX = x
            }

            if started {
                areaPath.addLine(to: CGPoint(x: lastX, y: plotRect.maxY))
                areaPath.closeSubpath()
                context.fill(
                    areaPath,
                    with: .linearGradient(
                        grad,
                        startPoint: CGPoint(x: 0, y: plotRect.minY),
                        endPoint: CGPoint(x: 0, y: plotRect.maxY)
                    )
                )
                context.stroke(linePath, with: .color(color), lineWidth: 1.75)
            }
        }
    }

    private func drawHoverCrosshair(context: GraphicsContext, plotRect: CGRect, maxVal: Double, span: TimeInterval) {
        guard let hoverX = hoverLocationX, hoverX >= plotRect.minX, hoverX <= plotRect.maxX else { return }
        var line = Path()
        line.move(to: CGPoint(x: hoverX, y: plotRect.minY))
        line.addLine(to: CGPoint(x: hoverX, y: plotRect.maxY))
        context.stroke(line, with: .color(.secondary.opacity(0.55)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))

        if let pt = nearestRecordedPoint(atX: hoverX, in: plotRect, span: span) {
            let x = xPosition(for: pt.timestamp, in: plotRect, span: span)
            let y1 = plotRect.maxY - CGFloat(min(1.0, max(0.0, pt.primary / maxVal))) * plotRect.height
            context.fill(Path(ellipseIn: CGRect(x: x - 3.5, y: y1 - 3.5, width: 7, height: 7)), with: .color(primaryColor))

            if let sec = pt.secondary, secondaryLabel != nil {
                let y2 = plotRect.maxY - CGFloat(min(1.0, max(0.0, sec / maxVal))) * plotRect.height
                context.fill(Path(ellipseIn: CGRect(x: x - 3.5, y: y2 - 3.5, width: 7, height: 7)), with: .color(secondaryColor))
            }
        }
    }
}
