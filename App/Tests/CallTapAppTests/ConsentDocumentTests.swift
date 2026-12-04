@testable import CallTapApp
import Foundation
import Testing

/// The app bundles a copy of docs/CONSENT.md; they must not drift apart.
@Test func bundledConsentMatchesDocs() throws {
    let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let docs = try String(contentsOf: repo.appendingPathComponent("docs/CONSENT.md"), encoding: .utf8)
    #expect(ConsentDocument.markdown == docs, "copy docs/CONSENT.md to App/Sources/CallTapApp/Resources/")
}

@Test func consentParsesHeadingsBulletsParagraphs() {
    let blocks = ConsentDocument.parse("# T\n\nPara one\ncontinued.\n\n## H\n\n- a\n  wrapped\n- b\n")
    #expect(blocks == [.title("T"), .paragraph("Para one continued."), .heading("H"), .bullet("a wrapped"), .bullet("b")])
}
