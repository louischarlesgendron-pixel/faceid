// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "MacFaceUnlock",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "FaceUnlockCore", targets: ["FaceUnlockCore"]),
        .executable(name: "faceunlock", targets: ["faceunlock"]),
        // The app target is not called "FaceUnlock": on a case-insensitive disk it would
        // collide with the "faceunlock" CLI (same source folder, same binary path).
        .executable(name: "FaceUnlockApp", targets: ["FaceUnlockApp"]),
    ],
    targets: [
        .target(name: "FaceUnlockCore"),
        .executableTarget(
            name: "faceunlock",
            dependencies: ["FaceUnlockCore"],
            linkerSettings: [
                // Embeds NSCameraUsageDescription so macOS will show the camera prompt for the CLI.
                .unsafeFlags(["-Xlinker", "-sectcreate", "-Xlinker", "__TEXT",
                              "-Xlinker", "__info_plist", "-Xlinker", Context.packageDirectory + "/Support/cli-Info.plist"])
            ]
        ),
        .executableTarget(name: "FaceUnlockApp", dependencies: ["FaceUnlockCore"]),
        .testTarget(name: "FaceUnlockCoreTests", dependencies: ["FaceUnlockCore"]),
    ]
)
