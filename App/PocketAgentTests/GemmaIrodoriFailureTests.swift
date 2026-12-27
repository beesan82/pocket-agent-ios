import Foundation
import Testing
@testable import PocketAgent

struct GemmaIrodoriFailureTests {
    private enum SampleError: Error {
        case missing
        case unsupported(String)
    }

    private struct DescribedError: LocalizedError, CustomNSError {
        static let errorDomain = "Sample.Domain"
        let errorCode = 7
        let errorDescription: String?
    }

    private enum SelfDescribingError: Error, CustomStringConvertible {
        case failed
        var description: String { "秘密の本文" }
    }

    private let path = "/var/mobile/Containers/Data/Application/ABC/Library/Application Support/Models/config.json"

    @Test func keepsTypeDomainCodeAndDescription() {
        let summary = GemmaIrodoriErrorSummary(
            DescribedError(errorDescription: "Unsupported model type"), phase: .gemmaLoad)
        #expect(summary.name == "DescribedError")
        #expect(summary.domain == "Sample.Domain")
        #expect(summary.errorCode == 7)
        #expect(summary.detail == "Unsupported model type")
        #expect(summary.screenText == "DescribedError、Sample.Domain 7\nUnsupported model type")
    }

    @Test func keepsEnumCaseNameWithoutItsAssociatedValue() {
        let plain = GemmaIrodoriErrorSummary(SampleError.missing, phase: .synthesis)
        #expect(plain.name == "SampleError.missing")
        let carrying = GemmaIrodoriErrorSummary(SampleError.unsupported("秘密の本文"), phase: .synthesis)
        #expect(carrying.name == "SampleError.unsupported")
        #expect(!carrying.screenText.contains("秘密"))
        #expect(!carrying.logFields.joined().contains("秘密"))
    }

    @Test func ignoresCustomDescriptionOfTheError() {
        let summary = GemmaIrodoriErrorSummary(SelfDescribingError.failed, phase: .gemmaLoad)
        #expect(summary.name == "SelfDescribingError")
        #expect(!summary.screenText.contains("秘密"))
    }

    @Test func removesPathsIncludingTheirTailAfterASpace() throws {
        let summary = GemmaIrodoriErrorSummary(
            DescribedError(errorDescription: "Failed to open \(path): denied"), phase: .gemmaLoad)
        let detail = try #require(summary.detail)
        #expect(detail == "Failed to open " + GemmaIrodoriErrorSummary.omittedPath)
        for text in [summary.screenText, summary.logFields.joined(separator: " ")] {
            #expect(!text.contains("/var"))
            #expect(!text.contains("Support"))
            #expect(!text.contains("config.json"))
        }
    }

    @Test(arguments: [
        "file:///var/mobile/model.bin", "https://example.com/a", "~/Library/x", "models/jorch/gemma",
        "%2Fvar%2Fmobile",
    ])
    func removesOtherPathForms(value: String) {
        #expect(GemmaIrodoriErrorSummary.redacted("読み込めません: \(value) 続き")
            == "読み込めません: " + GemmaIrodoriErrorSummary.omittedPath)
    }

    @Test func collapsesLinesAndCapsTheDescription() {
        #expect(GemmaIrodoriErrorSummary.redacted("a\n  b\tc") == "a b c")
        #expect(GemmaIrodoriErrorSummary.redacted(" \n ") == nil)
        #expect(GemmaIrodoriErrorSummary.redacted(String(repeating: "あ", count: 500))?.count
            == GemmaIrodoriErrorSummary.maximumDetailLength)
    }

    @Test func omitsDescriptionInPhasesThatHandleText() {
        for phase in GemmaIrodoriPhase.allCases {
            let summary = GemmaIrodoriErrorSummary(
                DescribedError(errorDescription: "秘密の本文"), phase: phase)
            let handlesText = [.generation, .synthesis, .concurrent].contains(phase)
            #expect((summary.detail == nil) == handlesText)
            // The log and the status never carry the description, whatever the phase.
            #expect(!summary.logFields.joined().contains("秘密"))
            for speech in GemmaSpeechEngine.allCases {
                #expect(!phase.failureStatus(summary, speech: speech).contains("秘密"))
            }
        }
    }

    @Test func logCarriesCodesAndTheUnderlyingCodeOnly() {
        let cause = NSError(domain: "com.apple.CoreML", code: 3, userInfo: [NSFilePathErrorKey: path])
        let error = NSError(domain: "Outer Domain", code: -50, userInfo: [
            NSUnderlyingErrorKey: cause, NSLocalizedDescriptionKey: "Cannot read \(path)",
        ])
        let fields = GemmaIrodoriErrorSummary(error, phase: .playback).logFields
        #expect(fields.dropFirst() == [
            "error_domain=Outer_Domain", "error_code=-50", "error_underlying=com.apple.CoreML/3",
        ])
        #expect(fields.allSatisfy { !$0.contains(" ") && !$0.contains("/var") })
    }

    @Test func tokenRejectsPathsAndFreeText() {
        #expect(GemmaIrodoriErrorSummary.token(path) == "unknown")
        #expect(GemmaIrodoriErrorSummary.token("") == "unknown")
        #expect(GemmaIrodoriErrorSummary.token("本文 a") == "___a")
        #expect(GemmaIrodoriErrorSummary.token(String(repeating: "a", count: 200)).count == 80)
    }

    @Test func statusNamesThePhaseAndTheError() {
        let summary = GemmaIrodoriErrorSummary(DescribedError(errorDescription: nil), phase: .gemmaLoad)
        #expect(GemmaIrodoriPhase.gemmaLoad.failureStatus(summary, speech: .irodori)
            == "Gemma ロードで失敗しました（DescribedError、Sample.Domain 7）")
        #expect(GemmaIrodoriPhase.synthesis.failureStatus(summary, speech: .chibi)
            == "chibi 合成で失敗しました（DescribedError、Sample.Domain 7）")
    }

    @Test func labelNamesTheSpeechEngineOfTheRun() {
        #expect(GemmaIrodoriPhase.synthesis.label(speech: .irodori) == "Irodori 合成")
        #expect(GemmaIrodoriPhase.concurrent.label(speech: .irodori) == "Gemma 生成・Irodori 読み上げ")
        #expect(GemmaIrodoriPhase.synthesis.label(speech: .chibi) == "chibi 合成")
        #expect(GemmaIrodoriPhase.concurrent.label(speech: .chibi) == "Gemma 生成・chibi 読み上げ")
    }

    @Test func nextStepPointsAtTheFailedPart() {
        #expect(GemmaIrodoriPhase.synthesis.nextStep(speech: .irodori).contains("Irodori を削除して再ダウンロード"))
        #expect(GemmaIrodoriPhase.synthesis.nextStep(speech: .chibi).contains("chibi を削除して再ダウンロード"))
        for speech in GemmaSpeechEngine.allCases {
            #expect(GemmaIrodoriPhase.gemmaLoad.nextStep(speech: speech).contains("Gemma を削除して再ダウンロード"))
            #expect(GemmaIrodoriPhase.playback.nextStep(speech: speech).contains("出力先"))
            #expect(GemmaIrodoriPhase.concurrent.nextStep(speech: speech).contains("段階実行"))
            #expect(GemmaIrodoriPhase.allCases.allSatisfy { !$0.nextStep(speech: speech).contains("\n") })
        }
    }
}
