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

// Tap-local, low-cost audio activity hint. It never gates or drops audio
// before Apple transcribes it. Realtime callback only samples a few PCM values.
private final class VoiceLevelProbe: @unchecked Sendable {
    private var floor: Float = 0.003
    private var lastReport = -Double.infinity
    func speechTime(_ buffer: AVAudioPCMBuffer) -> Double? {
        guard let channel = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return nil }
        let n = Int(buffer.frameLength)
        let step = max(1,n / 96)
        var sum: Float = 0
        var count = 0
        for index in stride(from:0,to:n,by:step) {
            let sample = channel[index]
            sum += sample * sample
            count += 1
        }
        let rms = sqrt(sum / Float(max(1,count)))
        guard rms.isFinite else { return nil }
        let threshold = max(0.007,floor*2.8)
        // Adapt slowly to steady background and rapidly to quiet, without
        // treating normal speech bursts as a new noise floor.
        let rate: Float = rms < threshold ? 0.05 : 0.001
        floor = min(0.08,max(0.001,floor + rate*(rms-floor)))
        guard rms > threshold else { return nil }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastReport >= 0.08 else { return nil }
        lastReport = now
        return now
    }
}

@MainActor
private protocol OnDeviceVoiceCapture: AnyObject {
    func start(locale: Locale, words: [String], onResult: @escaping @MainActor (VoiceUpdate) -> Void,
               onActivity: @escaping @MainActor (Double) -> Void,
               onFailure: @escaping @MainActor (Error) -> Void) async throws
    func finalizePending() async throws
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
               onResult: @escaping @MainActor (VoiceUpdate) -> Void,
               onActivity: @escaping @MainActor (Double) -> Void,
               onFailure: @escaping @MainActor (Error) -> Void) async throws {
        stopped = false
        // Latest local model, with Apple's local dictation model as the hardware/locale fallback.
        if SpeechTranscriber.isAvailable,
           let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) {
            let module = SpeechTranscriber(locale: supported, preset: .timeIndexedProgressiveTranscription)
            try await prepare(modules: [module], words: words, onActivity: onActivity)
            try Task.checkCancellation()
            resultTask = Task { @MainActor [weak self] in
                do {
                    for try await result in module.results {
                        guard let self, !self.stopped, !Task.isCancelled else { return }
                        onResult(VoiceUpdate(fragments: [VoiceFragment(text: String(result.text.characters), final: result.isFinal,
                                                begin: CMTimeGetSeconds(result.range.start),
                                                end: CMTimeGetSeconds(CMTimeRangeGetEnd(result.range)))], cumulative: false))
                    }
                } catch {
                    if let self, !self.stopped, !Task.isCancelled { onFailure(error) }
                }
            }
        } else if let supported = await DictationTranscriber.supportedLocale(equivalentTo: locale) {
            let module = DictationTranscriber(locale: supported, preset: .progressiveShortDictation)
            try await prepare(modules: [module], words: words, onActivity: onActivity)
            try Task.checkCancellation()
            resultTask = Task { @MainActor [weak self] in
                do {
                    for try await result in module.results {
                        guard let self, !self.stopped, !Task.isCancelled else { return }
                        onResult(VoiceUpdate(fragments: [VoiceFragment(text: String(result.text.characters), final: result.isFinal,
                                                begin: CMTimeGetSeconds(result.range.start),
                                                end: CMTimeGetSeconds(CMTimeRangeGetEnd(result.range)))], cumulative: false))
                    }
                } catch {
                    if let self, !self.stopped, !Task.isCancelled { onFailure(error) }
                }
            }
        } else {
            throw VoiceCaptureError.unsupportedLanguage
        }
    }

    private func prepare(modules: [any SpeechModule], words: [String],
                         onActivity: @escaping @MainActor (Double) -> Void) async throws {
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
        let activity = VoiceLevelProbe()
        node.installTap(onBus: 0, bufferSize: 1024, format: sourceFormat) { buffer, _ in
            if let time = activity.speechTime(buffer) { Task { @MainActor in onActivity(time) } }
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

    func finalizePending() async throws {
        if let analyzer { try await analyzer.finalize(through:nil) }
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
               onResult: @escaping @MainActor (VoiceUpdate) -> Void,
               onActivity: @escaping @MainActor (Double) -> Void,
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
        let activity = VoiceLevelProbe()
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            request.append(buffer)
            if let time = activity.speechTime(buffer) { Task { @MainActor in onActivity(time) } }
        }
        tapInstalled = true
        task = recognizer.recognitionTask(with: request) { result, error in
            Task { @MainActor in
                if let result {
                    let fragments = result.bestTranscription.segments.map { segment in
                        VoiceFragment(text: segment.substring, final: result.isFinal,
                                      begin: segment.timestamp, end: segment.timestamp + segment.duration)
                    }
                    onResult(VoiceUpdate(fragments:fragments,cumulative:true))
                }
                if let error { onFailure(error) }
            }
        }
        engine.prepare()
        try engine.start()
    }

    // Legacy recognition already returns a timestamped cumulative snapshot.
    func finalizePending() async throws {}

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
    private var endpointTask: Task<Void, Never>?
    private var generation = 0
    private var name = ""
    private var utterance = VoiceUtterance()
    private var endpoint = VoiceEndpoint()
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
        utterance = VoiceUtterance(); endpoint.reset()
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
                    capture = AnalyzerVoiceCapture()
                } else {
                    capture = LegacyLocalVoiceCapture()
                }
                self.capture = capture
                try await capture.start(locale: locale, words: LocalPetCommandParser.contextualVocabulary + [name],
                                        onResult: { [weak self] fragment in
                    guard let self, self.generation == token else { return }
                    self.consume(fragment)
                }, onActivity: { [weak self] time in
                    guard let self, self.generation == token else { return }
                    self.endpoint.speech(at:time)
                    if self.utterance.isEmpty && self.active && self.status != "正在听 · 等待转写" {
                        self.status = "正在听 · 等待转写"
                    }
                }, onFailure: { [weak self] error in
                    guard let self, self.generation == token else { return }
                    self.stop()
                    self.status = "语音识别已停止：" + error.localizedDescription
                })
                guard self.generation == token, !Task.isCancelled else { return }
                self.starting = false
                self.active = true
                self.status = "正在聆听 · 本地识别"
                self.startEndpointMonitor(token:token)
            } catch {
                guard self.generation == token else { return }
                self.stop()
                self.status = error.localizedDescription
            }
        }
    }

    private func consume(_ update: VoiceUpdate) {
        guard active || starting, utterance.accept(update) else { return }
        guard !utterance.isEmpty else { return }
        endpoint.revision(at:ProcessInfo.processInfo.systemUptime)
        // Display Apple's revisable live text as soon as it arrives. This
        // is a preview only: never route or execute from this callback.
        let preview = utterance.text
        if transcript != preview { transcript = preview }
        if status != "正在听 · 实时转写" { status = "正在听 · 实时转写" }
        if recognizedCommand != "等待说完" { recognizedCommand = "等待说完" }
        if routedCommand != "尚未执行" { routedCommand = "尚未执行" }
    }

    private var awaitingNameContinuation: Bool {
        let spoken = LocalPetCommandParser.normalized(utterance.text)
        let petName = LocalPetCommandParser.normalized(name)
        return !spoken.isEmpty && !petName.isEmpty && petName.hasPrefix(spoken)
    }

    private func startEndpointMonitor(token: Int) {
        endpointTask?.cancel()
        endpointTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds:70_000_000)
                guard let self, !Task.isCancelled, self.generation == token,
                      self.active, let capture = self.capture else { return }
                guard !self.utterance.isEmpty,
                      self.endpoint.ready(at:ProcessInfo.processInfo.systemUptime,
                                          nameOnly:self.awaitingNameContinuation) else { continue }
                let lastActivity = self.endpoint.lastSpeech
                // Final Apple results need no second finalization round.
                // Otherwise ask the analyzer to finalize the spoken range and
                // give the result callback a short, bounded settling window.
                if !self.utterance.isFinal {
                    self.status = "确认整句…"
                    do { try await capture.finalizePending() }
                    catch {
                        guard !Task.isCancelled, self.generation == token else { return }
                        self.status = "等待本地语音确认"
                        continue
                    }
                    try? await Task.sleep(nanoseconds:120_000_000)
                    for _ in 0..<4 {
                        guard !Task.isCancelled, self.generation == token, self.active else { return }
                        if self.endpoint.lastSpeech > lastActivity ||
                            self.endpoint.ready(at:ProcessInfo.processInfo.systemUptime,
                                                nameOnly:self.awaitingNameContinuation) { break }
                        try? await Task.sleep(nanoseconds:60_000_000)
                    }
                }
                guard !Task.isCancelled, self.generation == token, self.active else { return }
                // Speech resumed during finalization: retain the full text and
                // wait for a new pause; never execute an unfinished preview.
                guard self.endpoint.lastSpeech <= lastActivity,
                      self.endpoint.ready(at:ProcessInfo.processInfo.systemUptime,
                                          nameOnly:self.awaitingNameContinuation),
                      let spoken = self.utterance.commit() else { continue }
                self.endpoint.reset()
                self.transcript = spoken
                // Only here may the full utterance be parsed and acted upon.
                guard let command = LocalPetCommandParser.parse(spoken,name:self.name) else {
                    self.status = "正在聆听 · 未识别为指令"
                    self.recognizedCommand = "未匹配"
                    self.routedCommand = "未执行：不在当前词汇中或语义冲突"
                    continue
                }
                self.status = "正在聆听 · 本地识别"
                self.recognizedCommand = command.commandTitle
                self.routedCommand = self.output?(command) ?? "未执行：麦克风已停止"
            }
        }
    }

    func stop() {
        generation += 1
        startup?.cancel()
        startup = nil
        endpointTask?.cancel()
        endpointTask = nil
        capture?.stop()
        capture = nil
        if active || starting {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        active = false
        starting = false
        output = nil
        utterance = VoiceUtterance(); endpoint.reset()
        status = "语音未开启"
    }
}
