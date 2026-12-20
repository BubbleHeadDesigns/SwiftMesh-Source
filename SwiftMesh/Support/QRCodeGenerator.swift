//
//  QRCodeGenerator.swift
//  SwiftMesh
//
//  QR generation for contact cards and channel key sharing (Must: "Import /
//  export via QR or URI", "Channel key share via QR").
//

import CoreImage.CIFilterBuiltins
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

enum QRCodeGenerator {
    static func image(for string: String, scale: CGFloat = 8) -> Image? {
        let context = CIContext()
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let transformed = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cgImage = context.createCGImage(transformed, from: transformed.extent) else { return nil }
        #if canImport(UIKit)
        return Image(uiImage: UIImage(cgImage: cgImage))
        #elseif canImport(AppKit)
        return Image(nsImage: NSImage(cgImage: cgImage, size: NSSize(width: transformed.extent.width, height: transformed.extent.height)))
        #else
        return nil
        #endif
    }
}
