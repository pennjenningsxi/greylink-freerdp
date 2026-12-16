// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "RSAHarness",
    platforms: [.macOS(.v13)],
    dependencies: [
        .package(path: "../NIOSSH-RSA"),
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.81.0"),
    ],
    targets: [
        .executableTarget(
            name: "RSAHarness",
            dependencies: [
                .product(name: "NIOSSH", package: "NIOSSH-RSA"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
            ]
        )
    ]
)
