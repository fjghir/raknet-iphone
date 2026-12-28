import SwiftUI

struct Countdown: Decodable, Equatable { let port: Int; let left: Int }

struct CentralState: Decodable {
    let mega: Bool
    let estop: Bool
    let block: String
    let fired: Int
    let locks: [Int]
    let waiting: [Int]
    let countdown: Countdown?
    let note: String
    let version: String
}

struct ApiError: LocalizedError {
    let status: Int
    let text: String
    var errorDescription: String? { text }
}

enum PairPhase: Equatable {
    case scan, starting, sequence, checking
    case failed(String)
}

@MainActor
final class Model: ObservableObject {
    @AppStorage("host") var host = "10.42.0.1"
    @Published var token: String?
    @Published var state: CentralState?
    @Published var online = false
    @Published var phase: PairPhase = .scan
    @Published var hits = 0
    @Published var needed = 12
    @Published var steps = 15
    @Published var message = ""

    private var session: String?
    private var seen = Set<String>()
    private var poll: Task<Void, Never>?
    private var finish: Task<Void, Never>?
    private var active = true

    private let net: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 2
        c.allowsCellularAccess = false          // nur übers WLAN, nie über Mobilfunk
        c.waitsForConnectivity = false
        return URLSession(configuration: c)
    }()

    init() {
        #if DEBUG
        // Nur für die Bildschirmfotos im Bau-Test
        if ProcessInfo.processInfo.arguments.contains("-demo") {
            token = "demo"; online = true; active = false
            state = CentralState(mega: true, estop: false, block: "", fired: 2, locks: [0, 3, 0, 0, 0, 0, 0, 0],
                                 waiting: [], countdown: nil, note: "", version: "2.2")
        }
        #endif
    }

    // MARK: Netzwerk

    private func call(_ path: String, _ body: [String: Any]? = nil) async throws -> Data {
        guard let url = URL(string: "http://\(host)\(path)") else { throw ApiError(status: 0, text: "Adresse ist ungültig") }
        var r = URLRequest(url: url)
        if let t = token { r.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization") }
        if let b = body {
            r.httpMethod = "POST"
            r.httpBody = try JSONSerialization.data(withJSONObject: b)
        }
        let (data, resp) = try await net.data(for: r)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code != 200 {
            let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            throw ApiError(status: code, text: obj?["error"] as? String ?? "Fehler \(code)")
        }
        return data
    }

    private func object(_ d: Data) -> [String: Any] {
        ((try? JSONSerialization.jsonObject(with: d)) as? [String: Any]) ?? [:]
    }

    private func explain(_ e: Error) -> String {
        (e as? ApiError)?.text ?? "Zentrale nicht erreichbar. Ist das iPhone im WLAN „Raknet“?"
    }

    // MARK: Kopplung

    /// Löst die iOS-Frage nach dem lokalen Netzwerk schon vor dem Scannen aus.
    func probe() { Task { _ = try? await call("/api/info") } }

    func scanned(_ code: String) {
        guard token == nil, code.count == 13 else { return }
        if code.hasPrefix("R"), phase == .scan {
            start(code)
        } else if code.hasPrefix("S"), phase == .sequence, let s = session, seen.insert(code).inserted {
            Task {
                if let d = try? await call("/api/pair/step", ["session": s, "code": code]),
                   let h = object(d)["hits"] as? Int { hits = max(hits, h) }
            }
        }
    }

    private func start(_ code: String) {
        phase = .starting
        hits = 0
        seen = []
        finish = Task {
            do {
                let d = object(try await call("/api/pair/start", ["code": code, "name": UIDevice.current.name]))
                session = d["session"] as? String
                needed = d["needed"] as? Int ?? 12
                steps = d["steps"] as? Int ?? 15
                phase = .sequence
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                let sec = d["seconds"] as? Double ?? 5.6
                try await Task.sleep(nanoseconds: UInt64((sec + 0.5) * 1_000_000_000))
                phase = .checking
                let r = object(try await call("/api/pair/finish", ["session": session ?? ""]))
                guard let t = r["token"] as? String else { throw ApiError(status: 0, text: "Aktivierung fehlgeschlagen") }
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                session = nil
                phase = .scan
                state = nil
                token = t
                startPolling()
            } catch is CancellationError {
                phase = .scan
            } catch {
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                session = nil
                phase = .failed(explain(error))
            }
        }
    }

    func retry() { phase = .scan }

    // MARK: Zentrale

    func setActive(_ on: Bool) {
        active = on
        if on { startPolling() } else {
            // App im Hintergrund: Die Zentrale bricht einen Countdown nach 2 s ohne iPhone ab.
            poll?.cancel()
            poll = nil
            finish?.cancel()
        }
    }

    private func startPolling() {
        guard token != nil, token != "demo", active, poll == nil else { return }
        poll = Task { [weak self] in
            var misses = 0
            while !Task.isCancelled {
                guard let self else { return }
                do {
                    let d = try await self.call("/api/app/state")
                    self.state = try JSONDecoder().decode(CentralState.self, from: d)
                    self.online = true
                    misses = 0
                } catch let e as ApiError where e.status == 401 {
                    self.disconnect("Bitte die App neu aktivieren")
                    return
                } catch {
                    misses += 1
                    if misses >= 2 { self.online = false }
                }
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
        }
    }

    private func disconnect(_ why: String) {
        poll?.cancel()
        poll = nil
        token = nil
        state = nil
        online = false
        phase = .failed(why)
    }

    func fire(_ port: Int, seconds: Int) {
        Task {
            do { _ = try await call("/api/app/fire", ["port": port, "seconds": seconds]) } catch { show(explain(error)) }
        }
    }

    func abort() {
        Task {
            // mehrmals versuchen: Abbrechen ist wichtiger als alles andere
            for _ in 0..<4 {
                if (try? await call("/api/app/abort", [:])) != nil { return }
            }
            show("Abbruch nicht bestätigt! Not-Aus drücken!")
        }
    }

    func logout() {
        Task {
            _ = try? await call("/api/app/logout", [:])
            disconnect("Abgemeldet")
        }
    }

    private func show(_ t: String) {
        message = t
        UINotificationFeedbackGenerator().notificationOccurred(.error)
        Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if message == t { message = "" }
        }
    }
}
