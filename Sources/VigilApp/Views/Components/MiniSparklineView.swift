import SwiftUI

struct MiniSparklineView: View {
    let values: [Double]
    var secondaryValues: [Double]? = nil
    var maxValue: Double? = nil
    var primaryColor: Color = .accentColor
    var secondaryColor: Color = .orange
    var fillOpacity: Double = 0.22
    var lineWidth: CGFloat = 1.6
    var showGrid: Bool = false

    var body: some View {
        Canvas { context, size in
            guard size.width > 2, size.height > 2 else { return }

            if showGrid {
                var gridPath = Path()
                for fraction in [0.25, 0.5, 0.75] {
                    let y = size.height * fraction
                    gridPath.move(to: CGPoint(x: 0, y: y))
                    gridPath.addLine(to: CGPoint(x: size.width, y: y))
                }
                context.stroke(gridPath, with: .color(.secondary.opacity(0.14)), lineWidth: 0.75)
            }

            let combinedMax = max(
                values.max() ?? 0,
                secondaryValues?.max() ?? 0
            )
            let resolvedMax = max(maxValue ?? combinedMax, 0.0001)

            drawSeries(
                context: context,
                size: size,
                series: values,
                maxVal: resolvedMax,
                color: primaryColor
            )

            if let secondaryValues, !secondaryValues.isEmpty {
                drawSeries(
                    context: context,
                    size: size,
                    series: secondaryValues,
                    maxVal: resolvedMax,
                    color: secondaryColor
                )
            }
        }
    }

    private func drawSeries(
        context: GraphicsContext,
        size: CGSize,
        series: [Double],
        maxVal: Double,
        color: Color
    ) {
        guard series.count >= 2 else { return }

        let count = series.count
        let stepX = size.width / CGFloat(count - 1)
        let padTop: CGFloat = 2
        let usableHeight = max(1, size.height - padTop - 1)

        var linePath = Path()
        var areaPath = Path()

        for (idx, val) in series.enumerated() {
            let x = CGFloat(idx) * stepX
            let normalized = min(1.0, max(0.0, val / maxVal))
            let y = padTop + usableHeight * (1.0 - CGFloat(normalized))
            let pt = CGPoint(x: x, y: y)
            if idx == 0 {
                linePath.move(to: pt)
                areaPath.move(to: CGPoint(x: x, y: size.height))
                areaPath.addLine(to: pt)
            } else {
                linePath.addLine(to: pt)
                areaPath.addLine(to: pt)
            }
        }

        areaPath.addLine(to: CGPoint(x: size.width, y: size.height))
        areaPath.closeSubpath()

        let gradient = Gradient(colors: [color.opacity(fillOpacity), color.opacity(0.02)])
        context.fill(
            areaPath,
            with: .linearGradient(
                gradient,
                startPoint: CGPoint(x: 0, y: 0),
                endPoint: CGPoint(x: 0, y: size.height)
            )
        )
        context.stroke(linePath, with: .color(color), lineWidth: lineWidth)
    }
}
