import Foundation
import Speech

struct SpeechEngine: Sendable {
    let locale: Locale
    let rate: Double

    @MainActor static func prepare(_ language: Language,
                                   installing: (Progress) -> Void = { _ in }) async throws -> Self {
        guard SpeechTranscriber.isAvailable,
              let locale = await SpeechTranscriber.supportedLocale(equivalentTo: language.locale)
        else { throw DictationFailure.unsupported }

        let module = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
        let modules: [any SpeechModule] = [SpeechDetector(), module]
        try Task.checkCancellation()
        do {
            if let request = try await AssetInventory.assetInstallationRequest(supporting: modules) {
                try Task.checkCancellation()
                installing(request.progress)
                try await request.downloadAndInstall()
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw DictationFailure.assets
        }
        try Task.checkCancellation()
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: modules),
              format.commonFormat == .pcmFormatInt16, format.channelCount == 1 else {
            throw DictationFailure.format
        }
        return Self(locale: locale, rate: format.sampleRate)
    }

    /// A new analysis and result stream for every hold. The consumer must finish
    /// reading the final result before the caller is allowed to commit a copy.
    @MainActor func transcribe(_ stream: AudioStream,
                               onChange: @escaping @MainActor (String) -> Void) async throws -> String {
        try Task.checkCancellation()
        let transcriber = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
        // Gate transcription on a voice, not just sound level. The transcriber
        // alone can return plausible words for digital silence.
        let analyzer = SpeechAnalyzer(modules: [SpeechDetector(), transcriber],
                                      options: .init(priority: .userInitiated, modelRetention: .lingering))
        let results = Task { @MainActor in
            var transcript = Transcript()
            for try await result in transcriber.results {
                try Task.checkCancellation()
                transcript.receive(String(result.text.characters), final: result.isFinal)
                onChange(transcript.text)
            }
            return transcript.text
        }

        return try await withTaskCancellationHandler {
            do {
                guard let last = try await analyzer.analyzeSequence(stream) else {
                    results.cancel()
                    await analyzer.cancelAndFinishNow()
                    return ""
                }
                try Task.checkCancellation()
                try await analyzer.finalizeAndFinish(through: last)
                let text = try await results.value
                try Task.checkCancellation()
                return text
            } catch {
                results.cancel()
                await analyzer.cancelAndFinishNow()
                let failure = error as NSError
                if failure.domain == "SFSpeechErrorDomain" && failure.localizedDescription == "RecogRejected" {
                    return ""
                }
                throw error
            }
        } onCancel: {
            results.cancel()
            Task { await analyzer.cancelAndFinishNow() }
        }
    }
}
