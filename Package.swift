// swift-tools-version: 6.0
import PackageDescription
import Foundation

let packageRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path
let cliPlistPath = "\(packageRoot)/Packaging/CLIInfo.plist"

let package = Package(
    name: "MyLink",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "MyLinkCore", targets: ["MyLinkCore"]),
        .executable(name: "mylink", targets: ["MyLinkCLI"]),
        .executable(name: "MyLinkApp", targets: ["MyLinkApp"])
    ],
    targets: [
        .target(
            name: "MyLinkCore",
            path: "Sources/MyLinkCore",
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("Carbon")
            ]
        ),
        .executableTarget(
            name: "MyLinkCLI",
            dependencies: ["MyLinkCore"],
            path: "Sources/MyLinkCLI",
            linkerSettings: [
                .unsafeFlags([
                    "-Xlinker", "-sectcreate",
                    "-Xlinker", "__TEXT",
                    "-Xlinker", "__info_plist",
                    "-Xlinker", cliPlistPath
                ])
            ]
        ),
        .executableTarget(
            name: "MyLinkApp",
            dependencies: ["MyLinkCore"],
            path: "Sources/MyLinkApp",
            linkerSettings: [
                .linkedFramework("SwiftUI"),
                .linkedFramework("AppKit"),
                .linkedFramework("Carbon")
            ]
        ),
        .testTarget(
            name: "MyLinkTests",
            dependencies: ["MyLinkCore"],
            path: "Tests/MyLinkTests"
        )
    ],
    swiftLanguageModes: [.v5]
)
