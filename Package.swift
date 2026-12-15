// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Panely",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Panely", targets: ["Panely"]),
        .executable(name: "PanelyTerminalServer", targets: ["PanelyTerminalServer"]),
        .library(name: "PanelyCore", targets: ["PanelyCore"]),
    ],
    dependencies: [
        .package(path: "Vendor/SwiftTerm"),
    ],
    targets: [
        .target(name: "PanelyCore"),
        .executableTarget(
            name: "Panely",
            dependencies: ["PanelyCore", .product(name: "SwiftTerm", package: "SwiftTerm")]
        ),
        .executableTarget(name: "PanelyTerminalServer", dependencies: ["PanelyCore"]),
        .testTarget(name: "PanelyCoreTests", dependencies: ["PanelyCore"]),
        .testTarget(name: "TerminalLinkTests", dependencies: ["Panely", .product(name: "SwiftTerm", package: "SwiftTerm")]),
    ]
)
