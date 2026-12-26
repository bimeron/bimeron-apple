import BimeronSSHAuth
import SwiftUI

/// Present with sheet(item:) so replacement challenges get fresh input fields.
struct SSHAuthRequestView: View {
    let request: SSHAuthRequest
    let language: String
    let submit: (SSHAuthRequest, [String]) throws -> Void
    let finish: (SSHAuthRequest, SSHAuthForm.Outcome) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var form = SSHAuthForm()

    private func text(_ en: String, _ ru: String) -> String {
        language == "ru" ? ru : en
    }

    private var title: String {
        switch request.challenge.kind {
        case .keyPassphrase: text("SSH key passphrase", "Пароль ключа SSH")
        case .password: text("SSH authentication", "Аутентификация SSH")
        case .keyboardInteractive: text("SSH authentication", "Аутентификация SSH")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(verbatim: title).font(.headline)
            ScrollView {
                VStack(spacing: 12) {
                    ForEach(request.challenge.prompts.indices, id: \.self) { index in
                        field(index).frame(minHeight: 28)
                    }
                }
                .padding(4)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: CGFloat(min(3, request.challenge.prompts.count) * 40))
            if form.tooLarge {
                Text(verbatim: text("Shorten the answers (1024 bytes each, 16 KiB per request).",
                                    "Сократите ответы (1024 байта на ответ, 16 КиБ на запрос)."))
                    .foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button(text("Cancel", "Отмена"), action: dismissRequest)
                    .keyboardShortcut(.cancelAction)
                Button("OK", action: send)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 452)
        .disabled(form.finished)
        .onDisappear { form.cancel { finish(request, $0) } }
        .task(id: request.deadline) {
            do {
                try await Task.sleep(for: .seconds(max(0, request.deadline.timeIntervalSinceNow)))
                try Task.checkCancellation()
                dismissRequest()
            } catch {}
        }
    }

    private func field(_ index: Int) -> some View {
        let prompt = request.challenge.prompts[index]
        let fallback = request.challenge.kind == .password ? text("Password", "Пароль") : title
        let label = Text(verbatim: prompt.isEmpty ? fallback : prompt)
        return HStack {
            label
            Spacer()
            Group {
                if request.challenge.allowsEcho(at: index) {
                    TextField(text: $form.answers[index], prompt: Text(verbatim: "")) { label }
                } else {
                    SecureField(text: $form.answers[index], prompt: Text(verbatim: "")) { label }
                }
            }
            .labelsHidden()
            .privacySensitive()
            .frame(width: 125)
        }
    }

    private func send() {
        form.send(request, now: .now, submit: submit, complete: close)
    }

    private func dismissRequest() {
        form.cancel(complete: close)
    }

    private func close(_ outcome: SSHAuthForm.Outcome) {
        dismiss()
        finish(request, outcome)
    }
}

@MainActor @Observable
final class SSHAuthForm {
    enum Outcome: Equatable { case submitted, cancelled, deliveryFailed, invalidated }

    var answers = Array(repeating: "", count: 8)
    private(set) var finished = false
    private(set) var tooLarge = false

    func send(_ request: SSHAuthRequest, now: Date,
              submit: (SSHAuthRequest, [String]) throws -> Void, complete: (Outcome) -> Void) {
        guard !finished else { return }
        guard now < request.deadline else { return cancel(complete: complete) }
        do {
            try submit(request, Array(answers.prefix(request.challenge.prompts.count)))
            end(.submitted, complete)
        } catch SSHAuthError.invalidAnswers, SSHAuthError.requestTooLarge {
            tooLarge = true
        } catch SSHAuthError.replyDeliveryFailed {
            end(.deliveryFailed, complete)
        } catch {
            end(.invalidated, complete)
        }
    }

    func cancel(complete: (Outcome) -> Void) {
        end(.cancelled, complete)
    }

    private func end(_ outcome: Outcome, _ complete: (Outcome) -> Void) {
        guard !finished else { return }
        finished = true
        answers = Array(repeating: "", count: 8)
        tooLarge = false
        complete(outcome)
    }
}
