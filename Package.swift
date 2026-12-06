// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TrackballScroll",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "ScrollCore", targets: ["ScrollCore"]),
        .executable(name: "TrackballScroll", targets: ["TrackballScroll"])
    ],
    targets: [
        .target(
            name: "ScrollCore",
            path: "Sources/ScrollCore"
        ),
        .executableTarget(
            name: "TrackballScroll",
            dependencies: ["ScrollCore"],
            path: "Sources/TrackballScroll",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("Security"),
                .linkedFramework("ServiceManagement")
            ]
        ),
        .testTarget(
            name: "ScrollCoreTests",
            dependencies: ["ScrollCore"],
            path: "Tests/ScrollCoreTests"
        )
    ]
)
