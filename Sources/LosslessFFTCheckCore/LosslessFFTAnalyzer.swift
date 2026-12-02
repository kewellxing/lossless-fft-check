import Foundation
import Accelerate
import AVFoundation
import AudioToolbox

public enum LosslessVerdict: String, Codable, Equatable, Sendable {
    case cleanLossless = "CLEAN LOSSLESS"
    case suspectUpsampledHiRes = "SUSPECT UPSAMPLED HI-RES"
    case inconclusive = "INCONCLUSIVE"
    case suspectTranscode = "SUSPECT LOSSY TRANSCODE"
    case knownLossy = "KNOWN LOSSY FORMAT"
    case unsupported = "UNSUPPORTED / TOO SHORT"

    public var isFlagged: Bool {
        switch self {
        case .suspectTranscode, .suspectUpsampledHiRes, .inconclusive, .knownLossy:
            return true
        case .cleanLossless, .unsupported:
            return false
        }
    }

    public var isSuspect: Bool {
        self == .suspectTranscode || self == .suspectUpsampledHiRes
    }
}

public enum BitDepthVerdict: String, Codable, Equatable, Sendable {
    case genuineHighBit = "GENUINE 24-BIT"
    case zeroPadded16Bit = "16-BIT PADDED IN 24-BIT"
    case standard16Bit = "STANDARD 16-BIT"
    case notApplicable = "N/A"
}

public struct BitDepthAudit: Codable, Equatable, Sendable {
    public let declaredBitDepth: Int
    public let effectiveBitDepth: Int
    public let verdict: BitDepthVerdict
    public let lower8ZeroRatio: Double?
    public let nonSilentSamplesInspected: Int
    public let note: String

    public init(
        declaredBitDepth: Int,
        effectiveBitDepth: Int,
        verdict: BitDepthVerdict,
        lower8ZeroRatio: Double?,
        nonSilentSamplesInspected: Int,
        note: String
    ) {
        self.declaredBitDepth = declaredBitDepth
        self.effectiveBitDepth = effectiveBitDepth
        self.verdict = verdict
        self.lower8ZeroRatio = lower8ZeroRatio
        self.nonSilentSamplesInspected = nonSilentSamplesInspected
        self.note = note
    }
}

public struct SpectrumBinPoint: Codable, Equatable, Sendable {
    public let frequencyKHz: Double
    public let levelDB: Double

    public init(frequencyKHz: Double, levelDB: Double) {
        self.frequencyKHz = frequencyKHz
        self.levelDB = levelDB
    }
}

/// 2D Time-Frequency STFT data used exclusively when exporting a visual spectrogram PNG.
public struct SpectrogramGrid: Sendable {
    public let timeColumns: Int
    public let freqRows: Int
    public let maxFreqHz: Double
    public let durationSeconds: Double
    /// Row-major (`col * freqRows + row`) dBFS levels clamped to `[-120, 0]`, where row 0 is DC and row `freqRows - 1` is `maxFreqHz`.
    public let dbValues: [Float]
    /// Full-band averaged spectrum profile (`freqRows` entries from `0` to `maxFreqHz`) for the side curve.
    public let avgProfileDB: [Float]
}

public struct FFTAuditReport: Codable, Equatable, Sendable {
    public let filePath: String
    public let fileName: String
    public let formatLabel: String
    public let sampleRateHz: Double
    public let bitDepth: Int
    public let channels: Int
    public let durationSeconds: Double
    public let fftSize: Int
    public let windowsAnalyzed: Int
    public let silentWindowsSkipped: Int
    public let verdict: LosslessVerdict
    public let estimatedCutoffKHz: Double?
    public let steepestDropDBPerKHz: Double?
    public let highBandResidualDB: Double?
    public let hiResExtensionDB: Double?
    public let cdWallDropDB: Double?
    public let bitDepthAudit: BitDepthAudit?
    public let spectrumPoints: [SpectrumBinPoint]
    public let note: String

    public var isFlagged: Bool {
        verdict.isFlagged || bitDepthAudit?.verdict == .zeroPadded16Bit
    }
}

public struct AnalysisBundle: Sendable {
    public let report: FFTAuditReport
    public let spectrogram: SpectrogramGrid?
}

public enum LosslessFFTAnalyzer {
    public static let toolVersion = "2.0.0"
    public static let defaultFFTSize = 16_384
    private static let knownLossyExtensions: Set<String> = ["mp3", "aac", "ogg", "opus", "wma", "mp2", "ac3"]
    private static let supportedExtensions: Set<String> = ["flac", "wav", "aiff", "aif", "alac", "m4a", "caf", "mp3", "aac", "ogg", "opus"]

    public static func collectAudioFiles(from paths: [String], recursive: Bool) -> [URL] {
        let fm = FileManager.default
        var results: [URL] = []

        for rawPath in paths {
            let url = URL(fileURLWithPath: (rawPath as NSString).expandingTildeInPath).standardizedFileURL
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }

            if !isDir.boolValue {
                results.append(url)
            } else if recursive {
                if let enumerator = fm.enumerator(
                    at: url,
                    includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                    options: [.skipsHiddenFiles]
                ) {
                    for case let fileURL as URL in enumerator {
                        let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                        if values?.isSymbolicLink == true { continue }
                        if values?.isRegularFile == true && supportedExtensions.contains(fileURL.pathExtension.lowercased()) {
                            results.append(fileURL)
                        }
                    }
                }
            } else {
                if let entries = try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) {
                    for fileURL in entries where supportedExtensions.contains(fileURL.pathExtension.lowercased()) {
                        results.append(fileURL)
                    }
                }
            }
        }

        return results.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    public static func analyzeFile(at url: URL) -> FFTAuditReport {
        analyzeFileBundle(at: url, includeSpectrogram: false).report
    }

    public static func analyzeFileBundle(at url: URL, includeSpectrogram: Bool) -> AnalysisBundle {
        let ext = url.pathExtension.lowercased()
        let fileName = url.lastPathComponent

        if knownLossyExtensions.contains(ext) {
            // Still try reading basic audio header metadata so JSON/CSV reports accurate rate/duration.
            var metaRate: Double = 0
            var metaChannels = 0
            var metaDuration: Double = 0
            if let probe = try? AVAudioFile(forReading: url) {
                metaRate = probe.fileFormat.sampleRate
                metaChannels = Int(probe.fileFormat.channelCount)
                metaDuration = metaRate > 0 ? Double(probe.length) / metaRate : 0
            }
            let rep = FFTAuditReport(
                filePath: url.path,
                fileName: fileName,
                formatLabel: ext.uppercased(),
                sampleRateHz: metaRate,
                bitDepth: 0,
                channels: metaChannels,
                durationSeconds: metaDuration,
                fftSize: defaultFFTSize,
                windowsAnalyzed: 0,
                silentWindowsSkipped: 0,
                verdict: .knownLossy,
                estimatedCutoffKHz: nil,
                steepestDropDBPerKHz: nil,
                highBandResidualDB: nil,
                hiResExtensionDB: nil,
                cdWallDropDB: nil,
                bitDepthAudit: nil,
                spectrumPoints: [],
                note: "Container/codec is inherently lossy (\(ext.uppercased())); no transcode inference required."
            )
            return AnalysisBundle(report: rep, spectrogram: nil)
        }

        do {
            let audioFile = try AVAudioFile(forReading: url)
            let fileFormat = audioFile.fileFormat
            let asbd = fileFormat.streamDescription.pointee
            let sampleRate = fileFormat.sampleRate
            let channels = Int(fileFormat.channelCount)
            let totalFrames = audioFile.length
            let duration = sampleRate > 0 ? Double(totalFrames) / sampleRate : 0
            let bitDepth = detectBitDepth(fileFormat: fileFormat, asbd: asbd)
            let formatID = asbd.mFormatID
            let codecLabel = describeCodec(formatID: formatID, fallbackExt: ext)

            if formatID == kAudioFormatMPEG4AAC || formatID == kAudioFormatMPEGLayer3 || formatID == kAudioFormatOpus {
                let rep = FFTAuditReport(
                    filePath: url.path,
                    fileName: fileName,
                    formatLabel: codecLabel,
                    sampleRateHz: sampleRate,
                    bitDepth: bitDepth,
                    channels: channels,
                    durationSeconds: duration,
                    fftSize: defaultFFTSize,
                    windowsAnalyzed: 0,
                    silentWindowsSkipped: 0,
                    verdict: .knownLossy,
                    estimatedCutoffKHz: nil,
                    steepestDropDBPerKHz: nil,
                    highBandResidualDB: nil,
                    hiResExtensionDB: nil,
                    cdWallDropDB: nil,
                    bitDepthAudit: nil,
                    spectrumPoints: [],
                    note: "Stream codec inside .\(ext) is lossy (\(codecLabel))."
                )
                return AnalysisBundle(report: rep, spectrogram: nil)
            }

            guard sampleRate >= 40_000, channels >= 1, totalFrames >= AVAudioFramePosition(defaultFFTSize) else {
                let rep = FFTAuditReport(
                    filePath: url.path,
                    fileName: fileName,
                    formatLabel: codecLabel,
                    sampleRateHz: sampleRate,
                    bitDepth: bitDepth,
                    channels: channels,
                    durationSeconds: duration,
                    fftSize: defaultFFTSize,
                    windowsAnalyzed: 0,
                    silentWindowsSkipped: 0,
                    verdict: .unsupported,
                    estimatedCutoffKHz: nil,
                    steepestDropDBPerKHz: nil,
                    highBandResidualDB: nil,
                    hiResExtensionDB: nil,
                    cdWallDropDB: nil,
                    bitDepthAudit: nil,
                    spectrumPoints: [],
                    note: "Track is too short or sample rate is below 40 kHz for reliable 16K FFT inspection."
                )
                return AnalysisBundle(report: rep, spectrogram: nil)
            }

            // 1. Multi-segment Float PCM extraction (25% / 50% / 75% slices of 7s each) to avoid quiet bridges/intros.
            let channelData = try readMultiSegmentFloatPCM(audioFile: audioFile, sampleRate: sampleRate, totalFrames: totalFrames)

            // 2. Mathematical 24-bit zero-padding verification via raw Int32 PCM (for declared >=24-bit integer tracks).
            let bitAudit: BitDepthAudit?
            if bitDepth >= 24 && (asbd.mFormatFlags & kAudioFormatFlagIsFloat) == 0 {
                let int32Samples = (try? readInt32SampleSlice(url: url, sampleRate: sampleRate, totalFrames: totalFrames)) ?? []
                bitAudit = inspectEffectiveBitDepth(int32Samples: int32Samples, declaredBitDepth: bitDepth)
            } else if bitDepth == 16 {
                bitAudit = BitDepthAudit(
                    declaredBitDepth: 16,
                    effectiveBitDepth: 16,
                    verdict: .standard16Bit,
                    lower8ZeroRatio: nil,
                    nonSilentSamplesInspected: 0,
                    note: "Standard 16-bit Red Book PCM container."
                )
            } else {
                bitAudit = nil
            }

            let report = analyzePCM(
                channels: channelData,
                sampleRate: sampleRate,
                filePath: url.path,
                fileName: fileName,
                formatLabel: codecLabel,
                bitDepth: bitDepth,
                durationSeconds: duration,
                bitDepthAudit: bitAudit
            )

            // 3. Optional 2D STFT spectrogram grid for PNG export
            let specGrid: SpectrogramGrid?
            if includeSpectrogram {
                specGrid = try? buildSpectrogramGrid(url: url, sampleRate: sampleRate, totalFrames: totalFrames, durationSeconds: duration)
            } else {
                specGrid = nil
            }

            return AnalysisBundle(report: report, spectrogram: specGrid)
        } catch {
            let rep = FFTAuditReport(
                filePath: url.path,
                fileName: fileName,
                formatLabel: ext.uppercased(),
                sampleRateHz: 0,
                bitDepth: 0,
                channels: 0,
                durationSeconds: 0,
                fftSize: defaultFFTSize,
                windowsAnalyzed: 0,
                silentWindowsSkipped: 0,
                verdict: .unsupported,
                estimatedCutoffKHz: nil,
                steepestDropDBPerKHz: nil,
                highBandResidualDB: nil,
                hiResExtensionDB: nil,
                cdWallDropDB: nil,
                bitDepthAudit: nil,
                spectrumPoints: [],
                note: "Unable to decode file with macOS AudioToolbox: \(error.localizedDescription)"
            )
            return AnalysisBundle(report: rep, spectrogram: nil)
        }
    }

    // MARK: - Mathematical 24-bit Zero-Padding Audit

    /// Inspects left-aligned 32-bit signed integer PCM samples (`pcmFormatInt32`).
    /// In Core Audio, 16-bit PCM occupies bits [31:16] (leaving bits [15:8] = 0),
    /// whereas genuine 24-bit PCM actively populates bits [15:8].
    public static func inspectEffectiveBitDepth(int32Samples: [Int32], declaredBitDepth: Int) -> BitDepthAudit {
        guard declaredBitDepth >= 24 else {
            return BitDepthAudit(
                declaredBitDepth: declaredBitDepth,
                effectiveBitDepth: declaredBitDepth,
                verdict: declaredBitDepth == 16 ? .standard16Bit : .notApplicable,
                lower8ZeroRatio: nil,
                nonSilentSamplesInspected: 0,
                note: "Declared \(declaredBitDepth)-bit PCM."
            )
        }

        var nonSilentCount = 0
        var lower8ZeroCount = 0

        for s in int32Samples {
            let bits = UInt32(bitPattern: s)
            if bits == 0 { continue }
            nonSilentCount += 1
            if (bits & 0x0000_FF00) == 0 {
                lower8ZeroCount += 1
            }
        }

        guard nonSilentCount >= 2_048 else {
            return BitDepthAudit(
                declaredBitDepth: declaredBitDepth,
                effectiveBitDepth: declaredBitDepth,
                verdict: .notApplicable,
                lower8ZeroRatio: nil,
                nonSilentSamplesInspected: nonSilentCount,
                note: "Too few non-silent samples to verify effective bit depth."
            )
        }

        let zeroRatio = Double(lower8ZeroCount) / Double(nonSilentCount)
        if zeroRatio >= 0.9995 {
            return BitDepthAudit(
                declaredBitDepth: declaredBitDepth,
                effectiveBitDepth: 16,
                verdict: .zeroPadded16Bit,
                lower8ZeroRatio: zeroRatio,
                nonSilentSamplesInspected: nonSilentCount,
                note: String(format: "16-bit audio zero-padded inside %d-bit container (%.2f%% of %d samples have zero lower 8 bits).", declaredBitDepth, zeroRatio * 100.0, nonSilentCount)
            )
        }

        return BitDepthAudit(
            declaredBitDepth: declaredBitDepth,
            effectiveBitDepth: declaredBitDepth,
            verdict: .genuineHighBit,
            lower8ZeroRatio: zeroRatio,
            nonSilentSamplesInspected: nonSilentCount,
            note: String(format: "Genuine >16-bit precision active (lower 8 bits populated in %.1f%% of %d samples).", (1.0 - zeroRatio) * 100.0, nonSilentCount)
        )
    }

    // MARK: - Core 16K Blackman-Harris FFT Analysis

    public static func analyzePCM(
        channels: [[Float]],
        sampleRate: Double,
        filePath: String = "<memory>",
        fileName: String = "<memory>",
        formatLabel: String = "PCM",
        bitDepth: Int = 16,
        durationSeconds: Double = 0,
        bitDepthAudit: BitDepthAudit? = nil
    ) -> FFTAuditReport {
        let fftSize = defaultFFTSize
        let log2n = vDSP_Length(round(log2(Double(fftSize))))
        let halfN = fftSize / 2

        guard let firstChannel = channels.first, firstChannel.count >= fftSize else {
            return FFTAuditReport(
                filePath: filePath,
                fileName: fileName,
                formatLabel: formatLabel,
                sampleRateHz: sampleRate,
                bitDepth: bitDepth,
                channels: channels.count,
                durationSeconds: durationSeconds,
                fftSize: fftSize,
                windowsAnalyzed: 0,
                silentWindowsSkipped: 0,
                verdict: .unsupported,
                estimatedCutoffKHz: nil,
                steepestDropDBPerKHz: nil,
                highBandResidualDB: nil,
                hiResExtensionDB: nil,
                cdWallDropDB: nil,
                bitDepthAudit: bitDepthAudit,
                spectrumPoints: [],
                note: "Not enough samples for a 16,384-point FFT."
            )
        }

        let window = makeBlackmanHarrisWindow(size: fftSize)

        guard let fft = vDSP.FFT(log2n: log2n, radix: .radix2, ofType: DSPSplitComplex.self) else {
            return FFTAuditReport(
                filePath: filePath,
                fileName: fileName,
                formatLabel: formatLabel,
                sampleRateHz: sampleRate,
                bitDepth: bitDepth,
                channels: channels.count,
                durationSeconds: durationSeconds,
                fftSize: fftSize,
                windowsAnalyzed: 0,
                silentWindowsSkipped: 0,
                verdict: .unsupported,
                estimatedCutoffKHz: nil,
                steepestDropDBPerKHz: nil,
                highBandResidualDB: nil,
                hiResExtensionDB: nil,
                cdWallDropDB: nil,
                bitDepthAudit: bitDepthAudit,
                spectrumPoints: [],
                note: "Failed to initialize Accelerate vDSP FFT."
            )
        }

        let hopSize = fftSize / 2
        let sampleCount = firstChannel.count
        var avgPower = [Double](repeating: 0, count: halfN)
        var fallbackPower = [Double](repeating: 0, count: halfN)
        var windowsAnalyzed = 0
        var fallbackWindows = 0
        var silentWindowsSkipped = 0

        var windowed = [Float](repeating: 0, count: fftSize)
        var realIn = [Float](repeating: 0, count: halfN)
        var imagIn = [Float](repeating: 0, count: halfN)
        var realOut = [Float](repeating: 0, count: halfN)
        var imagOut = [Float](repeating: 0, count: halfN)
        var magSq = [Float](repeating: 0, count: halfN)

        let activeChannels = Array(channels.prefix(2))
        // Skip near-silent frames (< -65 dBFS RMS) so quiet intros/bridges never dilute spectral statistics.
        let silenceRMSThreshold: Float = 0.0005623 // ~ -65 dBFS

        var offset = 0
        while offset + fftSize <= sampleCount {
            var maxChannelRMS: Float = 0
            for ch in activeChannels {
                guard offset + fftSize <= ch.count else { continue }
                var rms: Float = 0
                ch.withUnsafeBufferPointer { chPtr in
                    vDSP_rmsqv(chPtr.baseAddress! + offset, 1, &rms, vDSP_Length(fftSize))
                }
                if rms > maxChannelRMS { maxChannelRMS = rms }
            }

            var windowPower = [Double](repeating: 0, count: halfN)
            for ch in activeChannels {
                guard offset + fftSize <= ch.count else { continue }
                ch.withUnsafeBufferPointer { chPtr in
                    vDSP_vmul(chPtr.baseAddress! + offset, 1, window, 1, &windowed, 1, vDSP_Length(fftSize))
                }
                realIn.withUnsafeMutableBufferPointer { rIn in
                    imagIn.withUnsafeMutableBufferPointer { iIn in
                        realOut.withUnsafeMutableBufferPointer { rOut in
                            imagOut.withUnsafeMutableBufferPointer { iOut in
                                var splitIn = DSPSplitComplex(realp: rIn.baseAddress!, imagp: iIn.baseAddress!)
                                var splitOut = DSPSplitComplex(realp: rOut.baseAddress!, imagp: iOut.baseAddress!)
                                windowed.withUnsafeBytes { rawBuf in
                                    let complexPtr = rawBuf.bindMemory(to: DSPComplex.self)
                                    vDSP_ctoz(complexPtr.baseAddress!, 2, &splitIn, 1, vDSP_Length(halfN))
                                }
                                fft.forward(input: splitIn, output: &splitOut)
                                vDSP_zvmags(&splitOut, 1, &magSq, 1, vDSP_Length(halfN))
                            }
                        }
                    }
                }
                for bin in 0..<halfN {
                    windowPower[bin] += Double(magSq[bin])
                }
            }
            let chScale = 1.0 / Double(max(1, activeChannels.count))
            for bin in 0..<halfN {
                fallbackPower[bin] += windowPower[bin] * chScale
            }
            fallbackWindows += 1

            if maxChannelRMS >= silenceRMSThreshold {
                for bin in 0..<halfN {
                    avgPower[bin] += windowPower[bin] * chScale
                }
                windowsAnalyzed += 1
            } else {
                silentWindowsSkipped += 1
            }

            offset += hopSize
        }

        // If every single window was ultra-quiet, fall back to all windows rather than dividing by zero.
        let usedPower: [Double]
        let usedWindows: Int
        if windowsAnalyzed > 0 {
            usedPower = avgPower
            usedWindows = windowsAnalyzed
        } else {
            usedPower = fallbackPower
            usedWindows = max(1, fallbackWindows)
            silentWindowsSkipped = 0
        }

        let normScale = 1.0 / (Double(usedWindows) * Double(fftSize) * Double(fftSize))
        let binHz = sampleRate / Double(fftSize)

        func bandDB(lowHz: Double, highHz: Double) -> Double? {
            let startBin = max(1, Int((lowHz / binHz).rounded(.up)))
            let endBin = min(halfN - 1, Int((highHz / binHz).rounded(.down)))
            guard endBin >= startBin else { return nil }
            var sum = 0.0
            for b in startBin...endBin {
                sum += usedPower[b] * normScale
            }
            let mean = sum / Double(endBin - startBin + 1)
            return 10.0 * log10(max(mean, 1e-16))
        }

        let refDB = bandDB(lowHz: 8_000, highHz: 14_000) ?? -120.0
        let highResidualAbs = bandDB(lowHz: 19_000, highHz: min(21_500, sampleRate * 0.49)) ?? -150.0
        let highResidualRel = highResidualAbs - refDB

        let hiResExt: Double?
        let cdWallDrop: Double?
        if sampleRate >= 88_000 {
            if let ultraAbs = bandDB(lowHz: 23_500, highHz: min(40_000, sampleRate * 0.48)) {
                hiResExt = ultraAbs - refDB
            } else {
                hiResExt = nil
            }
            // Detect sharp CD (22.05 kHz) or 48k (24 kHz) brickwall inside a Hi-Res (>=88.2 kHz) container
            let cdPre = bandDB(lowHz: 18_000, highHz: 21_200) ?? -150.0
            let cdPost = bandDB(lowHz: 23_000, highHz: 27_000) ?? -150.0
            let drop44 = cdPre - cdPost

            let k48Pre = bandDB(lowHz: 20_000, highHz: 23_200) ?? -150.0
            let k48Post = bandDB(lowHz: 25_000, highHz: 29_000) ?? -150.0
            let drop48 = k48Pre - k48Post

            cdWallDrop = max(drop44, drop48)
        } else {
            hiResExt = nil
            cdWallDrop = nil
        }

        // Build 0.5 kHz spectrum profile from 8 kHz to 24 kHz (or up to 40 kHz for Hi-Res display)
        let maxDisplayKHz = min(sampleRate >= 88_000 ? 40.0 : 24.0, (sampleRate * 0.495) / 1000.0)
        var points: [SpectrumBinPoint] = []
        var f = 8.0
        while f <= maxDisplayKHz + 0.001 {
            let db = bandDB(lowHz: max(100, (f - 0.25) * 1000.0), highHz: min(sampleRate * 0.498, (f + 0.25) * 1000.0)) ?? -150.0
            points.append(SpectrumBinPoint(frequencyKHz: (f * 10).rounded() / 10.0, levelDB: db))
            f += 0.5
        }

        // Measure steepest 1 kHz drop between 14.0 kHz and 20.5 kHz (lossy transcode cliff zone)
        var steepestDrop = 0.0
        var steepestFreq: Double?
        for idx in 0..<points.count {
            let freq = points[idx].frequencyKHz
            guard freq >= 14.0, freq <= 20.5, idx + 2 < points.count else { continue }
            let drop = points[idx].levelDB - points[idx + 2].levelDB
            if drop > steepestDrop {
                steepestDrop = drop
                steepestFreq = points[idx + 1].frequencyKHz
            }
        }

        // Estimate sustained cutoff frequency (first frequency >= 14 kHz where all remaining bins up to 21.5 kHz stay >= 30 dB below refDB)
        var estimatedCutoff: Double?
        for idx in 0..<points.count {
            let freq = points[idx].frequencyKHz
            guard freq >= 14.0, freq <= 21.0 else { continue }
            let tail = points[idx...].filter { $0.frequencyKHz <= 21.5 }
            if !tail.isEmpty && tail.allSatisfy({ ($0.levelDB - refDB) <= -30.0 }) {
                estimatedCutoff = freq
                break
            }
        }

        // If no <21 kHz MP3 cutoff was found on a Hi-Res file, check for a CD/48k Nyquist wall at 22.0–24.5 kHz
        var hiResCutoffKHz: Double?
        if estimatedCutoff == nil && sampleRate >= 88_000 {
            for idx in 0..<points.count {
                let freq = points[idx].frequencyKHz
                guard freq >= 21.5, freq <= 25.0 else { continue }
                let tail = points[idx...].filter { $0.frequencyKHz <= 36.0 }
                if !tail.isEmpty && tail.allSatisfy({ ($0.levelDB - refDB) <= -35.0 }) {
                    hiResCutoffKHz = freq
                    break
                }
            }
        }

        // Conservative 4-tier classification
        let verdict: LosslessVerdict
        let note: String
        if refDB < -90.0 {
            verdict = .inconclusive
            note = "Mid-high band (8–14 kHz) energy is extremely quiet (\(String(format: "%.1f", refDB)) dB); mastering/silence prevents reliable judgment."
        } else if let cutoff = estimatedCutoff, cutoff <= 19.5, steepestDrop >= 18.0, highResidualRel <= -34.0 {
            verdict = .suspectTranscode
            note = String(format: "Sharp brickwall cutoff around %.1f kHz (steepest drop %.1f dB/kHz, 19–21.5 kHz residual %.1f dB rel ref).", cutoff, steepestDrop, highResidualRel)
        } else if (estimatedCutoff != nil && (estimatedCutoff ?? 22.0) <= 20.0 && highResidualRel <= -30.0) || (steepestDrop >= 14.0 && highResidualRel <= -28.0) {
            verdict = .inconclusive
            note = String(format: "Noticeable high-frequency roll-off (steepest drop %.1f dB/kHz at ~%.1f kHz). Could be a high-bitrate transcode OR natural acoustic/vintage mastering.", steepestDrop, steepestFreq ?? 19.0)
        } else if sampleRate >= 88_000,
                  let wallDrop = cdWallDrop,
                  let ultra = hiResExt,
                  wallDrop >= 24.0,
                  ultra <= -38.0 {
            verdict = .suspectUpsampledHiRes
            let wallFreq = hiResCutoffKHz ?? 22.0
            note = String(format: "CD-band audio is intact, but a sharp %.1f dB brickwall at ~%.1f kHz leaves 23.5–40 kHz empty (%.1f dB rel ref) — likely upsampled from 44.1/48 kHz.", wallDrop, wallFreq, ultra)
        } else {
            verdict = .cleanLossless
            if let ultra = hiResExt, ultra > -45.0 {
                note = String(format: "Full-band lossless energy preserved with genuine Hi-Res ultrasonic extension (23.5–40 kHz: %.1f dB rel ref).", ultra)
            } else {
                note = String(format: "No obvious lossy brickwall cutoff detected (19–21.5 kHz residual %.1f dB rel ref).", highResidualRel)
            }
        }

        return FFTAuditReport(
            filePath: filePath,
            fileName: fileName,
            formatLabel: formatLabel,
            sampleRateHz: sampleRate,
            bitDepth: bitDepth,
            channels: channels.count,
            durationSeconds: durationSeconds,
            fftSize: fftSize,
            windowsAnalyzed: usedWindows,
            silentWindowsSkipped: silentWindowsSkipped,
            verdict: verdict,
            estimatedCutoffKHz: estimatedCutoff ?? hiResCutoffKHz,
            steepestDropDBPerKHz: steepestDrop > 0 ? steepestDrop : nil,
            highBandResidualDB: highResidualRel,
            hiResExtensionDB: hiResExt,
            cdWallDropDB: cdWallDrop,
            bitDepthAudit: bitDepthAudit,
            spectrumPoints: points,
            note: note
        )
    }

    // MARK: - Audio Decoding Helpers

    private static func readMultiSegmentFloatPCM(
        audioFile: AVAudioFile,
        sampleRate: Double,
        totalFrames: AVAudioFramePosition
    ) throws -> [[Float]] {
        let processingFormat = audioFile.processingFormat
        let chCount = Int(processingFormat.channelCount)
        var channelData: [[Float]] = Array(repeating: [], count: chCount)
        let chunkFrames: AVAudioFrameCount = 32_768

        guard let buffer = AVAudioPCMBuffer(pcmFormat: processingFormat, frameCapacity: chunkFrames) else {
            throw NSError(domain: "LosslessFFTCheck", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to allocate PCM buffer"])
        }

        let maxTotalFrames = AVAudioFramePosition(sampleRate * 21.0)
        let segments: [(start: AVAudioFramePosition, length: AVAudioFramePosition)]
        if totalFrames <= maxTotalFrames {
            segments = [(0, totalFrames)]
        } else {
            let sliceLen = AVAudioFramePosition(sampleRate * 7.0)
            let p25 = max(0, min(totalFrames - sliceLen, AVAudioFramePosition(Double(totalFrames) * 0.25) - sliceLen / 2))
            let p50 = max(0, min(totalFrames - sliceLen, AVAudioFramePosition(Double(totalFrames) * 0.50) - sliceLen / 2))
            let p75 = max(0, min(totalFrames - sliceLen, AVAudioFramePosition(Double(totalFrames) * 0.75) - sliceLen / 2))
            segments = [(p25, sliceLen), (p50, sliceLen), (p75, sliceLen)]
        }

        for seg in segments {
            audioFile.framePosition = seg.start
            var remaining = seg.length
            while remaining > 0 {
                let toRead = AVAudioFrameCount(min(AVAudioFramePosition(chunkFrames), remaining))
                try audioFile.read(into: buffer, frameCount: toRead)
                let readCount = Int(buffer.frameLength)
                if readCount == 0 { break }
                if let floatChannels = buffer.floatChannelData {
                    for ch in 0..<chCount {
                        channelData[ch].append(contentsOf: UnsafeBufferPointer(start: floatChannels[ch], count: readCount))
                    }
                }
                remaining -= AVAudioFramePosition(readCount)
            }
        }
        return channelData
    }

    private static func readInt32SampleSlice(url: URL, sampleRate: Double, totalFrames: AVAudioFramePosition) throws -> [Int32] {
        let intFile = try AVAudioFile(forReading: url, commonFormat: .pcmFormatInt32, interleaved: false)
        let fmt = intFile.processingFormat
        let targetFrames = min(totalFrames, AVAudioFramePosition(sampleRate * 6.0))
        let startFrame = max(0, (totalFrames - targetFrames) / 2)
        intFile.framePosition = startFrame

        let chunk: AVAudioFrameCount = 32_768
        guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: chunk) else { return [] }
        var out: [Int32] = []
        out.reserveCapacity(min(Int(targetFrames), 600_000))

        var remaining = targetFrames
        while remaining > 0 && out.count < 600_000 {
            let toRead = AVAudioFrameCount(min(AVAudioFramePosition(chunk), remaining))
            try intFile.read(into: buf, frameCount: toRead)
            let count = Int(buf.frameLength)
            if count == 0 { break }
            if let chData = buf.int32ChannelData {
                let ptr = chData[0]
                out.append(contentsOf: UnsafeBufferPointer(start: ptr, count: count))
            }
            remaining -= AVAudioFramePosition(count)
        }
        return out
    }

    /// Computes a genuine 2D Time-Frequency STFT spectrogram grid across the entire track for PNG export.
    public static func buildSpectrogramGrid(
        url: URL,
        sampleRate: Double,
        totalFrames: AVAudioFramePosition,
        durationSeconds: Double,
        columns: Int = 240,
        freqRows: Int = 256
    ) throws -> SpectrogramGrid {
        let stftSize = 4_096
        let halfN = stftSize / 2
        let log2n = vDSP_Length(round(log2(Double(stftSize))))
        guard let fft = vDSP.FFT(log2n: log2n, radix: .radix2, ofType: DSPSplitComplex.self) else {
            throw NSError(domain: "LosslessFFTCheck", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to initialize STFT"])
        }

        let audioFile = try AVAudioFile(forReading: url)
        let processingFormat = audioFile.processingFormat
        let chCount = Int(processingFormat.channelCount)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: processingFormat, frameCapacity: AVAudioFrameCount(stftSize)) else {
            throw NSError(domain: "LosslessFFTCheck", code: 3, userInfo: [NSLocalizedDescriptionKey: "Failed to allocate STFT buffer"])
        }

        let window = makeBlackmanHarrisWindow(size: stftSize)
        var mono = [Float](repeating: 0, count: stftSize)
        var windowed = [Float](repeating: 0, count: stftSize)
        var realIn = [Float](repeating: 0, count: halfN)
        var imagIn = [Float](repeating: 0, count: halfN)
        var realOut = [Float](repeating: 0, count: halfN)
        var imagOut = [Float](repeating: 0, count: halfN)
        var magSq = [Float](repeating: 0, count: halfN)

        let maxFreqHz = min(sampleRate * 0.5, sampleRate >= 88_000 ? 48_000.0 : sampleRate * 0.5)
        let binHz = sampleRate / Double(stftSize)
        let normScale = 1.0 / (Double(stftSize) * Double(stftSize))

        var gridDB = [Float](repeating: -120.0, count: columns * freqRows)
        var avgPowRows = [Double](repeating: 0, count: freqRows)
        let maxStart = max(0, totalFrames - AVAudioFramePosition(stftSize))

        for col in 0..<columns {
            let frac = columns > 1 ? Double(col) / Double(columns - 1) : 0.5
            let pos = AVAudioFramePosition(Double(maxStart) * frac)
            audioFile.framePosition = pos
            try audioFile.read(into: buffer, frameCount: AVAudioFrameCount(stftSize))
            let readLen = Int(buffer.frameLength)
            if readLen < stftSize {
                for i in readLen..<stftSize { mono[i] = 0 }
            }
            if let floatCh = buffer.floatChannelData, readLen > 0 {
                let activeCh = min(2, chCount)
                let scale = 1.0 / Float(max(1, activeCh))
                for i in 0..<readLen {
                    var sum: Float = 0
                    for c in 0..<activeCh { sum += floatCh[c][i] }
                    mono[i] = sum * scale
                }
            }

            vDSP_vmul(mono, 1, window, 1, &windowed, 1, vDSP_Length(stftSize))
            realIn.withUnsafeMutableBufferPointer { rIn in
                imagIn.withUnsafeMutableBufferPointer { iIn in
                    realOut.withUnsafeMutableBufferPointer { rOut in
                        imagOut.withUnsafeMutableBufferPointer { iOut in
                            var splitIn = DSPSplitComplex(realp: rIn.baseAddress!, imagp: iIn.baseAddress!)
                            var splitOut = DSPSplitComplex(realp: rOut.baseAddress!, imagp: iOut.baseAddress!)
                            windowed.withUnsafeBytes { rawBuf in
                                let cPtr = rawBuf.bindMemory(to: DSPComplex.self)
                                vDSP_ctoz(cPtr.baseAddress!, 2, &splitIn, 1, vDSP_Length(halfN))
                            }
                            fft.forward(input: splitIn, output: &splitOut)
                            vDSP_zvmags(&splitOut, 1, &magSq, 1, vDSP_Length(halfN))
                        }
                    }
                }
            }

            for row in 0..<freqRows {
                let fLow = (Double(row) / Double(freqRows)) * maxFreqHz
                let fHigh = (Double(row + 1) / Double(freqRows)) * maxFreqHz
                let bStart = max(1, min(halfN - 1, Int((fLow / binHz).rounded(.down))))
                let bEnd = max(bStart, min(halfN - 1, Int((fHigh / binHz).rounded(.up))))
                var peakPow = 0.0
                for b in bStart...bEnd {
                    let p = Double(magSq[b]) * normScale
                    if p > peakPow { peakPow = p }
                }
                avgPowRows[row] += peakPow
                let db = Float(max(-120.0, min(0.0, 10.0 * log10(max(peakPow, 1e-12)))))
                gridDB[col * freqRows + row] = db
            }
        }

        let avgProfile: [Float] = avgPowRows.map { sum in
            let mean = sum / Double(max(1, columns))
            return Float(max(-120.0, min(0.0, 10.0 * log10(max(mean, 1e-12)))))
        }

        return SpectrogramGrid(
            timeColumns: columns,
            freqRows: freqRows,
            maxFreqHz: maxFreqHz,
            durationSeconds: durationSeconds,
            dbValues: gridDB,
            avgProfileDB: avgProfile
        )
    }

    private static func makeBlackmanHarrisWindow(size: Int) -> [Float] {
        var window = [Float](repeating: 0, count: size)
        let a0: Double = 0.35875
        let a1: Double = 0.48829
        let a2: Double = 0.14128
        let a3: Double = 0.01168
        let denom = Double(size - 1)
        for n in 0..<size {
            let phase = 2.0 * Double.pi * Double(n) / denom
            let w = a0 - a1 * cos(phase) + a2 * cos(2.0 * phase) - a3 * cos(3.0 * phase)
            window[n] = Float(w)
        }
        return window
    }

    private static func detectBitDepth(fileFormat: AVAudioFormat, asbd: AudioStreamBasicDescription) -> Int {
        if asbd.mBitsPerChannel > 0 {
            return Int(asbd.mBitsPerChannel)
        }
        if let bitDepthNum = fileFormat.settings[AVLinearPCMBitDepthKey] as? Int, bitDepthNum > 0 {
            return bitDepthNum
        }
        switch asbd.mFormatFlags {
        case 1: return 16
        case 2: return 20
        case 3: return 24
        case 4: return 32
        default: return 16
        }
    }

    private static func describeCodec(formatID: AudioFormatID, fallbackExt: String) -> String {
        switch formatID {
        case kAudioFormatFLAC: return "FLAC"
        case kAudioFormatAppleLossless: return "ALAC"
        case kAudioFormatLinearPCM: return fallbackExt.uppercased()
        case kAudioFormatMPEG4AAC: return "AAC"
        case kAudioFormatMPEGLayer3: return "MP3"
        case kAudioFormatOpus: return "Opus"
        default: return fallbackExt.uppercased()
        }
    }
}
