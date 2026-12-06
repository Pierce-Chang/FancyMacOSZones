// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "FancyMacOSZones",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "FancyMacOSZones", targets: ["FancyMacOSZones"]),
        .library(name: "ZonesCore", targets: ["ZonesCore"]),
    ],
    targets: [
        // Pure, AppKit-free logic: models, templates, geometry, hit testing, editor math.
        .target(name: "ZonesCore"),
        // The menu bar app.
        .executableTarget(
            name: "FancyMacOSZones",
            dependencies: ["ZonesCore"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("Carbon"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("SwiftUI"),
            ]
        ),
        .testTarget(name: "ZonesCoreTests", dependencies: ["ZonesCore"]),
    ]
)
