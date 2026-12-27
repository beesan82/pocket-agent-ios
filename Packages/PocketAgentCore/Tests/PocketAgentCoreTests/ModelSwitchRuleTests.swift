import PocketAgentCore
import Testing

struct ModelSwitchRuleTests {
    @Test(arguments: [ModelChoice.appleLocal, .mlxLocal])
    func leavingTheDeviceAsksAndComingBackDoesNot(local: ModelChoice) {
        #expect(ModelSwitchRule.needsConfirmation(from: local, to: .claude))
        #expect(!ModelSwitchRule.needsConfirmation(from: .claude, to: local))
    }

    @Test func nothingToAskWithoutASwitchToTheCloud() {
        for choice in ModelChoice.allCases {
            #expect(!ModelSwitchRule.needsConfirmation(from: choice, to: choice))
        }
        #expect(!ModelSwitchRule.needsConfirmation(from: .appleLocal, to: .mlxLocal))
        #expect(!ModelSwitchRule.needsConfirmation(from: .mlxLocal, to: .appleLocal))
    }

    @Test func theMessageNamesWhatIsSentAndWhere() {
        for part in ["Anthropic", "これから入力する文章", "直近のやりとり", "メモ", "日誌・会議"] {
            #expect(ModelSwitchRule.confirmationMessage.contains(part))
        }
    }
}
