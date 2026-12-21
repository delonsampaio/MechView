import Foundation

/// Which build is installed. The version number never changes between test builds, so the time the app
/// was built is what tells two installs apart.
enum BuildInfo {
    static var text: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        var text = "Version \(version) (\(build))"
        if let url = Bundle.main.executableURL,
           let built = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate {
            text += " \u{00B7} built " + built.formatted(date: .abbreviated, time: .shortened)
        }
        return text
    }
}
