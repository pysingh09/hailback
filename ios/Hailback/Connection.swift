import Foundation
import Network
import SwiftUI
import AuthenticationServices
import UIKit

/// Which address of the Mac the app talks to. The server lists its addresses (GET /api/endpoints: the direct
/// Wi-Fi / Tailscale ones in the order they're configured, then the public Cloudflare one); the app uses the first
/// that answers and recognises this iPhone, so Wi-Fi wins when you're home. It looks again when the network
/// changes, when the app comes back, when requests start failing, and every 30 s while on a fallback.
/// The label comes from the server ("via" in /api/sessions: how the request actually arrived).
@MainActor
final class Connection: ObservableObject {
    typealias Route = ServerAddress
    enum Status: Equatable { case unknown, ok, signIn, unreachable }

    @Published private(set) var routes: [Route] = []
    @Published private(set) var status: [String: Status] = [:]
    @Published private(set) var current: Route?
    @Published private(set) var kind = ""      // lan, tailscale, cloudflare, proxy; "" = not connected
    @Published private(set) var checking = false
    var onChange: (() -> Void)?

    private let monitor = NWPathMonitor()
    private var timer: Timer?
    private var failures = 0
    private var lastPath: String?

    var label: String {
        switch kind {
        case "lan": return "Wi-Fi"
        case "tailscale": return "Tailscale"
        case "cloudflare": return "Cloudflare"
        case "": return checking ? "Connecting…" : "Offline"
        default: return current?.name ?? "Connected"
        }
    }
    var color: Color {
        switch kind {
        case "lan": return .green
        case "tailscale": return .blue
        case "cloudflare": return .orange
        case "": return checking ? .secondary : .red
        default: return .secondary
        }
    }
    var icon: String {
        switch kind {
        case "lan": return "wifi"
        case "tailscale": return "point.3.connected.trianglepath.dotted"
        case "cloudflare": return "cloud"
        case "": return checking ? "antenna.radiowaves.left.and.right" : "wifi.slash"
        default: return "network"
        }
    }

    init() {
        if let d = UserDefaults.standard.data(forKey: "routes"), let r = try? JSONDecoder().decode([Route].self, from: d) { routes = r }
        monitor.pathUpdateHandler = { [weak self] path in
            let sig = path.status == .satisfied ? path.availableInterfaces.map { "\($0.type)" }.joined(separator: ",") : "none"
            Task { @MainActor in
                guard let self, self.lastPath != sig else { return }
                let first = self.lastPath == nil
                self.lastPath = sig
                if !first { await self.choose() }  // Wi-Fi joined or left
            }
        }
        monitor.start(queue: .global(qos: .utility))
    }

    func start() {
        Task { await choose(); await refreshRoutes() }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.current != self.routes.first || self.kind.isEmpty { await self.choose() }  // back to Wi-Fi when it's there
            }
        }
    }

    func stop() { timer?.invalidate(); timer = nil }

    func reset() {
        stop()
        routes = []; status = [:]; current = nil; kind = ""
        UserDefaults.standard.removeObject(forKey: "routes")
        HailbackAPI.shared.baseOverride = nil
    }

    /// A request failed: after two in a row, look for another address.
    func failed() {
        failures += 1
        if failures >= 2 { failures = 0; Task { await choose() } }
    }
    func succeeded() { failures = 0 }

    /// The addresses to try, best first: the server's direct ones, the paired one, then the public one.
    private var candidates: [Route] {
        var list = routes
        if let paired = UserDefaults.standard.string(forKey: "serverURL"), !list.contains(where: { $0.url == paired }) {
            let i = list.firstIndex { $0.name == "Cloudflare" || $0.name == "Public address" } ?? list.endIndex
            list.insert(Route(name: "Paired address", url: paired), at: i)
        }
        return list
    }

    /// Tries each address in order and switches to the first that works.
    func choose() async {
        guard !checking, UserDefaults.standard.string(forKey: "serverURL") != nil else { return }
        checking = true
        defer { checking = false }
        for (i, r) in candidates.enumerated() {
            guard let url = URL(string: r.url) else { continue }
            copyDeviceCookie(to: url)
            let (st, via) = await probe(url, timeout: i == 0 ? 2.5 : 8)
            status[r.url] = st
            if st == .ok {
                let changed = current != r
                current = r
                kind = via
                HailbackAPI.shared.baseOverride = url
                if changed { onChange?() }
                checkRest(after: i)
                return
            }
        }
        current = nil
        kind = ""
    }

    /// The fallbacks' state for Settings (e.g. Cloudflare needing a sign-in while you're still on Wi-Fi).
    private func checkRest(after i: Int) {
        let rest = Array(candidates.dropFirst(i + 1))
        Task {
            for r in rest {
                guard let url = URL(string: r.url) else { continue }
                copyDeviceCookie(to: url)
                status[r.url] = await probe(url, timeout: 8).0
            }
        }
    }

    /// Learns the server's addresses (GET /api/endpoints) and keeps them for next time.
    func refreshRoutes() async {
        guard let r = try? await HailbackAPI.shared.endpoints() else { return }
        var list = r.direct
        if let p = r.public, !list.contains(p) { list.append(p) }
        guard !list.isEmpty, list != routes else { return }
        routes = list
        UserDefaults.standard.set(try? JSONEncoder().encode(list), forKey: "routes")
        if current == nil || current != candidates.first { await choose() }
    }

    /// GET /api/sessions on one address without following redirects (Cloudflare Access sends a login redirect).
    private func probe(_ base: URL, timeout: TimeInterval) async -> (Status, String) {
        var req = URLRequest(url: base.appendingPathComponent("api/sessions"))
        req.timeoutInterval = timeout
        req.cachePolicy = .reloadIgnoringLocalCacheData
        do {
            let (data, resp) = try await Self.probeSession.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if code == 200 {
                let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
                let via = (j?["via"] as? [String: Any])?["kind"] as? String ?? "proxy"
                return j?["sessions"] != nil ? (.ok, via) : (.unreachable, "")
            }
            let loc = (resp as? HTTPURLResponse)?.value(forHTTPHeaderField: "Location") ?? ""
            if (300..<400).contains(code) && (loc.contains("cloudflareaccess.com") || loc.contains("/cdn-cgi/access/")) { return (.signIn, "") }
            return (code == 401 || code == 403) && base.host != URL(string: UserDefaults.standard.string(forKey: "serverURL") ?? "")?.host
                ? (.signIn, "") : (.unreachable, "")
        } catch {
            return (.unreachable, "")
        }
    }

    private static let probeSession: URLSession = {
        let c = URLSessionConfiguration.default
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.waitsForConnectivity = false
        return URLSession(configuration: c, delegate: NoRedirect(), delegateQueue: nil)
    }()

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse,
                        newRequest: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    }

    /// The pairing cookie was set for the address used to pair; the server recognises the same device on any of
    /// its addresses, so give each one the same cookie.
    private func copyDeviceCookie(to url: URL) {
        guard let host = url.host, let store = Optional(HTTPCookieStorage.shared),
              let dev = store.cookies?.first(where: { $0.name == "hb_device" }) else { return }
        if store.cookies?.contains(where: { $0.name == "hb_device" && $0.domain.trimmingCharacters(in: ["."]) == host }) == true { return }
        var props: [HTTPCookiePropertyKey: Any] = [.name: "hb_device", .value: dev.value, .domain: host, .path: "/", .secure: "TRUE"]
        if let exp = dev.expiresDate { props[.expires] = exp }
        if let c = HTTPCookie(properties: props) { store.setCookie(c) }
    }

    @Published var signInError: String?
    private var authSession: ASWebAuthenticationSession?
    private let anchor = Anchor()

    /// Cloudflare Access sign-in in Apple's sign-in sheet, which shares Safari's cookies: if you're already signed in
    /// to the dashboard in Safari it goes straight through (and Google sign-in works, unlike in an in-app web view).
    /// The server's /app/access-done hands the Access token back as hailback://access?state=…&token=…; the app keeps
    /// it as the CF_Authorization cookie for that address.
    func signIn(to base: URL) {
        signInError = nil
        let state = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        guard var c = URLComponents(url: base.appendingPathComponent("app/access-done"), resolvingAgainstBaseURL: false) else { return }
        c.queryItems = [.init(name: "state", value: state)]
        guard let url = c.url, let host = base.host else { return }
        let s = ASWebAuthenticationSession(url: url, callbackURLScheme: "hailback") { [weak self] cb, err in
            Task { @MainActor in
                guard let self else { return }
                self.authSession = nil
                if let err = err as? ASWebAuthenticationSessionError, err.code == .canceledLogin { return }
                let q = cb.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []
                guard q.first(where: { $0.name == "state" })?.value == state,
                      let token = q.first(where: { $0.name == "token" })?.value, !token.isEmpty else {
                    self.signInError = err?.localizedDescription ?? "Cloudflare didn't sign you in. Try again."
                    return
                }
                var props: [HTTPCookiePropertyKey: Any] = [.name: "CF_Authorization", .value: token, .domain: host, .path: "/", .secure: "TRUE"]
                if let exp = Self.expiry(token) { props[.expires] = exp }
                if let ck = HTTPCookie(properties: props) { HTTPCookieStorage.shared.setCookie(ck) }
                await self.choose()
            }
        }
        s.presentationContextProvider = anchor
        s.prefersEphemeralWebBrowserSession = false  // share Safari's sign-in
        authSession = s
        if !s.start() { signInError = "Couldn't open the sign-in sheet." }
    }

    /// The token's own expiry (exp claim), so the cookie lasts as long as the Access session.
    private static func expiry(_ jwt: String) -> Date? {
        let parts = jwt.split(separator: ".")
        guard parts.count == 3 else { return nil }
        var b = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        b += String(repeating: "=", count: (4 - b.count % 4) % 4)
        guard let d = Data(base64Encoded: b), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let exp = j["exp"] as? Double else { return nil }
        return Date(timeIntervalSince1970: exp)
    }

    private final class Anchor: NSObject, ASWebAuthenticationPresentationContextProviding {
        func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
            UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first ?? ASPresentationAnchor()
        }
    }
}
