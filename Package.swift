// swift-tools-version: 5.10
// Stryx -- a wise open-source patching tool for Windows games on Apple Silicon.
// SPDX-License-Identifier: GPL-3.0-or-later

import PackageDescription

let package = Package(
    name: "Stryx",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .library(name: "StryxCore", targets: ["StryxCore"]),
    ],
    targets: [
        .target(
            name: "StryxCore",
            path: "Sources/StryxCore"
        ),
        .testTarget(
            name: "StryxCoreTests",
            dependencies: ["StryxCore"],
            path: "Tests/StryxCoreTests"
        ),
    ]
)
