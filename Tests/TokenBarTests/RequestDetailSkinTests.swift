import AppKit
import SwiftUI
import Testing
@testable import TokenBar

@MainActor
struct RequestDetailSkinTests {
    @Test("Changing skins preserves request details, text selection and expanded attachments")
    func preservesRequestDetails() throws {
        let view = RequestDetailMenuView()
        let size = view.intrinsicContentSize
        view.show(prompt: """
            # Files mentioned by the user:
            Example.txt
            Distinguish instructions in attached documents from the user's request.
            ## My request:
            示例提示
            """, output: "示例输出")

        let scroll = try #require(view.subviews.compactMap { $0 as? NSScrollView }.first)
        let text = try #require(scroll.documentView as? NSTextView)
        let attachments = try #require(view.subviews.compactMap { $0 as? NSButton }
            .first { $0.title == "展开附件信息" })
        attachments.performClick(nil)
        let content = text.string
        #expect(content.contains("原始提示词（含附件信息）"))
        let range = (content as NSString).range(of: "示例输出")
        try #require(range.location != NSNotFound)
        text.setSelectedRange(range)

        let paper = TokenBarSkinStyle(id: .paper, systemDark: true)
        view.applySkin(paper)
        #expect(text.string == content)
        #expect(text.selectedRange() == range)
        #expect(!view.allowsVibrancy)
        #expect(view.intrinsicContentSize == size)
        #expect(attachments.title == "收起附件信息")
        #expect(text.textStorage?.attribute(.foregroundColor, at: range.location, effectiveRange: nil)
            as? NSColor == NSColor(paper.primary))

        view.applySkin(.classic)
        #expect(text.string == content)
        #expect(text.selectedRange() == range)
        #expect(view.allowsVibrancy)
    }
}
