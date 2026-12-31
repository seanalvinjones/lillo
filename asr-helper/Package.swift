// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "LilloASR",
    platforms: [.macOS("26.0")],
    dependencies: [.package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.17.7", traits: [])],
    targets: [.executableTarget(name: "lillo-asr", dependencies: [.product(name: "FluidAudio", package: "FluidAudio")], swiftSettings: [.unsafeFlags(["-parse-as-library"])]),
              .testTarget(name: "LilloASRTests", dependencies: ["lillo-asr"])]
)
