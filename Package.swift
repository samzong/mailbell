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
            revision: "c1728c9849d50ab32756bc24f359314174dd693e"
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
