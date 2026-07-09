// swift-tools-version: 6.2
import PackageDescription

// Packaging note for the standalone runtime .app wrapper:
// The final macOS 15+ app bundle must preserve:
// - AppIcon.icns
// - Assets.car
// - CFBundleIconFile = "AppIcon"
// - CFBundleIconName = "AppIcon"
// This keeps the app icon presentation intact when packaging the
// executable outside the Xcode-generated app bundle.
enum RuntimeAppPackagingDefaults {
    static let appName = "任务管理器"
    static let bundleIdentifier = "com.linqin.MacOSTSKMGR"
    static let minimumMacOSVersion = "15.0"
    static let iconBaseName = "AppIcon"
    static let requiresAssetCatalog = true
    static let requiresCFBundleIconName = true
}

let package = Package(
    name: "MacOSTSKMGR",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .executable(name: "MacOSTSKMGR", targets: ["MacOSTSKMGR"])
    ],
    targets: [
        .executableTarget(
            name: "MacOSTSKMGR"
        )
    ]
)
