import SwiftUI

@main
struct RaknetApp: App {
    @StateObject private var model = Model()
    @StateObject private var account = Account()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            Group {
                if account.step != .ready { AccountView() } else if model.token == nil { PairView() } else { ControlView() }
            }
            .environmentObject(model)
            .environmentObject(account)
            .preferredColorScheme(.dark)
            .onChange(of: phase) { p in model.setActive(p != .background) }
        }
    }
}

extension Color {
    static let bg = Color(red: 0.043, green: 0.051, blue: 0.078)
    static let card = Color(red: 0.086, green: 0.102, blue: 0.157)
    static let gold = Color(red: 1, green: 0.824, blue: 0.478)
    static let hot = Color(red: 1, green: 0.302, blue: 0.302)
    static let good = Color(red: 0.239, green: 0.863, blue: 0.518)
}

struct Logo: View {
    var body: some View {
        (Text("R").foregroundColor(.hot) + Text("aknet").foregroundColor(.white))
            .font(.system(size: 40, weight: .bold))
            .accessibilityLabel("Raknet")
    }
}
