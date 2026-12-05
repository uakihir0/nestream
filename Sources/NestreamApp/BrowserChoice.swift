import AppKit

/// The browser used for links, Google sign-in and the go2rtc page.
/// Stored as a bundle identifier; empty means the system default browser.
enum BrowserChoice {
    static let defaultsKey = "browserBundleID"

    struct Browser: Identifiable, Hashable {
        let bundleID: String
        let name: String
        let url: URL
        var id: String { bundleID }
    }

    /// Apps that can open https links, sorted by name.
    static func installedBrowsers() -> [Browser] {
        let probe = URL(string: "https://www.youtube.com/")!
        var seen = Set<String>()
        return NSWorkspace.shared.urlsForApplications(toOpen: probe)
            .compactMap { url -> Browser? in
                guard let bundle = Bundle(url: url), let id = bundle.bundleIdentifier, seen.insert(id).inserted else {
                    return nil
                }
                let name = FileManager.default.displayName(atPath: url.path)
                    .replacingOccurrences(of: ".app", with: "")
                return Browser(bundleID: id, name: name, url: url)
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static var systemDefaultName: String {
        guard let url = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://www.youtube.com/")!) else {
            return "Safari"
        }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    /// Opens `url` in the chosen browser, falling back to the system default
    /// when the chosen one is no longer installed.
    @MainActor
    static func open(_ url: URL, bundleID: String) {
        guard !bundleID.isEmpty,
              let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        else {
            NSWorkspace.shared.open(url)
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: configuration) { _, error in
            if error != nil {
                Task { @MainActor in NSWorkspace.shared.open(url) }
            }
        }
    }
}
