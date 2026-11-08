// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "TaskReminderShared",
    platforms: [.macOS(.v13), .watchOS(.v10)],
    products: [.library(name: "TaskReminderShared", targets: ["TaskReminderShared"])],
    targets: [
        .target(name: "TaskReminderShared"),
        .testTarget(name: "TaskReminderSharedTests", dependencies: ["TaskReminderShared"])
    ]
)
