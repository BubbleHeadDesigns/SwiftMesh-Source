import AVFoundation
import Foundation
import Observation

/// The audio tap and the UI use different queues. Copy one channel into
/// bounded memory and resample once, after the microphone has stopped.
final class VoiceSamples: @unchecked Sendable {
    private let lock = NSLock()
    private var values = [Float]()
    let rate: Double
    let limit: Int

    init?(rate: Double) {
        guard (8000...192000).contains(rate) else { return nil }
        self.rate = rate
        limit = Int(rate * 30)
        values.reserveCapacity(limit)
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        guard let channel = buffer.floatChannelData?[0], buffer.format.sampleRate == rate else { return }
        lock.withLock {
            let count = min(limit - values.count, Int(buffer.frameLength))
            for i in 0..<count { values.append(channel[i * buffer.stride]) }
        }
    }

    var seconds: Double { lock.withLock { Double(values.count) / rate } }

    func converted() -> [Int16]? {
        let snapshot = lock.withLock { values }
        guard !snapshot.isEmpty,
              let source = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
              let dest = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 8000, channels: 1, interleaved: false),
              let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(snapshot.count)),
              let output = AVAudioPCMBuffer(pcmFormat: dest, frameCapacity: 240_000),
              let converter = AVAudioConverter(from: source, to: dest) else { return nil }
        input.frameLength = input.frameCapacity
        snapshot.withUnsafeBufferPointer { samples in
            if let base = samples.baseAddress { input.floatChannelData?[0].update(from: base, count: snapshot.count) }
        }
        let feed = VoiceInput(input)
        var error: NSError?
        let result = converter.convert(to: output, error: &error) { _, status in feed.next(status) }
        guard result != .error, error == nil, let pcm = output.int16ChannelData?[0], output.frameLength > 0 else { return nil }
        return Array(UnsafeBufferPointer(start: pcm, count: Int(output.frameLength)))
    }
}

/// AVAudioConverter consumes this source serially during a single synchronous conversion.
private final class VoiceInput: @unchecked Sendable {
    private var buffer: AVAudioPCMBuffer?
    init(_ buffer: AVAudioPCMBuffer) { self.buffer = buffer }
    func next(_ status: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer? {
        guard let buffer else { status.pointee = .endOfStream; return nil }
        self.buffer = nil
        status.pointee = .haveData
        return buffer
    }
}

@MainActor @Observable
final class VoiceCapture {
    let preview = PeerVoicePlayback()
    private(set) var clip: OutgoingVoice?
    private(set) var elapsed = 0.0
    private(set) var recording = false
    private(set) var busy = false
    var error: String?
    private var engine: AVAudioEngine?
    private var samples: VoiceSamples?
    private var task: Task<Void, Never>?
    #if os(iOS)
    private var previous: (AVAudioSession.Category, AVAudioSession.Mode, AVAudioSession.CategoryOptions)?
    #endif

    func start(mode: UInt8) {
        guard !busy, !recording else { return }
        discard()
        busy = true
        task = Task { [weak self] in
            let allowed = await AVCaptureDevice.requestAccess(for: .audio)
            guard let self, !Task.isCancelled else { return }
            self.busy = false
            guard allowed else {
                self.error = "Allow microphone access in Settings to record a clip."
                return
            }
            do {
                #if os(iOS)
                let session = AVAudioSession.sharedInstance()
                self.previous = (session.category, session.mode, session.categoryOptions)
                try session.setCategory(.record, mode: .default)
                try session.setActive(true)
                #endif
                let engine = AVAudioEngine()
                let input = engine.inputNode
                let format = input.outputFormat(forBus: 0)
                guard format.channelCount > 0, format.commonFormat == .pcmFormatFloat32,
                      let samples = VoiceSamples(rate: format.sampleRate) else { throw CancellationError() }
                self.engine = engine
                self.samples = samples
                input.installTap(onBus: 0, bufferSize: 2048, format: format) { @Sendable buffer, _ in
                    samples.append(buffer)
                }
                try engine.start()
                self.recording = true
                let started = ContinuousClock.now
                while !Task.isCancelled {
                    try await Task.sleep(for: .milliseconds(100))
                    self.elapsed = samples.seconds
                    if self.elapsed >= 30 || ContinuousClock.now >= started + .seconds(30) {
                        self.finish(mode: mode)
                        return
                    }
                    if !engine.isRunning { throw CancellationError() }
                }
            } catch {
                if !Task.isCancelled {
                    self.discard()
                    self.error = "Recording stopped. Check the microphone and try again."
                }
            }
        }
    }

    func finish(mode: UInt8) {
        guard recording, let samples else { return }
        stopInput()
        busy = true
        task = Task { [weak self] in
            let encode = Task.detached(priority: .userInitiated) { () -> (OutgoingVoice, Data)? in
                guard let pcm = samples.converted(), let clip = OutgoingVoice(samples: pcm, mode: mode),
                      let wave = clip.spec.wave(clip.packets) else { return nil }
                return (clip, wave)
            }
            let result = await withTaskCancellationHandler { await encode.value } onCancel: { encode.cancel() }
            guard let self, !Task.isCancelled else { return }
            self.busy = false
            guard let (clip, wave) = result, self.preview.load(wave) else {
                self.error = "Couldn’t prepare the clip. Record again."
                return
            }
            self.clip = clip
            self.elapsed = self.preview.duration
        }
    }

    private func stopInput() {
        task?.cancel()
        task = nil
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        samples = nil
        recording = false
        #if os(iOS)
        if let previous {
            let session = AVAudioSession.sharedInstance()
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            try? session.setCategory(previous.0, mode: previous.1, options: previous.2)
            self.previous = nil
        }
        #endif
    }

    func discard() {
        stopInput()
        preview.clear()
        busy = false
        elapsed = 0
        clip = nil
        error = nil
    }
}
