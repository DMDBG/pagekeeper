import AVFoundation
import Speech

/// Live sync: listens to a short stretch of an audiobook file (not the microphone) with Apple's
/// speech recognizer, on the iPhone itself when it can, and returns each word with the moment
/// it's spoken. The page matches those words to the book's text to keep follow-along exact.
final class Listener {
    private var task: SFSpeechRecognitionTask?
    private var busy = false

    static func status() -> String {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: return "ok"
        case .denied: return "denied"
        case .restricted: return "restricted"
        default: return "ask"
        }
    }

    func authorize(_ done: @escaping (String) -> Void) {
        if SFSpeechRecognizer.authorizationStatus() != .notDetermined { done(Self.status()); return }
        SFSpeechRecognizer.requestAuthorization { _ in DispatchQueue.main.async { done(Self.status()) } }
    }

    /// Recognize `dur` seconds of the file starting at `start`. Words come back as
    /// [["w": word, "t": seconds in the file, "d": length]].
    func listen(url: URL, start: Double, dur: Double, locale: String, done: @escaping ([[String: Any]]?, String?) -> Void) {
        guard !busy else { done(nil, "busy"); return }
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else { done(nil, "not allowed"); return }
        guard let rec = SFSpeechRecognizer(locale: Locale(identifier: locale)) ?? SFSpeechRecognizer(), rec.isAvailable else {
            done(nil, "unavailable"); return
        }
        busy = true
        var finished = false
        let finish: ([[String: Any]]?, String?) -> Void = { [weak self] words, err in
            DispatchQueue.main.async {
                if finished { return }
                finished = true
                self?.busy = false
                self?.task = nil
                done(words, err)
            }
        }
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = false
        req.taskHint = .dictation
        if rec.supportsOnDeviceRecognition { req.requiresOnDeviceRecognition = true }
        task = rec.recognitionTask(with: req) { result, error in
            if let r = result, r.isFinal {
                let words: [[String: Any]] = r.bestTranscription.segments.map {
                    ["w": $0.substring, "t": start + $0.timestamp, "d": $0.duration]
                }
                finish(words, nil)
            } else if let e = error {
                finish(nil, e.localizedDescription)
            }
        }
        // read the stretch of audio off the main thread and hand it to the recognizer
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let file = try AVAudioFile(forReading: url)
                let fmt = file.processingFormat
                let rate = fmt.sampleRate
                let startFrame = AVAudioFramePosition(max(0, start) * rate)
                if startFrame < file.length {
                    file.framePosition = startFrame
                    var left = AVAudioFrameCount(min(Double(file.length - startFrame), dur * rate))
                    while left > 0 {
                        let n = min(left, 8192)
                        guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: n) else { break }
                        try file.read(into: buf, frameCount: n)
                        if buf.frameLength == 0 { break }
                        req.append(buf)
                        left -= min(left, buf.frameLength)
                    }
                }
            } catch {
                req.endAudio()
                finish(nil, "couldn't read the audio: " + error.localizedDescription)
                return
            }
            req.endAudio()
        }
        // never wait forever
        DispatchQueue.main.asyncAfter(deadline: .now() + 45) { [weak self] in
            if !finished { self?.task?.cancel(); finish(nil, "timed out") }
        }
    }
}
