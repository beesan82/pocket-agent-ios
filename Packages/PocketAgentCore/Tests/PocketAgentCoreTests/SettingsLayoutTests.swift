import Testing
@testable import PocketAgentCore

struct SettingsLayoutTests {
    private func state(
        choice: ModelChoice = .mlxLocal, voice: Bool = false, lock: Bool = true, key: Bool = false, developer: Bool = false
    ) -> SettingsState {
        SettingsState(
            choice: choice, downloadedModelName: "Qwen", hasVoiceModel: voice, isLockOn: lock,
            hasAPIKey: key, isDeveloperModeOn: developer)
    }

    @Test func tableHasAtMostFiveRowsInOrder() {
        #expect(SettingsRow.allCases.map(\.title) == ["モデル", "声", "金庫", "クラウド", "開発者"])
        #expect(SettingsRow.allCases.count <= SettingsRow.maximumCount)
    }

    @Test func modelRowShowsTheCurrentChoice() {
        #expect(SettingsRow.model.value(for: state(choice: .claude)) == "Claude")
        #expect(SettingsRow.model.value(for: state(choice: .appleLocal)) == "Apple")
        #expect(SettingsRow.model.value(for: state(choice: .mlxLocal)) == "Qwen")
    }

    @Test func otherRowsShowTheirState() {
        let off = state(voice: false, lock: false, key: false, developer: false)
        let on = state(voice: true, lock: true, key: true, developer: true)
        for row in SettingsRow.allCases where row != .model {
            #expect(!row.value(for: off).isEmpty)
            #expect(row.value(for: off) != row.value(for: on))
        }
    }

    @Test func validationEntriesNeedDeveloperMode() {
        #expect(ValidationEntry.visible(developerMode: false).isEmpty)
        #expect(ValidationEntry.visible(developerMode: true) == [.gemmaIrodori, .mlx])
    }

    /// Guidance must name a row that exists (it once pointed at a settings tab that did not).
    @Test func guidanceNamesARealRow() {
        #expect(ModelUnavailableReason.missingAPIKey.userMessage.contains(SettingsRow.cloud.place))
        #expect(ModelUnavailableReason.modelNotDownloaded.userMessage.contains(SettingsRow.model.place))
        #expect(TranslationEngineResolver.UnavailableReason.plamoModelNotDownloaded.userMessage
            .contains(SettingsRow.model.place))
    }
}
