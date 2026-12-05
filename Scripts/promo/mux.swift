import AVFoundation

// usage: mux <video.mp4> <audio.m4a> <out.mp4>: the video as it is, the audio cut to its length, no re-encoding; faststart.
let args = CommandLine.arguments
let video = AVURLAsset(url: URL(fileURLWithPath: args[1]))
let audio = AVURLAsset(url: URL(fileURLWithPath: args[2]))
let out = URL(fileURLWithPath: args[3])
try? FileManager.default.removeItem(at: out)
let done = DispatchSemaphore(value: 0)
var failed = false
Task {
    do {
        let composition = AVMutableComposition()
        let duration = try await video.load(.duration)
        let range = CMTimeRange(start: .zero, duration: duration)
        let v = try await video.loadTracks(withMediaType: .video)[0]
        let a = try await audio.loadTracks(withMediaType: .audio)[0]
        let vt = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)!
        try vt.insertTimeRange(range, of: v, at: .zero)
        vt.preferredTransform = try await v.load(.preferredTransform)
        let at = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)!
        try at.insertTimeRange(range, of: a, at: .zero)
        let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough)!
        export.shouldOptimizeForNetworkUse = true  // moov first: plays while it loads
        try await export.export(to: out, as: .mp4)
    } catch {
        print("error: \(error)")
        failed = true
    }
    done.signal()
}
done.wait()
exit(failed ? 1 : 0)
