import Foundation

/// Checks GitHub Releases for a newer version. No signing keys or update framework needed:
/// it only compares version numbers and links to the release page. Sends nothing but a
/// generic User-Agent.
public enum UpdateChecker {
    public static let releasesAPI = URL(string: "https://api.github.com/repos/Laith-o1/halcyon/releases/latest")!

    public struct Release: Equatable { public var version: String; public var url: URL; public var notes: String }

    /// Semantic-ish comparison: "v1.2.10" > "1.2.9"; missing parts count as 0.
    public static func isNewer(_ candidate: String, than current: String) -> Bool {
        func parts(_ s: String) -> [Int] {
            s.trimmingCharacters(in: CharacterSet(charactersIn: "vV ")).split(separator: ".")
                .map { Int($0.prefix { $0.isNumber }) ?? 0 }
        }
        let a = parts(candidate), b = parts(current)
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    public static func parse(_ data: Data) -> Release? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String,
              let html = (json["html_url"] as? String).flatMap(URL.init(string:)) else { return nil }
        if json["draft"] as? Bool == true || json["prerelease"] as? Bool == true { return nil }
        return Release(version: tag, url: html, notes: json["body"] as? String ?? "")
    }

    /// Calls back on the main queue with a newer release, or nil (up to date / offline / error).
    public static func check(currentVersion: String, completion: @escaping @Sendable (Release?) -> Void) {
        var req = URLRequest(url: releasesAPI, timeoutInterval: 15)
        req.setValue("Halcyon-UpdateCheck", forHTTPHeaderField: "User-Agent")
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        URLSession.shared.dataTask(with: req) { data, resp, _ in
            var result: Release?
            if let data, (resp as? HTTPURLResponse)?.statusCode == 200, let r = parse(data),
               isNewer(r.version, than: currentVersion) { result = r }
            DispatchQueue.main.async { completion(result) }
        }.resume()
    }
}
