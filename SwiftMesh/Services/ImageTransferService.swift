//
//  ImageTransferService.swift
//  SwiftMesh
//
//  SwiftMesh channel JPEGs use SwM1 framing in MeshCore developer
//  datagrams. See docs/INTEROPERABILITY.md for framing and peer limits.
//  A radio accepting a datagram is not a receipt from a listener.
//

import Foundation
import ImageIO
import UniformTypeIdentifiers
import Security
import MeshCore
#if canImport(UIKit)
import UIKit
public typealias PlatformImage = UIImage
#elseif canImport(AppKit)
import AppKit
public typealias PlatformImage = NSImage
#endif

private let developerDataType: UInt16 = 0xFFFF
private let magic: [UInt8] = Array("SwM1".utf8) // SwiftMesh, framing version 1
private let subtypeManifest: UInt8 = 0
private let subtypeChunk: UInt8 = 1
private let chunkHeaderLength = 15
private let interChunkDelay: Duration = .milliseconds(300)
private let reassemblyTimeout: TimeInterval = 120

private struct PendingImageTransfer {
    let totalSize: Int
    let chunkSize: Int
    var lastProgress: Date
    var chunks: [UInt16: Data] = [:]

    var expectedChunkCount: Int { (totalSize + chunkSize - 1) / chunkSize }

    mutating func insert(index: UInt16, payload: Data, at now: Date) -> Data? {
        let offset = Int(index) * chunkSize
        guard offset < totalSize, payload.count == min(chunkSize, totalSize - offset),
              chunks[index] == nil else { return nil }
        chunks[index] = payload
        lastProgress = now
        guard chunks.count == expectedChunkCount else { return nil }
        var data = Data(capacity: totalSize)
        for position in 0..<expectedChunkCount {
            guard let chunk = chunks[UInt16(position)] else { return nil }
            data.append(chunk)
        }
        return data
    }
}

@MainActor
final class ImageTransferService {
    private struct Key: Hashable {
        let channel: UInt8
        let id: Data
    }

    private var pending: [Key: PendingImageTransfer] = [:]
    private var completed: [Key: Date] = [:]

    func reset() {
        pending.removeAll()
        completed.removeAll()
    }

    /// Use the saved bytes verbatim, including on a manual resend. Only
    /// pause between writes, so cancellation after the final write cannot
    /// turn a fully submitted transfer into a failed one.
    static func transmit(_ jpeg: Data, delay: Duration = interChunkDelay,
                         write: (UInt16, Data) async throws -> Void) async throws {
        guard let plan = MediaAirtime.photo(bytes: jpeg.count) else { throw ImageTransferError.imageTooLarge }
        var id = Data(count: 8)
        let result = id.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 8, $0.baseAddress!) }
        guard result == errSecSuccess else { throw ImageTransferError.randomID }
        var manifest = Data(magic)
        manifest.append(subtypeManifest)
        manifest.append(id)
        manifest.appendLittleEndian(UInt32(jpeg.count))
        manifest.append(contentsOf: [UInt8(MediaAirtime.chunkBytes), 0, 0])
        try Task.checkCancellation()
        try await write(developerDataType, manifest)

        var start = jpeg.startIndex
        for index in 0..<(plan.packets - 1) {
            try await Task.sleep(for: delay)
            try Task.checkCancellation()
            let end = min(start + MediaAirtime.chunkBytes, jpeg.endIndex)
            var chunk = Data(magic)
            chunk.append(subtypeChunk)
            chunk.append(id)
            chunk.append(UInt8(truncatingIfNeeded: index))
            chunk.append(UInt8(index >> 8))
            chunk.append(jpeg[start..<end])
            try await write(developerDataType, chunk)
            start = end
        }
    }

    /// Reassemble the wire bytes. The persistence boundary checks JPEG
    /// contents separately. Retries of a manifest must not erase progress.
    func handle(_ datagram: ChannelDatagram, now: Date = .now) -> (transferID: Data, imageData: Data)? {
        guard datagram.dataType == developerDataType, (16...163).contains(datagram.data.count),
              datagram.data.starts(with: magic) else { return nil }
        let data = Data(datagram.data)
        let key = Key(channel: datagram.channelIndex, id: data.subdata(in: 5..<13))
        pending = pending.filter { now.timeIntervalSince($0.value.lastProgress) < reassemblyTimeout }
        completed = completed.filter { now.timeIntervalSince($0.value) < 600 }
        guard completed[key] == nil else { return nil }
        switch data[4] {
        case subtypeManifest:
            guard data.count == 20, data[19] == 0, pending[key] == nil else { return nil }
            let total = Int(data.readUInt32LE(at: 13))
            let size = Int(data.readUInt16LE(at: 17))
            guard (1...MediaAirtime.maxImageBytes).contains(total),
                  (1...MediaAirtime.chunkBytes).contains(size) else { return nil }
            let transfer = PendingImageTransfer(totalSize: total, chunkSize: size, lastProgress: now)
            guard transfer.expectedChunkCount <= 512, pending.count < 8 else { return nil }
            pending[key] = transfer
        case subtypeChunk:
            let index = data.readUInt16LE(at: 13)
            guard let full = pending[key]?.insert(index: index, payload: Data(data.dropFirst(chunkHeaderLength)),
                                                   at: now) else { return nil }
            pending[key] = nil
            if completed.count >= 64, let oldest = completed.min(by: { $0.value < $1.value }) {
                completed[oldest.key] = nil
            }
            completed[key] = now
            return (key.id, full)
        default: break
        }
        return nil
    }

    /// Reject other formats and oversized decoded images before they reach
    /// a chat or notification. ImageIO can otherwise tolerate partial JPEGs.
    nonisolated static func validJPEG(_ data: Data) -> Bool {
        guard (1...MediaAirtime.maxImageBytes).contains(data.count),
              data.suffix(2).elementsEqual([0xff, 0xd9]),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) == UTType.jpeg.identifier as CFString,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (1...8192).contains(width), (1...8192).contains(height),
              width * height <= 20_000_000 else { return false }
        return CGImageSourceCreateImageAtIndex(source, 0, nil) != nil &&
            CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
    }

    /// Render a bounded thumbnail with orientation applied. Encode only
    /// the pixels, without copying the source photo's metadata.
    nonisolated static func prepareJPEG(from input: Data, maxBytes: Int = MediaAirtime.maxImageBytes) -> Data? {
        guard let source = CGImageSourceCreateWithData(input as CFData, nil) else { return nil }
        let sizes = maxBytes < MediaAirtime.maxImageBytes ? [1280, 800, 480, 320, 240, 160] : [1280, 800, 480, 320]
        for size in sizes {
            guard !Task.isCancelled else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: size
            ]
            guard let pixels = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { continue }
            for quality in [0.75, 0.5, 0.3] {
                guard !Task.isCancelled else { return nil }
                let bytes = NSMutableData()
                guard let target = CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil)
                else { return nil }
                CGImageDestinationAddImage(target, pixels, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
                if CGImageDestinationFinalize(target), bytes.length <= maxBytes, validJPEG(bytes as Data) { return bytes as Data }
            }
        }
        return nil
    }
}

enum ImageTransferError: Error {
    case randomID, imageTooLarge, destinationChanged
}

/// Text announcements from peers. These are unverified metadata and never
/// trigger a fetch. Keep the source text in the transcript and in exports.
enum PeerMediaAnnouncement: Equatable {
    case image(format: String, width: Int, height: Int, bytes: Int)
    case voice(seconds: Int)

    static func parse(_ text: String, channelSender: Bool) -> Self? {
        guard text.utf8.count <= 256 else { return nil }
        var body = text[...]
        if channelSender, let separator = text.range(of: ": "), separator.lowerBound != text.startIndex {
            body = text[separator.upperBound...]
        }
        let image = body.hasPrefix("IE4:")
        guard image || body.hasPrefix("VE3:") else { return nil }
        let tokens = body.dropFirst(4).split(separator: ":", omittingEmptySubsequences: false)
        guard tokens.count == (image ? 6 : 4) else { return nil }
        var fields: [Int] = []
        for token in tokens {
            guard (1...8).contains(token.utf8.count),
                  token.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) }),
                  let number = UInt32(token, radix: 36) else { return nil }
            fields.append(Int(number))
        }
        guard (1...255).contains(fields[2]) else { return nil }
        if image {
            guard fields[1] <= 1, fields[3] > 0, fields[4] > 0, fields[5] > 0 else { return nil }
            return .image(format: fields[1] == 0 ? "AVIF" : "JPEG", width: fields[3], height: fields[4], bytes: fields[5])
        }
        guard fields[1] <= 6, fields[3] <= 600 else { return nil }
        return .voice(seconds: fields[3])
    }
}
