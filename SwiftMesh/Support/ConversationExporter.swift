//
//  ConversationExporter.swift
//  SwiftMesh
//
//  Exports one conversation's transcript as plain text or a paginated PDF.
//  The PDF path uses Core Text directly (CTFramesetter/CGContext) rather
//  than UIGraphicsPDFRenderer or NSPrintOperation, so the same pagination
//  and drawing code runs identically on iOS and macOS instead of needing
//  two separate implementations.
//

import Foundation
import CoreText
import CoreGraphics
#if canImport(UIKit)
import UIKit
private typealias PlatformFont = UIFont
private typealias PlatformColor = UIColor
#elseif canImport(AppKit)
import AppKit
private typealias PlatformFont = NSFont
private typealias PlatformColor = NSColor
#endif

enum ConversationExporter {
    struct Line {
        let sender: String
        let timestamp: Date
        let text: String
    }

    private static var timestampFormatter: DateFormatter {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }

    static func writePlainTextFile(title: String, lines: [Line]) -> URL? {
        let formatter = timestampFormatter
        var output = "\(title)\nExported \(formatter.string(from: .now))\n\n"
        for line in lines {
            output += "[\(formatter.string(from: line.timestamp))] \(line.sender): \(line.text)\n"
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(sanitized(title)).txt")
        guard (try? output.write(to: url, atomically: true, encoding: .utf8)) != nil else { return nil }
        return url
    }

    static func writePDFFile(title: String, lines: [Line]) -> URL? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(sanitized(title)).pdf")

        // US Letter at 72 dpi, matching the units CGContext/Core Text draw in.
        let pageWidth: CGFloat = 612
        let pageHeight: CGFloat = 792
        let margin: CGFloat = 48
        let textHeight = pageHeight - margin * 2

        guard let consumer = CGDataConsumer(url: url as CFURL) else { return nil }
        var mediaBox = CGRect(x: 0, y: 0, width: pageWidth, height: pageHeight)
        guard let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else { return nil }

        let attributed = attributedTranscript(title: title, lines: lines)
        let framesetter = CTFramesetterCreateWithAttributedString(attributed)
        let fullLength = attributed.length
        var location = 0

        repeat {
            context.beginPDFPage(nil)
            // The PDF coordinate space is bottom-up; flip it so the frame
            // fills from the top margin down like every other page-layout
            // assumption in the app.
            context.saveGState()
            context.translateBy(x: 0, y: pageHeight)
            context.scaleBy(x: 1, y: -1)

            let path = CGPath(rect: CGRect(x: margin, y: margin, width: pageWidth - margin * 2, height: textHeight), transform: nil)
            let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: location, length: 0), path, nil)
            CTFrameDraw(frame, context)

            let visibleRange = CTFrameGetVisibleStringRange(frame)
            // A frame that fits nothing (e.g. one line taller than a full
            // page) would otherwise loop forever re-requesting the same
            // range — bail out rather than hang.
            guard visibleRange.length > 0 else {
                context.restoreGState()
                context.endPDFPage()
                break
            }
            location = visibleRange.location + visibleRange.length

            context.restoreGState()
            context.endPDFPage()
        } while location < fullLength

        context.closePDF()
        return url
    }

    private static func sanitized(_ title: String) -> String {
        title.replacingOccurrences(of: "/", with: "-")
    }

    private static func attributedTranscript(title: String, lines: [Line]) -> NSAttributedString {
        let formatter = timestampFormatter
        let result = NSMutableAttributedString()

        result.append(NSAttributedString(
            string: "\(title)\n",
            attributes: [.font: PlatformFont.boldSystemFont(ofSize: 16)]
        ))
        result.append(NSAttributedString(
            string: "Exported \(formatter.string(from: .now))\n\n",
            attributes: [.font: PlatformFont.systemFont(ofSize: 9), .foregroundColor: PlatformColor.gray]
        ))

        for line in lines {
            result.append(NSAttributedString(
                string: "\(line.sender)  ·  \(formatter.string(from: line.timestamp))\n",
                attributes: [.font: PlatformFont.boldSystemFont(ofSize: 11)]
            ))
            result.append(NSAttributedString(
                string: "\(line.text)\n\n",
                attributes: [.font: PlatformFont.systemFont(ofSize: 11)]
            ))
        }
        return result
    }
}
