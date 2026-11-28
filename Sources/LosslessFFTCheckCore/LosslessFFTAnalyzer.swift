import Foundation
import Accelerate
import AVFoundation
import AudioToolbox

public enum LosslessVerdict: String, Codable, Equatable, Sendable {
    case cleanLossless = "CLEAN LOSSLESS"
    case inconclusive = "INCONCLUSIVE"
    case suspectTranscode = "SUSPECT LOSSY TRANSCODE"
    case knownLossy = "KNOWN LOSSY FORMAT"
    case unsupported = "UNSUPPORTED / TOO SHORT"
}

public struct SpectrumBinPoint: Codable, Equatable, Sendable {
    public let frequencyKHz: Double
    public let levelDB: Double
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
    public let verdict: LosslessVerdict
    public let estimatedCutoffKHz: Double?
    public let steepestDropDBPerKHz: Double?
    public let highBandResidualDB: Double?
    public let hiResExtensionDB: Double?
    public let spectrumPoints: [SpectrumBinPoint]
    public let note: String
}

public enum LosslessFFTAnalyzer {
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
        let ext = url.pathExtension.lowercased()
        let fileName = url.lastPathComponent

        if knownLossyExtensions.contains(ext) {
            return FFTAuditReport(
                filePath: url.path,
                fileName: fileName,
                formatLabel: ext.uppercased(),
                sampleRateHz: 0,
                bitDepth: 0,
                channels: 0,
                durationSeconds: 0,
                fftSize: defaultFFTSize,
                windowsAnalyzed: 0,
                verdict: .knownLossy,
                estimatedCutoffKHz: nil,
                steepestDropDBPerKHz: nil,
                highBandResidualDB: nil,
                hiResExtensionDB: nil,
                spectrumPoints: [],
                note: "Container/codec is inherently lossy (\(ext.uppercased())); no transcode inference required."
            )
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

            if formatID == kAudioFormatMPEG4AAC || formatID == kAudioFormatMPEGLayer3 || formatID == kAudioFormatOpus {
                return FFTAuditReport(
                    filePath: url.path,
                    fileName: fileName,
                    formatLabel: describeCodec(formatID: formatID, fallbackExt: ext),
                    sampleRateHz: sampleRate,
                    bitDepth: bitDepth,
                    channels: channels,
                    durationSeconds: duration,
                    fftSize: defaultFFTSize,
                    windowsAnalyzed: 0,
                    verdict: .knownLossy,
                    estimatedCutoffKHz: nil,
                    steepestDropDBPerKHz: nil,
                    highBandResidualDB: nil,
                    hiResExtensionDB: nil,
                    spectrumPoints: [],
                    note: "Stream codec inside .\(ext) is lossy (\(describeCodec(formatID: formatID, fallbackExt: ext)))."
                )
            }

            guard sampleRate >= 40_000, channels >= 1, totalFrames >= AVAudioFramePosition(defaultFFTSize) else {
                return FFTAuditReport(
                    filePath: url.path,
                    fileName: fileName,
                    formatLabel: describeCodec(formatID: formatID, fallbackExt: ext),
                    sampleRateHz: sampleRate,
                    bitDepth: bitDepth,
                    channels: channels,
                    durationSeconds: duration,
                    fftSize: defaultFFTSize,
                    windowsAnalyzed: 0,
                    verdict: .unsupported,
                    estimatedCutoffKHz: nil,
                    steepestDropDBPerKHz: nil,
                    highBandResidualDB: nil,
                    hiResExtensionDB: nil,
                    spectrumPoints: [],
                    note: "Track is too short or sample rate is below 40 kHz for reliable 16K FFT inspection."
                )
            }

            // Read up to 20 seconds from the middle of the track for steady musical energy.
            let targetFrames = min(totalFrames, AVAudioFramePosition(sampleRate * 20.0))
            let startFrame = max(0, (totalFrames - targetFrames) / 2)
            audioFile.framePosition = startFrame

            let processingFormat = audioFile.processingFormat
            var channelData: [[Float]] = Array(repeating: [], count: Int(processingFormat.channelCount))
            let chunkFrames: AVAudioFrameCount = 32_768
            var framesRemaining = targetFrames

            guard let buffer = AVAudioPCMBuffer(pcmFormat: processingFormat, frameCapacity: chunkFrames) else {
                throw NSError(domain: "LosslessFFTCheck", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to allocate PCM buffer"])
            }

            while framesRemaining > 0 {
                let toRead = AVAudioFrameCount(min(AVAudioFramePosition(chunkFrames), framesRemaining))
                try audioFile.read(into: buffer, frameCount: toRead)
                let readCount = Int(buffer.frameLength)
                if readCount == 0 { break }

                if let floatChannels = buffer.floatChannelData {
                    for ch in 0..<Int(processingFormat.channelCount) {
                        let ptr = floatChannels[ch]
                        channelData[ch].append(contentsOf: UnsafeBufferPointer(start: ptr, count: readCount))
                    }
                }
                framesRemaining -= AVAudioFramePosition(readCount)
            }

            return analyzePCM(
                channels: channelData,
                sampleRate: sampleRate,
                filePath: url.path,
                fileName: fileName,
                formatLabel: describeCodec(formatID: formatID, fallbackExt: ext),
                bitDepth: bitDepth,
                durationSeconds: duration
            )
        } catch {
            return FFTAuditReport(
                filePath: url.path,
                fileName: fileName,
                formatLabel: ext.uppercased(),
                sampleRateHz: 0,
                bitDepth: 0,
                channels: 0,
                durationSeconds: 0,
                fftSize: defaultFFTSize,
                windowsAnalyzed: 0,
                verdict: .unsupported,
                estimatedCutoffKHz: nil,
                steepestDropDBPerKHz: nil,
                highBandResidualDB: nil,
                hiResExtensionDB: nil,
                spectrumPoints: [],
                note: "Unable to decode file with macOS AudioToolbox: \(error.localizedDescription)"
            )
        }
    }

    public static func analyzePCM(
        channels: [[Float]],
        sampleRate: Double,
        filePath: String = "<memory>",
        fileName: String = "<memory>",
        formatLabel: String = "PCM",
        bitDepth: Int = 16,
        durationSeconds: Double = 0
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
                verdict: .unsupported,
                estimatedCutoffKHz: nil,
                steepestDropDBPerKHz: nil,
                highBandResidualDB: nil,
                hiResExtensionDB: nil,
                spectrumPoints: [],
                note: "Not enough samples for a 16,384-point FFT."
            )
        }

        // Exact 4-term Blackman-Harris window (sidelobes < -92 dB)
        var window = [Float](repeating: 0, count: fftSize)
        let a0: Double = 0.35875
        let a1: Double = 0.48829
        let a2: Double = 0.14128
        let a3: Double = 0.01168
        let denom = Double(fftSize - 1)
        for n in 0..<fftSize {
            let phase = 2.0 * Double.pi * Double(n) / denom
            let w = a0 - a1 * cos(phase) + a2 * cos(2.0 * phase) - a3 * cos(3.0 * phase)
            window[n] = Float(w)
        }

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
                verdict: .unsupported,
                estimatedCutoffKHz: nil,
                steepestDropDBPerKHz: nil,
                highBandResidualDB: nil,
                hiResExtensionDB: nil,
                spectrumPoints: [],
                note: "Failed to initialize Accelerate vDSP FFT."
            )
        }

        let hopSize = fftSize / 2
        let sampleCount = firstChannel.count
        var avgPower = [Double](repeating: 0, count: halfN)
        var windowsAnalyzed = 0

        var windowed = [Float](repeating: 0, count: fftSize)
        var realIn = [Float](repeating: 0, count: halfN)
        var imagIn = [Float](repeating: 0, count: halfN)
        var realOut = [Float](repeating: 0, count: halfN)
        var imagOut = [Float](repeating: 0, count: halfN)
        var magSq = [Float](repeating: 0, count: halfN)

        let activeChannels = Array(channels.prefix(2))
        var offset = 0
        while offset + fftSize <= sampleCount {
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
                avgPower[bin] += windowPower[bin] * chScale
            }
            windowsAnalyzed += 1
            offset += hopSize
        }

        let normScale = 1.0 / (Double(max(1, windowsAnalyzed)) * Double(fftSize) * Double(fftSize))
        let binHz = sampleRate / Double(fftSize)

        func bandDB(lowHz: Double, highHz: Double) -> Double? {
            let startBin = max(1, Int((lowHz / binHz).rounded(.up)))
            let endBin = min(halfN - 1, Int((highHz / binHz).rounded(.down)))
            guard endBin >= startBin else { return nil }
            var sum = 0.0
            for b in startBin...endBin {
                sum += avgPower[b] * normScale
            }
            let mean = sum / Double(endBin - startBin + 1)
            return 10.0 * log10(max(mean, 1e-16))
        }

        let refDB = bandDB(lowHz: 8_000, highHz: 14_000) ?? -120.0
        let highResidualAbs = bandDB(lowHz: 19_000, highHz: min(21_500, sampleRate * 0.49)) ?? -150.0
        let highResidualRel = highResidualAbs - refDB

        let hiResExt: Double?
        if sampleRate >= 88_000 {
            if let ultraAbs = bandDB(lowHz: 23_000, highHz: min(40_000, sampleRate * 0.48)) {
                hiResExt = ultraAbs - refDB
            } else {
                hiResExt = nil
            }
        } else {
            hiResExt = nil
        }

        // Build 0.5 kHz spectrum profile from 8 kHz to 22 kHz (or 24 kHz for >=48k)
        let maxDisplayKHz = min(24.0, (sampleRate * 0.495) / 1000.0)
        var points: [SpectrumBinPoint] = []
        var f = 8.0
        while f <= maxDisplayKHz + 0.001 {
            let db = bandDB(lowHz: max(100, (f - 0.25) * 1000.0), highHz: min(sampleRate * 0.498, (f + 0.25) * 1000.0)) ?? -150.0
            points.append(SpectrumBinPoint(frequencyKHz: (f * 10).rounded() / 10.0, levelDB: db))
            f += 0.5
        }

        // Measure steepest 1 kHz drop between 14.0 kHz and 20.5 kHz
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

        // Conservative 3-tier classification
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
        } else {
            verdict = .cleanLossless
            if let ultra = hiResExt, ultra > -45.0 {
                note = String(format: "Full-band lossless energy preserved up to Nyquist with measurable Hi-Res ultrasonic extension (23–40 kHz: %.1f dB rel ref).", ultra)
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
            windowsAnalyzed: windowsAnalyzed,
            verdict: verdict,
            estimatedCutoffKHz: estimatedCutoff,
            steepestDropDBPerKHz: steepestDrop > 0 ? steepestDrop : nil,
            highBandResidualDB: highResidualRel,
            hiResExtensionDB: hiResExt,
            spectrumPoints: points,
            note: note
        )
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
