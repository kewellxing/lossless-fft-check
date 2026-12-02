import Foundation
import CoreGraphics
import CoreText
import ImageIO
import UniformTypeIdentifiers

/// Headless, zero-dependency 2× Retina Spek-style Spectrogram PNG renderer using CoreGraphics.
public enum SpectrogramRenderer {
    public static func renderPNG(report: FFTAuditReport, grid: SpectrogramGrid) -> Data? {
        let width = 1600
        let height = 960
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        // Flip to top-left origin for clean layout math
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)

        // 1. Studio Obsidian Background
        ctx.setFillColor(CGColor(red: 0.045, green: 0.055, blue: 0.082, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        // Header panel
        let headerRect = CGRect(x: 36, y: 28, width: width - 72, height: 112)
        drawRoundedRect(ctx, rect: headerRect, radius: 16, fill: CGColor(red: 0.075, green: 0.092, blue: 0.132, alpha: 1.0), stroke: CGColor(red: 1, green: 1, blue: 1, alpha: 0.09))

        let verdictColor = colorForVerdict(report.verdict)
        drawText(ctx, text: "LOSSLESS-FFT-CHECK v\(LosslessFFTAnalyzer.toolVersion)  ·  16K BLACKMAN-HARRIS FFT SPECTROGRAM", x: 60, y: 46, size: 13, weight: .bold, color: CGColor(red: 0.898, green: 0.710, blue: 0.404, alpha: 1.0), mono: true)
        drawText(ctx, text: report.fileName, x: 60, y: 70, size: 26, weight: .bold, color: CGColor(red: 0.96, green: 0.97, blue: 0.99, alpha: 1.0), mono: false)

        let rateStr = report.sampleRateHz > 0 ? String(format: "%.1f kHz", report.sampleRateHz / 1000.0) : "—"
        let durStr = formatDuration(report.durationSeconds)
        var metaParts = ["\(report.formatLabel)", rateStr, "\(report.bitDepth)-bit", "\(report.channels) ch", durStr]
        if let bit = report.bitDepthAudit {
            metaParts.append(bit.verdict.rawValue)
        }
        drawText(ctx, text: metaParts.joined(separator: "  ·  "), x: 60, y: 106, size: 14, weight: .medium, color: CGColor(red: 0.68, green: 0.73, blue: 0.82, alpha: 1.0), mono: true)

        // Verdict Pill on right of header
        let pillText = report.verdict.rawValue
        let pillWidth: CGFloat = max(250, CGFloat(pillText.count) * 11.2 + 44)
        let pillRect = CGRect(x: headerRect.maxX - pillWidth - 22, y: 58, width: pillWidth, height: 48)
        drawRoundedRect(ctx, rect: pillRect, radius: 24, fill: verdictColor.copy(alpha: 0.16)!, stroke: verdictColor.copy(alpha: 0.7)!)
        drawCenteredText(ctx, text: pillText, rect: pillRect, size: 15, weight: .bold, color: verdictColor, mono: true)

        // 2. Main Spectrogram Plot Area + Right-side Average Spectrum Profile
        let plotRect = CGRect(x: 106, y: 168, width: 1120, height: 636)
        let profileRect = CGRect(x: plotRect.maxX + 24, y: 168, width: 230, height: 636)
        let colorbarRect = CGRect(x: profileRect.maxX + 26, y: 168, width: 22, height: 636)

        // Render 2D STFT heatmap into an offscreen CGImage for crisp pixel-exact plotting
        if let heatmapImage = buildHeatmapCGImage(grid: grid) {
            ctx.saveGState()
            ctx.clip(to: plotRect)
            ctx.interpolationQuality = .medium
            ctx.draw(heatmapImage, in: plotRect)
            ctx.restoreGState()
        }

        // Plot border
        ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.22))
        ctx.setLineWidth(1.2)
        ctx.stroke(plotRect)

        // Frequency gridlines (Y axis: bottom = 0 kHz, top = maxFreqKHz)
        let maxKHz = grid.maxFreqHz / 1000.0
        let tickStep: Double = maxKHz > 30 ? 4.0 : 2.0
        var fKHz = 0.0
        while fKHz <= maxKHz + 0.01 {
            let y = plotRect.maxY - CGFloat(fKHz / maxKHz) * plotRect.height
            ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.14))
            ctx.setLineWidth(1.0)
            ctx.move(to: CGPoint(x: plotRect.minX, y: y))
            ctx.addLine(to: CGPoint(x: plotRect.maxX, y: y))
            ctx.strokePath()

            let lbl = String(format: "%2.0f kHz", fKHz)
            drawText(ctx, text: lbl, x: 38, y: y - 8, size: 13, weight: .medium, color: CGColor(red: 0.72, green: 0.77, blue: 0.85, alpha: 1.0), mono: true)
            fKHz += tickStep
        }

        // Highlight critical audiophile cutoff reference lines (16 kHz MP3-128 & 22.05 kHz CD Nyquist)
        drawReferenceFreqLine(ctx, plotRect: plotRect, freqKHz: 16.0, maxKHz: maxKHz, label: "16 kHz", color: CGColor(red: 0.96, green: 0.40, blue: 0.45, alpha: 0.55))
        if maxKHz >= 24.0 {
            drawReferenceFreqLine(ctx, plotRect: plotRect, freqKHz: 22.05, maxKHz: maxKHz, label: "22.05 kHz (CD)", color: CGColor(red: 0.96, green: 0.72, blue: 0.25, alpha: 0.75))
        }

        // Time axis ticks along bottom
        let timeTicks = 6
        for i in 0...timeTicks {
            let frac = Double(i) / Double(timeTicks)
            let x = plotRect.minX + CGFloat(frac) * plotRect.width
            ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.25))
            ctx.move(to: CGPoint(x: x, y: plotRect.maxY))
            ctx.addLine(to: CGPoint(x: x, y: plotRect.maxY + 6))
            ctx.strokePath()
            drawText(ctx, text: formatDuration(grid.durationSeconds * frac), x: x - 20, y: plotRect.maxY + 12, size: 12, weight: .medium, color: CGColor(red: 0.65, green: 0.70, blue: 0.78, alpha: 1.0), mono: true)
        }

        // 3. Right-side Average Spectrum Curve Panel
        drawRoundedRect(ctx, rect: profileRect, radius: 8, fill: CGColor(red: 0.068, green: 0.082, blue: 0.118, alpha: 1.0), stroke: CGColor(red: 1, green: 1, blue: 1, alpha: 0.14))
        drawText(ctx, text: "AVG FFT (dBFS)", x: profileRect.minX + 6, y: profileRect.minY - 18, size: 11, weight: .bold, color: CGColor(red: 0.898, green: 0.710, blue: 0.404, alpha: 0.95), mono: true)

        if !grid.avgProfileDB.isEmpty {
            let rows = grid.avgProfileDB.count
            ctx.saveGState()
            ctx.clip(to: profileRect)
            ctx.setStrokeColor(CGColor(red: 0.298, green: 0.788, blue: 0.941, alpha: 0.95))
            ctx.setLineWidth(2.0)

            var first = true
            for r in 0..<rows {
                let db = Double(grid.avgProfileDB[r])
                let normX = max(0.0, min(1.0, (db + 120.0) / 110.0))
                let x = profileRect.minX + 12 + CGFloat(normX) * (profileRect.width - 24)
                let y = profileRect.maxY - CGFloat(Double(r) / Double(max(1, rows - 1))) * profileRect.height
                if first {
                    ctx.move(to: CGPoint(x: x, y: y))
                    first = false
                } else {
                    ctx.addLine(to: CGPoint(x: x, y: y))
                }
            }
            ctx.strokePath()
            ctx.restoreGState()
        }

        drawText(ctx, text: "-120", x: profileRect.minX + 8, y: profileRect.maxY + 12, size: 11, weight: .medium, color: CGColor(red: 0.55, green: 0.60, blue: 0.68, alpha: 1.0), mono: true)
        drawText(ctx, text: "-60", x: profileRect.midX - 12, y: profileRect.maxY + 12, size: 11, weight: .medium, color: CGColor(red: 0.55, green: 0.60, blue: 0.68, alpha: 1.0), mono: true)
        drawText(ctx, text: "0 dB", x: profileRect.maxX - 34, y: profileRect.maxY + 12, size: 11, weight: .medium, color: CGColor(red: 0.55, green: 0.60, blue: 0.68, alpha: 1.0), mono: true)

        // 4. Colorbar (-120 dB -> 0 dB)
        let steps = 128
        for i in 0..<steps {
            let norm = Double(i) / Double(steps - 1)
            let rgb = infernoColor(norm)
            let segH = colorbarRect.height / CGFloat(steps)
            let y = colorbarRect.maxY - CGFloat(i + 1) * segH
            ctx.setFillColor(CGColor(red: CGFloat(rgb.0) / 255.0, green: CGFloat(rgb.1) / 255.0, blue: CGFloat(rgb.2) / 255.0, alpha: 1.0))
            ctx.fill(CGRect(x: colorbarRect.minX, y: y, width: colorbarRect.width, height: segH + 0.8))
        }
        ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.25))
        ctx.stroke(colorbarRect)
        for dbVal in [0, -30, -60, -90, -120] {
            let norm = Double(dbVal + 120) / 120.0
            let y = colorbarRect.maxY - CGFloat(norm) * colorbarRect.height
            drawText(ctx, text: "\(dbVal)", x: colorbarRect.maxX + 6, y: y - 7, size: 11, weight: .medium, color: CGColor(red: 0.65, green: 0.70, blue: 0.78, alpha: 1.0), mono: true)
        }

        // 5. Bottom Diagnostics Summary & Engineering Honesty Footer
        let footerRect = CGRect(x: 36, y: 842, width: width - 72, height: 92)
        drawRoundedRect(ctx, rect: footerRect, radius: 14, fill: CGColor(red: 0.075, green: 0.092, blue: 0.132, alpha: 1.0), stroke: CGColor(red: 1, green: 1, blue: 1, alpha: 0.09))

        drawText(ctx, text: report.note, x: 58, y: 860, size: 15, weight: .semibold, color: CGColor(red: 0.93, green: 0.95, blue: 0.98, alpha: 1.0), mono: false)

        var statsParts: [String] = []
        if let cut = report.estimatedCutoffKHz {
            statsParts.append(String(format: "Est Cutoff: ~%.1f kHz", cut))
        }
        if let drop = report.steepestDropDBPerKHz {
            statsParts.append(String(format: "Steepest Drop: %.1f dB/kHz", drop))
        }
        if let res = report.highBandResidualDB {
            statsParts.append(String(format: "19–21.5k Residual: %.1f dB", res))
        }
        if let ultra = report.hiResExtensionDB {
            statsParts.append(String(format: "Hi-Res 23.5–40k: %.1f dB", ultra))
        }
        statsParts.append("Windows: \(report.windowsAnalyzed) × 16K FFT")
        drawText(ctx, text: statsParts.joined(separator: "   |   "), x: 58, y: 886, size: 12.5, weight: .medium, color: CGColor(red: 0.62, green: 0.68, blue: 0.78, alpha: 1.0), mono: true)
        drawText(ctx, text: "Heuristic spectral audit — combine with listening & provenance · Guide: www.hifixplayer.com/fake-flac-guide", x: 58, y: 908, size: 11.5, weight: .regular, color: CGColor(red: 0.48, green: 0.54, blue: 0.63, alpha: 1.0), mono: false)

        guard let cgImg = ctx.makeImage() else { return nil }
        let mutableData = CFDataCreateMutable(nil, 0)!
        guard let dest = CGImageDestinationCreateWithData(mutableData, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, cgImg, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return mutableData as Data
    }

    private static func buildHeatmapCGImage(grid: SpectrogramGrid) -> CGImage? {
        let w = grid.timeColumns
        let h = grid.freqRows
        guard w > 0, h > 0, grid.dbValues.count == w * h else { return nil }

        var pixels = [UInt8](repeating: 255, count: w * h * 4)
        for col in 0..<w {
            for row in 0..<h {
                let db = Double(grid.dbValues[col * h + row])
                let norm = max(0.0, min(1.0, (db + 115.0) / 105.0))
                let (r, g, b) = infernoColor(norm)
                // Because CGContext is vertically flipped (`scaleBy(1, -1)`), CGImage row 0 draws at the BOTTOM
                // of `plotRect`, matching 0 kHz at bottom and Nyquist at top pixel-for-pixel with AVG FFT.
                let imgY = row
                let idx = (imgY * w + col) * 4
                pixels[idx] = r
                pixels[idx + 1] = g
                pixels[idx + 2] = b
                pixels[idx + 3] = 255
            }
        }

        let cfData = CFDataCreate(nil, pixels, pixels.count)!
        guard let provider = CGDataProvider(data: cfData) else { return nil }
        return CGImage(
            width: w,
            height: h,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: w * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    /// Perceptually uniform Inferno-inspired palette (-115 dBFS obsidian -> indigo -> magenta -> amber -> white).
    private static func infernoColor(_ t: Double) -> (UInt8, UInt8, UInt8) {
        let stops: [(Double, Double, Double, Double)] = [
            (0.00, 10, 13, 22),
            (0.22, 34, 20, 82),
            (0.45, 118, 28, 128),
            (0.66, 208, 66, 74),
            (0.84, 245, 158, 36),
            (1.00, 255, 248, 204)
        ]
        let x = max(0.0, min(1.0, t))
        for i in 0..<(stops.count - 1) {
            let a = stops[i]
            let b = stops[i + 1]
            if x >= a.0 && x <= b.0 {
                let f = (x - a.0) / max(1e-6, b.0 - a.0)
                let r = UInt8(max(0, min(255, (a.1 + (b.1 - a.1) * f).rounded())))
                let g = UInt8(max(0, min(255, (a.2 + (b.2 - a.2) * f).rounded())))
                let bl = UInt8(max(0, min(255, (a.3 + (b.3 - a.3) * f).rounded())))
                return (r, g, bl)
            }
        }
        return (255, 248, 204)
    }

    private static func colorForVerdict(_ verdict: LosslessVerdict) -> CGColor {
        switch verdict {
        case .cleanLossless: return CGColor(red: 0.208, green: 0.769, blue: 0.549, alpha: 1.0)
        case .suspectTranscode: return CGColor(red: 0.957, green: 0.28, blue: 0.39, alpha: 1.0)
        case .suspectUpsampledHiRes: return CGColor(red: 0.961, green: 0.620, blue: 0.043, alpha: 1.0)
        case .inconclusive: return CGColor(red: 0.94, green: 0.76, blue: 0.28, alpha: 1.0)
        case .knownLossy: return CGColor(red: 0.60, green: 0.65, blue: 0.75, alpha: 1.0)
        case .unsupported: return CGColor(red: 0.55, green: 0.58, blue: 0.64, alpha: 1.0)
        }
    }

    private static func drawReferenceFreqLine(_ ctx: CGContext, plotRect: CGRect, freqKHz: Double, maxKHz: Double, label: String, color: CGColor) {
        guard freqKHz < maxKHz else { return }
        let y = plotRect.maxY - CGFloat(freqKHz / maxKHz) * plotRect.height
        ctx.saveGState()
        ctx.setStrokeColor(color)
        ctx.setLineWidth(1.3)
        ctx.setLineDash(phase: 0, lengths: [6, 5])
        ctx.move(to: CGPoint(x: plotRect.minX, y: y))
        ctx.addLine(to: CGPoint(x: plotRect.maxX, y: y))
        ctx.strokePath()
        ctx.restoreGState()
        drawText(ctx, text: label, x: plotRect.maxX - 118, y: y - 16, size: 11, weight: .bold, color: color, mono: true)
    }

    private static func drawRoundedRect(_ ctx: CGContext, rect: CGRect, radius: CGFloat, fill: CGColor, stroke: CGColor) {
        let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        ctx.addPath(path)
        ctx.setFillColor(fill)
        ctx.fillPath()
        ctx.addPath(path)
        ctx.setStrokeColor(stroke)
        ctx.setLineWidth(1.1)
        ctx.strokePath()
    }

    private enum FontWeight { case regular, medium, semibold, bold }

    private static func makeFont(size: CGFloat, weight: FontWeight, mono: Bool) -> CTFont {
        let name: String
        if mono {
            switch weight {
            case .bold, .semibold: name = "Menlo-Bold"
            default: name = "Menlo-Regular"
            }
        } else {
            switch weight {
            case .bold: name = "HelveticaNeue-Bold"
            case .semibold, .medium: name = "HelveticaNeue-Medium"
            case .regular: name = "HelveticaNeue"
            }
        }
        return CTFontCreateWithName(name as CFString, size, nil)
    }

    private static func drawText(_ ctx: CGContext, text: String, x: CGFloat, y: CGFloat, size: CGFloat, weight: FontWeight, color: CGColor, mono: Bool) {
        let font = makeFont(size: size, weight: weight, mono: mono)
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color
        ]
        let attrStr = NSAttributedString(string: text, attributes: attrs)
        let line = CTLineCreateWithAttributedString(attrStr)
        ctx.saveGState()
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        ctx.textPosition = CGPoint(x: x, y: y + size)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    private static func drawCenteredText(_ ctx: CGContext, text: String, rect: CGRect, size: CGFloat, weight: FontWeight, color: CGColor, mono: Bool) {
        let font = makeFont(size: size, weight: weight, mono: mono)
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color
        ]
        let attrStr = NSAttributedString(string: text, attributes: attrs)
        let line = CTLineCreateWithAttributedString(attrStr)
        let bounds = CTLineGetBoundsWithOptions(line, [])
        let x = rect.midX - bounds.width / 2.0
        let y = rect.midY - size * 0.62
        ctx.saveGState()
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        ctx.textPosition = CGPoint(x: x, y: y + size)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    private static func formatDuration(_ sec: Double) -> String {
        let total = max(0, Int(sec.rounded()))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
