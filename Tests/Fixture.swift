import Foundation
import AVFoundation
import Speech

enum Fixture {
    /// Feed the same sample-buffer format as a live microphone, without opening one.
    @MainActor static func load(_ file: URL, rate: Double) async throws -> [AnalyzerInput] {
        let asset = AVURLAsset(url: file)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw DictationFailure.noInput }
        let reader = try AVAssetReader(asset: asset)
        let source = AVAssetReaderTrackOutput(track: track, outputSettings: AudioPCM.settings(rate: rate))
        reader.add(source)
        guard reader.startReading() else { throw reader.error ?? DictationFailure.noInput }
        var inputs: [AnalyzerInput] = []
        var peak: Double = 0
        while let sample = source.copyNextSampleBuffer() {
            let pcm = try AudioPCM.read(sample, rate: rate)
            peak = max(peak, AudioPCM.level(pcm))
            inputs.append(AnalyzerInput(buffer: pcm))
        }
        guard reader.status == .completed, !inputs.isEmpty, peak > 0, peak <= 1 else {
            throw reader.error ?? DictationFailure.noInput
        }
        return inputs
    }
}
