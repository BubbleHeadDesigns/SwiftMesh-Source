#!/usr/bin/env swift
//
//  make-icon-variants.swift
//  Builds the iOS 18+ dark and tinted app icons from the standard icon:
//    swift scripts/make-icon-variants.swift SwiftMesh/Assets.xcassets/AppIcon.appiconset
//  The standard icon is a mesh drawn over a vertical blue gradient. Each
//  pixel is compared with that row's background color (sampled at the
//  plain left edge), so the mesh, its glow and the faint signal arcs all
//  separate cleanly from the background.
//  Dark: the mesh over a near-black navy gradient.
//  Tinted: the mesh in greyscale on black, which iOS recolors.
//

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let folder = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "SwiftMesh/Assets.xcassets/AppIcon.appiconset")
let sourceURL = folder.appendingPathComponent("icon_1024.png")
guard let src = CGImageSourceCreateWithURL(sourceURL as CFURL, nil),
      let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else { fatalError("Can't read \(sourceURL.path)") }

let width = image.width, height = image.height
let bytesPerRow = width * 4
var pixels = [UInt8](repeating: 0, count: height * bytesPerRow)
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let info = CGImageAlphaInfo.premultipliedLast.rawValue
pixels.withUnsafeMutableBytes { buffer in
    let ctx = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                        bytesPerRow: bytesPerRow, space: space, bitmapInfo: info)!
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
}

var dark = pixels
var tinted = pixels
for y in 0..<height {
    let row = y * bytesPerRow
    // Background for this row: the average of a few plain edge pixels.
    var bg = (0.0, 0.0, 0.0)
    for x in 4..<12 {
        let i = row + x * 4
        bg.0 += Double(pixels[i]); bg.1 += Double(pixels[i + 1]); bg.2 += Double(pixels[i + 2])
    }
    bg = (bg.0 / 8, bg.1 / 8, bg.2 / 8)
    let t = Double(y) / Double(height - 1) // 0 at top
    let darkBG = (5.0 + 5 * t, 8.0 + 10 * t, 18.0 + 22 * t)
    for x in 0..<width {
        let i = row + x * 4
        let r = Double(pixels[i]), g = Double(pixels[i + 1]), b = Double(pixels[i + 2])
        let diff = max(abs(r - bg.0), abs(g - bg.1), abs(b - bg.2))
        let mask = min(max((diff - 6) / 60, 0), 1)
        dark[i] = UInt8(darkBG.0 + (r - darkBG.0) * mask)
        dark[i + 1] = UInt8(darkBG.1 + (g - darkBG.1) * mask)
        dark[i + 2] = UInt8(darkBG.2 + (b - darkBG.2) * mask)
        let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
        let lifted = min(255, luma * 1.25) * mask
        tinted[i] = UInt8(lifted); tinted[i + 1] = UInt8(lifted); tinted[i + 2] = UInt8(lifted)
        dark[i + 3] = 255; tinted[i + 3] = 255
    }
}

func write(_ bytes: [UInt8], _ name: String) {
    var copy = bytes
    let url = folder.appendingPathComponent(name)
    copy.withUnsafeMutableBytes { buffer in
        let ctx = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                            bytesPerRow: bytesPerRow, space: space, bitmapInfo: info)!
        let out = ctx.makeImage()!
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, out, nil)
        guard CGImageDestinationFinalize(dest) else { fatalError("Can't write \(name)") }
    }
    print("wrote", url.path)
}

write(dark, "icon_1024_dark.png")
write(tinted, "icon_1024_tinted.png")
