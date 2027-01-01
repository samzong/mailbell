// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "mailbell",
    platforms: [
        .macOS(.v13)
    ],
    dependencies: [
        .package(
            url: "https://github.com/samzong/otpx.git",
            revision: "c657d13528e19b6af40830bcadd02e62d3ecd723"
        )
    ],
    targets: [
        .executableTarget(
            name: "mailbell",
            dependencies: [
                .product(name: "OTPX", package: "otpx")
            ],
            path: "Sources/Mailbell"
        ),
        .testTarget(
            name: "MailbellTests",
            dependencies: ["mailbell"],
            path: "Tests/MailbellTests"
        )
    ]
)
