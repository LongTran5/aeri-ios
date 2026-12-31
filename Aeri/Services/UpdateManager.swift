import Foundation
import UIKit

struct AppUpdateInfo: Identifiable, Sendable {
    var id: String { tagName }
    let tagName: String
    let version: String
    let releaseNotes: String
    let ipaDownloadURL: URL?
    let releasePageURL: URL
    let publishedAt: String
}

/// Checks GitHub Releases automatically on launch (like Aeri Desktop's auto-updater)
/// and triggers 1-tap update via SideStore / AltStore feed or direct IPA release download.
@MainActor
final class UpdateManager: ObservableObject {
    static let shared = UpdateManager()

    private static let repoDefaultsKey = "aeri_ios_github_repo"
    private static let autoCheckDefaultsKey = "aeri_ios_auto_check_updates"
    private static let tokenKeychainKey = "aeri_ios_github_token"

    @Published var githubRepo: String {
        didSet { UserDefaults.standard.set(githubRepo, forKey: Self.repoDefaultsKey) }
    }
    @Published var githubToken: String {
        didSet {
            let trimmed = githubToken.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                KeychainStore.delete(forKey: Self.tokenKeychainKey)
            } else {
                _ = KeychainStore.saveString(trimmed, forKey: Self.tokenKeychainKey)
            }
        }
    }
    @Published var autoCheckEnabled: Bool {
        didSet { UserDefaults.standard.set(autoCheckEnabled, forKey: Self.autoCheckDefaultsKey) }
    }
    @Published private(set) var availableUpdate: AppUpdateInfo?
    @Published private(set) var isChecking: Bool = false
    @Published private(set) var lastCheckedText: String?

    var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
    }

    init() {
        self.githubRepo = UserDefaults.standard.string(forKey: Self.repoDefaultsKey) ?? "LongTran5/aeri-ios"
        self.githubToken = KeychainStore.loadString(forKey: Self.tokenKeychainKey) ?? ""
        if UserDefaults.standard.object(forKey: Self.autoCheckDefaultsKey) == nil {
            self.autoCheckEnabled = true
        } else {
            self.autoCheckEnabled = UserDefaults.standard.bool(forKey: Self.autoCheckDefaultsKey)
        }
    }

    /// URL of the auto-generated SideStore / AltStore source feed hosted in the user's GitHub repo.
    var sideStoreSourceURL: URL? {
        let trimmed = githubRepo.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.contains("/") else { return nil }
        return URL(string: "https://raw.githubusercontent.com/\(trimmed)/main/apps.json")
    }

    func checkOnLaunchIfEnabled() {
        guard autoCheckEnabled, !githubRepo.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        Task { await checkForUpdates(silent: true) }
    }

    func checkForUpdates(silent: Bool = false) async {
        let repo = githubRepo.trimmingCharacters(in: .whitespacesAndNewlines)
        guard repo.contains("/") else {
            if !silent { lastCheckedText = "Hãy nhập tên GitHub repo của bạn (vd: tenban/aeri-ios)." }
            return
        }
        guard let url = URL(string: "https://api.github.com/repos/\(repo)/releases/latest") else { return }
        isChecking = true
        defer { isChecking = false }

        var req = URLRequest(url: url)
        req.setValue("AeriIOS/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let token = githubToken.trimmingCharacters(in: .whitespacesAndNewlines)
        if !token.isEmpty {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        req.timeoutInterval = 12

        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200,
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tag = json["tag_name"] as? String else {
                if !silent { lastCheckedText = "Chưa tìm thấy bản Release nào trên GitHub." }
                return
            }

            let latestVer = tag.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
            let notes = (json["body"] as? String) ?? "Cải thiện hiệu năng và sửa lỗi."
            let htmlUrlStr = (json["html_url"] as? String) ?? "https://github.com/\(repo)/releases"
            let published = (json["published_at"] as? String) ?? ""
            let assets = (json["assets"] as? [[String: Any]]) ?? []
            let ipaAsset = assets.first { (($0["name"] as? String) ?? "").lowercased().hasSuffix(".ipa") }
            let ipaURL = (ipaAsset?["browser_download_url"] as? String).flatMap(URL.init(string:))

            if Self.isVersion(latestVer, newerThan: currentVersion) {
                availableUpdate = AppUpdateInfo(
                    tagName: tag,
                    version: latestVer,
                    releaseNotes: notes,
                    ipaDownloadURL: ipaURL,
                    releasePageURL: URL(string: htmlUrlStr) ?? url,
                    publishedAt: published
                )
                lastCheckedText = "Đã tìm thấy bản mới \(tag)!"
            } else {
                availableUpdate = nil
                lastCheckedText = "Bạn đang dùng bản mới nhất (v\(currentVersion))."
            }
        } catch {
            if !silent { lastCheckedText = "Không kiểm tra được cập nhật: \(error.localizedDescription)" }
        }
    }

    /// Opens SideStore / AltStore directly for 1-tap seamless update, falling back to GitHub Release IPA.
    func installUpdateNow() {
        guard let update = availableUpdate else { return }
        let app = UIApplication.shared

        if let sourceURL = sideStoreSourceURL,
           let encoded = sourceURL.absoluteString.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
           let ssURL = URL(string: "sidestore://source?url=\(encoded)"),
           app.canOpenURL(ssURL) {
            app.open(ssURL)
            return
        }

        if let ipa = update.ipaDownloadURL,
           let encoded = ipa.absoluteString.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
           let altURL = URL(string: "altstore://install?url=\(encoded)"),
           app.canOpenURL(altURL) {
            app.open(altURL)
            return
        }

        app.open(update.ipaDownloadURL ?? update.releasePageURL)
    }

    func dismissBanner() {
        availableUpdate = nil
    }

    nonisolated static func isVersion(_ a: String, newerThan b: String) -> Bool {
        let pa = a.split(separator: "-").first.map(String.init) ?? a
        let pb = b.split(separator: "-").first.map(String.init) ?? b
        let va = pa.split(separator: ".").map { Int($0) ?? 0 }
        let vb = pb.split(separator: ".").map { Int($0) ?? 0 }
        let n = max(va.count, vb.count)
        for i in 0..<n {
            let x = i < va.count ? va[i] : 0
            let y = i < vb.count ? vb[i] : 0
            if x != y { return x > y }
        }
        return false
    }
}
