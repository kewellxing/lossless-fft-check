import Foundation
import Darwin
import LosslessFFTCheckCore

struct CLIOptions {
    var recursive = false
    var jsonOutput = false
    var csvOutput = false
    var showChart = true
    var onlySuspect = false
    var failOnSuspect = false
    var noColor = false
    var jobs: Int = max(1, min(12, ProcessInfo.processInfo.activeProcessorCount))
    var pngOutputPath: String?
    var showHelp = false
    var showVersion = false
    var unknownFlag: String?
    var paths: [String] = []
}

func parseArgs(_ args: [String]) -> CLIOptions {
    var options = CLIOptions()
    var i = 1
    while i < args.count {
        let arg = args[i]
        switch arg {
        case "-r", "--recursive":
            options.recursive = true
        case "--json":
            options.jsonOutput = true
        case "--csv":
            options.csvOutput = true
        case "--no-chart":
            options.showChart = false
        case "--only-suspect":
            options.onlySuspect = true
        case "--fail-on-suspect":
            options.failOnSuspect = true
        case "--no-color":
            options.noColor = true
        case "-j", "--jobs":
            if i + 1 < args.count, let n = Int(args[i + 1]), n >= 1 {
                i += 1
                options.jobs = min(32, n)
            } else {
                options.unknownFlag = "\(arg) (requires positive integer)"
            }
        case "--png", "--spectrogram":
            if i + 1 < args.count {
                i += 1
                options.pngOutputPath = args[i]
            } else {
                options.unknownFlag = "\(arg) (requires output .png file or folder path)"
            }
        case "-v", "--version":
            options.showVersion = true
        case "-h", "--help":
            options.showHelp = true
        default:
            if arg.hasPrefix("-") {
                options.unknownFlag = arg
            } else {
                options.paths.append(arg)
            }
        }
        i += 1
    }
    return options
}

struct ANSIColor {
    let enabled: Bool
    var reset: String { enabled ? "\u{001B}[0m" : "" }
    var bold: String { enabled ? "\u{001B}[1m" : "" }
    var dim: String { enabled ? "\u{001B}[2m" : "" }
    var green: String { enabled ? "\u{001B}[32m" : "" }
    var red: String { enabled ? "\u{001B}[31m" : "" }
    var yellow: String { enabled ? "\u{001B}[33m" : "" }
    var cyan: String { enabled ? "\u{001B}[36m" : "" }
    var magenta: String { enabled ? "\u{001B}[35m" : "" }

    func verdictColor(_ v: LosslessVerdict) -> String {
        guard enabled else { return "" }
        switch v {
        case .cleanLossless: return "\u{001B}[1;32m"
        case .suspectTranscode: return "\u{001B}[1;31m"
        case .suspectUpsampledHiRes: return "\u{001B}[1;33m"
        case .inconclusive: return "\u{001B}[33m"
        case .knownLossy: return "\u{001B}[35m"
        case .unsupported: return "\u{001B}[2m"
        }
    }
}

func printHelp() {
    print("""
    lossless-fft-check v\(LosslessFFTAnalyzer.toolVersion) — 16K Blackman-Harris FFT Lossless, Hi-Res & 24-Bit Auditor for macOS

    USAGE:
      lossless-fft-check [options] <file-or-folder> [...]

    OPTIONS:
      -r, --recursive          Recursively scan folders for FLAC, WAV, AIFF, ALAC, etc.
      --png <file-or-dir>      Export 2x Retina Spek-style spectrogram PNG (file for 1 track, dir for batch)
      --only-suspect           Show only flagged tracks (suspect transcode, upsampled Hi-Res, padded 24-bit, inconclusive)
      --fail-on-suspect        Exit with code 2 if any suspect transcode, upsampled Hi-Res, or padded 24-bit file is found
      -j, --jobs <n>           Number of concurrent worker threads (default: CPU core count)
      --no-chart               Omit the ASCII high-frequency spectrum bar chart
      --no-color               Disable ANSI terminal colors
      --json                   Output structured JSON
      --csv                    Output RFC-4180 CSV summary table
      -v, --version            Print version
      -h, --help               Show this help message

    EXAMPLES:
      lossless-fft-check track.flac
      lossless-fft-check track.flac --png spectrogram.png
      lossless-fft-check -r ~/Music/HiRes --only-suspect --fail-on-suspect
      lossless-fft-check -r ~/Music/Albums --csv > audit.csv
      lossless-fft-check album/ --png ./spectrograms/ --json

    Spectral guide & visual reference: https://www.hifixplayer.com/fake-flac-guide
    """)
}

func renderASCIISpectrum(_ points: [SpectrumBinPoint], sampleRateHz: Double, color: ANSIColor) -> String {
    guard !points.isEmpty else { return "" }
    let upperLimit = sampleRateHz >= 88_000 ? 36.01 : 22.01
    let stride = sampleRateHz >= 88_000 ? 4 : 2
    let sampled = points.enumerated().compactMap { $0.offset % stride == 0 ? $0.element : nil }
    let rangeLabel = sampleRateHz >= 88_000 ? "8–36 kHz" : "8–22 kHz"
    var lines: [String] = ["    \(color.dim)High-Frequency Spectrum (\(rangeLabel), dBFS):\(color.reset)"]
    for pt in sampled where pt.frequencyKHz <= upperLimit {
        let clamped = max(-110.0, min(-20.0, pt.levelDB))
        let ratio = (clamped + 110.0) / 90.0
        let barCount = max(0, min(32, Int((ratio * 32.0).rounded())))
        let filled = String(repeating: "█", count: barCount)
        let empty = String(repeating: "░", count: 32 - barCount)
        let barTone = pt.levelDB > -82.0 ? color.cyan : color.dim
        lines.append(String(format: "    %4.1f kHz | %@%@%@%@ | %6.1f dB", pt.frequencyKHz, barTone, filled, color.dim, empty + color.reset, pt.levelDB))
    }
    return lines.joined(separator: "\n")
}

func printTerminalReports(
    allReports: [FFTAuditReport],
    displayedReports: [FFTAuditReport],
    pngPaths: [String: String],
    showChart: Bool,
    onlySuspect: Bool,
    color: ANSIColor
) {
    if allReports.isEmpty {
        print("No supported audio files found.")
        return
    }

    if displayedReports.isEmpty && onlySuspect {
        print("\(color.green)All \(allReports.count) audited file(s) passed cleanly (0 suspect/flagged files).\(color.reset)")
        return
    }

    for (idx, r) in displayedReports.enumerated() {
        let rateStr = r.sampleRateHz > 0 ? String(format: "%.1f kHz", r.sampleRateHz / 1000.0) : "—"
        let bitsStr = r.bitDepth > 0 ? "\(r.bitDepth)-bit" : "—"
        let skipNote = r.silentWindowsSkipped > 0 ? ", skipped \(r.silentWindowsSkipped) silent" : ""
        print("\(color.bold)[\(idx + 1)/\(displayedReports.count)] \(r.fileName)\(color.reset)")
        print("    Verdict    : \(color.verdictColor(r.verdict))\(r.verdict.rawValue)\(color.reset)")
        print("    Format     : \(r.formatLabel) · \(rateStr) · \(bitsStr) · \(r.channels) ch (\(r.windowsAnalyzed) × 16K FFT windows\(skipNote))")
        if let bit = r.bitDepthAudit, bit.declaredBitDepth >= 24 {
            let bitCol = bit.verdict == .zeroPadded16Bit ? color.yellow : color.green
            print("    Bit Depth  : \(bitCol)\(bit.verdict.rawValue)\(color.reset) — \(bit.note)")
        }
        if let cutoff = r.estimatedCutoffKHz {
            print(String(format: "    Est Cutoff : ~%.1f kHz", cutoff))
        }
        if let drop = r.steepestDropDBPerKHz {
            print(String(format: "    Max Drop   : %.1f dB/kHz", drop))
        }
        if let res = r.highBandResidualDB {
            print(String(format: "    19–21.5k   : %.1f dB (relative to 8–14 kHz)", res))
        }
        if let ultra = r.hiResExtensionDB {
            let wallSuffix = r.cdWallDropDB.map { String(format: ", CD-wall drop %.1f dB", $0) } ?? ""
            print(String(format: "    Hi-Res>23k : %.1f dB (23.5–40 kHz rel ref%@)", ultra, wallSuffix))
        }
        print("    Note       : \(r.note)")
        if let savedPng = pngPaths[r.filePath] {
            print("    PNG Export : \(color.cyan)\(savedPng)\(color.reset)")
        }
        if showChart && !r.spectrumPoints.isEmpty {
            print(renderASCIISpectrum(r.spectrumPoints, sampleRateHz: r.sampleRateHz, color: color))
        }
        print("")
    }

    if allReports.count > 1 || onlySuspect {
        let clean = allReports.filter { $0.verdict == .cleanLossless }.count
        let suspect = allReports.filter { $0.verdict == .suspectTranscode }.count
        let upsampled = allReports.filter { $0.verdict == .suspectUpsampledHiRes }.count
        let padded24 = allReports.filter { $0.bitDepthAudit?.verdict == .zeroPadded16Bit }.count
        let inconclusive = allReports.filter { $0.verdict == .inconclusive }.count
        let lossy = allReports.filter { $0.verdict == .knownLossy }.count
        print("\(color.bold)Summary:\(color.reset) \(allReports.count) file(s) — \(color.green)\(clean) Clean\(color.reset), \(color.red)\(suspect) Suspect Transcode\(color.reset), \(color.yellow)\(upsampled) Upsampled Hi-Res\(color.reset), \(color.yellow)\(padded24) Padded 24-bit\(color.reset), \(inconclusive) Inconclusive, \(lossy) Known Lossy")
    }
}

func csvEscape(_ value: String) -> String {
    if value.contains(",") || value.contains("\"") || value.contains("\n") {
        return "\"\(value.replacingOccurrences(of: "\"", with: "\"\""))\""
    }
    return value
}

func printCSV(_ reports: [FFTAuditReport]) {
    print("file_name,format,sample_rate_hz,declared_bit_depth,effective_bit_depth,bit_depth_verdict,verdict,estimated_cutoff_khz,steepest_drop_db_per_khz,high_band_residual_db,hires_extension_db,cd_wall_drop_db,note")
    for r in reports {
        let row: [String] = [
            csvEscape(r.fileName),
            csvEscape(r.formatLabel),
            String(format: "%.0f", r.sampleRateHz),
            "\(r.bitDepth)",
            r.bitDepthAudit.map { "\($0.effectiveBitDepth)" } ?? "",
            csvEscape(r.bitDepthAudit?.verdict.rawValue ?? ""),
            csvEscape(r.verdict.rawValue),
            r.estimatedCutoffKHz.map { String(format: "%.1f", $0) } ?? "",
            r.steepestDropDBPerKHz.map { String(format: "%.1f", $0) } ?? "",
            r.highBandResidualDB.map { String(format: "%.1f", $0) } ?? "",
            r.hiResExtensionDB.map { String(format: "%.1f", $0) } ?? "",
            r.cdWallDropDB.map { String(format: "%.1f", $0) } ?? "",
            csvEscape(r.note)
        ]
        print(row.joined(separator: ","))
    }
}

func resolvePNGOutputURL(for audioURL: URL, totalCount: Int, rawOutput: String) -> URL {
    let expanded = (rawOutput as NSString).expandingTildeInPath
    let outURL = URL(fileURLWithPath: expanded).standardizedFileURL
    let fm = FileManager.default
    var isDir: ObjCBool = false
    let existsAsDir = fm.fileExists(atPath: outURL.path, isDirectory: &isDir) && isDir.boolValue

    if totalCount == 1 && !existsAsDir && rawOutput.lowercased().hasSuffix(".png") {
        try? fm.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        return outURL
    }

    try? fm.createDirectory(at: outURL, withIntermediateDirectories: true)
    let stem = audioURL.deletingPathExtension().lastPathComponent
    return outURL.appendingPathComponent("\(stem).spectrogram.png")
}

// MARK: - Main Entrypoint

let options = parseArgs(CommandLine.arguments)

// Fix v1.0.0 bug: always handle --version and --help BEFORE checking paths.isEmpty!
if options.showVersion {
    print("lossless-fft-check \(LosslessFFTAnalyzer.toolVersion)")
    exit(0)
}
if options.showHelp {
    printHelp()
    exit(0)
}
if let badFlag = options.unknownFlag {
    fputs("Error: Unknown or invalid option '\(badFlag)'. Run 'lossless-fft-check --help' for usage.\n", stderr)
    exit(1)
}
if options.paths.isEmpty {
    printHelp()
    exit(1)
}

let urls = LosslessFFTAnalyzer.collectAudioFiles(from: options.paths, recursive: options.recursive)
let wantPNG = (options.pngOutputPath != nil)
let stderrIsTTY = (isatty(STDERR_FILENO) != 0)
let stdoutIsTTY = (isatty(STDOUT_FILENO) != 0)
let color = ANSIColor(enabled: stdoutIsTTY && !options.noColor && !options.jsonOutput && !options.csvOutput)

// Multi-core concurrent processing with deterministic sorted output order
var bundles = [AnalysisBundle?](repeating: nil, count: urls.count)
let lock = NSLock()
var completedCount = 0
let semaphore = DispatchSemaphore(value: max(1, options.jobs))
let group = DispatchGroup()
let queue = DispatchQueue(label: "com.kewellxing.lossless-fft-check.workers", attributes: .concurrent)

for idx in 0..<urls.count {
    semaphore.wait()
    group.enter()
    let fileURL = urls[idx]
    queue.async {
        let bundle = LosslessFFTAnalyzer.analyzeFileBundle(at: fileURL, includeSpectrogram: wantPNG)
        lock.lock()
        bundles[idx] = bundle
        completedCount += 1
        let done = completedCount
        if stderrIsTTY && urls.count > 1 && !options.jsonOutput && !options.csvOutput {
            fputs("\rAuditing \(done)/\(urls.count) files...", stderr)
        }
        lock.unlock()
        semaphore.signal()
        group.leave()
    }
}
group.wait()
if stderrIsTTY && urls.count > 1 && !options.jsonOutput && !options.csvOutput {
    fputs("\r" + String(repeating: " ", count: 36) + "\r", stderr)
}

let allBundles = bundles.compactMap { $0 }
let allReports = allBundles.map(\.report)

// Render optional 2x Retina PNG spectrograms
var pngSavedMap: [String: String] = [:]
if let rawPNG = options.pngOutputPath {
    for (idx, b) in allBundles.enumerated() {
        if options.onlySuspect && !b.report.isFlagged { continue }
        guard let grid = b.spectrogram,
              let pngData = SpectrogramRenderer.renderPNG(report: b.report, grid: grid) else { continue }
        let dest = resolvePNGOutputURL(for: urls[idx], totalCount: urls.count, rawOutput: rawPNG)
        do {
            try pngData.write(to: dest, options: .atomic)
            pngSavedMap[b.report.filePath] = dest.path
        } catch {
            fputs("Warning: Failed to write PNG to \(dest.path): \(error.localizedDescription)\n", stderr)
        }
    }
}

let displayedReports = options.onlySuspect ? allReports.filter(\.isFlagged) : allReports

if options.jsonOutput {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    if let data = try? encoder.encode(displayedReports), let text = String(data: data, encoding: .utf8) {
        print(text)
    }
} else if options.csvOutput {
    printCSV(displayedReports)
} else {
    printTerminalReports(
        allReports: allReports,
        displayedReports: displayedReports,
        pngPaths: pngSavedMap,
        showChart: options.showChart,
        onlySuspect: options.onlySuspect,
        color: color
    )
}

if options.failOnSuspect {
    let hasBad = allReports.contains { $0.verdict.isSuspect || $0.bitDepthAudit?.verdict == .zeroPadded16Bit }
    if hasBad {
        exit(2)
    }
}
