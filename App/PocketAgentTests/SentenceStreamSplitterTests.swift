import Testing
@testable import PocketAgent

struct SentenceStreamSplitterTests {
    @Test func attachesBoundariesAndClosersAcrossChunks() {
        var splitter = SentenceStreamSplitter()
        #expect(splitter.append("「本当！") == [])
        #expect(splitter.append("？」次です。") == ["「本当！？」"])
        #expect(splitter.append("」\n続き") == ["次です。」\n"])
        #expect(splitter.flush() == "続き")
        #expect(splitter.flush() == nil)
    }

    @Test func emitsCompleteSentencesBeforeTheStreamEnds() {
        var splitter = SentenceStreamSplitter()
        #expect(splitter.append("値は3.14。A.B.です\n次") == ["値は3.14。", "A.B.です\n"])
        #expect(splitter.flush() == "次")
    }

    @Test func ignoresWhitespaceAndKeepsRepeatedPunctuationTogether() {
        var splitter = SentenceStreamSplitter()
        #expect(splitter.append("  \r\n\n 文。。！？』）】”’  \n") == ["文。。！？』）】”’"])
        #expect(splitter.flush() == nil)
    }

    @Test func splitsTheLeadAtTheFirstCommaOnly() {
        #expect(SentenceStreamSplitter.splitLead("朝の公園はとても静かで、鳥の声が聞こえ、風も涼しいです。\n") ==
                ["朝の公園はとても静かで、", "鳥の声が聞こえ、風も涼しいです。\n"])
    }

    @Test func splitsTheLeadFromEightCharactersIncludingTheComma() {
        #expect(SentenceStreamSplitter.splitLead("朝の公園では、鳥が鳴きます。") == ["朝の公園では、鳥が鳴きます。"])
        #expect(SentenceStreamSplitter.splitLead("朝の公園の中は、鳥が鳴きます。") ==
                ["朝の公園の中は、", "鳥が鳴きます。"])
    }

    @Test func doesNotLookForALaterCommaWhenTheLeadIsShort() {
        #expect(SentenceStreamSplitter.splitLead("朝は、公園がとても静かで、鳥が鳴きます。") ==
                ["朝は、公園がとても静かで、鳥が鳴きます。"])
    }

    @Test func keepsTheSentenceWholeWithoutACommaOrSpeakableRemainder() {
        #expect(SentenceStreamSplitter.splitLead("朝の公園はとても静かです。") == ["朝の公園はとても静かです。"])
        #expect(SentenceStreamSplitter.splitLead("朝の公園はとても静かで、") == ["朝の公園はとても静かで、"])
        #expect(SentenceStreamSplitter.splitLead("「朝の公園はとても静かで、」。") == ["「朝の公園はとても静かで、」。"])
        #expect(SentenceStreamSplitter.splitLead("") == [""])
    }

    @Test func ignoresMarkdownWhenMeasuringTheLead() {
        #expect(SentenceStreamSplitter.splitLead("## **朝の公園では**、鳥が鳴きます。") ==
                ["## **朝の公園では**、鳥が鳴きます。"])
    }

    @Test func stripsMarkdownWhilePreservingTagsAndDecimals() {
        #expect(SpeechText.clean("## **見出し**\n- `3.14`\n2. <whisper>静かに</whisper>") ==
                "見出し\n3.14\n<whisper>静かに</whisper>")
        #expect(SpeechText.clean("  **`  ") == "")
    }
}
