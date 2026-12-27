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

    // MARK: Segments while generating (ADR-066)

    @Test func leadIsReadyBeforeTheSentenceEnds() {
        var segmenter = SpeechSegmenter()
        #expect(segmenter.append("朝の公園はとても静かで、") == [])
        #expect(segmenter.append("鳥") == ["朝の公園はとても静かで、"])
        #expect(segmenter.append("の声が聞こえ、風も涼しいです。") == [])
        #expect(segmenter.append("次は、") == ["鳥の声が聞こえ、風も涼しいです。"])
        #expect(segmenter.flush() == ["次は、"])
    }

    @Test func firstSentenceWithoutALeadIsReadyWhenTheNextOneStarts() {
        var segmenter = SpeechSegmenter()
        #expect(segmenter.append("静かな朝です。") == [])
        #expect(segmenter.append("朝の公園はとても静かで、鳥が鳴きます。") == ["静かな朝です。"])
        // Only the first sentence is split.
        #expect(segmenter.flush() == ["朝の公園はとても静かで、鳥が鳴きます。"])
    }

    /// However the text is chunked, the segments are those of `splitLead` on the finished sentences.
    @Test(arguments: [
        "朝の公園はとても静かで、鳥の声が聞こえ、風も涼しいです。\n次の文です。",
        "朝は、公園がとても静かで、鳥が鳴きます。次の文は長くて、続きます。",
        "「朝の公園はとても静かで、」。鳥が鳴きます。",
        "朝の公園はとても静かで、「鳥」が鳴きます。",
        "**\n朝の公園はとても静かで、鳥が鳴きます。",
        "## **朝の公園では**、鳥が鳴きます。次です。",
        "朝の公園はとても静かで、",
        "",
    ])
    func chunkingDoesNotChangeTheSegments(text: String) {
        var splitter = SentenceStreamSplitter()
        var sentences = splitter.append(text)
        if let last = splitter.flush() { sentences.append(last) }
        sentences.removeAll { SpeechText.clean($0).isEmpty }
        var expected: [String] = []
        for (index, sentence) in sentences.enumerated() {
            expected += index == 0 ? SentenceStreamSplitter.splitLead(sentence) : [sentence]
        }

        var whole = SpeechSegmenter()
        var fromWhole = whole.append(text)
        fromWhole += whole.flush()
        #expect(fromWhole == expected)

        var single = SpeechSegmenter()
        var fromCharacters: [String] = []
        for character in text { fromCharacters += single.append(String(character)) }
        fromCharacters += single.flush()
        #expect(fromCharacters == expected)
    }

    /// ADR-067: a code block is skipped however it is chunked, and reading goes on after it.
    @Test func skipsFencedCode() {
        let text = "例です。\n```json\n{\"text\": \"朝の公園はとても静かで、鳥。次\"}\n```\n続きです。"
        var whole = SpeechSegmenter()
        var fromWhole = whole.append(text)
        fromWhole += whole.flush()
        #expect(fromWhole == ["例です。\n", "続きです。"])

        var single = SpeechSegmenter()
        var fromCharacters: [String] = []
        for character in text { fromCharacters += single.append(String(character)) }
        fromCharacters += single.flush()
        #expect(fromCharacters == ["例です。\n", "続きです。"])
    }

    @Test func aFenceClosedOnItsOwnLineDoesNotSwallowTheRest() {
        var segmenter = SpeechSegmenter()
        #expect(segmenter.append("```swift build```\n続きです。") == [])
        #expect(segmenter.flush() == ["続きです。"])
    }

    @Test func stripsMarkdownWhilePreservingTagsAndDecimals() {
        #expect(SpeechText.clean("## **見出し**\n- `3.14`\n2. <whisper>静かに</whisper>") ==
                "見出し\n3.14\n<whisper>静かに</whisper>")
        #expect(SpeechText.clean("  **`  ") == "")
    }
}
