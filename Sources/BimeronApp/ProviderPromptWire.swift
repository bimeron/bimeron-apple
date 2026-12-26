import BimeronSSHAuth
import Foundation

/// Prompt encoding and decoding are bound to a verified owner outside JSON.
@MainActor
struct ProviderPromptWire {
    let scope: SSHAuthScope
    let read: () throws -> Data
    let send: (Data) -> Bool
    let cancel: () -> Void

    private static let maximumPendingBytes = 16 * 1024
    private static let maximumReplyBytes = 4096

    enum Failure: Error, Equatable { case invalidSnapshot, unavailable }

    func makePresentation() -> ProviderPromptPresentation {
        let flow = ProviderPromptPresentation(transport: .init(
            ssh: { scope, id, answers in
                submit(scope: scope, id: id, answers: answers)
            }, approve: { scope, hop in
                submit(scope: scope, id: hop.id, approve: Origins(From: hop.from, To: hop.to))
            }, decline: { scope, id in
                guard scope == self.scope else { return }
                if !submit(scope: scope, id: id.wireChallengeID, decline: true) { cancel() }
            }, cancelAfterFailedDelivery: { scope, _ in
                if scope == self.scope { cancel() }
            }))
        flow.setScope(scope)
        return flow
    }

    func poll(_ flow: ProviderPromptPresentation, guiAvailable: Bool,
              now: () -> Date = { .now }) throws {
        let started = now()
        do {
            let bytes: Data
            do { bytes = try read() } catch { throw Failure.unavailable }
            let snapshot = try decode(bytes)
            try flow.observe(snapshot?.prompt, scope: scope, remainingMS: snapshot?.remainingMS ?? 0,
                             pollStarted: started, now: now(), guiAvailable: guiAvailable)
        } catch {
            if flow.invalidateScope(scope) { cancel() }
            throw error
        }
    }

    func decode(_ bytes: Data) throws -> (prompt: ProviderPrompt, remainingMS: Int64)? {
        guard bytes.count <= Self.maximumPendingBytes, String(data: bytes, encoding: .utf8) != nil else {
            throw Failure.invalidSnapshot
        }
        do {
            guard let snapshot = try JSONDecoder().decode(Snapshot?.self, from: bytes) else { return nil }
            guard snapshot.Instance == scope.instance, snapshot.Session == scope.session,
                  snapshot.Attempt == scope.attempt.uuidString,
                  (1...120_000).contains(snapshot.RemainingMS) else { throw Failure.invalidSnapshot }
            let prompt: ProviderPrompt
            switch (snapshot.SSH, snapshot.Redirect) {
            case (.some(let ssh), nil):
                prompt = .ssh(try SSHAuthChallenge(id: snapshot.ID, kind: ssh.Kind,
                                                  prompts: ssh.Prompts, echo: ssh.Echo))
            case (nil, .some(let hop)):
                prompt = .redirect(try SSConfRedirect(id: snapshot.ID, from: hop.From, to: hop.To))
            default:
                throw Failure.invalidSnapshot
            }
            return (prompt, snapshot.RemainingMS)
        } catch {
            throw Failure.invalidSnapshot
        }
    }

    private func submit(scope: SSHAuthScope, id: String, answers: [String]? = nil,
                        approve: Origins? = nil, decline: Bool? = nil) -> Bool {
        guard scope == self.scope,
              let bytes = try? JSONEncoder().encode(Reply(Instance: scope.instance, Session: scope.session,
                                                         Attempt: scope.attempt.uuidString, ID: id,
                                                         Answers: answers, Approve: approve, Decline: decline)),
              bytes.count <= Self.maximumReplyBytes else { return false }
        return send(bytes)
    }

    private struct Origins: Codable { let From: String; let To: String }
    private struct Question: Decodable { let Kind: String; let Prompts: [String]; let Echo: [Bool] }
    private struct Snapshot: Decodable {
        let Instance: String
        let Session: String
        let Attempt: String
        let ID: String
        let RemainingMS: Int64
        let SSH: Question?
        let Redirect: Origins?
    }
    private struct Reply: Encodable {
        let Instance: String
        let Session: String
        let Attempt: String
        let ID: String
        let Answers: [String]?
        let Approve: Origins?
        let Decline: Bool?
    }
}
