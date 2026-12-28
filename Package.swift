// swift-tools-version: 6.2
import PackageDescription

let main: [SwiftSetting] = [.defaultIsolation(MainActor.self)]
let package = Package(
  name: "YiTiao",
  platforms: [.macOS("26.4")],
  dependencies: [
    .package(url: "https://github.com/sindresorhus/KeyboardShortcuts", from: "3.1.0"),
    .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.11.1"),
  ],
  targets: [
    .target(name: "YiTiaoCore", swiftSettings: main),
    .target(name: "YiTiaoPlatform", dependencies: ["YiTiaoCore"], swiftSettings: main),
    .target(name: "YiTiaoUI", dependencies: ["YiTiaoCore"], swiftSettings: main),
    .executableTarget(name: "YiTiaoApp", dependencies: ["YiTiaoCore", "YiTiaoPlatform", "YiTiaoUI", "KeyboardShortcuts"], swiftSettings: main),
    .executableTarget(
      name: "YiTiaoUpdater", dependencies: [.product(name: "Sparkle", package: "Sparkle")], swiftSettings: main,
      linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]),
    .executableTarget(name: "FillHarness", dependencies: ["YiTiaoCore", "YiTiaoPlatform", "YiTiaoUI"], swiftSettings: main),
    .executableTarget(name: "BarSnapshots", dependencies: ["YiTiaoCore", "YiTiaoUI"], swiftSettings: main),
    .testTarget(name: "YiTiaoCoreTests", dependencies: ["YiTiaoCore"], swiftSettings: main),
    .testTarget(name: "YiTiaoUITests", dependencies: ["YiTiaoCore", "YiTiaoUI"], swiftSettings: main),
  ]
)
