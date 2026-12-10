import AppKit
import SwiftUI
import TokenBarCore

@MainActor
final class SoftwareUpdateWindowController: NSWindowController {
    let releaseTag: String

    init(release: TokenBarRelease, installedTag: String) {
        releaseTag = release.tag
        let window = NSWindow()
        window.contentViewController = NSHostingController(
            rootView: SoftwareUpdateView(release: release, installedTag: installedTag) { [weak window] in
                window?.close()
            })
        window.title = "TokenBar 软件更新"
        window.styleMask = [.titled, .closable, .resizable]
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 460, height: 340)
        window.setContentSize(NSSize(width: 590, height: 500))
        super.init(window: window)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func present() {
        if window?.isVisible != true {
            window?.center()
        }
        showWindow(nil)
        NSApplication.shared.activate()
        window?.makeKeyAndOrderFront(nil)
        window?.orderFrontRegardless()
    }
}

@MainActor
private struct SoftwareUpdateView: View {
    let release: TokenBarRelease
    let installedTag: String
    let close: () -> Void
    private let notes: [ReleaseNoteBlock]

    init(release: TokenBarRelease, installedTag: String, close: @escaping () -> Void) {
        self.release = release
        self.installedTag = installedTag
        self.close = close
        notes = ReleaseNoteBlock.parse(release.notes, pageURL: release.pageURL)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable()
                    .frame(width: 46, height: 46)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    Text("TokenBar 有新版本")
                        .font(.title2.weight(.semibold))
                    Text("当前版本 \(installedTag) · 最新版本 \(release.tag)")
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                Spacer(minLength: 0)
            }
            .padding(20)

            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 9) {
                    if notes.isEmpty {
                        Text("这个版本暂无更新说明。")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(notes) { block in
                        releaseNote(block)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
                .textSelection(.enabled)
            }

            Divider()
            HStack {
                if release.downloadURL != nil {
                    Button("查看发布页") {
                        NSWorkspace.shared.open(release.pageURL)
                    }
                    .buttonStyle(.link)
                }
                Spacer()
                Button("关闭", action: close)
                    .keyboardShortcut(.cancelAction)

                Button {
                    if let url = release.downloadURL, NSWorkspace.shared.open(url) {
                        return
                    }
                    NSWorkspace.shared.open(release.pageURL)
                } label: {
                    if release.downloadURL == nil {
                        Label("查看发布页", systemImage: "arrow.up.right")
                    } else {
                        Label("下载更新", systemImage: "arrow.down.to.line")
                    }
                }
                .labelStyle(.titleAndIcon)
                .buttonStyle(.borderedProminent)
                .tint(.blue)
                .keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    @ViewBuilder
    private func releaseNote(_ block: ReleaseNoteBlock) -> some View {
        switch block.kind {
        case let .header(level):
            Text(block.text)
                .font(level == 1 ? .title3.weight(.semibold) : .headline)
                .accessibilityAddTraits(.isHeader)
                .padding(.top, level == 1 ? 0 : 7)
        case .codeBlock:
            Text(block.text)
                .font(.system(.caption, design: .monospaced))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(9)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
        case .tableHeaderRow, .tableRow:
            let isHeader = block.kind == .tableHeaderRow
            HStack(alignment: .top, spacing: 12) {
                ForEach(block.cells.indices, id: \.self) { index in
                    Text(block.cells[index])
                        .font(isHeader ? .callout.weight(.semibold) : .callout)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.vertical, 4)
            .padding(.horizontal, 8)
            .background(isHeader ? Color.primary.opacity(0.08) : Color.primary.opacity(0.035))
        case .thematicBreak:
            Divider()
        default:
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                if let marker = block.listMarker {
                    Text(marker)
                        .foregroundStyle(.secondary)
                }
                Text(block.text)
                    .lineSpacing(3)
            }
            .padding(.leading, CGFloat(max(0, block.listDepth - 1)) * 16)
        }
    }
}

private struct ReleaseNoteBlock: Identifiable {
    let id: Int
    let kind: PresentationIntent.Kind
    var text = AttributedString()
    var cells: [AttributedString] = []
    var listMarker: String?
    var listDepth = 0

    static func parse(_ markdown: String, pageURL: URL) -> [Self] {
        guard !markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return []
        }
        guard let parsed = try? AttributedString(markdown: markdown, baseURL: pageURL) else {
            return [Self(id: 0, kind: .paragraph, text: AttributedString(markdown))]
        }

        var blocks: [Self] = []
        var seenListItems: Set<Int> = []
        for run in parsed.runs {
            let components = run.presentationIntent?.components ?? []
            let content = components.first(where: {
                switch $0.kind {
                case .tableHeaderRow, .tableRow: true
                default: false
                }
            }) ?? components.first
            let id = content?.identity ?? 0
            if blocks.last?.id != id {
                var block = Self(id: id, kind: content?.kind ?? .paragraph)
                let items = components.compactMap { component -> (Int, Int)? in
                    guard case let .listItem(ordinal) = component.kind else { return nil }
                    return (component.identity, ordinal)
                }
                block.listDepth = items.count
                if let (identity, ordinal) = items.first, seenListItems.insert(identity).inserted {
                    let list = components.first { $0.kind == .unorderedList || $0.kind == .orderedList }
                    block.listMarker = list?.kind == .orderedList ? "\(ordinal)." : "•"
                }
                blocks.append(block)
            }

            var fragment = AttributedString(parsed[run.range])
            fragment.presentationIntent = nil
            // Render image alt text locally. No view receives the remote image URL.
            if fragment.imageURL != nil {
                if fragment.characters.isEmpty {
                    fragment = AttributedString("图片（见发布页）")
                }
                fragment.imageURL = nil
            }
            if let url = fragment.link,
               !["http", "https"].contains(url.scheme?.lowercased() ?? "") {
                fragment.link = nil
            }

            let index = blocks.count - 1
            if let cell = components.first, case let .tableCell(column) = cell.kind {
                while blocks[index].cells.count <= column {
                    blocks[index].cells.append(AttributedString())
                }
                blocks[index].cells[column].append(fragment)
            } else {
                blocks[index].text.append(fragment)
            }
        }
        let changeHeadings = ["本次改动", "主要改动", "更新内容"]
        if let changesStart = blocks.firstIndex(where: {
            $0.kind == .header(level: 2) && changeHeadings.contains(String($0.text.characters))
        }), let installStart = blocks[..<changesStart].firstIndex(where: {
            $0.kind == .header(level: 2) && String($0.text.characters) == "下载与安装"
        }) {
            let changesEnd = blocks[(changesStart + 1)...].firstIndex {
                $0.kind == .header(level: 2)
            } ?? blocks.endIndex
            return Array(blocks[..<installStart]) + blocks[changesStart..<changesEnd]
                + blocks[installStart..<changesStart] + blocks[changesEnd...]
        }
        return blocks
    }
}
