//
//  UserGuidePDF.swift
//  SwiftMesh
//
//  Renders the User Guide (UserGuideContent) as a printable, shareable PDF:
//  US Letter, each section on a new page, page numbers at the foot. Uses
//  Core Text directly so the same code runs on iOS and macOS. The inline
//  Markdown in each body (bold, italic) is honoured; "- " list items become
//  bullets with a hanging indent.
//

import Foundation
import CoreText
import CoreGraphics

enum UserGuidePDF {
    private static let pageSize = CGSize(width: 612, height: 792)
    private static let margin: CGFloat = 54
    private static let footerHeight: CGFloat = 24

    /// Writes the guide to a temporary file and returns its URL.
    static func writeFile(sections: [UserGuideSection] = UserGuideContent.sections, title: String = String(localized: "SwiftMesh User Guide")) -> URL? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(title).pdf")
        guard let data = data(sections: sections, title: title) else { return nil }
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }

    static func data(sections: [UserGuideSection], title: String) -> Data? {
        let output = NSMutableData()
        var mediaBox = CGRect(origin: .zero, size: pageSize)
        guard let consumer = CGDataConsumer(data: output as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else { return nil }

        var pageNumber = 0
        let textRect = CGRect(x: margin, y: margin + footerHeight,
                              width: pageSize.width - margin * 2,
                              height: pageSize.height - margin * 2 - footerHeight)

        // One title page, then each section from the top of a fresh page.
        var documents: [NSAttributedString] = [titlePage(title: title, sections: sections)]
        documents += sections.map(sectionText)

        for document in documents {
            let framesetter = CTFramesetterCreateWithAttributedString(document)
            var location = 0
            repeat {
                pageNumber += 1
                context.beginPDFPage(nil)
                let path = CGPath(rect: textRect, transform: nil)
                let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: location, length: 0), path, nil)
                CTFrameDraw(frame, context)
                drawFooter(pageNumber, in: context)
                context.endPDFPage()
                let visible = CTFrameGetVisibleStringRange(frame)
                // A zero-length frame would loop forever; stop instead.
                guard visible.length > 0 else { break }
                location += visible.length
            } while location < document.length
        }
        context.closePDF()
        return output as Data
    }

    // MARK: - Content

    private static func titlePage(title: String, sections: [UserGuideSection]) -> NSAttributedString {
        let result = NSMutableAttributedString()
        result.append(run("\n" + title + "\n", font: font(size: 30, bold: true), paragraph: paragraph(spacingAfter: 12)))
        result.append(run(String(localized: "A guide for getting started with MeshCore and SwiftMesh") + "\n\n", font: font(size: 14), paragraph: paragraph(spacingAfter: 24)))
        result.append(run(String(localized: "Contents") + "\n", font: font(size: 16, bold: true), paragraph: paragraph(spacingAfter: 8)))
        for (index, section) in sections.enumerated() {
            result.append(run("\(index + 1). \(section.title)\n", font: font(size: 12), paragraph: paragraph(spacingAfter: 4)))
        }
        return result
    }

    private static func sectionText(_ section: UserGuideSection) -> NSAttributedString {
        let result = NSMutableAttributedString()
        result.append(run(section.title + "\n", font: font(size: 20, bold: true), paragraph: paragraph(spacingAfter: 10)))
        for rawLine in section.body.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            let leadingSpaces = rawLine.prefix { $0 == " " }.count
            if line.isEmpty {
                result.append(run("\n", font: font(size: 6), paragraph: paragraph()))
                continue
            }
            if line.hasPrefix("- ") {
                let indent: CGFloat = 16 + CGFloat(leadingSpaces / 3) * 14
                result.append(inline("•\t" + line.dropFirst(2), paragraph: paragraph(indent: indent, spacingAfter: 3)))
            } else if let marker = line.firstMatch(of: /^\d+\.\s/) {
                let indent: CGFloat = 18 + CGFloat(leadingSpaces / 3) * 14
                let number = line[marker.range].trimmingCharacters(in: .whitespaces)
                result.append(inline(number + "\t" + line[marker.range.upperBound...], paragraph: paragraph(indent: indent, spacingAfter: 3)))
            } else {
                result.append(inline(Substring(line), paragraph: paragraph(spacingAfter: 4)))
            }
            result.append(run("\n", font: font(size: 11), paragraph: paragraph()))
        }
        return result
    }

    /// One line of inline Markdown (bold/italic) as attributed text.
    private static func inline(_ text: Substring, paragraph: CTParagraphStyle) -> NSAttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        let parsed = (try? AttributedString(markdown: String(text), options: options)) ?? AttributedString(String(text))
        let result = NSMutableAttributedString()
        for piece in parsed.runs {
            let intent = piece.inlinePresentationIntent ?? []
            let string = String(parsed[piece.range].characters)
            result.append(run(string, font: font(size: 11,
                                                 bold: intent.contains(.stronglyEmphasized),
                                                 italic: intent.contains(.emphasized)),
                              paragraph: paragraph))
        }
        return result
    }

    // MARK: - Styling

    private static func run(_ string: String, font: CTFont, paragraph: CTParagraphStyle) -> NSAttributedString {
        NSAttributedString(string: string, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0.1, alpha: 1),
            NSAttributedString.Key(kCTParagraphStyleAttributeName as String): paragraph,
        ])
    }

    private static func font(size: CGFloat, bold: Bool = false, italic: Bool = false) -> CTFont {
        let base = CTFontCreateUIFontForLanguage(.system, size, nil) ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
        var traits: CTFontSymbolicTraits = []
        if bold { traits.insert(.traitBold) }
        if italic { traits.insert(.traitItalic) }
        guard !traits.isEmpty else { return base }
        return CTFontCreateCopyWithSymbolicTraits(base, size, nil, traits, traits) ?? base
    }

    /// Hanging indent for list items: the bullet/number sits at the left,
    /// wrapped lines align with the text after it.
    private static func paragraph(indent: CGFloat = 0, spacingAfter: CGFloat = 0) -> CTParagraphStyle {
        var firstIndent: CGFloat = 0
        var headIndent = indent
        var after = spacingAfter
        var lineSpacing: CGFloat = 2
        let tabStop = CTTextTabCreate(.left, Double(indent), nil)
        let tabs = [tabStop] as CFArray
        return withUnsafeBytes(of: &firstIndent) { first in
            withUnsafeBytes(of: &headIndent) { head in
                withUnsafeBytes(of: &after) { spacing in
                    withUnsafeBytes(of: &lineSpacing) { line in
                        withUnsafeBytes(of: tabs) { tabsPointer in
                            let settings = [
                                CTParagraphStyleSetting(spec: .firstLineHeadIndent, valueSize: MemoryLayout<CGFloat>.size, value: first.baseAddress!),
                                CTParagraphStyleSetting(spec: .headIndent, valueSize: MemoryLayout<CGFloat>.size, value: head.baseAddress!),
                                CTParagraphStyleSetting(spec: .paragraphSpacing, valueSize: MemoryLayout<CGFloat>.size, value: spacing.baseAddress!),
                                CTParagraphStyleSetting(spec: .lineSpacingAdjustment, valueSize: MemoryLayout<CGFloat>.size, value: line.baseAddress!),
                                CTParagraphStyleSetting(spec: .tabStops, valueSize: MemoryLayout<CFArray>.size, value: tabsPointer.baseAddress!),
                            ]
                            return CTParagraphStyleCreate(settings, settings.count)
                        }
                    }
                }
            }
        }
    }

    private static func drawFooter(_ pageNumber: Int, in context: CGContext) {
        let text = run(String(localized: "SwiftMesh User Guide · Page \(pageNumber)"), font: font(size: 9), paragraph: paragraph())
        let line = CTLineCreateWithAttributedString(text)
        let width = CTLineGetTypographicBounds(line, nil, nil, nil)
        context.textPosition = CGPoint(x: (pageSize.width - CGFloat(width)) / 2, y: margin / 2)
        CTLineDraw(line, context)
    }
}
