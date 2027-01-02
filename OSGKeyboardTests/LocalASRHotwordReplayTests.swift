import AVFoundation
import Foundation
import os
@testable import OSGKeyboard
@testable import OSGKeyboardHostSupport
import OSGKeyboardShared
import XCTest

final class LocalASRHotwordReplayTests: XCTestCase {
    private struct Corpus: Decodable {
        let hints: [String]
        let clips: [Clip]
    }

    private struct Clip: Decodable {
        let file: String
        let reference: String
        let names: [String]
        let forbidden: [String]
    }

    private struct Transcript: Codable {
        let raw: String
        let corrected: String
    }

    private struct Pair: Codable {
        let file: String
        let reference: String
        let names: [String]
        let forbidden: [String]
        let off: Transcript
        let on: Transcript
    }

    private struct Scores: Codable {
        var namesCorrect = 0
        var namesTotal = 0
        var ordinaryExact = 0
        var ordinaryTotal = 0
        var ordinaryWithFalseHints = 0
        var ordinaryEdits = 0
        var ordinaryReferenceCharacters = 0

        mutating func add(_ pair: Pair, text: String) {
            namesTotal += pair.names.count
            namesCorrect += pair.names.filter { LocalASRHotwordReplayTests.contains($0, in: text) }.count
            guard pair.names.isEmpty else { return }
            ordinaryTotal += 1
            if pair.forbidden.contains(where: { LocalASRHotwordReplayTests.contains($0, in: text, exactCase: false) }) {
                ordinaryWithFalseHints += 1
            }
            let reference = LocalASRHotwordReplayTests.normalized(pair.reference)
            let recognized = LocalASRHotwordReplayTests.normalized(text)
            if reference == recognized { ordinaryExact += 1 }
            ordinaryEdits += LocalASRHotwordReplayTests.editDistance(reference, recognized)
            ordinaryReferenceCharacters += reference.count
        }
    }

    private struct Stage: Codable {
        var off = Scores()
        var on = Scores()
        var namesRecovered = 0
        var namesLost = 0
        var newFalseHints = 0

        mutating func add(_ pair: Pair, at text: KeyPath<Transcript, String>) {
            let baseline = pair.off[keyPath: text]
            let treatment = pair.on[keyPath: text]
            off.add(pair, text: baseline)
            on.add(pair, text: treatment)
            for term in pair.names {
                let before = LocalASRHotwordReplayTests.contains(term, in: baseline)
                let after = LocalASRHotwordReplayTests.contains(term, in: treatment)
                if !before, after { namesRecovered += 1 }
                if before, !after { namesLost += 1 }
            }
            let hasFalseHint: (String) -> Bool = { text in
                pair.forbidden.contains { LocalASRHotwordReplayTests.contains($0, in: text, exactCase: false) }
            }
            if pair.names.isEmpty, !hasFalseHint(baseline), hasFalseHint(treatment) {
                newFalseHints += 1
            }
        }
    }

    private struct Report: Codable {
        let locale: String
        let hints: [String]
        let raw: Stage
        let corrected: Stage
        let pairs: [Pair]
    }

    func testReplayLocalASRWithAndWithoutHints() async throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("Speech recognition replay requires a physical iPhone.")
        #else
        let directory = URL.documentsDirectory.appending(path: "LocalASRHotwordReplay", directoryHint: .isDirectory)
        let manifest = directory.appending(path: "manifest.json")
        guard FileManager.default.fileExists(atPath: manifest.path) else {
            throw XCTSkip("No local replay corpus at Documents/LocalASRHotwordReplay/manifest.json.")
        }
        let corpus = try JSONDecoder().decode(Corpus.self, from: Data(contentsOf: manifest))
        let locale = Locale(identifier: "zh-Hans")
        try validate(corpus)

        let store = AppGroupStore()
        guard store.localASRCustomLanguageModelEnabled else {
            throw ReplayError.invalid("Enable the existing static custom language model before replay.")
        }
        guard try await CustomLanguageModelManager.shared.prepareIfNeeded() != nil else {
            throw ReplayError.invalid("The existing static custom language model did not prepare.")
        }
        let dictionary = store.personalDictionary
        let analyzer = SpeechAnalyzerASR()
        await analyzer.warmup(locale: locale)

        var pairs = [Pair]()
        var raw = Stage()
        var corrected = Stage()
        for (index, clip) in corpus.clips.enumerated() {
            try Task.checkCancellation()
            let samples = try readPCM(directory.appending(path: clip.file))
            let off: Transcript
            let on: Transcript
            // Counterbalance warm-cache and run-order effects.
            if index.isMultiple(of: 2) {
                off = try await recognize(samples, hints: [], with: analyzer, locale: locale, dictionary: dictionary)
                on = try await recognize(samples, hints: corpus.hints, with: analyzer, locale: locale, dictionary: dictionary)
            } else {
                on = try await recognize(samples, hints: corpus.hints, with: analyzer, locale: locale, dictionary: dictionary)
                off = try await recognize(samples, hints: [], with: analyzer, locale: locale, dictionary: dictionary)
            }
            let pair = Pair(
                file: clip.file, reference: clip.reference, names: clip.names,
                forbidden: clip.forbidden, off: off, on: on
            )
            raw.add(pair, at: \.raw)
            corrected.add(pair, at: \.corrected)
            pairs.append(pair)
        }

        let report = Report(locale: locale.identifier(.bcp47), hints: corpus.hints, raw: raw, corrected: corrected, pairs: pairs)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let attachment = XCTAttachment(data: try encoder.encode(report), uniformTypeIdentifier: "public.json")
        attachment.name = "Local ASR hotword replay"
        attachment.lifetime = .keepAlways
        add(attachment)
        #endif
    }

    private func recognize(
        _ samples: [Float],
        hints: [String],
        with analyzer: SpeechAnalyzerASR,
        locale: Locale,
        dictionary: PersonalDictionary
    ) async throws -> Transcript {
        switch await analyzer.transcribeChunk(samples: samples, locale: locale, contextualPhrases: hints) {
        case .success(let raw):
            let corrected = FlowASRPostProcessor.process(
                text: raw, textForPolish: raw, engineMode: "local", dictionary: dictionary
            ).text
            return Transcript(raw: raw, corrected: corrected)
        case .failure(let message):
            throw ReplayError.invalid(message)
        case .cancelled:
            throw CancellationError()
        }
    }

    private func validate(_ corpus: Corpus) throws {
        guard (1...30).contains(corpus.hints.count),
              Set(corpus.hints).count == corpus.hints.count,
              corpus.hints.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
              corpus.clips.contains(where: { !$0.names.isEmpty }),
              corpus.clips.contains(where: { $0.names.isEmpty && !$0.forbidden.isEmpty }) else {
            throw ReplayError.invalid("Provide 1–30 distinct hints, named clips and ordinary controls with forbidden terms.")
        }
        try validateClips(corpus.clips)
    }

    private func validateClips(_ clips: [Clip]) throws {
        guard !clips.isEmpty, Set(clips.map(\.file)).count == clips.count else {
            throw ReplayError.invalid("Provide at least one clip with unique filenames.")
        }
        for clip in clips {
            guard !clip.file.contains("/"), clip.file.hasSuffix(".wav"),
                  !Self.normalized(clip.reference).isEmpty,
                  Set(clip.names).count == clip.names.count,
                  clip.names.allSatisfy({ !$0.isEmpty && Self.contains($0, in: clip.reference) }),
                  clip.forbidden.allSatisfy({ !$0.isEmpty && !Self.contains($0, in: clip.reference) }) else {
                throw ReplayError.invalid("Invalid audio filename or reference labels for \(clip.file).")
            }
        }
    }

    private func readPCM(_ url: URL, maximumSeconds: Int64 = 30) throws -> [Float] {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let format = file.processingFormat
        guard format.sampleRate == 16_000, format.channelCount == 1,
              (1...(16_000 * maximumSeconds)).contains(file.length),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length)) else {
            throw ReplayError.invalid("Expected a mono 16 kHz WAV of at most \(maximumSeconds) seconds: \(url.lastPathComponent).")
        }
        try file.read(into: buffer)
        guard let channel = buffer.floatChannelData?.pointee, buffer.frameLength > 0 else {
            throw ReplayError.invalid("Empty PCM data: \(url.lastPathComponent).")
        }
        return Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
    }

    private static func contains(_ term: String, in text: String, exactCase: Bool = true) -> Bool {
        let leading = hasASCIIWordCharacter(term.first) ? "(?<![A-Za-z0-9])" : ""
        let trailing = hasASCIIWordCharacter(term.last) ? "(?![A-Za-z0-9])" : ""
        let pattern = leading + NSRegularExpression.escapedPattern(for: term) + trailing
        let options: String.CompareOptions = exactCase ? .regularExpression : [.regularExpression, .caseInsensitive]
        return text.range(of: pattern, options: options) != nil
    }

    private static func hasASCIIWordCharacter(_ character: Character?) -> Bool {
        guard let character, character.isASCII else { return false }
        return character.isLetter || character.isNumber
    }

    private static func normalized(_ text: String) -> [Character] {
        Array(text.precomposedStringWithCanonicalMapping.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    private static func editDistance(_ reference: [Character], _ text: [Character]) -> Int {
        var previous = Array(0...text.count)
        var current = previous
        for (row, expected) in reference.enumerated() {
            current[0] = row + 1
            for (column, actual) in text.enumerated() {
                current[column + 1] = min(
                    previous[column + 1] + 1, current[column] + 1,
                    previous[column] + (expected == actual ? 0 : 1)
                )
            }
            swap(&previous, &current)
        }
        return previous[text.count]
    }

    private enum ReplayError: LocalizedError {
        case invalid(String)

        var errorDescription: String? {
            switch self {
            case .invalid(let message): message
            }
        }
    }
}

extension LocalASRHotwordReplayTests {
    private struct CloudBaselineRow: Encodable {
        let file: String
        let reference: String
        let names: [String]
        let forbidden: [String]
        var raw: String?
        var polishInput: String?
        var final: String?
        var stage: String
        var asrBatchFallback = false
        var error: String?
    }

    private struct CloudBaselineReport: Encodable {
        let credentialSource: String
        let asrProvider: String
        let asrModel: String
        let polishProvider: String
        let polishModel: String?
        let locale: String
        let style: String
        let rows: [CloudBaselineRow]
    }

    @MainActor
    func testReplayConfiguredCloudDictationBaseline() async throws {
        try await replayConfiguredCloudCorpus(named: "LocalASRHotwordReplay")
    }

    @MainActor
    func testReplayOriginalProperNameRegressions() async throws {
        try await replayConfiguredCloudCorpus(named: "CloudASRProperNameReplay")
    }

    @MainActor
    private func replayConfiguredCloudCorpus(named name: String) async throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("Run the configured cloud baseline in the iPhone app.")
        #else
        let directory = URL.documentsDirectory.appending(path: name, directoryHint: .isDirectory)
        let manifest = directory.appending(path: "manifest.json")
        guard FileManager.default.fileExists(atPath: manifest.path) else {
            throw XCTSkip("No local replay corpus at Documents/\(name)/manifest.json.")
        }
        let corpus = try JSONDecoder().decode(Corpus.self, from: Data(contentsOf: manifest))
        try validateClips(corpus.clips)
        let store = AppGroupStore()
        let managed = store.credentialSource == .managed
        let provider = store.polishProviderIdOverride ?? store.providerId
        print("Cloud baseline configuration: engine=\(store.engineMode) credentialSource=\(store.credentialSource.rawValue) asr=\(store.asrProviderId) polish=\(provider) translation=\(store.isTranslationEffective)")
        guard store.engineMode == "cloud", managed || store.asrProviderId == "volcengine",
              managed || provider == "deepseek" || store.model.lowercased().contains("deepseek"),
              !store.isTranslationEffective else {
            throw ReplayError.invalid("The iPhone is not configured for Volcengine and DeepSeek dictation polish.")
        }

        let locale = SpeechLocaleResolver.resolve(store.localeId)
        let asr = CloudASRService(store: store)
        guard asr.supportsUtteranceStreaming else {
            throw ReplayError.invalid("The configured Volcengine route does not support the streaming replay.")
        }
        let polisher = PolishingService()
        var rows = [CloudBaselineRow]()
        for clip in corpus.clips {
            try Task.checkCancellation()
            let samples = try readPCM(directory.appending(path: clip.file), maximumSeconds: 180)
            let row = await replayCloudClip(clip, samples: samples, locale: locale, asr: asr, polisher: polisher, store: store)
            rows.append(row)
            print("Cloud baseline completed \(rows.count)/\(corpus.clips.count): \(clip.file) stage=\(row.stage)")
        }

        let report = CloudBaselineReport(
            credentialSource: store.credentialSource.rawValue,
            asrProvider: managed ? "volcengine (managed)" : store.asrProviderId,
            asrModel: managed ? "gateway-selected" : store.asrModel,
            polishProvider: managed ? "gateway-selected" : provider,
            polishModel: managed ? nil : (store.model.isEmpty ? LLMProvider.provider(id: provider).defaultModel : store.model),
            locale: locale.identifier(.bcp47), style: store.activePolishStyleId, rows: rows
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let attachment = XCTAttachment(data: try encoder.encode(report), uniformTypeIdentifier: "public.json")
        attachment.name = "Configured cloud dictation baseline"
        attachment.lifetime = .keepAlways
        add(attachment)
        #endif
    }

    @MainActor
    private func replayCloudClip(
        _ clip: Clip, samples: [Float], locale: Locale, asr: CloudASRService,
        polisher: PolishingService, store: AppGroupStore
    ) async -> CloudBaselineRow {
        var row = CloudBaselineRow(
            file: clip.file, reference: clip.reference, names: clip.names, forbidden: clip.forbidden, stage: "asrFailure"
        )
        let partial = OSAllocatedUnfairLock(initialState: "")
        let (stream, continuation) = AsyncStream<AudioBufferSnapshot>.makeStream()
        let producer = Task {
            defer { continuation.finish() }
            for offset in stride(from: 0, to: samples.count, by: 1_600) {
                guard !Task.isCancelled else { return }
                let end = min(samples.count, offset + 1_600)
                continuation.yield(AudioBufferSnapshot(samples: Array(samples[offset..<end]), sampleRate: 16_000))
                do {
                    try await Task.sleep(for: .milliseconds((end - offset) / 16))
                } catch {
                    return
                }
            }
        }
        let result = await asr.transcribeUtteranceStreaming(stream: stream, locale: locale) { text in
            partial.withLock { if text.count >= $0.count { $0 = text } }
        }
        producer.cancel()
        let snapshot = partial.withLock { $0 }
        let streamed: ChunkedUtteranceSuccess?
        switch result {
        case .success(let value): streamed = value
        case .failure(let message): streamed = nil; row.error = message
        case .cancelled: streamed = nil; row.error = "ASR cancelled"
        }

        let finalASR = streamed?.text ?? ""
        var raw = UtteranceTranscriptGuard.resolve(stitchedFinal: finalASR, partialSnapshot: snapshot)
        if UtteranceBatchFallbackPolicy.shouldRunBatchFallback(
            stitchedFinal: finalASR, partialSnapshot: snapshot,
            recognitionFailed: streamed == nil, recognitionStalled: finalASR.isEmpty
        ) {
            row.asrBatchFallback = true
            if case .success(let batch) = await asr.transcribeChunk(samples: samples, locale: locale), !batch.isEmpty {
                raw = UtteranceBatchFallbackPolicy.preferredTranscript(
                    batch: batch, stitchedFinal: finalASR, partialSnapshot: snapshot, current: raw
                )
            }
        }
        guard !raw.isEmpty else { return row }
        let marked = streamed?.textWithPauseMarks ?? ""
        let input = raw == finalASR && !marked.isEmpty ? marked : raw
        row.raw = raw
        row.polishInput = input
        do {
            let outcome = try await HardTimeout.run(seconds: FlowSessionKeys.polishTimeout(forCharacterCount: input.count)) {
                try await polisher.polishWithOutcome(
                    input, mode: .polish, providerIdOverride: store.polishProviderIdOverride, context: PolishContext()
                )
            }
            row.final = outcome.text
            row.stage = outcome.qualityDegraded ? "qualityFallback" : (outcome.polishStyleID == nil ? "localSkip" : "remotePolish")
        } catch {
            row.final = raw
            row.stage = "polishFailureFallback"
            row.error = error.localizedDescription
        }
        return row
    }
}
