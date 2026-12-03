import Foundation

/// Renders broadcast titles such as `Nest Cam {start:%Y-%m-%d %H:%M} - {end:%H:%M}`.
///
/// The syntax matches the earlier Python implementation (`str.format` with
/// strftime directives) so existing templates keep working.
public enum TitleTemplate {
    private static var placeholder: Regex<(Substring, Substring, Substring?)> {
        /\{(start|end)(?::([^}]*))?\}/
    }

    public static func render(_ template: String, start: Date, end: Date, timeZone: TimeZone) -> String {
        template.replacing(placeholder) { match in
            let date = match.output.1 == "start" ? start : end
            let format = match.output.2.map(String.init) ?? "%Y-%m-%d %H:%M"
            return strftime(format, date: date, timeZone: timeZone)
        }
    }

    /// Returns an error message when the template contains unknown placeholders.
    public static func validate(_ template: String) -> String? {
        let stripped = template.replacing(placeholder, with: "")
        if stripped.contains("{") || stripped.contains("}") {
            return "タイトルで使える差し込みは {start:...} と {end:...} だけです"
        }
        return nil
    }

    /// Subset of strftime(3) that is useful for titles, evaluated in `timeZone`.
    static func strftime(_ format: String, date: Date, timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let c = calendar.dateComponents(
            [.year, .month, .day, .hour, .minute, .second, .weekday], from: date
        )
        let posix = Locale(identifier: "en_US_POSIX")
        func two(_ value: Int?) -> String { String(format: "%02d", value ?? 0) }
        func named(_ pattern: String) -> String {
            let formatter = DateFormatter()
            formatter.locale = posix
            formatter.timeZone = timeZone
            formatter.dateFormat = pattern
            return formatter.string(from: date)
        }

        var output = ""
        var iterator = format.makeIterator()
        while let character = iterator.next() {
            guard character == "%", let directive = iterator.next() else {
                output.append(character)
                continue
            }
            switch directive {
            case "Y": output += String(c.year ?? 0)
            case "y": output += two((c.year ?? 0) % 100)
            case "m": output += two(c.month)
            case "d": output += two(c.day)
            case "e": output += String(format: "%2d", c.day ?? 0)
            case "H": output += two(c.hour)
            case "I": output += two(((c.hour ?? 0) + 11) % 12 + 1)
            case "M": output += two(c.minute)
            case "S": output += two(c.second)
            case "p": output += (c.hour ?? 0) < 12 ? "AM" : "PM"
            case "a": output += named("EEE")
            case "A": output += named("EEEE")
            case "b": output += named("MMM")
            case "B": output += named("MMMM")
            case "j": output += String(format: "%03d", calendar.ordinality(of: .day, in: .year, for: date) ?? 0)
            case "Z": output += timeZone.abbreviation(for: date) ?? timeZone.identifier
            case "%": output += "%"
            default: output += "%\(directive)"
            }
        }
        return output
    }
}
