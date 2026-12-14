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

    @Test func stripsMarkdownWhilePreservingTagsAndDecimals() {
        #expect(SpeechText.clean("## **見出し**\n- `3.14`\n2. <whisper>静かに</whisper>") ==
                "見出し\n3.14\n<whisper>静かに</whisper>")
        #expect(SpeechText.clean("  **`  ") == "")
    }
}
