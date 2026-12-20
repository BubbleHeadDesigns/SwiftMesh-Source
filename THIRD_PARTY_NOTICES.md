# Third-party notices for iOS 1.0 (31)

SwiftMesh uses a modified copy of the [MeshCore Swift package](Packages/MeshCore/VENDORED.md) from [MeshCoreOne](https://github.com/Avi0n/MeshCoreOne/tree/e94c498d256f60531a4181472cc97b560f5221e0/MeshCore). Keep the package's [MIT license](Packages/MeshCore/LICENSE) with it. The copyright line gives the year 2025 without naming a holder. The original wording is preserved. The vendoring notes describe selected changes. Build with the supplied copy.

The package [README](Packages/MeshCore/README.md) credits [meshcore_py](https://github.com/meshcore-dev/meshcore_py) as the basis of the Swift port. This distribution adds its [MIT license](Packages/MeshCore/meshcore_py-MIT.txt), copyright 2025 Florent de Lamotte, as supplemental attribution. The exact Python revision used during porting is unknown.

The Swift package manifest declares the [Swift DocC plugin](https://github.com/apple/swift-docc-plugin). The verification build resolved version 1.5.0 and [SymbolKit](https://github.com/swiftlang/swift-docc-symbolkit) 1.0.0, both Apache 2.0 documentation tools. Neither checkout nor the Apple SDKs are bundled here. No Codec2 target was present in the iOS build 31 dependency graph.
