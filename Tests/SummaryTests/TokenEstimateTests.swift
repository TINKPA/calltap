import Summary
import Testing

@Test func tokenEstimate() {
    #expect(FoundationModelsSummarizer.estimateTokens("") == 0)
    #expect(FoundationModelsSummarizer.estimateTokens("你好世界") == 3)          // 4 × 0.6 = 2.4 → 3
    #expect(FoundationModelsSummarizer.estimateTokens("hello there world") == 5) // 3 × 1.4 = 4.2 → 5
}
