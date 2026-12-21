// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "MacFaceUnlock",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "FaceUnlockCore", targets: ["FaceUnlockCore"]),
        .executable(name: "faceunlock", targets: ["faceunlock"]),
        .executable(name: "FaceUnlock", targets: ["FaceUnlock"]),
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
        .executableTarget(name: "FaceUnlock", dependencies: ["FaceUnlockCore"]),
    ]
)
