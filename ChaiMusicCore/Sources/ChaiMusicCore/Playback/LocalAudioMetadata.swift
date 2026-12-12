import AVFoundation
import AudioToolbox
import Foundation

/// Only inspect complete local bytes. Never consult a remote URL or guess a
/// codec/bitrate from an itag, quality preference, or container filename.
enum LocalAudioMetadata {
    static func recover(_ stream: ResolvedStream) async -> AudioStreamMetadata? {
        guard stream.url.isFileURL else { return nil }
        let asset = AVURLAsset(url: stream.url)
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first,
              let formats = try? await track.load(.formatDescriptions),
              let description = formats.first,
              let pointer = CMAudioFormatDescriptionGetStreamBasicDescription(description) else { return nil }
        let format = pointer.pointee
        let mime: String?
        switch format.mFormatID {
        case kAudioFormatMPEG4AAC: mime = "audio/mp4; codecs=\"mp4a.40.2\""
        case kAudioFormatMPEG4AAC_HE: mime = "audio/mp4; codecs=\"mp4a.40.5\""
        case kAudioFormatMPEG4AAC_HE_V2: mime = "audio/mp4; codecs=\"mp4a.40.29\""
        case kAudioFormatOpus: mime = "audio/ogg; codecs=opus"
        default: mime = nil
        }
        let rate = format.mSampleRate
        let channels = Int(format.mChannelsPerFrame)
        // The track's estimated data rate is for the audio track, unlike whole
        // file bytes divided by a possibly doubled fragmented-M4A duration.
        let estimated = try? await track.load(.estimatedDataRate)
        guard !Task.isCancelled else { return nil }
        let bitrate = estimated.flatMap { value -> Int? in
            guard value.isFinite, (8_000...10_000_000).contains(value) else { return nil }
            return Int(value.rounded())
        }
        let measured = AudioStreamMetadata(mimeType: mime, bitrate: bitrate,
                                           sampleRate: rate, channels: channels)
        return merge(declared: stream.metadata, measured: measured)
    }

    static func merge(declared: AudioStreamMetadata?, measured: AudioStreamMetadata) -> AudioStreamMetadata? {
        var value = declared ?? AudioStreamMetadata()
        // A known disagreement cannot safely inherit bitrate from another codec.
        if let old = value.codec, let actual = measured.codec, old != actual {
            value = AudioStreamMetadata()
        }
        let before = value
        if value.codec == nil, measured.codec != nil { value.mimeType = measured.mimeType }
        if value.bitrate == nil, measured.bitrate != nil, measured.codec != nil {
            value.bitrate = measured.bitrate
            value.bitrateIsEstimated = true
        }
        if value.sampleRate == nil { value.sampleRate = measured.sampleRate }
        if value.channels == nil { value.channels = measured.channels }
        if value != before || (declared != nil && value != declared) { value.recoveredFromFile = true }
        guard value.mimeType != nil || value.bitrate != nil || value.sampleRate != nil || value.channels != nil else { return nil }
        return value
    }
}
