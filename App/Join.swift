import AVFoundation

/// Joins picture and sound into one normal file without re-encoding, so nothing is lost and it takes seconds.
enum Join {
    static func run(video: URL?, audio: URL, to out: URL, from: Double? = nil, until: Double? = nil) async throws {
        try? FileManager.default.removeItem(at: out)
        let mix = AVMutableComposition()
        var range: CMTimeRange?
        for (file, kind) in [(video, AVMediaType.video), (audio, .audio)] {
            guard let file else { continue }
            let a = AVURLAsset(url: file, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            guard let t = try await a.loadTracks(withMediaType: kind).first, let to = mix.addMutableTrack(withMediaType: kind, preferredTrackID: kCMPersistentTrackID_Invalid) else { throw CocoaError(.fileReadCorruptFile) }
            var r = try await t.load(.timeRange)
            if let from, let until { r = r.intersection(CMTimeRange(start: CMTime(seconds: from, preferredTimescale: 600), end: CMTime(seconds: until, preferredTimescale: 600))) }
            if let v = range { r.duration = min(r.duration, v.duration) } else { range = r }
            try to.insertTimeRange(r, of: t, at: .zero)
        }
        guard let e = AVAssetExportSession(asset: mix, presetName: AVAssetExportPresetPassthrough) else { throw CocoaError(.fileWriteUnknown) }
        e.outputURL = out; e.outputFileType = video == nil ? .m4a : .mp4; e.shouldOptimizeForNetworkUse = true
        await e.export()
        if let x = e.error { throw x }
        guard e.status == .completed else { throw CocoaError(.fileWriteUnknown) }
    }
}
