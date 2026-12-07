// swift-tools-version:5.9
// Hailback for Mac: a native window on the Hailback server running on this computer. No webview: the chat list
// is SwiftUI and each chat is a real terminal (SwiftTerm) mirroring its tmux pane. Build: ./build-app.sh
import PackageDescription

let package = Package(
    name: "Hailback",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm", from: "1.2.0"),
    ],
    targets: [
        .executableTarget(name: "Hailback", dependencies: ["SwiftTerm"], path: "Sources/Hailback"),
    ]
)
