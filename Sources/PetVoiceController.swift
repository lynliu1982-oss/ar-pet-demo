import SwiftUI
import AVFoundation
import Speech
import CoreMedia

private enum VoiceCaptureError: LocalizedError {
    case microphonePermission, unsupportedLanguage, invalidFormat
    var errorDescription: String? {
        switch self {
        case .microphonePermission: return "请在设置中允许麦克风权限"
        case .unsupportedLanguage: return "当前设备不支持该语言的本地语音识别"
        case .invalidFormat: return "暂时无法启动麦克风"
        }
    }
}

private struct VoiceFragment {
    let text: String
    let final: Bool
    let begin: Double
    let end: Double
}

@MainActor
private protocol OnDeviceVoiceCapture: AnyObject {
    func start(locale: Locale, words: [String], onResult: @escaping @MainActor (VoiceFragment) -> Void,
               onFailure: @escaping @MainActor (Error) -> Void) async throws
    func stop()
}

@available(iOS 26.0, *)
@MainActor
private final class AnalyzerVoiceCapture: OnDeviceVoiceCapture {
    private let engine = AVAudioEngine()
    private var analyzer: SpeechAnalyzer?
    private var continuation: AsyncStream<AnalyzerInput>.Continuation?
    private var resultTask: Task<Void, Never>?
    private var tapInstalled = false
    private var stopped = false

    func start(locale: Locale, words: [String],
               onResult: @escaping @MainActor (VoiceFragment) -> Void,
               onFailure: @escaping @MainActor (Error) -> Void) async throws {
        stopped = false
        // Latest local model, with Apple's local dictation model as the hardware/locale fallback.
        if SpeechTranscriber.isAvailable,
           let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) {
            let module = SpeechTranscriber(locale: supported, preset: .timeIndexedProgressiveTranscription)
            try await prepare(modules: [module], words: words)
            try Task.checkCancellation()
            resultTask = Task { @MainActor [weak self] in
                do {
                    for try await result in module.results {
                        guard let self, !self.stopped, !Task.isCancelled else { return }
                        onResult(VoiceFragment(text: String(result.text.characters), final: result.isFinal,
                                                begin: CMTimeGetSeconds(result.range.start),
                                                end: CMTimeGetSeconds(CMTimeRangeGetEnd(result.range))))
                    }
                } catch {
                    if let self, !self.stopped, !Task.isCancelled { onFailure(error) }
                }
            }
        } else if let supported = await DictationTranscriber.supportedLocale(equivalentTo: locale) {
            let module = DictationTranscriber(locale: supported, preset: .progressiveShortDictation)
            try await prepare(modules: [module], words: words)
            try Task.checkCancellation()
            resultTask = Task { @MainActor [weak self] in
                do {
                    for try await result in module.results {
                        guard let self, !self.stopped, !Task.isCancelled else { return }
                        onResult(VoiceFragment(text: String(result.text.characters), final: result.isFinal,
                                                begin: CMTimeGetSeconds(result.range.start),
                                                end: CMTimeGetSeconds(CMTimeRangeGetEnd(result.range))))
                    }
                } catch {
                    if let self, !self.stopped, !Task.isCancelled { onFailure(error) }
                }
            }
        } else {
            throw VoiceCaptureError.unsupportedLanguage
        }
    }

    private func prepare(modules: [any SpeechModule], words: [String]) async throws {
        if let request = try await AssetInventory.assetInstallationRequest(supporting: modules) {
            try await request.downloadAndInstall()
        }
        try Task.checkCancellation()
        guard !stopped else { throw CancellationError() }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .mixWithOthers, .allowBluetooth])
        try session.setActive(true)
        let node = engine.inputNode
        let sourceFormat = node.outputFormat(forBus: 0)
        guard sourceFormat.sampleRate > 0, sourceFormat.channelCount > 0,
              let targetFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: modules, considering: sourceFormat),
              let converter = AVAudioConverter(from: sourceFormat, to: targetFormat) else {
            throw VoiceCaptureError.invalidFormat
        }
        try Task.checkCancellation()
        guard !stopped else { throw CancellationError() }
        let analyzer = SpeechAnalyzer(modules: modules)
        self.analyzer = analyzer
        let context = AnalysisContext()
        context.contextualStrings[.general] = words
        try await analyzer.setContext(context)
        try await analyzer.prepareToAnalyze(in: targetFormat)
        try Task.checkCancellation()
        guard !stopped else { throw CancellationError() }
        let (stream, input) = AsyncStream.makeStream(of: AnalyzerInput.self)
        self.continuation = input
        try await analyzer.start(inputSequence: stream)
        try Task.checkCancellation()
        guard !stopped else { throw CancellationError() }
        // The system tap buffer is reused; enqueue a separate converted PCM buffer.
        let multiplier = targetFormat.sampleRate / sourceFormat.sampleRate
        node.installTap(onBus: 0, bufferSize: 1024, format: sourceFormat) { buffer, _ in
            let size = AVAudioFrameCount(ceil(Double(buffer.frameLength) * multiplier)) + 32
            guard let converted = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: size) else { return }
            var supplied = false
            var conversionError: NSError?
            let output = converter.convert(to: converted, error: &conversionError) { _, status in
                if supplied {
                    status.pointee = .noDataNow
                    return nil
                }
                supplied = true
                status.pointee = .haveData
                return buffer
            }
            guard conversionError == nil, output != .error, converted.frameLength > 0 else { return }
            input.yield(AnalyzerInput(buffer: converted))
        }
        tapInstalled = true
        engine.prepare()
        try engine.start()
    }

    func stop() {
        stopped = true
        if tapInstalled {
            engine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        engine.stop()
        continuation?.finish()
        continuation = nil
        resultTask?.cancel()
        resultTask = nil
        if let analyzer {
            Task { await analyzer.cancelAndFinishNow() }
        }
        analyzer = nil
    }
}

// For iOS 16–25, use the system recognizer only if on-device operation exists.
// Never fall through to a network-backed recognition request.
@MainActor
private final class LegacyLocalVoiceCapture: OnDeviceVoiceCapture {
    private let engine = AVAudioEngine()
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var tapInstalled = false

    func start(locale: Locale, words: [String],
               onResult: @escaping @MainActor (VoiceFragment) -> Void,
               onFailure: @escaping @MainActor (Error) -> Void) async throws {
        let authorized = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in continuation.resume(returning: status == .authorized) }
        }
        guard authorized else { throw VoiceCaptureError.unsupportedLanguage }
        try Task.checkCancellation()
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.supportsOnDeviceRecognition else {
            throw VoiceCaptureError.unsupportedLanguage
        }
        self.recognizer = recognizer
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .mixWithOthers, .allowBluetooth])
        try session.setActive(true)
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.contextualStrings = words
        self.request = request
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw VoiceCaptureError.invalidFormat }
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in request.append(buffer) }
        tapInstalled = true
        task = recognizer.recognitionTask(with: request) { result, error in
            Task { @MainActor in
                if let result {
                    let segments = result.bestTranscription.segments
                    let end = segments.last.map { $0.timestamp + $0.duration } ?? 0
                    onResult(VoiceFragment(text: result.bestTranscription.formattedString, final: result.isFinal,
                                            begin: 0, end: end))
                }
                if let error { onFailure(error) }
            }
        }
        engine.prepare()
        try engine.start()
    }

    func stop() {
        if tapInstalled {
            engine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        engine.stop()
        request?.endAudio()
        task?.cancel()
        task = nil
        request = nil
        recognizer = nil
    }
}

@MainActor
final class PetVoiceController: ObservableObject {
    @Published private(set) var active = false
    @Published private(set) var starting = false
    @Published private(set) var transcript = ""
    @Published private(set) var recognizedCommand = "等待识别"
    @Published private(set) var routedCommand = "—"
    @Published private(set) var status = "语音未开启"
    private var capture: (any OnDeviceVoiceCapture)?
    private var startup: Task<Void, Never>?
    private var debounce: Task<Void, Never>?
    private var generation = 0
    private var name = ""
    private var finals: [VoiceFragment] = []
    private var volatile: VoiceFragment?
    private var consumedThrough = -1.0
    private var legacyPrevious = ""
    private var isLegacy = false
    private var output: ((PetIntent) -> String)?

    func start(name: String, locale: Locale, onIntent: @escaping (PetIntent) -> String) {
        guard !active, !starting else { return }
        generation += 1
        let token = generation
        self.name = name
        self.output = onIntent
        transcript = ""
        recognizedCommand = "等待识别"
        routedCommand = "—"
        finals = []; volatile = nil; consumedThrough = -1; legacyPrevious = ""
        starting = true
        status = "准备本地语音模型…"
        startup = Task { @MainActor [weak self] in
            guard let self else { return }
            let permitted = await withCheckedContinuation { continuation in
                AVAudioSession.sharedInstance().requestRecordPermission { continuation.resume(returning: $0) }
            }
            guard self.generation == token, !Task.isCancelled else { return }
            guard permitted else {
                self.status = VoiceCaptureError.microphonePermission.localizedDescription
                self.starting = false
                return
            }
            do {
                let capture: any OnDeviceVoiceCapture
                if #available(iOS 26.0, *) {
                    self.isLegacy = false
                    capture = AnalyzerVoiceCapture()
                } else {
                    self.isLegacy = true
                    capture = LegacyLocalVoiceCapture()
                }
                self.capture = capture
                try await capture.start(locale: locale, words: LocalPetCommandParser.contextualVocabulary + [name],
                                        onResult: { [weak self] fragment in
                    guard let self, self.generation == token else { return }
                    self.consume(fragment)
                }, onFailure: { [weak self] error in
                    guard let self, self.generation == token else { return }
                    self.stop()
                    self.status = "语音识别已停止：" + error.localizedDescription
                })
                guard self.generation == token, !Task.isCancelled else { return }
                self.starting = false
                self.active = true
                self.status = "正在聆听 · 本地识别"
            } catch {
                guard self.generation == token else { return }
                self.stop()
                self.status = error.localizedDescription
            }
        }
    }

    private func consume(_ fragment: VoiceFragment) {
        guard active || starting else { return }
        guard !fragment.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if isLegacy {
            // Legacy callbacks contain the full session transcript; strip the already-handled prefix.
            let all = fragment.text
            let fresh = all.hasPrefix(legacyPrevious) ? String(all.dropFirst(legacyPrevious.count)) : all
            volatile = VoiceFragment(text: fresh, final: fragment.final, begin: 0, end: 0)
        } else {
            guard fragment.begin.isFinite, fragment.end.isFinite else { return }
            guard fragment.end > consumedThrough + 0.02,
                  fragment.begin >= consumedThrough - 0.05 else { return }
            if fragment.final {
                finals.removeAll { abs($0.begin - fragment.begin) < 0.04 }
                finals.append(fragment)
                if let current = volatile, abs(current.begin - fragment.begin) < 0.08 { volatile = nil }
            } else {
                volatile = fragment
            }
        }
        let ordered = finals.sorted { $0.begin < $1.begin }
        let spoken = (ordered.map { $0.text } + [volatile?.text ?? ""]).joined(separator: " ")
        transcript = spoken
        let proposed = LocalPetCommandParser.parse(spoken, name: name)
        recognizedCommand = proposed.map { "候选：\($0.commandTitle)" } ?? "解析中…"
        routedCommand = "等待确认"
        // Give a name-only recognition longer to gather a following command.
        // Concrete commands therefore win over a leading name in one phrase.
        debounce?.cancel()
        let delay: UInt64 = proposed == .attention ? 950_000_000 : 520_000_000
        debounce = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard let self, !Task.isCancelled, self.active || self.starting else { return }
            let end = (self.finals.map { $0.end } + [self.volatile?.end ?? -1]).max() ?? -1
            if self.isLegacy { self.legacyPrevious += self.volatile?.text ?? "" }
            else { self.consumedThrough = max(self.consumedThrough, end) }
            self.finals = []
            self.volatile = nil
            guard let command = proposed else {
                self.status = "正在聆听 · 未识别为指令"
                self.recognizedCommand = "未匹配"
                self.routedCommand = "未执行：不在当前词汇中或语义冲突"
                return
            }
            self.status = "正在聆听 · 本地识别"
            self.recognizedCommand = command.commandTitle
            self.routedCommand = self.output?(command) ?? "未执行：麦克风已停止"
        }
    }

    func stop() {
        generation += 1
        startup?.cancel()
        startup = nil
        debounce?.cancel()
        debounce = nil
        capture?.stop()
        capture = nil
        if active || starting {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        active = false
        starting = false
        output = nil
        finals = []; volatile = nil
        status = "语音未开启"
    }
}
