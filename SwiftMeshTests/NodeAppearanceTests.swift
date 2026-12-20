//
//  NodeAppearanceTests.swift
//  SwiftMeshTests
//

import Testing
import SwiftUI
@testable import SwiftMesh

struct NodeAppearanceTests {
    @Test func parsesHexWithOrWithoutHash() {
        #expect(Color(hexRGB: "#0090FF") != nil)
        #expect(Color(hexRGB: "0090ff") != nil)
        #expect(Color(hexRGB: "0090F") == nil)
        #expect(Color(hexRGB: "zzzzzz") == nil)
    }

    @Test func everyPaletteShadeRoundTrips() throws {
        for shade in NodeColorPalette.shades {
            let color = try #require(Color(hexRGB: shade.hex))
            #expect(color.hexRGB == shade.hex)
        }
    }

    @MainActor @Test func avatarThumbnailIsSmallJPEG() throws {
        // A 1000×600 solid image encoded as PNG, then thumbnailed.
        let width = 1000, height = 600
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(context.makeImage())
        let png = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(png, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))

        let jpeg = try #require(ContactAppearanceSection.avatarJPEG(from: png as Data))
        let source = try #require(CGImageSourceCreateWithData(jpeg as CFData, nil))
        let thumbnail = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(max(thumbnail.width, thumbnail.height) == 256)
    }
}
