// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CVoice",
    products: [.library(name: "CVoice", targets: ["CVoice"])],
    targets: [.target(name: "CVoice", cSettings: [.headerSearchPath("vendor")])]
)
