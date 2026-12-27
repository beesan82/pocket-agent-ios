import Foundation

/// Phases of the validation run. Outside the device-only run so the simulator tests can cover the texts.
enum GemmaIrodoriPhase: String, CaseIterable, Sendable {
    case preparing, preflight
    case gemmaLoad = "gemma_load"
    case generation
    case gemmaRelease = "gemma_release"
    case synthesis, playback
    case concurrent = "generation_and_speech"

    /// Screen text only; the log keeps `rawValue`, which is the same for every speech engine.
    func label(speech: GemmaSpeechEngine) -> String {
        switch self {
        case .preparing: "準備"
        case .preflight: "開始前チェック"
        case .gemmaLoad: "Gemma ロード"
        case .generation: "Gemma 生成"
        case .gemmaRelease: "Gemma 解放"
        case .synthesis: "\(speech.shortName) 合成"
        case .playback: "音声再生"
        case .concurrent: "Gemma 生成・\(speech.shortName) 読み上げ"
        }
    }

    /// The SDK receives the prompt or generated text here, so its error description may quote it.
    var mayCarryContent: Bool {
        switch self {
        case .generation, .synthesis, .concurrent: true
        case .preparing, .preflight, .gemmaLoad, .gemmaRelease, .playback: false
        }
    }

    /// One line of advice after a failure. A guess per phase, so it never claims to be the cause.
    func nextStep(speech: GemmaSpeechEngine) -> String {
        switch self {
        case .preparing, .preflight, .gemmaRelease:
            "アプリを開き直してから、もう一度お試しください。"
        case .gemmaLoad:
            "もう一度試しても失敗する場合は、Gemma を削除して再ダウンロードすると直ることがあります。"
        case .generation:
            "アプリを開き直しても失敗する場合は、Gemma を削除して再ダウンロードすると直ることがあります。"
        case .synthesis:
            "もう一度試しても失敗する場合は、\(speech.shortName) を削除して再ダウンロードすると直ることがあります。"
        case .playback:
            "音量と出力先（イヤホンや Bluetooth）を確認してから、もう一度お試しください。"
        case .concurrent:
            "段階実行で試すと、生成と読み上げのどちらで失敗するかを切り分けられます。"
        }
    }

    func failureStatus(_ failure: GemmaIrodoriErrorSummary, speech: GemmaSpeechEngine) -> String {
        "\(label(speech: speech))で失敗しました（\(failure.code)）"
    }
}

/// What may be kept from a thrown error (ADR-061): codes for the screen and the log,
/// and a path-free description for the screen only.
struct GemmaIrodoriErrorSummary: Equatable, Sendable {
    static let maximumDetailLength = 160
    static let omittedPath = "［パス以降を省略］"

    /// Type name, plus the case name for enums. Never an associated value.
    let name: String
    let domain: String
    let errorCode: Int
    /// "domain/code" of the wrapped error, e.g. the Core ML error behind an SDK error.
    let underlying: String?
    /// Screen only: must not be written to the measurement log.
    let detail: String?

    init(_ error: any Error, phase: GemmaIrodoriPhase) {
        let nsError = error as NSError
        let typeName = Self.token(String(describing: type(of: error)))
        name = Self.caseName(of: error).map { "\(typeName).\($0)" } ?? typeName
        domain = Self.token(nsError.domain)
        errorCode = nsError.code
        underlying = (nsError.userInfo[NSUnderlyingErrorKey] as? NSError).map {
            "\(Self.token($0.domain))/\($0.code)"
        }
        detail = phase.mayCarryContent
            ? nil : (error as? any LocalizedError)?.errorDescription.flatMap(Self.redacted)
    }

    var code: String { "\(name)、\(domain) \(errorCode)" }

    var screenText: String {
        var text = code
        if let underlying { text += "、原因 \(underlying)" }
        if let detail { text += "\n\(detail)" }
        return text
    }

    /// Codes only (ADR-026).
    var logFields: [String] {
        var fields = ["error_type=\(name)", "error_domain=\(domain)", "error_code=\(errorCode)"]
        if let underlying { fields.append("error_underlying=\(underlying)") }
        return fields
    }

    /// Collapses whitespace, caps the length, and drops everything from the first path or URL on.
    /// Paths may contain spaces ("Application Support"), so the end of a path cannot be trusted.
    static func redacted(_ description: String) -> String? {
        let line = String(description.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .prefix(maximumDetailLength))
        guard !line.isEmpty else { return nil }
        guard let path = line.range(
            of: #"[A-Za-z0-9._~:%+\-]*(?:/|%2F)"#, options: [.regularExpression, .caseInsensitive])
        else { return line }
        return String(line[..<path.lowerBound]) + omittedPath
    }

    /// Keeps identifiers readable while making free text and paths impossible to pass through.
    static func token(_ value: String) -> String {
        guard !value.isEmpty, !value.contains("/") else { return "unknown" }
        return String(value.prefix(80).map { character in
            character.isASCII && (character.isLetter || character.isNumber || "._-".contains(character))
                ? character : "_"
        })
    }

    private static func caseName(of error: any Error) -> String? {
        // Custom descriptions and mirrors could return arbitrary text instead of the case name.
        guard !(error is any CustomReflectable) else { return nil }
        let mirror = Mirror(reflecting: error)
        guard mirror.displayStyle == .enum else { return nil }
        if let label = mirror.children.first?.label { return token(label) }
        guard !(error is any CustomStringConvertible), !(error is any CustomDebugStringConvertible) else { return nil }
        return token(String(describing: error))
    }
}
