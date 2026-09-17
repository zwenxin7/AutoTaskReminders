// swift-tools-version: 5.9

import PackageDescription
import Foundation

let packageRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path
let embeddedInfoPlist = "\(packageRoot)/TaskReminder/App/Info.plist"

let package = Package(
    name: "TaskReminder",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "TaskReminder", targets: ["TaskReminder"])
    ],
    targets: [
        .executableTarget(
            name: "TaskReminder",
            path: "TaskReminder",
            exclude: ["App/Info.plist"],
            linkerSettings: [
                .linkedFramework("SwiftUI"),
                .linkedFramework("AppKit"),
                .linkedFramework("EventKit"),
                .linkedFramework("CoreData"),
                .linkedFramework("Charts"),
                .unsafeFlags([
                    "-Xlinker", "-sectcreate",
                    "-Xlinker", "__TEXT",
                    "-Xlinker", "__info_plist",
                    "-Xlinker", embeddedInfoPlist
                ])
            ]
        ),
        .testTarget(
            name: "TaskReminderTests",
            dependencies: ["TaskReminder"],
            path: "Tests",
            resources: [
                .copy("Fixtures")
            ]
        )
    ]
)
