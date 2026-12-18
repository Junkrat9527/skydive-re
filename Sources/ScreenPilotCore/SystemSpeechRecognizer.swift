import Foundation
import Speech
import AVFoundation

public enum SystemSpeechError: Error, LocalizedError {
    case unauthorized
    case unavailable(String)
    case emptyAudio
    case timeout
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .unauthorized:
            return "macOS 系统语音识别未授权：请到 系统设置 → 隐私与安全性 → 语音识别 勾选 ScreenPilot/终端后重试，或在 设置 → 语音识别（ASR） 改用其他模式。"
        case .unavailable(let detail):
            return "macOS 系统语音识别不可用：\(detail)。请检查系统语言/地区设置，或在 设置 → 语音识别（ASR） 改用 OpenAI 兼容或流式 ASR。"
        case .emptyAudio:
            return "没有可识别的音频，请靠近麦克风重试或使用文字输入。"
        case .timeout:
            return "macOS 系统语音识别超时，请重试或使用文字输入。"
        case .failed(let detail):
            return "macOS 系统语音识别失败：\(detail)。请重试、检查系统语音识别权限，或改用文字输入。"
        }
    }
}

/// 基于公开 Speech / SFSpeechRecognizer API 的系统语音识别（优先 on-device）。
/// 不主动触发权限；只有调用 requestAuthorization / transcribe 时才请求。
public enum SystemSpeechRecognizer {
    public static func authorizationStatus() -> SFSpeechRecognizerAuthorizationStatus {
        SFSpeechRecognizer.authorizationStatus()
    }

    public static func requestAuthorization() async -> Bool {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status == .authorized)
            }
        }
    }

    public static func availability(language: String) -> (available: Bool, onDevice: Bool, message: String?) {
        let locale = Locale(identifier: language.isEmpty ? "zh-CN" : language)
        guard let recognizer = SFSpeechRecognizer(locale: locale) else {
            return (false, false, "系统不支持语言 \(locale.identifier)")
        }
        guard recognizer.isAvailable else {
            return (false, false, "当前系统语言 \(locale.identifier) 的语音识别服务暂不可用")
        }
        return (true, recognizer.supportsOnDeviceRecognition, nil)
    }

    /// 识别 16k mono 16-bit PCM（内部写入临时 WAV）。
    public static func transcribe(
        pcm16kMono: Data,
        language: String,
        timeout: TimeInterval = 30
    ) async throws -> String {
        guard !pcm16kMono.isEmpty else { throw SystemSpeechError.emptyAudio }
        let status = authorizationStatus()
        if status == .notDetermined {
            let granted = await requestAuthorization()
            if !granted { throw SystemSpeechError.unauthorized }
        } else if status != .authorized {
            throw SystemSpeechError.unauthorized
        }
        let locale = Locale(identifier: language.isEmpty ? "zh-CN" : language)
        guard let recognizer = SFSpeechRecognizer(locale: locale) else {
            throw SystemSpeechError.unavailable("系统不支持语言 \(locale.identifier)")
        }
        guard recognizer.isAvailable else {
            throw SystemSpeechError.unavailable("当前语言 \(locale.identifier) 的语音识别服务暂不可用")
        }
        let wav = WAVBuilder.wav(pcm16kMono: pcm16kMono)
        let tempURL = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("screenpilot-speech-\(UUID().uuidString).wav")
        do {
            try wav.write(to: tempURL, options: .atomic)
        } catch {
            throw SystemSpeechError.failed("无法写入临时音频：\(error.localizedDescription)")
        }
        defer { try? FileManager.default.removeItem(at: tempURL) }

        return try await withCheckedThrowingContinuation { continuation in
            let lock = NSLock()
            var resumed = false
            func finish(_ result: Result<String, Error>) {
                lock.lock()
                let shouldResume = !resumed
                resumed = true
                lock.unlock()
                guard shouldResume else { return }
                continuation.resume(with: result)
            }

            let request = SFSpeechURLRecognitionRequest(url: tempURL)
            request.shouldReportPartialResults = false
            request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
            if #available(macOS 13.0, *) {
                request.addsPunctuation = true
            }
            var task: SFSpeechRecognitionTask?
            task = recognizer.recognitionTask(with: request) { result, error in
                if let error {
                    let ns = error as NSError
                    if ns.domain == "kAFAssistantErrorDomain" && ns.code == 0 {
                        finish(.success(result?.bestTranscription.formattedString ?? ""))
                        return
                    }
                    finish(.failure(SystemSpeechError.failed(error.localizedDescription)))
                    return
                }
                guard let result else { return }
                if result.isFinal {
                    let text = result.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
                    finish(.success(text))
                }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + max(3, timeout)) {
                task?.cancel()
                finish(.failure(SystemSpeechError.timeout))
            }
        }
    }
}
