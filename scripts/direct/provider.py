"""Adapt only the archived ae9ce84c system provider, never the source repository."""
from pathlib import Path


def adapt(checkout):
    provider = checkout / 'apple/PacketTunnel/PacketTunnelProvider.swift'
    source = provider.read_text()
    edits = {
        '                let profile: Data': '''                guard let token = options?["ack_token"] as? Data,
                      let uuid = UUID(uuidString: id) else { throw self.failure(9) }
                let store = try SystemAckStore(profile: uuid, token: token)
                self.stopSession = StopSession(store: store)
                let profile: Data''',
        '        #if BIMERON_PROMPT_FIXTURE\n        if routePromptFixture': '''        let prefix = Data("ack-v1:".utf8)
        if messageData.starts(with: prefix) {
            guard messageData.count == prefix.count + 32,
                  let config = protocolConfiguration as? NETunnelProviderProtocol,
                  let id = config.providerConfiguration?["profile_id"] as? String,
                  let uuid = UUID(uuidString: id) else { completionHandler?(nil); return }
            lifecycle.async {
                let store = try? SystemAckStore(profile: uuid, token: Data(messageData.suffix(32)))
                completionHandler?(try? store?.read())
            }
            return
        }
        #if BIMERON_PROMPT_FIXTURE
        if routePromptFixture''',
    }
    for old, new in edits.items():
        if source.count(old) != 1:
            raise ValueError('Unexpected packet provider source')
        source = source.replace(old, new)
    provider.write_text(source + '\n' + Path(__file__).with_name('SystemAckStore.swift').read_text())
