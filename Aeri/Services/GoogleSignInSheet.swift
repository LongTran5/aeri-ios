import SwiftUI
import WebKit

/// Native WKWebView Google Sign-In sheet matching Aeri Desktop & Mobile:
/// Never reads passwords; captures all YouTube Music auth cookies (`SAPISID`, `__Secure-1PAPISID`,
/// `__Secure-3PAPISID`) plus `ytcfg` (`DATASYNC_ID` / Brand Account `pageId`, `SESSION_INDEX`, `VISITOR_DATA`).
struct GoogleSignInSheet: View {
    @Environment(\.dismiss) private var dismiss
    let onSignedIn: (YouTubeAuthSession) -> Void

    var body: some View {
        NavigationStack {
            GoogleSignInWebView { session in
                onSignedIn(session)
                dismiss()
            }
            .navigationTitle("Đăng nhập Google")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Đóng") { dismiss() }
                }
            }
        }
    }
}

private struct GoogleSignInWebView: UIViewRepresentable {
    let onCaptured: (YouTubeAuthSession) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onCaptured: onCaptured)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_3 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.3 Mobile/15E148 Safari/604.1"
        if let url = URL(string: "https://accounts.google.com/ServiceLogin?service=youtube&continue=https%3A%2F%2Fmusic.youtube.com%2F") {
            webView.load(URLRequest(url: url))
        }
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        let onCaptured: (YouTubeAuthSession) -> Void
        private var captured = false

        init(onCaptured: @escaping (YouTubeAuthSession) -> Void) {
            self.onCaptured = onCaptured
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard !captured, let host = webView.url?.host?.lowercased(), host.contains("music.youtube.com") else {
                return
            }
            // Give music.youtube.com a brief beat to populate ytcfg & cookies after OAuth redirect
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self, weak webView] in
                guard let self, let webView, !self.captured else { return }
                self.extractSession(from: webView)
            }
        }

        private func extractSession(from webView: WKWebView) {
            let js = """
            (function() {
                try {
                    var cfg = (window.ytcfg && window.ytcfg.data_) ? window.ytcfg.data_ : {};
                    return JSON.stringify({
                        datasyncId: cfg.DATASYNC_ID || "",
                        sessionIndex: String(cfg.SESSION_INDEX || "0"),
                        visitorData: cfg.VISITOR_DATA || "",
                        delegatedId: cfg.DELEGATED_SESSION_ID || ""
                    });
                } catch (e) { return "{}"; }
            })();
            """

            webView.evaluateJavaScript(js) { [weak self, weak webView] result, _ in
                guard let self, let webView, !self.captured else { return }

                var datasyncId = ""
                var sessionIndex = 0
                var visitorData: String? = nil
                var delegatedId: String? = nil

                if let jsonStr = result as? String,
                   let data = jsonStr.data(using: .utf8),
                   let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    datasyncId = (obj["datasyncId"] as? String) ?? ""
                    if let idxStr = obj["sessionIndex"] as? String, let idx = Int(idxStr) {
                        sessionIndex = idx
                    }
                    if let v = obj["visitorData"] as? String, !v.isEmpty { visitorData = v }
                    if let d = obj["delegatedId"] as? String, !d.isEmpty { delegatedId = d }
                }

                // Parse Brand Account pageId from DATASYNC_ID ("<page>||<user>" for brand channel, "<user>||" for personal)
                var pageId: String? = delegatedId
                if pageId == nil, let sep = datasyncId.range(of: "||") {
                    let page = String(datasyncId[..<sep.lowerBound])
                    let user = String(datasyncId[sep.upperBound...])
                    if !page.isEmpty && !user.isEmpty {
                        pageId = page
                    }
                }

                webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
                    guard let self, !self.captured else { return }
                    let ytCookies = cookies.filter { c in
                        let d = c.domain.lowercased()
                        return d.contains("youtube.com") || d.contains("google.com")
                    }

                    // Deduplicate cookies by name, preferring .youtube.com over .google.com
                    var cookieMap: [String: String] = [:]
                    for c in ytCookies where !c.value.isEmpty {
                        let isYT = c.domain.lowercased().contains("youtube.com")
                        if cookieMap[c.name] == nil || isYT {
                            cookieMap[c.name] = c.value
                        }
                    }

                    let sap0 = cookieMap["SAPISID"]
                    let sap1 = cookieMap["__Secure-1PAPISID"]
                    let sap3 = cookieMap["__Secure-3PAPISID"]
                    guard let primarySap = sap0 ?? sap1 ?? sap3, !primarySap.isEmpty else { return }

                    let header = cookieMap.map { "\($0.key)=\($0.value)" }.joined(separator: "; ")
                    self.captured = true

                    let session = YouTubeAuthSession(
                        cookieHeader: header,
                        sapisid: primarySap,
                        sapisid1P: sap1,
                        sapisid3P: sap3,
                        sessionIndex: sessionIndex,
                        pageId: pageId,
                        visitorData: visitorData,
                        accountName: nil,
                        avatarURL: nil
                    )
                    DispatchQueue.main.async {
                        self.onCaptured(session)
                    }
                }
            }
        }
    }
}
