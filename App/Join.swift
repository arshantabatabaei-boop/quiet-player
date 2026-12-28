import AVFoundation

/// Joins picture and sound into one normal file without re-encoding, so nothing is lost and it takes seconds.
enum Join {
    /// A file, and the moment in the full video where it begins.
    struct Track { let file: URL; var start = 0.0 }

    static func run(video: Track?, audio: Track, to out: URL, from: Double? = nil, until: Double? = nil) async throws {
        try? FileManager.default.removeItem(at: out)
        let mix = AVMutableComposition()
        var found: [(track: AVAssetTrack, range: CMTimeRange, start: CMTime)] = [], keep: [AVURLAsset] = []
        for (t, kind) in [(video, AVMediaType.video), (audio, .audio)] {
            guard let t else { continue }
            let a = AVURLAsset(url: t.file, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            guard let track = try await a.loadTracks(withMediaType: kind).first else { throw CocoaError(.fileReadCorruptFile) }
            let r = try await track.load(.timeRange), start = CMTime(seconds: t.start, preferredTimescale: 90_000)
            found.append((track, CMTimeRange(start: r.start + start, duration: r.duration), start)); keep.append(a)
        }
        // Only the time that every track covers, counted in the full video's time.
        var range = found.dropFirst().reduce(found[0].range) { $0.intersection($1.range) }
        if let from, let until { range = range.intersection(CMTimeRange(start: CMTime(seconds: from, preferredTimescale: 90_000), end: CMTime(seconds: until, preferredTimescale: 90_000))) }
        guard range.duration.seconds > 0.1 else { throw CocoaError(.fileReadCorruptFile) }
        for f in found {
            guard let to = mix.addMutableTrack(withMediaType: f.track.mediaType, preferredTrackID: kCMPersistentTrackID_Invalid) else { throw CocoaError(.fileWriteUnknown) }
            try to.insertTimeRange(CMTimeRange(start: range.start - f.start, duration: range.duration), of: f.track, at: .zero)
        }
        guard let e = AVAssetExportSession(asset: mix, presetName: AVAssetExportPresetPassthrough) else { throw CocoaError(.fileWriteUnknown) }
        e.outputURL = out; e.outputFileType = video == nil ? .m4a : .mp4; e.shouldOptimizeForNetworkUse = true
        await e.export()
        withExtendedLifetime(keep) {}
        if let x = e.error { throw x }
        guard e.status == .completed else { throw CocoaError(.fileWriteUnknown) }
    }
}
