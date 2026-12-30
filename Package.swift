// swift-tools-version:6.0
import PackageDescription

// Shared holds the cat; Mac and Windows each hold a window, a renderer and a menu for it.
#if os(Windows)
let targets: [Target] = [
    .target(name: "WinHost", path: "Sources/WinHost", linkerSettings: [
        "advapi32", "d2d1", "d3d11", "d3dcompiler", "dcomp", "dwmapi", "dwrite", "dxgi", "gdi32", "ole32", "shell32", "user32", "uuid", "windowscodecs", "wtsapi32"
    ].map { .linkedLibrary($0) }),
    .executableTarget(name: "CatCursor", dependencies: ["WinHost"], path: "Sources/CatCursor", exclude: ["Mac"])
]
#else
let targets: [Target] = [
    .executableTarget(name: "CatCursor", path: "Sources/CatCursor", exclude: ["Windows"]),
    .testTarget(name: "CatCursorTests", dependencies: ["CatCursor"])
]
#endif

let package = Package(name: "CatCursor", platforms: [.macOS(.v14)], targets: targets, swiftLanguageModes: [.v5], cxxLanguageStandard: .cxx17)
