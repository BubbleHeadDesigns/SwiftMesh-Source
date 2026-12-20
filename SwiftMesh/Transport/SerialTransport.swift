//
//  SerialTransport.swift
//  SwiftMesh
//
//  USB-serial `MeshTransport`, macOS only (see docs/PLAN.md: iOS has no
//  general USB-serial API without an MFi accessory, so this is scoped to
//  macOS for a companion node plugged in directly). Talks to a
//  `/dev/cu.*` device node using POSIX termios, with no external
//  dependency (no ORSSerialPort, no IOKit) — just Darwin.
//
//  Framing differs from BLE: the companion serial protocol wraps each frame
//  with a `>`/`<` marker and a 2-byte little-endian length prefix (see
//  docs/companion_protocol.md in meshcore-dev/MeshCore). BLE has no such
//  wrapper because each GATT write/notification is already exactly one
//  frame. `SerialFrameCodec` below applies/strips it.
//
//  NOTE: like BLETransport.swift, this is a first pass written outside
//  Xcode and not yet compiled or run against real hardware.
//

#if os(macOS)
import Foundation
import Darwin
import MeshCore
import os

private let serialLogger = Logger(subsystem: "dev.swiftmesh.mesh", category: "Serial")

/// Connection and error events are retained in unified logging. Per-frame
/// traces are deliberately opt-in: formatting hex and synchronously writing
/// to stderr for every serial packet can starve an active companion session.
func serialLog(_ message: String) {
    serialLogger.info("\(message, privacy: .public)")
}

func serialFrameLog(_ message: @autoclosure () -> String) {
    guard ProcessInfo.processInfo.environment["SWIFTMESH_SERIAL_TRACE"] == "1" else { return }
    serialLog(message())
}

/// A `/dev/cu.*` device visible to the system, offered to the user to pick
/// from rather than typing a path.
public struct SerialPortInfo: Identifiable, Sendable, Hashable {
    public var id: String { path }
    public let path: String
    public var name: String { (path as NSString).lastPathComponent }
}

public enum SerialPortLister {
    /// Lists `/dev/cu.*` nodes. `cu.*` (call-up) rather than `tty.*` is the
    /// conventional choice for outbound connections that don't wait for
    /// carrier detect, which is what a USB-serial companion device needs.
    public static func availablePorts() -> [SerialPortInfo] {
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: "/dev") else { return [] }
        return entries
            .filter { $0.hasPrefix("cu.") }
            .sorted()
            .map { SerialPortInfo(path: "/dev/\($0)") }
    }
}

/// Applies/strips the companion serial framing: `>` + UInt16LE length + payload
/// for writes, `<` + UInt16LE length + payload for reads.
enum SerialFrameCodec {
    static func encode(_ payload: Data) -> Data {
        var frame = Data()
        frame.append(UInt8(ascii: ">"))
        let length = UInt16(payload.count)
        frame.append(UInt8(length & 0xFF))
        frame.append(UInt8((length >> 8) & 0xFF))
        frame.append(payload)
        return frame
    }

    /// Feed raw bytes in as they arrive; returns any complete frames found
    /// and retains a partial trailing frame for the next call.
    struct Decoder {
        static let maxFrameLength = 512
        private var buffer = Data()

        mutating func feed(_ data: Data) -> [Data] {
            buffer.append(data)
            var frames: [Data] = []
            while true {
                guard let markerIndex = buffer.firstIndex(of: UInt8(ascii: "<")) else {
                    buffer.removeAll()
                    break
                }
                if markerIndex > buffer.startIndex {
                    buffer.removeSubrange(buffer.startIndex..<markerIndex)
                }
                guard buffer.count >= 3 else { break }
                let lengthLow = buffer[buffer.index(buffer.startIndex, offsetBy: 1)]
                let lengthHigh = buffer[buffer.index(buffer.startIndex, offsetBy: 2)]
                let length = Int(lengthLow) | (Int(lengthHigh) << 8)
                // A real companion frame is at most a few hundred bytes. A
                // stray "<" in boot text or line noise (e.g. "<--") decodes
                // to a length in the thousands, and waiting for that many
                // bytes swallowed every real frame behind it. Skip the bogus
                // marker and rescan instead.
                guard length <= Self.maxFrameLength else {
                    buffer.removeFirst()
                    continue
                }
                let headerLength = 3
                guard buffer.count >= headerLength + length else { break }
                let payloadStart = buffer.index(buffer.startIndex, offsetBy: headerLength)
                let payloadEnd = buffer.index(payloadStart, offsetBy: length)
                frames.append(buffer[payloadStart..<payloadEnd])
                buffer.removeSubrange(buffer.startIndex..<payloadEnd)
            }
            return frames
        }
    }
}

public actor SerialTransport: MeshTransport {
    private let path: String
    private var fileDescriptor: Int32 = -1
    private var readSource: DispatchSourceRead?
    private var decoder = SerialFrameCodec.Decoder()

    private let (dataStream, dataContinuation) = AsyncStream<Data>.makeStream()

    /// Reads arrive on a dispatch queue; each used to spawn its own
    /// `Task { await handleIncoming }`, and unstructured tasks hopping onto
    /// an actor have no FIFO guarantee, so two chunks of one burst could be
    /// decoded in the wrong order and corrupt the framing. They now go
    /// through one stream with a single in-order consumer.
    private enum ReadEvent: Sendable { case chunk(Data), failure }
    private var readConsumer: Task<Void, Never>?
    private let logger = Logger(subsystem: "dev.swiftmesh.mesh", category: "SerialTransport")

    public init(path: String) {
        self.path = path
    }

    public var receivedData: AsyncStream<Data> { dataStream }

    public var isConnected: Bool { fileDescriptor >= 0 }

    public func connect() async throws {
        let fd = open(path, O_RDWR | O_NOCTTY | O_NONBLOCK)
        guard fd >= 0 else {
            throw MeshTransportError.connectionFailed("open(\(path)) failed: errno \(errno)")
        }

        var settings = termios()
        tcgetattr(fd, &settings)
        cfmakeraw(&settings)
        cfsetispeed(&settings, speed_t(B115200))
        cfsetospeed(&settings, speed_t(B115200))
        settings.c_cflag |= tcflag_t(CLOCAL | CREAD)
        settings.c_cflag &= ~tcflag_t(CRTSCTS)
        tcsetattr(fd, TCSANOW, &settings)

        fileDescriptor = fd

        // Confirmed live: every single connect attempt against a real USB
        // companion node (cu.usbmodem...) timed out waiting for appStart's
        // reply, at almost exactly the session's 5s default timeout, on
        // every reconnect — not just a flaky first try. That pattern
        // matches a well-known USB CDC-ACM quirk: many boards reset
        // themselves when the serial port is opened (the same mechanism
        // Arduino-style auto-reset-to-bootloader relies on). Since every
        // failed handshake here led to a full disconnect + reopen, each
        // retry was almost certainly re-triggering the reset mid-handshake
        // and creating a permanent loop that could never succeed. Give the
        // board a moment to finish booting before the handshake begins.
        try? await Task.sleep(for: .milliseconds(1500))
        serialLog("settled after open, starting read loop")

        let (readEvents, readSink) = AsyncStream<ReadEvent>.makeStream()
        readConsumer?.cancel()
        readConsumer = Task { [weak self] in
            for await event in readEvents {
                guard let self else { return }
                switch event {
                case let .chunk(chunk): await self.handleIncoming(chunk)
                case .failure:
                    await self.handleReadFailure()
                    return
                }
            }
        }

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .global(qos: .userInitiated))
        source.setEventHandler {
            var buffer = [UInt8](repeating: 0, count: 4096)
            let bytesRead = read(fd, &buffer, buffer.count)
            if bytesRead > 0 {
                readSink.yield(.chunk(Data(buffer[0..<bytesRead])))
            } else if bytesRead == 0 {
                // True EOF — the far end closed (e.g. cable unplugged, or
                // the device reset). This is a real disconnect.
                serialLog("read() returned EOF (0 bytes) — tearing down")
                readSink.yield(.failure)
            } else {
                let code = errno
                if code == EAGAIN || code == EWOULDBLOCK || code == EINTR {
                    // The fd is opened O_NONBLOCK, so a `read()` racing the
                    // exact instant data lands can legitimately return -1
                    // with EAGAIN/EWOULDBLOCK even though DispatchSourceRead
                    // just fired readable — a normal, transient condition
                    // for a USB CDC-ACM serial device, not a disconnect.
                    // Confirmed live: without this check, a real USB
                    // companion connection ("cu.usbmodem...") dropped
                    // within moments of connecting on ~every attempt — this
                    // one-line distinction was tearing the transport down
                    // on the first benign non-blocking read miss instead of
                    // just waiting for the next read-ready event. Nothing
                    // to do here; the source stays armed and fires again
                    // once real data is available.
                    return
                }
                // Any other errno is a genuine read error (device removed,
                // I/O error, etc.) — a real disconnect.
                serialLog("read() failed: errno \(code) (\(String(cString: strerror(code)))) — tearing down")
                readSink.yield(.failure)
            }
        }
        source.setCancelHandler {
            readSink.finish()
            close(fd)
        }
        source.resume()
        readSource = source
        serialLog("connected: \(path)")
    }

    public func disconnect() async {
        serialLog("disconnect() called")
        readSource?.cancel()
        readSource = nil
        readConsumer?.cancel()
        readConsumer = nil
        fileDescriptor = -1
        dataContinuation.finish()
    }

    public func send(_ data: Data) async throws {
        guard fileDescriptor >= 0 else { throw MeshTransportError.notConnected }
        // `SerialFrameCodec.encode` traps constructing a `UInt16` length prefix
        // for anything over 65535 bytes — guard here so an oversized payload
        // (a bug elsewhere, or an unusually large config/command frame)
        // surfaces as a normal thrown error instead of crashing the process.
        guard data.count <= Int(UInt16.max) else {
            throw MeshTransportError.sendFailed("frame of \(data.count) bytes exceeds the 65535-byte serial length prefix")
        }
        let frame = SerialFrameCodec.encode(data)
        let written = frame.withUnsafeBytes { pointer -> Int in
            write(fileDescriptor, pointer.baseAddress, pointer.count)
        }
        let writeErrno = errno
        serialFrameLog("send: \(data.count) byte payload -> \(frame.count) byte frame, wrote \(written): \(frame.prefix(16).map { String(format: "%02x", $0) }.joined(separator: " "))")
        guard written == frame.count else {
            throw MeshTransportError.sendFailed("wrote \(written)/\(frame.count) bytes: errno \(writeErrno)")
        }
    }

    private func handleIncoming(_ chunk: Data) {
        serialFrameLog("recv: \(chunk.count) raw bytes: \(chunk.prefix(24).map { String(format: "%02x", $0) }.joined(separator: " "))")
        for frame in decoder.feed(chunk) {
            dataContinuation.yield(frame)
        }
    }

    private func handleReadFailure() {
        guard fileDescriptor >= 0 else { return } // already torn down by disconnect()
        serialLog("tearing down after read failure")
        readSource?.cancel()
        readSource = nil
        fileDescriptor = -1
        dataContinuation.finish()
    }
}
#endif
