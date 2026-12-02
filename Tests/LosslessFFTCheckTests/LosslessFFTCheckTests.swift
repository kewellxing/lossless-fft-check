import XCTest
import AVFoundation
@testable import LosslessFFTCheckCore

final class LosslessFFTCheckTests: XCTestCase {
    private func synthesizeMultiTone(sampleRate: Double, durationSec: Double, maxFreqHz: Double) -> [Float] {
        let count = Int(sampleRate * durationSec)
        var samples = [Float](repeating: 0, count: count)
        var freqs: [Double] = []
        var f = 1_000.0
        while f <= maxFreqHz {
            freqs.append(f)
            f += 450.0
        }
        let scale = 0.35 / Double(max(1, freqs.count))
        for i in 0..<count {
            let t = Double(i) / sampleRate
            var sum = 0.0
            for (idx, freq) in freqs.enumerated() {
                sum += sin(2.0 * Double.pi * freq * t + Double(idx) * 0.7)
            }
            samples[i] = Float(sum * scale)
        }
        return samples
    }

    func testCleanFullBandLosslessClassification() {
        let fullBand = synthesizeMultiTone(sampleRate: 44_100, durationSec: 2.0, maxFreqHz: 21_400)
        let report = LosslessFFTAnalyzer.analyzePCM(
            channels: [fullBand, fullBand],
            sampleRate: 44_100,
            fileName: "clean-fullband.wav",
            formatLabel: "WAV",
            bitDepth: 16,
            durationSeconds: 2.0
        )
        XCTAssertEqual(report.verdict, .cleanLossless)
        XCTAssertGreaterThanOrEqual(report.windowsAnalyzed, 8)
        XCTAssertGreaterThan(report.highBandResidualDB ?? -100, -15.0)
    }

    func testBrickwall16kHzSuspectTranscodeClassification() {
        let cut16k = synthesizeMultiTone(sampleRate: 44_100, durationSec: 2.0, maxFreqHz: 15_800)
        let report = LosslessFFTAnalyzer.analyzePCM(
            channels: [cut16k, cut16k],
            sampleRate: 44_100,
            fileName: "suspect-16k.flac",
            formatLabel: "FLAC",
            bitDepth: 16,
            durationSeconds: 2.0
        )
        XCTAssertEqual(report.verdict, .suspectTranscode)
        XCTAssertNotNil(report.estimatedCutoffKHz)
        XCTAssertLessThanOrEqual(report.estimatedCutoffKHz ?? 22.0, 17.5)
        XCTAssertLessThan(report.highBandResidualDB ?? 0, -40.0)
    }

    func testHiResUltrasonicExtensionDetection() {
        let hiRes = synthesizeMultiTone(sampleRate: 96_000, durationSec: 1.0, maxFreqHz: 36_000)
        let report = LosslessFFTAnalyzer.analyzePCM(
            channels: [hiRes, hiRes],
            sampleRate: 96_000,
            fileName: "hires-96k.flac",
            formatLabel: "FLAC",
            bitDepth: 24,
            durationSeconds: 1.0
        )
        XCTAssertEqual(report.verdict, .cleanLossless)
        XCTAssertNotNil(report.hiResExtensionDB)
        XCTAssertGreaterThan(report.hiResExtensionDB ?? -100, -15.0)
    }

    func testFakeUpsampledHiResDetection() {
        // 96 kHz container with content strictly cut off at 21.2 kHz (CD-band upsampled to 96 kHz)
        let fakeHiRes = synthesizeMultiTone(sampleRate: 96_000, durationSec: 1.2, maxFreqHz: 21_200)
        let report = LosslessFFTAnalyzer.analyzePCM(
            channels: [fakeHiRes, fakeHiRes],
            sampleRate: 96_000,
            fileName: "fake-upsampled-96k.flac",
            formatLabel: "FLAC",
            bitDepth: 24,
            durationSeconds: 1.2
        )
        XCTAssertEqual(report.verdict, .suspectUpsampledHiRes)
        XCTAssertGreaterThan(report.cdWallDropDB ?? 0, 30.0)
        XCTAssertLessThan(report.hiResExtensionDB ?? 0, -40.0)
    }

    func testEffective24BitZeroPaddingAudit() {
        // 16-bit audio left-aligned in Int32 has lower 16 bits (including bits [15:8]) strictly zero
        var paddedSamples = [Int32](repeating: 0, count: 10_000)
        for i in 0..<paddedSamples.count {
            let s16 = Int16(truncatingIfNeeded: (i * 37) % 30_000 + 1)
            paddedSamples[i] = Int32(s16) << 16
        }
        let paddedAudit = LosslessFFTAnalyzer.inspectEffectiveBitDepth(int32Samples: paddedSamples, declaredBitDepth: 24)
        XCTAssertEqual(paddedAudit.verdict, .zeroPadded16Bit)
        XCTAssertEqual(paddedAudit.effectiveBitDepth, 16)

        // Genuine 24-bit audio actively populates bits [15:8]
        var true24Samples = [Int32](repeating: 0, count: 10_000)
        for i in 0..<true24Samples.count {
            let s24 = Int32((i * 12345) % 8_000_000 + 7)
            true24Samples[i] = s24 << 8
        }
        let trueAudit = LosslessFFTAnalyzer.inspectEffectiveBitDepth(int32Samples: true24Samples, declaredBitDepth: 24)
        XCTAssertEqual(trueAudit.verdict, .genuineHighBit)
        XCTAssertEqual(trueAudit.effectiveBitDepth, 24)
    }

    func testSilentWindowsSkippedWithoutFalseInconclusive() {
        // 1.5s of pure silence followed by 1.5s of clean full-band audio
        let silence = [Float](repeating: 0, count: Int(44_100 * 1.5))
        let music = synthesizeMultiTone(sampleRate: 44_100, durationSec: 1.5, maxFreqHz: 21_400)
        let combined = silence + music
        let report = LosslessFFTAnalyzer.analyzePCM(
            channels: [combined, combined],
            sampleRate: 44_100,
            fileName: "quiet-intro.wav",
            formatLabel: "WAV",
            bitDepth: 16,
            durationSeconds: 3.0
        )
        XCTAssertEqual(report.verdict, .cleanLossless)
        XCTAssertGreaterThan(report.silentWindowsSkipped, 0)
    }

    func testCoreGraphicsSpectrogramPNGRendering() throws {
        let fullBand = synthesizeMultiTone(sampleRate: 44_100, durationSec: 1.2, maxFreqHz: 21_400)
        let report = LosslessFFTAnalyzer.analyzePCM(
            channels: [fullBand, fullBand],
            sampleRate: 44_100,
            fileName: "render-test.flac",
            formatLabel: "FLAC",
            bitDepth: 24,
            durationSeconds: 1.2
        )
        let grid = SpectrogramGrid(
            timeColumns: 64,
            freqRows: 64,
            maxFreqHz: 22_050,
            durationSeconds: 1.2,
            dbValues: [Float](repeating: -62.0, count: 64 * 64),
            avgProfileDB: [Float](repeating: -62.0, count: 64)
        )
        let pngData = try XCTUnwrap(SpectrogramRenderer.renderPNG(report: report, grid: grid))
        XCTAssertGreaterThan(pngData.count, 15_000)
        // Verify exact PNG magic header bytes: 89 50 4E 47 0D 0A 1A 0A
        XCTAssertEqual(Array(pngData.prefix(8)), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    }
}
