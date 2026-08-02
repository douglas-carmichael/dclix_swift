// swift-tools-version:5.9
import PackageDescription

// DCLixKit -- the shared OpenVMS "system side" of the DCL simulators.
//
// This package is a Swift translation of the Python DCLix shell, reduced
// to the parts a VMS-accurate DCL simulator typically DOESN'T have:
// system management (SYSMAN, AUTHORIZE/UAF, batch + print queues,
// accounting, cluster, ACLs, privileges) and the fifteen layered-product
// language interpreters (FORTRAN, COBOL, BASIC, PASCAL, C, CXX, MACRO,
// AMACRO, BLISS, ADA, PL/I, MUMPS, RATFOR, CORAL, DIBOL).
//
// It deliberately knows NOTHING about the host's domain, SwiftUI or any
// peer network: the host app hands it a `DCLixHost` and gets DCL-formatted
// text back. That keeps a host's highly-accurate domain simulation exactly
// where it already lives, and lets several hosts share one implementation
// of the generic OpenVMS surface.
//
// Foundation-only and platform-agnostic (macOS / Linux / Windows), like a
// headless cluster daemon needs, so `swift build && swift test` works in CI.
let package = Package(
    name: "DCLixKit",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(name: "DCLixKit", targets: ["DCLixKit"]),
        .executable(name: "dclix-repl", targets: ["DCLixREPL"]),
    ],
    targets: [
        .target(
            name: "DCLixKit",
            path: "Sources/DCLixKit"
        ),
        .executableTarget(
            name: "DCLixREPL",
            dependencies: ["DCLixKit"],
            path: "Sources/DCLixREPL"
        ),
        .testTarget(
            name: "DCLixKitTests",
            dependencies: ["DCLixKit"],
            path: "Tests/DCLixKitTests"
        ),
    ]
)
