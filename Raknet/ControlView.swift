import SwiftUI

struct ControlView: View {
    @EnvironmentObject var model: Model
    @AppStorage("seconds") private var seconds = 5

    private var st: CentralState? { model.state }
    private var blocked: Bool { !model.online || st == nil || st?.block != "" || st?.countdown != nil }

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Logo()
                Spacer()
                Button("Trennen") { model.logout() }.tint(.gray)
            }
            banner
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible())], spacing: 12) {
                ForEach(0..<8, id: \.self) { i in port(i) }
            }
            Spacer(minLength: 0)
            Picker("Countdown", selection: $seconds) {
                Text("3 s").tag(3); Text("5 s").tag(5); Text("10 s").tag(10)
            }
            .pickerStyle(.segmented)
            Text("\(st?.fired ?? 0) gezündet").font(.footnote).foregroundColor(.gray).monospacedDigit()
        }
        .padding()
        .background(Color.bg.ignoresSafeArea())
        .overlay { if let c = st?.countdown { countdown(c) } }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
    }

    private var banner: some View {
        let note = model.message.isEmpty ? (st?.note ?? "") : model.message
        let (text, color): (String, Color) =
            !model.online ? ("Keine Verbindung zur Zentrale", .hot)
            : st?.estop == true ? ("NOT-AUS AKTIV", .hot)
            : st?.block.isEmpty == false ? (st!.block, .hot)
            : !note.isEmpty ? (note, .orange)
            : ("Bereit", .good)
        return Text(text).font(.headline).foregroundColor(color)
            .frame(maxWidth: .infinity).padding(.vertical, 12)
            .background(color.opacity(0.15), in: RoundedRectangle(cornerRadius: 12))
    }

    private func port(_ i: Int) -> some View {
        let lock = (st?.locks.indices.contains(i) == true) ? st!.locks[i] : 0
        let off = blocked || lock > 0
        return Button { model.fire(i, seconds: seconds) } label: {
            VStack(spacing: 2) {
                Text("\(i + 1)").font(.system(size: 34, weight: .heavy))
                Text(lock > 0 ? "gesperrt \(lock) s" : "Zünder").font(.caption)
            }
            .frame(maxWidth: .infinity, minHeight: 92)
            .foregroundColor(.white.opacity(off ? 0.4 : 1))
            .background(off ? Color.card : Color(red: 0.8, green: 0.16, blue: 0.16), in: RoundedRectangle(cornerRadius: 16))
        }
        .disabled(off)
        .accessibilityLabel("Zünder \(i + 1)\(lock > 0 ? ", gesperrt" : "")")
    }

    private func countdown(_ c: Countdown) -> some View {
        VStack(spacing: 24) {
            Text("Zünder \(c.port + 1)").font(.title.bold())
            Text("\(c.left)").font(.system(size: 160, weight: .heavy)).foregroundColor(.hot).monospacedDigit()
            if !model.online { Text("Verbindung weg! Not-Aus drücken!").font(.headline).foregroundColor(.gold) }
            Button { model.abort() } label: {
                Text("ABBRUCH").font(.title.bold()).foregroundColor(.red)
                    .frame(maxWidth: .infinity, minHeight: 110)
                    .background(.white, in: RoundedRectangle(cornerRadius: 20))
            }
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.bg.opacity(0.97).ignoresSafeArea())
    }
}
