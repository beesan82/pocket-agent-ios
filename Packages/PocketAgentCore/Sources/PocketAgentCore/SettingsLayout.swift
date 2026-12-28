/// The rows of the Settings screen, in order (ADR-070). The table is one screen without scrolling, so
/// there are at most `maximumCount` rows: a new setting goes into one of these screens, not next to them.
/// Read-aloud settings belong in the voice row's screen once PR #39 is merged into this branch.
public enum SettingsRow: String, Sendable, CaseIterable, Identifiable {
    case model, voice, vault, cloud, developer

    public static let maximumCount = 5

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .model: "モデル"
        case .voice: "声"
        case .vault: "金庫"
        case .cloud: "クラウド"
        case .developer: "開発者"
        }
    }

    /// How messages elsewhere in the app point here. Built from the title, so the two cannot drift apart.
    public var place: String { "設定の「\(title)」" }

    /// The current value shown on the row.
    public func value(for state: SettingsState) -> String {
        switch self {
        case .model:
            switch state.choice {
            case .claude: "Claude"
            case .appleLocal: "Apple"
            case .mlxLocal: state.downloadedModelName
            }
        case .voice: state.hasVoiceModel ? "ダウンロード済み" : "未ダウンロード"
        case .vault: state.isLockOn ? "ロック オン" : "ロック オフ"
        case .cloud: state.hasAPIKey ? "APIキー保存済み" : "APIキー未保存"
        case .developer: state.isDeveloperModeOn ? "オン" : "オフ"
        }
    }
}

/// What the Settings table shows; never the API key itself.
public struct SettingsState: Sendable, Equatable {
    public var choice: ModelChoice
    public var downloadedModelName: String
    public var hasVoiceModel: Bool
    public var isLockOn: Bool
    public var hasAPIKey: Bool
    public var isDeveloperModeOn: Bool

    public init(
        choice: ModelChoice, downloadedModelName: String, hasVoiceModel: Bool, isLockOn: Bool,
        hasAPIKey: Bool, isDeveloperModeOn: Bool
    ) {
        self.choice = choice
        self.downloadedModelName = downloadedModelName
        self.hasVoiceModel = hasVoiceModel
        self.isLockOn = isLockOn
        self.hasAPIKey = hasAPIKey
        self.isDeveloperModeOn = isDeveloperModeOn
    }
}

/// The validation screens. They are for the developer only (ADR-070).
public enum ValidationEntry: String, Sendable, CaseIterable, Identifiable {
    case gemmaIrodori, mlx

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .gemmaIrodori: "Gemma + Irodori 同時実行検証"
        case .mlx: "MLX 検証（実機ゲート）"
        }
    }

    public static func visible(developerMode: Bool) -> [ValidationEntry] {
        developerMode ? allCases : []
    }
}
