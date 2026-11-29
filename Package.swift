// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "TrackHarbor",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "TrackHarbor", targets: ["TrackHarbor"])
    ],
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", exact: "1.2.5")
    ],
    targets: [
        .executableTarget(
            name: "TrackHarbor",
            dependencies: ["SwiftTerm"],
            path: "Sources/TrackHarbor"
        ),
        .testTarget(
            name: "TrackHarborTests",
            dependencies: ["TrackHarbor"]
        )
    ]
)
