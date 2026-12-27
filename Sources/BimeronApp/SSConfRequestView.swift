import BimeronSSHAuth
import SwiftUI

struct SSConfRequestView: View {
    let request: SSConfRequest
    let language: String
    let decide: (SSConfRequest, Bool) -> Void
    @State private var finished = false

    private var russian: Bool { language == "ru" }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(russian ? "SSConf меняет адресата" : "SSConf is changing destinations")
                .font(.headline)
            Text(russian ? "Разрешить этот переход только для текущей попытки?" :
                    "Allow this redirect for this connection attempt only?")
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: request.redirect.from)
                Image(systemName: "arrow.down").accessibilityHidden(true)
                Text(verbatim: request.redirect.to).bold()
            }
            .font(.body.monospaced())
            .environment(\.layoutDirection, .leftToRight)
            .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button(russian ? "Отказать" : "Decline") { finish(false) }
                    .keyboardShortcut(.cancelAction)
                Button(russian ? "Разрешить один раз" : "Allow once") { finish(true) }
            }
        }
        .padding(20)
        .frame(width: 452)
        .onDisappear { finish(false) }
        .task(id: request.deadline) {
            do {
                try await Task.sleep(for: .seconds(max(0, request.deadline.timeIntervalSinceNow)))
                try Task.checkCancellation()
                finish(false)
            } catch {}
        }
    }

    private func finish(_ approved: Bool) {
        guard !finished else { return }
        finished = true
        decide(request, approved && Date.now < request.deadline)
    }
}
