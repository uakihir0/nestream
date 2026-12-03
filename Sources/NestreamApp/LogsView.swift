import NestreamCore
import SwiftUI

struct LogsView: View {
    enum Source: String, CaseIterable, Identifiable {
        case all, agent, go2rtc, ffmpeg

        var id: String { rawValue }

        var label: String {
            switch self {
            case .all: "すべて"
            case .agent: "エージェント"
            case .go2rtc: "go2rtc"
            case .ffmpeg: "FFmpeg"
            }
        }
    }

    /// One parsed line: `2026-12-03 19:43:12 INFO [go2rtc] message`.
    struct Line: Identifiable, Hashable {
        let id: Int
        let raw: String
        let time: String
        let level: String
        let source: String
        let message: String

        init(id: Int, raw: String) {
            self.id = id
            self.raw = raw
            let parts = raw.split(separator: " ", maxSplits: 4, omittingEmptySubsequences: false)
            if parts.count == 5, parts[3].hasPrefix("["), parts[3].hasSuffix("]") {
                time = String(parts[1])
                level = String(parts[2])
                source = String(parts[3].dropFirst().dropLast())
                message = String(parts[4])
            } else {
                time = ""
                level = ""
                source = ""
                message = raw
            }
        }

        var isError: Bool { level == "ERROR" }
        var isWarning: Bool { level == "WARN" }
    }

    @EnvironmentObject private var model: AppModel
    @State private var source = Source.all
    @State private var follow = true
    @State private var query = ""
    @State private var lines: [Line] = []
    @State private var selection = Set<Line.ID>()

    private var visible: [Line] {
        lines.filter { line in
            (source == .all || line.source == source.rawValue)
                && (query.isEmpty || line.raw.localizedCaseInsensitiveContains(query))
        }
    }

    var body: some View {
        let visible = self.visible
        ScrollViewReader { proxy in
            List(visible, selection: $selection) { line in
                LogRow(line: line).id(line.id)
            }
            .listStyle(.inset)
            .alternatingRowBackgrounds()
            .contextMenu(forSelectionType: Line.ID.self) { ids in
                Button("コピー") { copyToPasteboard(text(for: ids)) }
            }
            .onCopyCommand {
                [NSItemProvider(object: text(for: selection) as NSString)]
            }
            .overlay {
                if visible.isEmpty {
                    if lines.isEmpty {
                        ContentUnavailableView(
                            "ログはまだありません",
                            systemImage: "doc.text",
                            description: Text("配信を開始するとエージェントのログがここに表示されます。")
                        )
                    } else {
                        ContentUnavailableView.search(text: query)
                    }
                }
            }
            .onChange(of: visible.last?.id) { _, last in
                if follow, let last { proxy.scrollTo(last, anchor: .bottom) }
            }
        }
        .searchable(text: $query, placement: .toolbar, prompt: "ログを検索")
        .navigationTitle("ログ")
        .navigationSubtitle("\(visible.count) 行")
        .toolbar {
            ToolbarItem {
                Picker("表示", selection: $source) {
                    ForEach(Source.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .fixedSize()
            }
            ToolbarSpacer(.fixed)
            ToolbarItemGroup {
                Toggle(isOn: $follow) {
                    Label("最新を追従", systemImage: "arrow.down.to.line")
                }
                .help("最新のログへ自動でスクロール")

                Button {
                    copyToPasteboard(visible.map(\.raw).joined(separator: "\n"))
                } label: {
                    Label("すべてコピー", systemImage: "doc.on.doc")
                }
                .help("表示中のログをすべてコピー")

                Button {
                    model.revealLogs()
                } label: {
                    Label("Finder で表示", systemImage: "folder")
                }
                .help("ログファイルを Finder で表示")
            }
        }
        .task {
            while !Task.isCancelled {
                let url = model.paths.agentLog
                let raw = await Task.detached { LogReader.tail(of: url, maxLines: 1000) }.value
                if raw.count != lines.count || raw.last != lines.last?.raw {
                    lines = raw.enumerated().map { Line(id: $0.offset, raw: $0.element) }
                }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func text(for ids: Set<Line.ID>) -> String {
        lines.filter { ids.contains($0.id) }.map(\.raw).joined(separator: "\n")
    }
}

private struct LogRow: View {
    let line: LogsView.Line

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(line.time)
                .foregroundStyle(.secondary)
                .frame(width: 64, alignment: .leading)
            Text(line.source)
                .font(.caption.weight(.semibold))
                .foregroundStyle(sourceColor)
                .padding(.horizontal, 7)
                .padding(.vertical, 1)
                .background(sourceColor.opacity(0.14), in: .capsule)
                .frame(width: 72, alignment: .leading)
            Text(line.message)
                .foregroundStyle(line.isError ? .red : line.isWarning ? .orange : .primary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(.callout, design: .monospaced))
        .padding(.vertical, 1)
    }

    private var sourceColor: Color {
        switch line.source {
        case "go2rtc": .teal
        case "ffmpeg": .purple
        default: .blue
        }
    }
}
