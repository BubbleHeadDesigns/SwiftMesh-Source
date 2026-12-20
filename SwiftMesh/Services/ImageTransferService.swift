//
//  ImageTransferService.swift
//  SwiftMesh
//
//  "Image send over mesh" (Must), implemented over the companion protocol's
//  binary channel-datagram primitive (`sendChannelData`, firmware v11+/
//  MeshCore v1.15.0+ only — older firmware can't receive these at all).
//  There is no cross-app standard for this (see docs/PLAN.md open question
//  #1: MeshCore Open, MCO Advanced and MeshCore SAR each appear to use their
//  own, undocumented, mutually incompatible codecs) so this defines its own
//  small framing under the protocol's shared 0xFFFF "developer" dataType
//  value, self-tagged with a 4-byte magic so it can coexist with anyone
//  else's experiments on the same channel instead of colliding with them.
//  It only interoperates with another copy of SwiftMesh, and only over a
//  channel (direct messages have no binary-payload primitive in the
//  vendored package).
//
//  There is no acknowledgement or retry at this layer — a lost chunk on a
//  lossy link just means an incomplete image. That's a real, disclosed
//  limitation, not an oversight.
//

import Foundation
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
private let headerLength = 4 /* magic */ + 1 /* subtype */
private let chunkHeaderLength = headerLength + 8 /* transferID */ + 2 /* index */
private let chunkPayloadCapacity = 163 - chunkHeaderLength
private let maxImageBytes = 60_000 // keep transfers finishable on a lossy mesh link
private let interChunkDelay: Duration = .milliseconds(300) // avoid flooding the radio queue
private let reassemblyTimeout: TimeInterval = 120

private struct PendingImageTransfer {
    let totalSize: Int
    let chunkSize: Int
    var chunks: [UInt16: Data] = [:]
    let startedAt = Date()

    var expectedChunkCount: Int { (totalSize + chunkSize - 1) / chunkSize }
    var isComplete: Bool { chunks.count >= expectedChunkCount }

    func reassembled() -> Data? {
        guard isComplete else { return nil }
        var data = Data()
        for index in 0..<UInt16(expectedChunkCount) {
            guard let chunk = chunks[index] else { return nil }
            data.append(chunk)
        }
        return data.prefix(totalSize)
    }
}

@MainActor
final class ImageTransferService {
    private var pending: [String: PendingImageTransfer] = [:] // key: "channel:transferIDHex"

    /// Compresses, chunks, and sends `image` as a manifest + chunk sequence
    /// on the given channel. Throws if the compressed image still exceeds
    /// `maxImageBytes`.
    func send(_ image: PlatformImage, toChannel channel: UInt8, session: MeshCoreSession) async throws {
        guard let jpeg = Self.jpegData(image, maxBytes: maxImageBytes) else {
            throw ImageTransferError.compressionFailed
        }
        guard jpeg.count <= maxImageBytes else {
            throw ImageTransferError.imageTooLarge
        }
        var transferID = Data(count: 8)
        _ = transferID.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 8, $0.baseAddress!) }

        var manifest = Data(magic)
        manifest.append(subtypeManifest)
        manifest.append(transferID)
        manifest.appendLittleEndian(UInt32(jpeg.count))
        manifest.append(UInt8(chunkPayloadCapacity & 0xFF))
        manifest.append(UInt8((chunkPayloadCapacity >> 8) & 0xFF))
        manifest.append(0x00) // mime type: 0 = jpeg

        try await session.sendChannelData(channelIndex: channel, dataType: developerDataType, payload: manifest)
        try await Task.sleep(for: interChunkDelay)

        var offset = 0
        var index: UInt16 = 0
        while offset < jpeg.count {
            let end = min(offset + chunkPayloadCapacity, jpeg.count)
            var chunk = Data(magic)
            chunk.append(subtypeChunk)
            chunk.append(transferID)
            chunk.append(UInt8(index & 0xFF))
            chunk.append(UInt8((index >> 8) & 0xFF))
            chunk.append(jpeg[offset..<end])
            try await session.sendChannelData(channelIndex: channel, dataType: developerDataType, payload: chunk)
            offset = end
            index += 1
            try await Task.sleep(for: interChunkDelay)
        }
    }

    /// Feed every `channelDataReceived` event here. Returns reassembled
    /// image data (and the transfer id, for de-duplication) once a transfer
    /// completes. Ignores datagrams that aren't ours (wrong dataType, or
    /// missing our magic — someone else's use of the shared developer slot).
    func handle(_ datagram: ChannelDatagram) -> (transferID: Data, imageData: Data)? {
        pruneStale()
        guard datagram.dataType == developerDataType, datagram.data.count > headerLength else { return nil }
        guard Array(datagram.data.prefix(4)) == magic else { return nil }
        let subtype = datagram.data[datagram.data.startIndex + 4]

        switch subtype {
        case subtypeManifest:
            guard datagram.data.count >= headerLength + 15 else { return nil }
            let id = datagram.data.subdata(in: (headerLength)..<(headerLength + 8))
            let totalSize = Int(datagram.data.readUInt32LE(at: headerLength + 8))
            let chunkSize = Int(datagram.data.readUInt16LE(at: headerLength + 12))
            guard totalSize > 0, totalSize <= maxImageBytes, chunkSize > 0 else { return nil }
            let key = "\(datagram.channelIndex):\(id.hexString)"
            pending[key] = PendingImageTransfer(totalSize: totalSize, chunkSize: chunkSize)
            return nil

        case subtypeChunk:
            guard datagram.data.count > chunkHeaderLength else { return nil }
            let id = datagram.data.subdata(in: headerLength..<(headerLength + 8))
            let index = datagram.data.readUInt16LE(at: headerLength + 8)
            let payload = datagram.data.subdata(in: chunkHeaderLength..<datagram.data.count)
            let key = "\(datagram.channelIndex):\(id.hexString)"
            guard var transfer = pending[key] else { return nil }
            transfer.chunks[index] = payload
            pending[key] = transfer
            if transfer.isComplete, let full = transfer.reassembled() {
                pending.removeValue(forKey: key)
                return (id, full)
            }
            return nil

        default:
            return nil
        }
    }

    private func pruneStale() {
        let cutoff = Date().addingTimeInterval(-reassemblyTimeout)
        pending = pending.filter { $0.value.startedAt > cutoff }
    }

    /// The exact bytes `send` transmits: a JPEG squeezed under the mesh
    /// transfer limit. Stored as the sent message's image too, so the local
    /// copy matches what recipients got (and isn't a multi-MB PNG).
    static func transferJPEG(_ image: PlatformImage) -> Data? {
        jpegData(image, maxBytes: maxImageBytes)
    }

    private static func jpegData(_ image: PlatformImage, maxBytes: Int) -> Data? {
        #if canImport(UIKit)
        var quality: CGFloat = 0.8
        var data = image.jpegData(compressionQuality: quality)
        while let current = data, current.count > maxBytes, quality > 0.1 {
            quality -= 0.15
            data = image.jpegData(compressionQuality: quality)
        }
        return data
        #elseif canImport(AppKit)
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        var quality: CGFloat = 0.8
        var data = rep.representation(using: .jpeg, properties: [.compressionFactor: quality])
        while let current = data, current.count > maxBytes, quality > 0.1 {
            quality -= 0.15
            data = rep.representation(using: .jpeg, properties: [.compressionFactor: quality])
        }
        return data
        #else
        return nil
        #endif
    }
}

enum ImageTransferError: Error {
    case compressionFailed
    case imageTooLarge
}
