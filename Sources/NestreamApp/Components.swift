import NestreamCore
import SwiftUI

// Liquid Glass は「内容の上に浮かぶ操作部品」にだけ使う。
// 情報を載せる面は標準の背景にして、ガラスが重なって濁らないようにする。

// MARK: - Surfaces

/// Titled group of content, styled like a grouped form section.
struct SectionCard<Content: View, Accessory: View>: View {
    let title: String
    var subtitle: String?
    @ViewBuilder var accessory: Accessory
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(.headline)
                if let subtitle {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                accessory
            }
            .padding(.horizontal, 4)

            VStack(alignment: .leading, spacing: 0) {
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.background.secondary, in: .rect(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(.separator.opacity(0.5), lineWidth: 0.5)
            }
        }
    }
}

extension SectionCard where Accessory == EmptyView {
    init(title: String, subtitle: String? = nil, @ViewBuilder content: () -> Content) {
        self.init(title: title, subtitle: subtitle, accessory: { EmptyView() }, content: content)
    }
}

/// One label/value line inside a `SectionCard`.
struct InfoRow<Value: View>: View {
    let label: String
    var symbol: String?
    var showsDivider = true
    @ViewBuilder var value: Value

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Label {
                    Text(label)
                } icon: {
                    if let symbol {
                        Image(systemName: symbol)
                            .foregroundStyle(.secondary)
                            .frame(width: 20)
                    }
                }
                .frame(width: 150, alignment: .leading)
                value
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
            if showsDivider {
                Divider().padding(.leading, 16)
            }
        }
    }
}

extension InfoRow where Value == Text {
    init(_ label: String, _ value: String, symbol: String? = nil, showsDivider: Bool = true) {
        self.init(label: label, symbol: symbol, showsDivider: showsDivider) {
            Text(value).foregroundStyle(.secondary)
        }
    }
}

/// Inline notice with optional actions.
struct Banner<Actions: View>: View {
    enum Kind {
        case info, warning

        var color: Color { self == .info ? .blue : .orange }
        var symbol: String { self == .info ? "info.circle.fill" : "exclamationmark.triangle.fill" }
    }

    let kind: Kind
    let title: String
    var message: String?
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: kind.symbol)
                .font(.title3)
                .foregroundStyle(kind.color)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(.semibold))
                if let message {
                    Text(message)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            HStack(spacing: 8) { actions }
                .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(kind.color.opacity(0.1), in: .rect(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(kind.color.opacity(0.25), lineWidth: 0.5)
        }
    }
}

extension Banner where Actions == EmptyView {
    init(kind: Kind, title: String, message: String? = nil) {
        self.init(kind: kind, title: title, message: message) { EmptyView() }
    }
}

/// Coloured dot that pulses while live.
struct StatusDot: View {
    let color: Color
    var pulsing = false
    var size: CGFloat = 8

    var body: some View {
        Image(systemName: "circle.fill")
            .font(.system(size: size))
            .foregroundStyle(color)
            .symbolEffect(.pulse, options: .repeating, isActive: pulsing)
    }
}

/// The day split into archive slots; the current one fills up over time.
struct DayTimeline: View {
    let hours: [Int]
    let slot: ArchiveSlot
    let timeZone: TimeZone
    let now: Date
    let tint: Color
    let isActive: Bool
    var showsLabels = true

    var body: some View {
        let current = currentIndex
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                ForEach(hours.indices, id: \.self) { index in
                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Capsule().fill(.quaternary)
                            if index < current {
                                Capsule().fill(tint.opacity(0.3))
                            } else if index == current {
                                Capsule()
                                    .fill(tint.gradient)
                                    .frame(width: max(proxy.size.width * slot.progress(at: now), 6))
                                    .opacity(isActive ? 1 : 0.4)
                            }
                        }
                    }
                    .frame(height: 6)
                }
            }
            if showsLabels {
                HStack(spacing: 4) {
                    ForEach(hours.indices, id: \.self) { index in
                        let end = hours[(index + 1) % hours.count]
                        Text("\(hours[index]):00 – \(end):00")
                            .font(.caption2.weight(index == current ? .semibold : .regular))
                            .foregroundStyle(index == current ? .primary : .tertiary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .monospacedDigit()
            }
        }
    }

    private var currentIndex: Int {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return hours.firstIndex(of: calendar.component(.hour, from: slot.start)) ?? 0
    }
}

// MARK: - Formatting

enum Formatters {
    private static let japanese = Locale(identifier: "ja_JP")

    static func time(_ date: Date, in timeZone: TimeZone) -> String {
        date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, timeZone: timeZone).locale(japanese))
    }

    static func dayAndTime(_ date: Date, in timeZone: TimeZone) -> String {
        let style = Date.FormatStyle(timeZone: timeZone)
            .locale(japanese)
            .month(.defaultDigits).day().hour(.defaultDigits(amPM: .omitted)).minute()
        return date.formatted(style)
    }

    static func duration(_ interval: TimeInterval) -> String {
        let formatter = DateComponentsFormatter()
        formatter.calendar?.locale = japanese
        formatter.unitsStyle = .short
        formatter.allowedUnits = interval >= 3600 ? [.day, .hour, .minute] : [.minute, .second]
        formatter.maximumUnitCount = 2
        return formatter.string(from: max(interval, 0)) ?? "-"
    }

    static func relative(_ date: Date) -> String {
        date.formatted(.relative(presentation: .named).locale(japanese))
    }
}

func copyToPasteboard(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}
