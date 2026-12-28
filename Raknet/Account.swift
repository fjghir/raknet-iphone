import CryptoKit
import Foundation
import Security
import SwiftUI
import WebKit

/// Prüft das Zertifikat von mfa.vantalia.de: entweder offiziell gültig oder genau das bekannte eigene.
final class ServerTrust: NSObject, URLSessionDelegate {
    static let shared = ServerTrust()
    static let host = "mfa.vantalia.de"
    static let base = URL(string: "https://mfa.vantalia.de:8163/")!
    /// SHA-256 des selbst erstellten Zertifikats (öffentlich, kein Geheimnis)
    private static let known: Set<String> = ["f02a4897467cdc4c8331ee7b9f4d5c890c5910ae839345718b863d54d847d356"]

    static func decide(_ c: URLAuthenticationChallenge) -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        guard c.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = c.protectionSpace.serverTrust else { return (.performDefaultHandling, nil) }
        if c.protectionSpace.host == host,
           let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first {
            let sum = SHA256.hash(data: SecCertificateCopyData(leaf) as Data).map { String(format: "%02x", $0) }.joined()
            if known.contains(sum) { return (.useCredential, URLCredential(trust: trust)) }
        }
        return (.performDefaultHandling, nil)
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let (d, c) = Self.decide(challenge)
        completionHandler(d, c)
    }
}

/// Kleiner Speicher im Schlüsselbund, nur auf diesem Gerät.
enum Vault {
    private static func query(_ k: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "de.raknet.konto", kSecAttrAccount: k]
    }
    static func get(_ k: String) -> String? {
        var q = query(k), out: CFTypeRef?
        q[kSecReturnData] = true
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    static func set(_ k: String, _ v: String?) {
        SecItemDelete(query(k) as CFDictionary)
        guard let v else { return }
        var q = query(k)
        q[kSecValueData] = Data(v.utf8)
        q[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        SecItemAdd(q as CFDictionary, nil)
    }
}

enum AccountStep { case email, code, mfa, ready }

@MainActor
final class Account: ObservableObject {
    @Published var step: AccountStep
    @Published var email = Vault.get("email") ?? ""
    @Published var needTotp = false
    @Published var busy = false
    @Published var error = ""
    @Published var setupURL: URL?

    private var token = Vault.get("token")
    private let net: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 15
        return URLSession(configuration: c, delegate: ServerTrust.shared, delegateQueue: nil)
    }()

    init() {
        // Nach der Einrichtung braucht die App kein Internet mehr (im WLAN „Raknet“ gibt es keins).
        step = Vault.get("token") == nil ? .email : (Vault.get("ready") == "1" ? .ready : .mfa)
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-demo") { step = .ready }
        if ProcessInfo.processInfo.arguments.contains("-demo-mfa") { step = .mfa; email = "max@example.com" }
        #endif
    }

    private func call(_ name: String, _ body: [String: Any]?) async throws -> [String: Any] {
        var r = URLRequest(url: ServerTrust.base.appendingPathComponent("api/\(name)"))
        if let t = token { r.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization") }
        if let b = body {
            r.httpMethod = "POST"
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try JSONSerialization.data(withJSONObject: b)
        }
        let (data, resp) = try await net.data(for: r)
        let obj = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any]) ?? [:]
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200, !obj.isEmpty else { throw ApiError(status: code, text: obj["error"] as? String ?? "Der Dienst antwortet nicht richtig (\(code)).") }
        return obj
    }

    private func run(_ work: @escaping () async throws -> Void) {
        guard !busy else { return }
        busy = true
        error = ""
        Task {
            do { try await work() } catch let e as ApiError {
                error = e.text
                if e.status == 401 { reset() }
            } catch { self.error = "mfa.vantalia.de ist nicht erreichbar. Für die Einrichtung brauchst du Internet, also nicht das WLAN „Raknet“." }
            busy = false
        }
    }

    func requestCode() {
        run { [self] in
            email = email.trimmingCharacters(in: .whitespaces).lowercased()
            _ = try await call("start", ["email": email])
            needTotp = false
            step = .code
        }
    }

    func confirm(code: String, totp: String) {
        run { [self] in
            let r = try await call("confirm", ["email": email, "code": code, "totp": totp, "device": true])
            if r["needTotp"] as? Bool == true { needTotp = true; return }
            guard let t = r["token"] as? String else { throw ApiError(status: 0, text: "Anmeldung fehlgeschlagen.") }
            token = t
            Vault.set("token", t)
            Vault.set("email", email)
            finish(r["mfa"] as? Bool == true)
        }
    }

    func openSetup() {
        run { [self] in
            let r = try await call("ticket", [:])
            guard let t = r["ticket"] as? String else { return }
            setupURL = URL(string: ServerTrust.base.absoluteString + "#t=" + t)
        }
    }

    func check(quiet: Bool = false) {
        guard token != nil else { return }
        run { [self] in
            let done = try await call("me", nil)["mfa"] as? Bool == true
            finish(done)
            if !done, !quiet { error = "MFA ist noch nicht eingerichtet." }
        }
    }

    private func finish(_ mfa: Bool) {
        Vault.set("ready", mfa ? "1" : nil)
        step = mfa ? .ready : .mfa
    }

    func reset() {
        for k in ["token", "ready"] { Vault.set(k, nil) }
        token = nil
        needTotp = false
        step = .email
    }
}

struct AccountView: View {
    @EnvironmentObject var account: Account
    @State private var code = ""
    @State private var totp = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Logo()
                content
                if !account.error.isEmpty { Text(account.error).foregroundColor(.hot) }
                if account.busy { ProgressView().frame(maxWidth: .infinity) }
            }.padding()
        }
        .background(Color.bg.ignoresSafeArea())
        .sheet(item: $account.setupURL, onDismiss: { account.check(quiet: true) }) { SetupPage(url: $0) }
    }

    @ViewBuilder private var content: some View {
        switch account.step {
        case .email, .ready:
            head("Konto einrichten", "Gib deine E-Mail-Adresse ein. Du bekommst einen Code von login@mfa.vantalia.de. Dafür brauchst du Internet.")
            field("E-Mail", $account.email).keyboardType(.emailAddress).textContentType(.emailAddress)
            button("Code senden", account.email.isEmpty) { code = ""; totp = ""; account.requestCode() }
        case .code:
            head("Code eingeben", "Wir haben einen 6-stelligen Code an \(account.email) geschickt.")
            field("Code aus der Mail", $code).keyboardType(.numberPad).textContentType(.oneTimeCode)
            if account.needTotp {
                Text("Für dieses Konto ist MFA schon aktiv. Gib auch den Code aus deiner Authenticator-App oder einen Notfall-Code ein.").foregroundColor(.gray)
                field("Code aus der Authenticator-App", $totp)
            }
            button("Weiter", code.count < 6 || (account.needTotp && totp.count < 6)) { account.confirm(code: code, totp: totp) }
            Button("Andere E-Mail") { account.reset() }.tint(.gray).frame(maxWidth: .infinity)
        case .mfa:
            head("MFA einrichten", "Verbinde jetzt eine Authenticator-App mit \(account.email), zum Beispiel Microsoft Authenticator.")
            button("mfa.vantalia.de öffnen", false) { account.openSetup() }
            Button("Ich habe es eingerichtet") { account.check() }.tint(.gold).frame(maxWidth: .infinity)
            Button("Abmelden") { account.reset() }.tint(.gray).frame(maxWidth: .infinity)
        }
    }

    private func head(_ a: String, _ b: String) -> some View {
        VStack(alignment: .leading, spacing: 8) { Text(a).font(.title2.bold()); Text(b).foregroundColor(.gray) }
    }

    private func field(_ label: String, _ text: Binding<String>) -> some View {
        TextField(label, text: text).autocorrectionDisabled().textInputAutocapitalization(.never)
            .padding(14).background(Color.card, in: RoundedRectangle(cornerRadius: 12))
    }

    private func button(_ t: String, _ off: Bool, _ go: @escaping () -> Void) -> some View {
        Button(action: go) { Text(t).font(.headline).frame(maxWidth: .infinity).padding(.vertical, 8) }
            .buttonStyle(.borderedProminent).tint(.hot).disabled(off || account.busy)
    }
}

extension URL: @retroactive Identifiable { public var id: String { absoluteString } }

/// Zeigt mfa.vantalia.de in der App. Links zur Authenticator-App (otpauth://) öffnet iOS.
struct SetupPage: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            WebPage(url: url).ignoresSafeArea(edges: .bottom)
                .navigationTitle("mfa.vantalia.de").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Fertig") { dismiss() } }
        }.interactiveDismissDisabled()
    }
}

struct WebPage: UIViewRepresentable {
    let url: URL
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> WKWebView {
        let c = WKWebViewConfiguration()
        c.websiteDataStore = .nonPersistent()
        let v = WKWebView(frame: .zero, configuration: c)
        v.navigationDelegate = context.coordinator
        v.load(URLRequest(url: url))
        return v
    }
    func updateUIView(_ v: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        func webView(_ w: WKWebView, didReceive challenge: URLAuthenticationChallenge,
                     completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            let (d, c) = ServerTrust.decide(challenge)
            completionHandler(d, c)
        }
        func webView(_ w: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let u = action.request.url else { return decisionHandler(.cancel) }
            if u.scheme == "otpauth" { UIApplication.shared.open(u); return decisionHandler(.cancel) }
            decisionHandler(u.host == ServerTrust.host ? .allow : .cancel)
        }
    }
}
