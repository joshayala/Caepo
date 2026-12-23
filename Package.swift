// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Caepo",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .executable(name: "Caepo", targets: ["Caepo"]),
        .executable(name: "caepo-cli", targets: ["CaepoCLI"])
    ],
    targets: [
        .target(
            name: "CRubberBand",
            path: "Sources/CRubberBand",
            cxxSettings: [
                .headerSearchPath("../../Vendor/rubberband"),
                .define("ALREADY_CONFIGURED", to: "1"),
                .define("USE_BQRESAMPLER", to: "1"),
                .define("NO_TIMING", to: "1"),
                .define("NO_THREADING", to: "1"),
                .define("NO_THREAD_CHECKS", to: "1"),
                .define("HAVE_VDSP", to: "1"),
                .unsafeFlags(["-O3", "-Wno-deprecated-declarations"])
            ],
            linkerSettings: [
                .linkedFramework("Accelerate")
            ]
        ),
        .target(
            name: "CCaepoAudio",
            dependencies: ["CRubberBand"],
            path: "Sources/CCaepoAudio",
            cxxSettings: [
                .headerSearchPath("../../Vendor/rubberband"),
                .unsafeFlags(["-O3", "-std=c++17", "-fobjc-arc"])
            ],
            linkerSettings: [
                .linkedFramework("Accelerate"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("CoreFoundation"),
                .linkedFramework("AppKit"),
                .linkedFramework("Foundation")
            ]
        ),
        .executableTarget(
            name: "CaepoCLI",
            dependencies: ["CCaepoAudio"],
            path: "Sources/CaepoCLI",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
        .executableTarget(
            name: "Caepo",
            dependencies: ["CCaepoAudio"],
            path: "Sources/Caepo",
            exclude: ["Info.plist"],
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        )
    ],
    cxxLanguageStandard: .cxx17
)
