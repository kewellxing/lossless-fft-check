// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "lossless-fft-check",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(name: "LosslessFFTCheckCore", targets: ["LosslessFFTCheckCore"]),
        .executable(name: "lossless-fft-check", targets: ["lossless-fft-check"])
    ],
    targets: [
        .target(
            name: "LosslessFFTCheckCore",
            linkerSettings: [
                .linkedFramework("Accelerate"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreText"),
                .linkedFramework("ImageIO")
            ]
        ),
        .executableTarget(
            name: "lossless-fft-check",
            dependencies: ["LosslessFFTCheckCore"]
        ),
        .testTarget(
            name: "LosslessFFTCheckTests",
            dependencies: ["LosslessFFTCheckCore"]
        )
    ]
)
