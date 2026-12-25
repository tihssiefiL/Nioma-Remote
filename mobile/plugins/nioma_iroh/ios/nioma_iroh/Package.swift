// swift-tools-version: 5.9
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

// iOS 原生网络桥：使用与 Android `computer.iroh:iroh-android:2.0.0` 同源的官方
// iroh-ffi 2.0.0 Swift 绑定（IrohLib，二进制 xcframework 由 SPM 从 GitHub Release 下载）。
let package = Package(
    name: "nioma_iroh",
    platforms: [
        .iOS("17.5")
    ],
    products: [
        // Flutter 要求 SwiftPM 产品名不能含下划线。
        .library(
            name: "nioma-iroh",
            targets: ["nioma_iroh"]
        )
    ],
    dependencies: [
        .package(url: "https://github.com/n0-computer/iroh-ffi", exact: "2.0.0")
    ],
    targets: [
        .target(
            name: "nioma_iroh",
            dependencies: [
                .product(name: "IrohLib", package: "iroh-ffi")
            ]
        )
    ]
)
