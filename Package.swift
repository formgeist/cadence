// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Cadence",
    // iOS is here for the library products cadence-ios depends on:
    // CadenceCore, CadenceDesign, CadenceRemote and CadenceLocal, which
    // brings CadenceLibrary and CadenceServer for a library kept on the
    // phone. What only the Mac needs (FSEvents, the TLS identity store) is
    // behind `#if os(macOS)`. The app and CadenceAudio are macOS-only. The
    // string form is because `.v26` needs tools 6.2.
    platforms: [.macOS(.v14), .iOS("26.0")],
    products: [
        .library(name: "CadenceCore", targets: ["CadenceCore"]),
        .library(name: "CadenceLibrary", targets: ["CadenceLibrary"]),
        .library(name: "CadenceAudio", targets: ["CadenceAudio"]),
        .library(name: "CadenceDesign", targets: ["CadenceDesign"]),
        .library(name: "CadenceServer", targets: ["CadenceServer"]),
        .library(name: "CadenceRemote", targets: ["CadenceRemote"]),
        .library(name: "CadenceLocal", targets: ["CadenceLocal"]),
        .executable(name: "Cadence", targets: ["Cadence"]),
        .library(name: "CadenceWidgetKit", targets: ["CadenceWidgetKit"]),
        .executable(name: "CadenceWidget", targets: ["CadenceWidget"]),
    ],
    dependencies: [
        // Not a product dependency: swift-testing normally ships inside Xcode's
        // toolchain, but this machine has Command Line Tools only, where
        // neither Testing nor XCTest is present. It is scoped to the test
        // target, so CadenceCore stays free of third-party code as PLAN.md §1
        // requires. Delete this once a full Xcode is installed.
        .package(url: "https://github.com/swiftlang/swift-testing.git", from: "6.3.2"),
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.11.1"),
        .package(url: "https://github.com/sbooth/SFBAudioEngine.git", from: "0.13.0"),
    ],
    targets: [
        // No third-party dependencies. Safe to import anywhere, including
        // previews and design prototypes.
        .target(name: "CadenceCore"),

        // Design tokens and the bundled faces: palette, spacing, radii, type
        // and motion. SwiftUI only, no third-party code, and no AppKit beyond
        // a conditional font lookup, so the iOS app imports the same values
        // the Mac draws with.
        .target(
            name: "CadenceDesign",
            resources: [.process("Resources")]
        ),

        // Decode, gapless, and metadata for every format SFB handles.
        .target(
            name: "CadenceAudio",
            dependencies: [
                "CadenceCore",
                .product(name: "SFBAudioEngine", package: "SFBAudioEngine"),
            ]
        ),

        // SQLite store, FTS5 search, import scanner, artwork cache, and a
        // pure-Swift FLAC tag reader.
        .target(
            name: "CadenceLibrary",
            dependencies: [
                "CadenceCore",
                .product(name: "GRDB", package: "GRDB.swift"),
            ]
        ),

        // The read-only library server: an HTTP request parser, the
        // OpenSubsonic envelope, and the endpoints. Apple frameworks only,
        // beyond the store it reads.
        .target(
            name: "CadenceServer",
            dependencies: ["CadenceCore", "CadenceLibrary"]
        ),

        // The client side of the library server, for the iOS app: a typed
        // OpenSubsonic client over URLSession that pins the server's
        // certificate, and pairing by QR code. Apple frameworks only.
        .target(
            name: "CadenceRemote",
            dependencies: ["CadenceCore"]
        ),

        // A library kept on the device, read with the client built for a
        // paired Mac: the Mac's own server, answering in process. For the iOS
        // app; it brings GRDB, which CadenceRemote deliberately does not.
        .target(
            name: "CadenceLocal",
            dependencies: ["CadenceCore", "CadenceLibrary", "CadenceServer", "CadenceRemote"]
        ),

        .executableTarget(
            name: "Cadence",
            dependencies: ["CadenceCore", "CadenceLibrary", "CadenceAudio", "CadenceDesign",
                           "CadenceServer", "CadenceRemote", "CadenceWidgetKit"],
            // The immersive turntable's rendered layers, made by
            // Scripts/turntable-scene. Copied as a folder so the layout file
            // and images keep their names.
            resources: [.copy("Resources/Turntable")]
        ),

        .testTarget(
            name: "CadenceCoreTests",
            dependencies: [
                "CadenceCore",
                .product(name: "Testing", package: "swift-testing"),
            ]
        ),

        .testTarget(
            name: "CadenceDesignTests",
            dependencies: [
                "CadenceDesign",
                .product(name: "Testing", package: "swift-testing"),
            ]
        ),

        .testTarget(
            name: "CadenceWidgetKitTests",
            dependencies: [
                "CadenceWidgetKit",
                .product(name: "Testing", package: "swift-testing"),
            ]
        ),

        .testTarget(
            name: "CadenceServerTests",
            dependencies: [
                "CadenceServer",
                "CadenceCore",
                "CadenceLibrary",
                .product(name: "Testing", package: "swift-testing"),
            ]
        ),

        // Runs the client against a real in-process server over TLS.
        .testTarget(
            name: "CadenceRemoteTests",
            dependencies: [
                "CadenceRemote",
                "CadenceServer",
                "CadenceCore",
                "CadenceLibrary",
                .product(name: "Testing", package: "swift-testing"),
            ]
        ),

        // The client against the same server in process, the answers
        // compared with the ones it gives over TLS, and the AVFoundation
        // tag reader.
        .testTarget(
            name: "CadenceLocalTests",
            dependencies: [
                "CadenceLocal",
                "CadenceRemote",
                "CadenceServer",
                "CadenceCore",
                "CadenceLibrary",
                // To check the AVFoundation reader against the Mac's.
                "CadenceAudio",
                .product(name: "Testing", package: "swift-testing"),
            ],
            // A few seconds of tagged audio per format, made with ffmpeg; see
            // Fixtures/README.md.
            resources: [.copy("Fixtures")]
        ),

        .testTarget(
            name: "CadenceAudioTests",
            dependencies: [
                "CadenceCore",
                "CadenceAudio",
                .product(name: "Testing", package: "swift-testing"),
            ]
        ),

        .testTarget(
            name: "CadenceLibraryTests",
            dependencies: [
                "CadenceCore",
                "CadenceLibrary",
                // Migration tests build a database at an older schema version
                // by hand, which needs the migrator's own API.
                .product(name: "GRDB", package: "GRDB.swift"),
                .product(name: "Testing", package: "swift-testing"),
            ]
        ),

        // The now-playing widget's views, the snapshot the app shares with it
        // and the store in the App Group container. The Mac's widget extension
        // and the iOS one both draw with it.
        .target(name: "CadenceWidgetKit", dependencies: ["CadenceDesign"]),

        // The Mac's widget extension, packed into Cadence.app as an .appex
        // by Scripts/make-app.sh. macOS only. Its entry point is
        // NSExtensionMain, as Xcode links an extension, not the `main` that
        // @main generates: started at `main` it exits as soon as it launches.
        .executableTarget(
            name: "CadenceWidget",
            dependencies: ["CadenceWidgetKit"],
            swiftSettings: [.unsafeFlags(["-application-extension"])],
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "-e", "-Xlinker", "_NSExtensionMain", "-Xlinker", "-application_extension"]),
            ]
        ),

        // The app layer. `Cadence` is an executable, not a library, so this
        // target depends on it directly and reaches in with `@testable` — see
        // #44. Scoped to logic over injected state (`AppModel` takes `any
        // LibraryStore`); the rendered layer stays covered by `make shots` and
        // `make a11y`.
        .testTarget(
            name: "CadenceTests",
            dependencies: [
                "Cadence",
                "CadenceCore",
                "CadenceLibrary",
                "CadenceServer",
                .product(name: "Testing", package: "swift-testing"),
            ]
        ),
    ]
)
