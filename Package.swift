// swift-tools-version: 5.10
// Athena Patch Project -- Athena Patch Interface (library + headless CLI) and Athena Patch Client (macOS SwiftUI app).
// SPDX-License-Identifier: GPL-3.0-or-later

import PackageDescription

let package = Package(
    name: "AthenaPatchProject",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .library(name: "AthenaPatchInterface", targets: ["AthenaPatchInterface"]),
        .executable(name: "athena-patch", targets: ["AthenaPatchCLI"]),
        .executable(name: "AthenaPatchClient", targets: ["AthenaPatchClient"]),
    ],
    targets: [
        .target(
            name: "AthenaPatchInterface",
            path: "Sources/AthenaPatchInterface"
        ),
        .executableTarget(
            name: "AthenaPatchCLI",
            dependencies: ["AthenaPatchInterface"],
            path: "Sources/AthenaPatchCLI"
        ),
        .executableTarget(
            name: "AthenaPatchClient",
            dependencies: ["AthenaPatchInterface"],
            path: "Sources/AthenaPatchClient"
        ),
        .testTarget(
            name: "AthenaPatchInterfaceTests",
            dependencies: ["AthenaPatchInterface"],
            path: "Tests/AthenaPatchInterfaceTests"
        ),
    ]
)
