import Foundation
import Testing
@testable import BimeronCoreCLI

private let capabilities = #"{"version":1,"capabilities":{"supported":true,"reserved":true,"document_api":1,"protocols":["wireguard","amneziawg"],"awg_versions":["1.0","1.5","2.0","3.1"],"key_operations":["public_key"],"uri_schemes":["wg"]}}"#

private func fixture(_ reply: @escaping @Sendable ([String: Any]) throws -> String) async throws -> WireGuardCLI {
    try await WireGuardCLI { data in
        let request = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(request["version"] as? Int == 1)
        if request["op"] as? String == "capabilities" { return Data(capabilities.utf8) }
        return try Data(reply(request).utf8)
    }
}

private let inspection = #""format":"wireguard","allowed_ips":{"prefixes":[],"ipv4":"none","ipv6":"none","coverage":"partial"}"#

@Test(arguments: ["", "1.0", "1.5", "2.0", "3.1"])
func wireGuardRoundTrip(version: String) async throws {
    let cli = try await fixture { request in
        let edit = request["op"] as? String == "edit"
        if edit {
            let operations = try #require(request["operations"] as? [[String: String]])
            #expect(operations == [["op":"set_field", "section":"Peer", "key":"Reserved", "value":"0, 0, 0"]])
        }
        let edited = edit || request["text"] as? String == "edited"
        let fields = edited ? #""Peer/Reserved":"0, 0, 0""# : ""
        let text = edit ? #""text":"edited","# : ""
        return #"{"version":1,\#(text)\#(inspection),"awg_version":"\#(version)","fields":{\#(fields)},"problems":[]}"#
    }
    let source = try await cli.inspect(file: Data("original".utf8))
    let edited = try await cli.edit(source, [.reserved(["0", "0", "0"])])
    let reopened = try await cli.inspect(edited.validated(for: cli.capabilities))
    #expect(reopened.version == version)
    #expect(reopened.fields["Peer/Reserved"] == "0, 0, 0")
    #expect(source.text == "original")
}

@Test func wireGuardDowngrade() throws {
    let fields = ["Interface/H1":"1-4", "Interface/H2":"12", "Interface/RandomTrailers":"false",
                  "Interface/DisableCookies":"true", "Interface/I1":"<t>", "Peer/PersistentKeepalive":"4-8"]
    let preview = WGDocument.removals(for: .v15, fields: fields)
    #expect(preview.map(\.key) == ["H1", "RandomTrailers", "DisableCookies", "PersistentKeepalive"])
    #expect(preview.allSatisfy { $0.value.isEmpty })
    #expect(WGDocument.removals(for: .v31, fields: fields).isEmpty)
    #expect(throws: WGFailure.self) { try WGEdit.reserved(["1", "", "2"]) }
    #expect(throws: WGFailure.self) { try WGEdit.reserved(["1", "256", "2"]) }
    #expect(try WGEdit.reserved(["", "", ""]).value.isEmpty)
}

@Test(arguments: ["wireguard_key_invalid", "value_required", "prefix_invalid"])
func wireGuardReject(code: String) async throws {
    let cli = try await fixture { request in
        if request["op"] as? String == "edit" {
            return #"{"version":1,"error":"request failed","text":"ignored","problems":[{"code":"option_duplicate"}]}"#
        }
        return #"{"version":1,\#(inspection),"awg_version":"","problems":[{"code":"\#(code)"}]}"#
    }
    let source = try await cli.inspect("source\r\n")
    #expect(throws: WGFailure.self) { try source.validated(for: cli.capabilities) }
    await #expect(throws: WGFailure.self) { try await cli.edit(source, [WGEdit("Peer", "AllowedIPs", "")]) }
    #expect(source.text == "source\r\n")
    #expect(source.problems.first?.code == code)
}

@Test func wireGuardCapabilities() async throws {
    let cli = try await fixture { request in
        #expect(request["op"] as? String == "public_key")
        #expect(request["private_key"] as? String == "fixture")
        return #"{"version":1,"public_key":"result"}"#
    }
    #expect(try await cli.key(.derive, privateKey: "fixture") == "result")
    await #expect(throws: WGFailure.self) { try await cli.key(.generate) }
    await #expect(throws: WGFailure.self) { try await cli.importLink("https://example.invalid") }
    #expect(!cli.capabilities.supports("4.0"))
}

@Test func wireGuardLinkToPacket() async throws {
    let cli = try await fixture { request in
        #expect(request["op"] as? String == "import_uri")
        #expect(request["uri"] as? String == "wg://fixture")
        return #"{"version":1,\#(inspection),"text":"original","name":"Demo","awg_version":"3.1","problems":[],"fields":{"Interface/PrivateKey":"fixture","Interface/Address":"10.8.0.2/32","Interface/RandomTrailers":"false","Peer/PublicKey":"peer","Peer/Endpoint":"192.0.2.1:51820","Peer/AllowedIPs":"::/0"}}"#
    }
    let source = try await cli.importLink("wg://fixture")
    let packet = try source.packetFields(for: cli.capabilities)
    #expect(source.name == "Demo")
    #expect(packet["Type"] == "wireguard")
    #expect(packet["RandomTrailers"] == "false")
    #expect(packet["DisableCookies"] == nil)
    #expect(packet["File"] == nil)
    let backend = try JSONDecoder().decode(WGCapabilities.self, from: Data(#"{"supported":true,"protocols":["wireguard"]}"#.utf8))
    #expect(throws: WGFailure.self) { try source.packetFields(for: backend) }
}

@Test(arguments: [false, true])
func wireGuardPipe(earlyClose: Bool) async throws {
    let script = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: script) }
    let body = """
    [ "$#" = 1 ] && [ "$1" = wireguard ] || exit 7
    IFS= read -r -n 100 prefix || :
    case "$prefix" in
      *capabilities*) echo '\(capabilities)' ;;
      *)
        if [ "\(earlyClose)" = true ]; then
          exec 0<&-
          echo private-fixture >&2
          exit 9
        fi
        /bin/dd if=/dev/zero bs=1024 count=128 >&2 2>/dev/null
        remaining=$(/usr/bin/wc -c)
        [ "$remaining" -gt 500000 ] || exit 8
        echo '{"version":1,"format":"wireguard"}' ;;
    esac
    """
    try body.write(to: script, atomically: true, encoding: .utf8)
    let cli = try await CoreCLI(testShellScript: script, timeout: .seconds(4)).wireGuard()
    let text = String(repeating: "x", count: 600_000)
    if earlyClose {
        do {
            _ = try await cli.isWireGuard(text)
            Issue.record("Expected transport failure")
        } catch WGFailure.transport {}
    } else {
        #expect(try await cli.isWireGuard(text))
    }
}

@Test func wireGuardKeyPair() async throws {
    let cli = try await WireGuardCLI { data in
        let request = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        switch request["op"] as? String {
        case "capabilities":
            return Data(capabilities.replacingOccurrences(of: "public_key", with: "generate_keypair").utf8)
        case "generate_keypair":
            return Data(#"{"version":1,"private_key":"private-fixture","public_key":"public-fixture"}"#.utf8)
        default:
            Issue.record("Unexpected key operation")
            return Data()
        }
    }
    let pair = try await cli.generateKeyPair()
    #expect(pair.privateKey == "private-fixture")
    #expect(pair.publicKey == "public-fixture")
}

@Test func wireGuardLargePipeReply() async throws {
    let script = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: script) }
    try """
    /bin/cat >/dev/null
    /bin/dd if=/dev/zero bs=1024 count=1050 2>/dev/null | /usr/bin/tr '\\000' ' '
    echo '\(capabilities)'
    """.write(to: script, atomically: true, encoding: .utf8)
    let cli = try await CoreCLI(testShellScript: script, timeout: .seconds(4)).wireGuard()
    #expect(cli.capabilities.documentApi == 1)
}
