import AVFoundation
import Foundation

/// RR-671: a note recorded on the phone, as it is heard: AAC at 16 kHz mono
/// and 32 kbps, what the Mac's own Notetaker keeps, in closed `.m4a` segments
/// of 30 seconds. An `.m4a` cannot be read until it is closed, so a crash
/// loses at most the open segment.
///
/// One encoder runs through every segment, a pause included, so the segments
/// are cuts of one stream: `join` puts them back together without encoding the
/// audio again and without gaps. Not thread safe.
public final class RecordingSegmentWriter {
    public enum Failure: Error { case unreadableAudio, encoder, storage, full }

    public static let sampleRate = 16_000
    static let bitRate = 32_000
    static let framesPerPacket = 1_024
    /// Encoder delay: the first frames out of an AAC encoder are not audio.
    static let priming = 2_112
    /// 30 seconds.
    static let segmentPackets = (30 * sampleRate + framesPerPacket - 1) / framesPerPacket
    /// Well inside `RelayRemoteProtocol.maxRecordingBytes`, which is about 13 hours.
    static let maxSeconds = 12 * 60 * 60
    static let segmentExtension = "m4a"
    static let openExtension = "part"

    private static let pcm = AVAudioFormat(standardFormatWithSampleRate: Double(sampleRate), channels: 1)!

    /// How much has been heard, in frames at `sampleRate`.
    public private(set) var frames = 0
    private let directory: URL
    private let encoder: AVAudioConverter
    private var resampler: AVAudioConverter?
    private var open: (file: PacketFile, url: URL)?
    private var segments = 0

    /// Writes into `directory`, which holds no segments yet.
    public init(directory: URL) throws {
        self.directory = directory
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: Self.sampleRate,
                                       AVNumberOfChannelsKey: 1]
        guard let aac = AVAudioFormat(settings: settings), let encoder = AVAudioConverter(from: Self.pcm, to: aac) else {
            throw Failure.encoder
        }
        encoder.bitRate = Self.bitRate
        self.encoder = encoder
    }

    /// Takes what the microphone heard, in whatever format its route has now.
    public func append(_ buffer: AVAudioPCMBuffer) throws {
        guard frames < Self.maxSeconds * Self.sampleRate else { throw Failure.full }
        let audio = try resampled(buffer)
        guard audio.frameLength > 0 else { return }
        try encode(audio)
        frames += Int(audio.frameLength)
    }

    /// Paused: everything encoded so far is safe on disk. `append` carries on.
    public func closeSegment() throws {
        guard let open else { return }
        self.open = nil
        open.file.close()
        do {
            try FileManager.default.moveItem(at: open.url, to: open.url.deletingPathExtension()
                .appendingPathExtension(Self.segmentExtension))
        } catch { throw Failure.storage }
    }

    /// Writes out what the encoder still holds. Nothing can be added after.
    public func finish() throws {
        if frames > 0 { try encode(nil) }
        try closeSegment()
    }

    // MARK: Encoding

    private func resampled(_ buffer: AVAudioPCMBuffer) throws -> AVAudioPCMBuffer {
        if buffer.format == Self.pcm { return buffer }
        if resampler?.inputFormat != buffer.format {
            resampler = AVAudioConverter(from: buffer.format, to: Self.pcm)
        }
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * Double(Self.sampleRate) / buffer.format.sampleRate) + 16
        guard let resampler, let output = AVAudioPCMBuffer(pcmFormat: Self.pcm, frameCapacity: capacity) else {
            throw Failure.unreadableAudio
        }
        guard Self.convert(buffer, with: resampler, to: output) != .error else { throw Failure.unreadableAudio }
        return output
    }

    /// nil ends the stream.
    private func encode(_ buffer: AVAudioPCMBuffer?) throws {
        var input = buffer
        while true {
            let output = AVAudioCompressedBuffer(format: encoder.outputFormat, packetCapacity: 16,
                                                 maximumPacketSize: encoder.maximumOutputPacketSize)
            let status = Self.convert(input, ending: buffer == nil, with: encoder, to: output)
            input = nil
            guard status != .error else { throw Failure.encoder }
            try write(output)
            if status != .haveData { return }
        }
    }

    /// One turn of `converter`, given `buffer` once.
    private static func convert(_ buffer: AVAudioPCMBuffer?, ending: Bool = false, with converter: AVAudioConverter,
                                to output: AVAudioBuffer) -> AVAudioConverterOutputStatus {
        var input = buffer
        var error: NSError?
        return converter.convert(to: output, error: &error) { _, status in
            defer { input = nil }
            status.pointee = input != nil ? .haveData : ending ? .endOfStream : .noDataNow
            return input
        }
    }

    private func write(_ buffer: AVAudioCompressedBuffer) throws {
        guard let descriptions = buffer.packetDescriptions else { return }
        for index in 0..<Int(buffer.packetCount) {
            if let open, open.file.packets >= Self.segmentPackets { try closeSegment() }
            if open == nil {
                segments += 1
                let url = directory.appendingPathComponent(String(format: "%05d", segments))
                    .appendingPathExtension(Self.openExtension)
                open = (try PacketFile(creating: url, cookie: encoder.magicCookie), url)
            }
            let packet = descriptions[index]
            try open?.file.write(UnsafeRawBufferPointer(start: buffer.data + Int(packet.mStartOffset),
                                                        count: Int(packet.mDataByteSize)))
        }
    }

    // MARK: Reading back

    /// The closed segments in `directory`, in order.
    static func segments(in directory: URL) -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == segmentExtension }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// How long `segments` last together.
    static func seconds(of segments: [URL]) -> TimeInterval {
        let packets = segments.reduce(0) { $0 + ((try? PacketFile(reading: $1).packets) ?? 0) }
        return Double(max(0, packets * framesPerPacket - priming)) / Double(sampleRate)
    }

    /// Copies the packets of `segments` into one file at `url`.
    static func join(_ segments: [URL], to url: URL) throws {
        guard let first = segments.first else { throw Failure.unreadableAudio }
        let output = try PacketFile(creating: url, cookie: PacketFile(reading: first).cookie)
        defer { output.close() }
        for segment in segments {
            let input = try PacketFile(reading: segment)
            defer { input.close() }
            try input.copyPackets(to: output)
        }
    }
}

/// An `.m4a` file of AAC packets: `AVAudioFile` reads and writes PCM only.
private final class PacketFile {
    private var id: AudioFileID?
    private(set) var packets = 0
    private var isWritable = false

    init(creating url: URL, cookie: Data?) throws {
        var format = AudioStreamBasicDescription(mSampleRate: Double(RecordingSegmentWriter.sampleRate),
                                                 mFormatID: kAudioFormatMPEG4AAC, mFormatFlags: 0, mBytesPerPacket: 0,
                                                 mFramesPerPacket: UInt32(RecordingSegmentWriter.framesPerPacket),
                                                 mBytesPerFrame: 0, mChannelsPerFrame: 1, mBitsPerChannel: 0, mReserved: 0)
        guard AudioFileCreateWithURL(url as CFURL, kAudioFileM4AType, &format, .eraseFile, &id) == noErr, let id else {
            throw RecordingSegmentWriter.Failure.storage
        }
        isWritable = true
        guard let cookie, cookie.withUnsafeBytes({
            AudioFileSetProperty(id, kAudioFilePropertyMagicCookieData, UInt32(cookie.count), $0.baseAddress!)
        }) == noErr else { throw RecordingSegmentWriter.Failure.encoder }
    }

    init(reading url: URL) throws {
        var count: UInt64 = 0
        var size = UInt32(MemoryLayout<UInt64>.size)
        guard AudioFileOpenURL(url as CFURL, .readPermission, kAudioFileM4AType, &id) == noErr, let id,
              AudioFileGetProperty(id, kAudioFilePropertyAudioDataPacketCount, &size, &count) == noErr else {
            throw RecordingSegmentWriter.Failure.unreadableAudio
        }
        packets = Int(count)
    }

    deinit { close() }

    func close() {
        if let id { AudioFileClose(id) }
        id = nil
    }

    var cookie: Data? {
        var size: UInt32 = 0
        guard let id, AudioFileGetPropertyInfo(id, kAudioFilePropertyMagicCookieData, &size, nil) == noErr, size > 0 else { return nil }
        var data = Data(count: Int(size))
        let status = data.withUnsafeMutableBytes { AudioFileGetProperty(id, kAudioFilePropertyMagicCookieData, &size, $0.baseAddress!) }
        return status == noErr ? data.prefix(Int(size)) : nil
    }

    /// Adds one packet.
    func write(_ packet: UnsafeRawBufferPointer) throws {
        var description = AudioStreamPacketDescription(mStartOffset: 0, mVariableFramesInPacket: 0,
                                                       mDataByteSize: UInt32(packet.count))
        try write(packet.baseAddress!, bytes: UInt32(packet.count), &description, count: 1)
    }

    private func write(_ data: UnsafeRawPointer, bytes: UInt32, _ descriptions: UnsafePointer<AudioStreamPacketDescription>,
                       count: UInt32) throws {
        var written = count
        guard let id, isWritable,
              AudioFileWritePackets(id, false, bytes, descriptions, Int64(packets), &written, data) == noErr,
              written == count else { throw RecordingSegmentWriter.Failure.storage }
        packets += Int(count)
    }

    func copyPackets(to output: PacketFile) throws {
        let batch = 256
        var data = [UInt8](repeating: 0, count: batch * 1_024)
        var descriptions = [AudioStreamPacketDescription](repeating: .init(), count: batch)
        var next = 0
        while next < packets {
            var bytes = UInt32(data.count)
            var count = UInt32(batch)
            guard let id, AudioFileReadPacketData(id, false, &bytes, &descriptions, Int64(next), &count, &data) == noErr,
                  count > 0 else { throw RecordingSegmentWriter.Failure.unreadableAudio }
            try output.write(data, bytes: bytes, descriptions, count: count)
            next += Int(count)
        }
    }
}
