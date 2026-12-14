// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Cantica",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "Cantica",
            path: "Sources/Cantica",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("Accelerate"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("Metal"),
                .linkedFramework("MetalKit"),
                .linkedFramework("WebKit"),
            ]
        ),
    ]
)
