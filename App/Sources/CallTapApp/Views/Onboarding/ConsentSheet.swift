import SwiftUI

/// The recording-consent notes (docs/CONSENT.md, bundled with the app), shown
/// in a sheet so they are readable offline and before the project is public.
struct ConsentSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(ConsentDocument.blocks.enumerated()), id: \.offset) { _, block in
                        blockView(block)
                    }
                }
                .padding(28)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
            }
            Divider()
            HStack {
                Spacer()
                Button(L("Done")) { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("consent.done")
            }
            .padding(14)
        }
        .frame(width: 560, height: 520)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("consent.sheet")
    }

    @ViewBuilder
    private func blockView(_ block: ConsentDocument.Block) -> some View {
        switch block {
        case .title(let text):
            Text(text).font(.title2.bold()).padding(.bottom, 4)
        case .heading(let text):
            Text(text).font(.headline).padding(.top, 8)
        case .bullet(let text):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("•").foregroundStyle(.secondary)
                Text(ConsentDocument.inline(text))
            }
        case .paragraph(let text):
            Text(ConsentDocument.inline(text))
        }
    }
}

/// Parses the small Markdown subset CONSENT.md uses: `#`/`##` headings,
/// `- ` bullets (with wrapped continuation lines) and paragraphs.
enum ConsentDocument {
    enum Block: Equatable {
        case title(String), heading(String), bullet(String), paragraph(String)
    }

    static var markdown: String {
        guard let url = Bundle.module.url(forResource: "CONSENT", withExtension: "md"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return "" }
        return text
    }

    static var blocks: [Block] { parse(markdown) }

    static func parse(_ text: String) -> [Block] {
        var blocks: [Block] = []
        var current: Block?
        func flush() { if let c = current { blocks.append(c) }; current = nil }
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { flush(); continue }
            if line.hasPrefix("## ") { flush(); blocks.append(.heading(String(line.dropFirst(3)))); continue }
            if line.hasPrefix("# ") { flush(); blocks.append(.title(String(line.dropFirst(2)))); continue }
            if line.hasPrefix("- ") { flush(); current = .bullet(String(line.dropFirst(2))); continue }
            switch current {
            case .bullet(let t): current = .bullet(t + " " + line)
            case .paragraph(let t): current = .paragraph(t + " " + line)
            default: current = .paragraph(line)
            }
        }
        flush()
        return blocks
    }

    /// Bold, italics, code and links inside one block.
    static func inline(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text)) ?? AttributedString(text)
    }
}
