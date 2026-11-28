import XCTest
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
}
