import CallTapCore
import Foundation
import Speech
@testable import Transcription
import Testing

private func run(_ text: String, _ start: Double, _ end: Double, _ confidence: Double? = nil) -> TimedRun {
    TimedRun(text: text, start: start, end: end, confidence: confidence)
}

@Test func sentencesSplitAtPunctuationWithRunTimes() {
    let runs = [run(" Hi", 0.2, 0.4), run(" Mark.", 0.4, 0.8), run(" Thanks", 1.0, 1.3),
                run(" for", 1.3, 1.4), run(" joining!", 1.4, 2.0), run(" Bye", 2.1, 2.5)]
    let s = SegmentBuilder.sentences(from: runs, fallback: 0...120)
    #expect(s.map(\.text) == ["Hi Mark.", "Thanks for joining!", "Bye"])
    #expect(s.map(\.start) == [0.2, 1.0, 2.1])
    #expect(s.map(\.end) == [0.8, 2.0, 2.5])
}

@Test func sentencesSplitAtLongPauseAndAfterClosers() {
    let runs = [run(" He said \"go.\"", 0, 1), run(" then", 1.1, 1.5), run(" later", 3.0, 3.5)]
    #expect(SegmentBuilder.sentences(from: runs, fallback: 0...10).map(\.text) == ["He said \"go.\"", "then", "later"])
}

@Test func cjkSentenceEnders() {
    let runs = [run("你好。", 0, 1), run("明天见！", 1, 2), run("「好的。」", 2, 3)]
    #expect(SegmentBuilder.sentences(from: runs, fallback: 0...3).count == 3)
}

@Test func segmentUsesFallbackTimesAndMeanConfidence() throws {
    let untimed = [TimedRun(text: " hello", confidence: 0.5), TimedRun(text: " world", confidence: 1)]
    let s = try #require(SegmentBuilder.segment(from: untimed, fallback: 3...7))
    #expect(s == Segment(start: 3, end: 7, text: "hello world", confidence: 0.75))
    #expect(SegmentBuilder.segment(from: [TimedRun(text: "  ")], fallback: 0...1) == nil)
    #expect(SegmentBuilder.sentences(from: [], fallback: 0...1).isEmpty)
}

@Test func wordSeparators() {
    #expect(SegmentBuilder.separator(between: nil, and: "hi") == "")
    #expect(SegmentBuilder.separator(between: "hello", and: "world") == " ")
    #expect(SegmentBuilder.separator(between: "你", and: "好") == "")
    #expect(SegmentBuilder.separator(between: "用", and: "Zoom") == " ")
    #expect(SegmentBuilder.separator(between: "12", and: "%") == "")
    #expect(SegmentBuilder.separator(between: "好", and: "。") == "")
}

@Test func shortFileIsOnePiece() {
    #expect(SilenceChunker.plan(levels: Array(repeating: 1, count: 300), duration: 30, maxChunk: 55) == [0...30])
    #expect(SilenceChunker.plan(levels: [], duration: 0, maxChunk: 55).isEmpty)
}

@Test func longFileIsCutAtQuietestMoment() throws {
    // 130 s of speech-level loudness with silences at 41 s and 92 s.
    var levels = Array(repeating: Float(1), count: 1300)
    for i in 409...411 { levels[i] = 0 }
    for i in 919...921 { levels[i] = 0 }
    let pieces = SilenceChunker.plan(levels: levels, duration: 130, maxChunk: 55)
    #expect(pieces.count == 3)
    #expect(abs(pieces[0].upperBound - 41.05) < 0.01)
    #expect(abs(pieces[1].upperBound - 92.05) < 0.01)
    #expect(pieces.last?.upperBound == 130)
    for (a, b) in zip(pieces, pieces.dropFirst()) { #expect(a.upperBound == b.lowerBound) }
    for piece in pieces { #expect(piece.upperBound - piece.lowerBound <= 55) }
}

@Test func uniformLoudnessCutsLateButWithinLimit() {
    let pieces = SilenceChunker.plan(levels: Array(repeating: 1, count: 2000), duration: 200, maxChunk: 55)
    for piece in pieces { #expect(piece.upperBound - piece.lowerBound <= 55) }
    #expect(pieces[0].upperBound > 50)
    #expect(pieces.last?.upperBound == 200)
}

@Test func localesGetARegion() {
    let us = Locale(identifier: "en_US")
    #expect(LocaleCatalog.withRegion(Locale(identifier: "en"), current: us).identifier(.bcp47) == "en-US")
    #expect(LocaleCatalog.withRegion(Locale(identifier: "en"), current: Locale(identifier: "en_GB")).identifier(.bcp47) == "en-GB")
    #expect(LocaleCatalog.withRegion(Locale(identifier: "zh-Hans"), current: us).region?.identifier == "CN")
    #expect(LocaleCatalog.withRegion(Locale(identifier: "zh-Hant"), current: us).region?.identifier == "TW")
    #expect(LocaleCatalog.withRegion(Locale(identifier: "fr-CA"), current: us).identifier(.bcp47) == "fr-CA")
    #expect(LocaleCatalog.displayName(for: "zh-CN", in: us).hasPrefix("Chinese"))
}

@Test func errorsSayWhatToDo() {
    let message = TranscriptionError.modelNotInstalled("zh-CN").localizedDescription
    #expect(message.contains("Settings"))
}

@Test func notAuthorizedIsRecognised() async {
    #expect(SpeechAuthorization.isNotAuthorized(TranscriptionError.notAuthorized))
    #expect(SpeechAuthorization.isNotAuthorized(NSError(domain: "kAFAssistantErrorDomain", code: 1700)))
    // Without NSSpeechRecognitionUsageDescription (test runner) asking must not crash.
    let granted = await SpeechAuthorization.request()
    #expect(granted == (SFSpeechRecognizer.authorizationStatus() == .authorized))
}
