// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Simulacro",
    platforms: [.macOS("26.0")],  // Liquid Glass
    targets: [
        .executableTarget(
            name: "Simulacro",
            // ponytail: Info.plist embedded in the binary gives it an identity (dev.renes.simulacro)
            // without assembling an .app; move to a real bundle when it needs to be distributed.
            linkerSettings: [
                .unsafeFlags([
                    "-Xlinker", "-sectcreate", "-Xlinker", "__TEXT", "-Xlinker", "__info_plist",
                    "-Xlinker", "\(Context.packageDirectory)/Info.plist",
                ])
            ]),
        .testTarget(name: "SimulacroTests", dependencies: ["Simulacro"]),
    ]
)
