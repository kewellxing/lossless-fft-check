import Foundation
import LosslessFFTCheckCore

struct CLIOptions {
    var recursive = false
    var jsonOutput = false
    var csvOutput = false
    var showChart = true
    var showHelp = false
    var showVersion = false
    var paths: [String] = []
}

func parseArgs(_ args: [String]) -> CLIOptions {
    var options = CLIOptions()
    var i = 1
    while i < args.count {
        switch args[i] {
        case "-r", "--recursive":
            options.recursive = true
        case "--json":
            options.jsonOutput = true
        case "--csv":
            options.csvOutput = true
        case "--no-chart":
            options.showChart = false
        case "-v", "--version":
            options.showVersion = true
        case "-h", "--help":
            options.showHelp = true
        default:
            if !args[i].hasPrefix("-") {
                options.paths.append(args[i])
            }
        }
        i += 1
    }
    return options
}

func printHelp() {
    print("""
    lossless-fft-check v1.0.0 — 16K Blackman-Harris FFT Lossless Audio Auditor for macOS

    USAGE:
      lossless-fft-check [options] <file-or-folder> [...]

    OPTIONS:
      -r, --recursive   Recursively scan folders for FLAC, WAV, AIFF, ALAC, etc.
      --no-chart        Omit the ASCII high-frequency spectrum bar chart
      --json            Output structured JSON
      --csv             Output RFC-4180 CSV summary table
      -v, --version     Print version
      -h, --help        Show this help message

    EXAMPLES:
      lossless-fft-check track.flac
      lossless-fft-check -r ~/Music/Albums --csv > audit.csv
      lossless-fft-check album/ --json
    """)
}

func renderASCIISpectrum(_ points: [SpectrumBinPoint]) -> String {
    guard !points.isEmpty else { return "" }
    let sampled = points.enumerated().compactMap { $0.offset % 2 == 0 ? $0.element : nil }
    var lines: [String] = ["    High-Frequency Spectrum (8–22 kHz, dBFS):"]
    for pt in sampled where pt.frequencyKHz <= 22.01 {
        let clamped = max(-110.0, min(-20.0, pt.levelDB))
        let ratio = (clamped + 110.0) / 90.0
        let barCount = max(0, min(32, Int((ratio * 32.0).rounded())))
        let bar = String(repeating: "█", count: barCount) + String(repeating: "░", count: 32 - barCount)
        lines.append(String(format: "    %4.1f kHz | %@ | %6.1f dB", pt.frequencyKHz, bar, pt.levelDB))
    }
    return lines.joined(separator: "\n")
}

func printTerminalReports(_ reports: [FFTAuditReport], showChart: Bool) {
    if reports.isEmpty {
        print("No supported audio files found.")
        return
    }

    for (idx, r) in reports.enumerated() {
        let rateStr = r.sampleRateHz > 0 ? String(format: "%.1f kHz", r.sampleRateHz / 1000.0) : "—"
        let bitsStr = r.bitDepth > 0 ? "\(r.bitDepth)-bit" : "—"
        print("[\(idx + 1)/\(reports.count)] \(r.fileName)")
        print("    Verdict    : \(r.verdict.rawValue)")
        print("    Format     : \(r.formatLabel) · \(rateStr) · \(bitsStr) · \(r.channels) ch (\(r.windowsAnalyzed) × 16K FFT windows)")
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
            print(String(format: "    Hi-Res >23k: %.1f dB (23–40 kHz relative to 8–14 kHz)", ultra))
        }
        print("    Note       : \(r.note)")
        if showChart && !r.spectrumPoints.isEmpty {
            print(renderASCIISpectrum(r.spectrumPoints))
        }
        print("")
    }

    if reports.count > 1 {
        let clean = reports.filter { $0.verdict == .cleanLossless }.count
        let suspect = reports.filter { $0.verdict == .suspectTranscode }.count
        let inconclusive = reports.filter { $0.verdict == .inconclusive }.count
        let lossy = reports.filter { $0.verdict == .knownLossy }.count
        print("Summary: \(reports.count) file(s) — \(clean) Clean Lossless, \(suspect) Suspect Transcode, \(inconclusive) Inconclusive, \(lossy) Known Lossy")
    }
}

func csvEscape(_ value: String) -> String {
    if value.contains(",") || value.contains("\"") || value.contains("\n") {
        return "\"\(value.replacingOccurrences(of: "\"", with: "\"\""))\""
    }
    return value
}

func printCSV(_ reports: [FFTAuditReport]) {
    print("file_name,format,sample_rate_hz,bit_depth,verdict,estimated_cutoff_khz,steepest_drop_db_per_khz,high_band_residual_db,hires_extension_db,note")
    for r in reports {
        let row: [String] = [
            csvEscape(r.fileName),
            csvEscape(r.formatLabel),
            String(format: "%.0f", r.sampleRateHz),
            "\(r.bitDepth)",
            csvEscape(r.verdict.rawValue),
            r.estimatedCutoffKHz.map { String(format: "%.1f", $0) } ?? "",
            r.steepestDropDBPerKHz.map { String(format: "%.1f", $0) } ?? "",
            r.highBandResidualDB.map { String(format: "%.1f", $0) } ?? "",
            r.hiResExtensionDB.map { String(format: "%.1f", $0) } ?? "",
            csvEscape(r.note)
        ]
        print(row.joined(separator: ","))
    }
}

let options = parseArgs(CommandLine.arguments)
if options.showHelp || options.paths.isEmpty {
    printHelp()
    exit(options.showHelp ? 0 : 1)
}
if options.showVersion {
    print("lossless-fft-check 1.0.0")
    exit(0)
}

let urls = LosslessFFTAnalyzer.collectAudioFiles(from: options.paths, recursive: options.recursive)
let reports = urls.map { LosslessFFTAnalyzer.analyzeFile(at: $0) }

if options.jsonOutput {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    if let data = try? encoder.encode(reports), let text = String(data: data, encoding: .utf8) {
        print(text)
    }
} else if options.csvOutput {
    printCSV(reports)
} else {
    printTerminalReports(reports, showChart: options.showChart)
}
