import BimeronCoreCLI
import Testing
@testable import BimeronApp

@Test(arguments: [WGDocument.Mode.v15, .plain])
func vis101WireGuardVersionConfirmation(target: WGDocument.Mode) {
    let original = [
        "Interface/Jc": "4",
        "Interface/H1": "1-4",
        "Interface/RandomTrailers": "false",
        "Peer/PersistentKeepalive": "4-8",
        "Peer/AllowedIPs": "192.0.2.0/24",
    ]
    var fields = original
    var change = WireGuardEditor.VersionChange(mode: .v31)

    change.select(target, fields: fields)
    #expect(change.pending == target)
    #expect(change.mode == .v31)
    #expect(fields == original)

    change.cancel()
    #expect(change.pending == nil)
    #expect(change.mode == .v31)
    #expect(fields == original)

    change.select(target, fields: fields)
    #expect(change.pending == target)
    change.confirm(target, fields: &fields)
    #expect(change.pending == nil)
    #expect(change.mode == target)

    var expected = original
    expected["Interface/H1"] = ""
    expected["Interface/RandomTrailers"] = ""
    expected["Peer/PersistentKeepalive"] = ""
    if target == .plain { expected["Interface/Jc"] = "" }
    #expect(fields == expected)
}
