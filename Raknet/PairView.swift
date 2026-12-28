import AVFoundation
import SwiftUI

struct PairView: View {
    @EnvironmentObject var model: Model
    @EnvironmentObject var account: Account
    @State private var camera = AVCaptureDevice.authorizationStatus(for: .video)
    @State private var settings = false

    var body: some View {
        VStack(spacing: 20) {
            HStack {
                Logo()
                Spacer()
                Button { settings = true } label: { Image(systemName: "gearshape").font(.title2) }
                    .accessibilityLabel("Einstellungen")
                    .tint(.gray)
            }
            ZStack {
                RoundedRectangle(cornerRadius: 20).fill(Color.card)
                if camera == .authorized {
                    Scanner { model.scanned($0) }.clipShape(RoundedRectangle(cornerRadius: 20))
                } else {
                    VStack(spacing: 12) {
                        Image(systemName: "camera").font(.largeTitle)
                        Text("Die App braucht die Kamera für den Kopplungs-Code.").multilineTextAlignment(.center)
                        Button("Kamera erlauben") {
                            if camera == .notDetermined {
                                Task { await AVCaptureDevice.requestAccess(for: .video); refresh() }
                            } else if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) }
                        }.buttonStyle(.borderedProminent).tint(.hot)
                    }.padding()
                }
                RoundedRectangle(cornerRadius: 20).stroke(ring, lineWidth: 4)
            }
            status.frame(minHeight: 130, alignment: .top)
        }
        .padding()
        .background(Color.bg.ignoresSafeArea())
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in refresh() }
        .onAppear { model.probe() }
        .alert("Einstellungen", isPresented: $settings) {
            TextField("10.42.0.1", text: $model.host).autocorrectionDisabled().textInputAutocapitalization(.never)
            Button("Fertig") {}
            Button("Konto abmelden", role: .destructive) { account.reset() }
        } message: { Text("Im WLAN „Raknet“ ist das 10.42.0.1. Angemeldet als \(account.email).") }
    }

    private func refresh() { camera = AVCaptureDevice.authorizationStatus(for: .video) }

    private var ring: Color {
        switch model.phase {
        case .scan: return .white.opacity(0.15)
        case .starting, .checking: return .gold
        case .sequence: return .good
        case .failed: return .hot
        }
    }

    @ViewBuilder private var status: some View {
        switch model.phase {
        case .scan:
            info("Code am kleinen Display scannen", "Das iPhone muss im WLAN „Raknet“ sein. Abstand etwa 15 cm.")
        case .starting:
            info("Code erkannt", "Bitte ruhig halten …")
        case .sequence:
            VStack(spacing: 10) {
                Text("Ruhig halten").font(.title2.bold())
                ProgressView(value: Double(min(model.hits, model.steps)), total: Double(model.steps)).tint(.good)
                Text("\(model.hits) von \(model.steps) Codes, nötig sind \(model.needed)").foregroundColor(.gray).monospacedDigit()
            }
        case .checking:
            info("Wird geprüft", "Einen Moment …")
        case .failed(let why):
            VStack(spacing: 12) {
                Text(why).multilineTextAlignment(.center)
                Button("Neu scannen") { model.retry() }.buttonStyle(.borderedProminent).tint(.hot)
            }
        }
    }

    private func info(_ a: String, _ b: String) -> some View {
        VStack(spacing: 6) {
            Text(a).font(.title3.bold()).multilineTextAlignment(.center)
            Text(b).foregroundColor(.gray).multilineTextAlignment(.center)
        }
    }
}
