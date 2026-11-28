import Foundation

/// Compares this build with the latest GitHub release.
@MainActor
final class UpdateChecker: ObservableObject {
    struct Release: Equatable { let version: String; let url: URL }

    @Published private(set) var latest: Release?
    @Published private(set) var status = ""
    private static let api = URL(string: "https://api.github.com/repos/0x-CryptoPriest/MiniC/releases/latest")!

    var currentVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0" }
    var updateAvailable: Bool { latest.map { Self.isNewer($0.version, than: currentVersion) } ?? false }

    func check() async {
        status = "Checking…"
        var request = URLRequest(url: Self.api)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tag = json["tag_name"] as? String,
                  let url = (json["html_url"] as? String).flatMap(URL.init(string:)) else {
                status = "No release found."
                return
            }
            latest = Release(version: tag.hasPrefix("v") ? String(tag.dropFirst()) : tag, url: url)
            status = updateAvailable ? "Version \(latest!.version) is available." : "You're up to date."
        } catch {
            status = error.localizedDescription
        }
    }

    /// Numeric dotted-version comparison ("1.10.0" > "1.9.2").
    nonisolated static func isNewer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l > r }
        }
        return false
    }
}
