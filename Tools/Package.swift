// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "MacOSTSKMGRTools",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .executable(name: "thermal_probe", targets: ["thermal_probe"]),
        .library(name: "CPUFrequencyTierReference", targets: ["CPUFrequencyTierReference"])
    ],
    targets: [
        .executableTarget(
            name: "thermal_probe",
            path: ".",
            exclude: [
                "Package.swift",
                "ane_probe.swift",
                "cpu_frequency_tier_reference.swift",
                "package_swift_runtime_app.sh",
                "set_version.sh",
                "Tests"
            ],
            sources: ["thermal_probe.swift"]
        ),
        .target(
            name: "CPUFrequencyTierReference",
            path: ".",
            exclude: [
                "Package.swift",
                "ane_probe.swift",
                "package_swift_runtime_app.sh",
                "set_version.sh",
                "thermal_probe.swift",
                "Tests"
            ],
            sources: ["cpu_frequency_tier_reference.swift"]
        ),
        .testTarget(
            name: "CPUFrequencyTierReferenceTests",
            dependencies: ["CPUFrequencyTierReference"]
        )
    ]
)
