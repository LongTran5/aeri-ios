import SwiftUI
import WebKit

/// Native WKWebView Google Sign-In sheet.
/// Never sees the user's password; captures the YouTube Music session cookies into iOS Keychain.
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
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
                guard let self, !self.captured else { return }
                let ytCookies = cookies.filter { c in
                    c.domain.lowercased().contains("youtube.com") || c.domain.lowercased().contains("google.com")
                }
                let sapisid = ytCookies.first(where: { $0.name == "__Secure-3PAPISID" || $0.name == "SAPISID" })?.value
                guard let sapisid, !sapisid.isEmpty else { return }

                let header = ytCookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
                self.captured = true
                let session = YouTubeAuthSession(cookieHeader: header, sapisid: sapisid, accountName: "Tài khoản Google")
                DispatchQueue.main.async {
                    self.onCaptured(session)
                }
            }
        }
    }
}
