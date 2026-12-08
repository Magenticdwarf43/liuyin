// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Liuyin",
    platforms: [.macOS("26.0"), .iOS("26.0")],
    products: [.library(name: "BiliCore", targets: ["BiliCore"]), .executable(name: "Liuyin", targets: ["BiliAudio"])],
    targets: [
        .target(name: "BiliCore"),
        .executableTarget(name: "BiliAudio", dependencies: ["BiliCore"], exclude: ["Assets.xcassets"]),
        .testTarget(name: "BiliCoreTests", dependencies: ["BiliCore", "BiliAudio"])
    ],
    swiftLanguageModes: [.v5]
)
