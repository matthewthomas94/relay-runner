import AudioToolbox
import Foundation
import RelayRemoteProtocol

/// Plays the Mac's voice (RR-458): AAC-LC in ADTS framing, appended in slices
/// cut anywhere, parsed by `AudioFileStream` and decoded and played gaplessly by
/// one `AudioQueue` per stream. It does not manage the audio session; the app's
/// `AudioSessionController` keeps it active while the playback queue is busy,
/// which also keeps a reply playing with the screen locked.
@MainActor
public final class AudioQueueSpeechPlayer: SpeechAudioPlaying {
    /// Output gain, 0...1. Tests play at 0.
    public var volume: Float = 1
    /// Playback speed, the Mac's TTS rate (0.5...2.0). The Mac renders its
    /// voice at 1.0 and its own player applies the rate, so the phone must
    /// too. Pitch is kept, as with the Mac's time-pitch processor.
    public var rate: Float = 1 {
        didSet {
            rate = min(max(rate, 0.5), 2)
            if let audioQueue { AudioQueueSetParameter(audioQueue, kAudioQueueParam_PlayRate, rate) }
        }
    }
    public private(set) var isPaused = false

    private var fileStream: AudioFileStreamID?
    private var audioQueue: AudioQueueRef?
    private var completion: (@MainActor (AudioPlaybackEnd) -> Void)?
    private var ended = false
    private var running = false
    private var enqueued = 0
    /// RR-578: true inside `AudioFileStreamParseBytes`. Its callbacks must not
    /// close the stream it is parsing: that crashed the parser (SIGSEGV in
    /// `ADTSAudioStream::GeneratePackets`) when a reply's queue failed to
    /// start in the background. An end asked for meanwhile waits here.
    private var parsing = false
    private var deferredEnd: AudioPlaybackEnd?
    private let log: RemoteLogger
    private static let callbackQueue = DispatchQueue(label: "relay-remote.speech-audio")

    public init(log: RemoteLogger = .system) {
        self.log = log
    }

    deinit {
        // Callbacks reach this object through an unretained pointer, so tear
        // the queue down before it goes away.
        if let audioQueue {
            AudioQueueDispose(audioQueue, true)
        }
        if let fileStream {
            AudioFileStreamClose(fileStream)
        }
    }

    public func startStream(format: AudioFormat, sampleRate: Int,
                            completion: @escaping @MainActor (AudioPlaybackEnd) -> Void) {
        finish(.stopped)
        self.completion = completion
        ended = false
        running = false
        enqueued = 0
        guard format == .aac else { return finish(.failed) }
        var stream: AudioFileStreamID?
        let status = AudioFileStreamOpen(Unmanaged.passUnretained(self).toOpaque(), streamPropertyChanged,
                                         streamPacketsReady, kAudioFileAAC_ADTSType, &stream)
        guard status == noErr, let stream else { return finish(.failed) }
        fileStream = stream
    }

    public func append(_ data: Data) {
        guard let fileStream, !ended, deferredEnd == nil, !data.isEmpty else { return }
        parsing = true
        let status = data.withUnsafeBytes { bytes in
            AudioFileStreamParseBytes(fileStream, UInt32(bytes.count), bytes.baseAddress!, [])
        }
        parsing = false
        if let end = deferredEnd {
            deferredEnd = nil
            return finish(end)
        }
        if status != noErr { fail("parse", status) }
    }

    public func endStream() {
        guard completion != nil, !ended else { return }
        ended = true
        guard let audioQueue, enqueued > 0 else { return finish(.failed) }
        if !isPaused { drain(audioQueue) }
    }

    public func stop() {
        finish(.stopped)
    }

    /// An audio session interruption began.
    public func pause() {
        isPaused = true
        if let audioQueue { AudioQueuePause(audioQueue) }
    }

    public func resume() {
        guard isPaused else { return }
        isPaused = false
        guard let audioQueue, enqueued > 0 else { return }
        if ended {
            drain(audioQueue)
        } else {
            let status = AudioQueueStart(audioQueue, nil)
            if status != noErr { fail("start", status) }
        }
    }

    // MARK: - Internals

    /// Plays what is queued, then stops; `queueRunningChanged` reports the end.
    private func drain(_ queue: AudioQueueRef) {
        if !running {
            let status = AudioQueueStart(queue, nil)
            if status != noErr { return fail("start", status) }
        }
        AudioQueueFlush(queue)
        AudioQueueStop(queue, false)
    }

    private func fail(_ stage: String, _ status: OSStatus) {
        log("speech audio failed: \(stage) \(status)")
        finish(.failed)
    }

    private func finish(_ end: AudioPlaybackEnd) {
        if parsing {
            if deferredEnd == nil { deferredEnd = end }
            return
        }
        if let audioQueue {
            AudioQueueRemovePropertyListener(audioQueue, kAudioQueueProperty_IsRunning, queueRunningChanged, nil)
            AudioQueueDispose(audioQueue, true)
            Self.live[UInt(bitPattern: audioQueue)] = nil
            self.audioQueue = nil
        }
        if let fileStream {
            AudioFileStreamClose(fileStream)
            self.fileStream = nil
        }
        running = false
        isPaused = false
        guard let completion else { return }
        self.completion = nil
        completion(end)
    }

    fileprivate func propertyChanged(_ property: AudioFileStreamPropertyID) {
        guard property == kAudioFileStreamProperty_ReadyToProducePackets, audioQueue == nil, deferredEnd == nil,
              let fileStream else { return }
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        let formatStatus = AudioFileStreamGetProperty(fileStream, kAudioFileStreamProperty_DataFormat, &size, &format)
        guard formatStatus == noErr else { return fail("format", formatStatus) }
        var queue: AudioQueueRef?
        // Not the main queue: disposing from main waits for this queue to drain.
        let status = AudioQueueNewOutputWithDispatchQueue(&queue, &format, 0, Self.callbackQueue) { queue, buffer in
            AudioQueueFreeBuffer(queue, buffer)
        }
        guard status == noErr, let queue else { return fail("queue", status) }
        audioQueue = queue
        var cookieSize: UInt32 = 0
        if AudioFileStreamGetPropertyInfo(fileStream, kAudioFileStreamProperty_MagicCookieData, &cookieSize, nil) == noErr,
           cookieSize > 0 {
            var cookie = [UInt8](repeating: 0, count: Int(cookieSize))
            if AudioFileStreamGetProperty(fileStream, kAudioFileStreamProperty_MagicCookieData, &cookieSize, &cookie) == noErr {
                AudioQueueSetProperty(queue, kAudioQueueProperty_MagicCookie, cookie, cookieSize)
            }
        }
        AudioQueueSetParameter(queue, kAudioQueueParam_Volume, volume)
        // Time-pitch must be enabled before the queue starts; the rate can
        // then change at any time.
        var enableTimePitch: UInt32 = 1
        AudioQueueSetProperty(queue, kAudioQueueProperty_EnableTimePitch, &enableTimePitch,
                              UInt32(MemoryLayout<UInt32>.size))
        var algorithm = kAudioQueueTimePitchAlgorithm_Spectral
        AudioQueueSetProperty(queue, kAudioQueueProperty_TimePitchAlgorithm, &algorithm,
                              UInt32(MemoryLayout<UInt32>.size))
        AudioQueueSetParameter(queue, kAudioQueueParam_PlayRate, rate)
        Self.live[UInt(bitPattern: queue)] = WeakPlayer(player: self)
        AudioQueueAddPropertyListener(queue, kAudioQueueProperty_IsRunning, queueRunningChanged, nil)
    }

    fileprivate func packetsReady(bytes: UInt32, packets: UInt32, data: UnsafeRawPointer,
                                  descriptions: UnsafeMutablePointer<AudioStreamPacketDescription>?) {
        guard let audioQueue, deferredEnd == nil, bytes > 0, packets > 0 else { return }
        var buffer: AudioQueueBufferRef?
        let allocated = AudioQueueAllocateBufferWithPacketDescriptions(audioQueue, bytes,
                                                                       descriptions == nil ? 0 : packets, &buffer)
        guard allocated == noErr, let buffer else { return fail("buffer", allocated) }
        buffer.pointee.mAudioData.copyMemory(from: data, byteCount: Int(bytes))
        buffer.pointee.mAudioDataByteSize = bytes
        if let descriptions, let target = buffer.pointee.mPacketDescriptions {
            target.update(from: descriptions, count: Int(packets))
            buffer.pointee.mPacketDescriptionCount = packets
        }
        let enqueuedStatus = AudioQueueEnqueueBuffer(audioQueue, buffer, 0, nil)
        guard enqueuedStatus == noErr else { return fail("enqueue", enqueuedStatus) }
        enqueued += 1
        if !running, !isPaused {
            let started = AudioQueueStart(audioQueue, nil)
            guard started == noErr else { return fail("start", started) }
            running = true
        }
    }

    private struct WeakPlayer {
        weak var player: AudioQueueSpeechPlayer?
    }

    /// Players by queue address, so a late `IsRunning` callback never touches
    /// a player that is gone.
    private static var live: [UInt: WeakPlayer] = [:]

    fileprivate static func runningChanged(queueAddress: UInt) {
        guard let player = live[queueAddress]?.player, let queue = player.audioQueue,
              UInt(bitPattern: queue) == queueAddress else { return }
        player.runningChanged(queue)
    }

    private func runningChanged(_ queue: AudioQueueRef) {
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        AudioQueueGetProperty(queue, kAudioQueueProperty_IsRunning, &value, &size)
        running = value != 0
        if !running, ended, !isPaused { finish(.finished) }
    }
}

// AudioFileStream calls these synchronously inside `AudioFileStreamParseBytes`,
// which the player only calls on the main actor.
private func streamPropertyChanged(_ client: UnsafeMutableRawPointer, _ stream: AudioFileStreamID,
                                   _ property: AudioFileStreamPropertyID,
                                   _ flags: UnsafeMutablePointer<AudioFileStreamPropertyFlags>) {
    let player = Unmanaged<AudioQueueSpeechPlayer>.fromOpaque(client).takeUnretainedValue()
    MainActor.assumeIsolated { player.propertyChanged(property) }
}

private func streamPacketsReady(_ client: UnsafeMutableRawPointer, _ bytes: UInt32, _ packets: UInt32,
                                _ data: UnsafeRawPointer,
                                _ descriptions: UnsafeMutablePointer<AudioStreamPacketDescription>?) {
    let player = Unmanaged<AudioQueueSpeechPlayer>.fromOpaque(client).takeUnretainedValue()
    MainActor.assumeIsolated {
        player.packetsReady(bytes: bytes, packets: packets, data: data, descriptions: descriptions)
    }
}

// AudioQueue calls this on its own thread; the player is looked up on main.
private func queueRunningChanged(_ client: UnsafeMutableRawPointer?, _ queue: AudioQueueRef,
                                 _ property: AudioQueuePropertyID) {
    let queueAddress = UInt(bitPattern: queue)
    DispatchQueue.main.async {
        MainActor.assumeIsolated { AudioQueueSpeechPlayer.runningChanged(queueAddress: queueAddress) }
    }
}
