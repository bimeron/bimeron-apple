import BimeronModel
import Foundation
import Testing
@testable import BimeronApp

@Test func httpsRequiresExplicitPurposeForEachInput() {
    var draft = AddProfileDraft()
    draft.input = "https://example.invalid/list#Atlas"
    #expect(draft.needsPurpose)
    #expect(!draft.showsName)
    #expect(!draft.canSave)
    draft.purpose = .subscription
    #expect(!draft.canSave)
    #expect(draft.problem != nil)
    draft.purpose = .proxy
    #expect(draft.showsName)
    #expect(draft.name == "Atlas")
    #expect(draft.canSave)
    draft.input = "HTTPS://example.invalid/another#New"
    #expect(draft.purpose == .undecided)
    #expect(!draft.canSave)
}

@Test func cancelledFileSelectionPreservesDraftAndPurpose() {
    var draft = AddProfileDraft()
    draft.input = "https://example.invalid#Atlas"
    draft.purpose = .proxy
    draft.chooseFile(nil)
    #expect(draft.input == "https://example.invalid#Atlas")
    #expect(draft.purpose == .proxy)
    #expect(draft.name == "Atlas")
    draft.chooseFile(URL(fileURLWithPath: "/tmp/example profile.conf"))
    #expect(draft.isFile && draft.canSave)
    #expect(!draft.showsName)
}

@Test(arguments: ["invalid", "file://example.invalid/tmp/example.json", "/tmp/example.txt"])
func unsupportedInputCannotSave(_ input: String) {
    var draft = AddProfileDraft()
    draft.input = input
    #expect(!draft.canSave)
    #expect(draft.problem != nil)
    #expect(draft.input == input)
}

@Test func draftChecksEncodedDocumentSizeAndPreservesManualName() {
    var draft = AddProfileDraft()
    draft.name = "Manual"
    draft.nameEdited = true
    draft.input = "ss://" + String(repeating: "é", count: ConfigDocument.sizeLimit / 2 - 3)
    #expect(draft.isLink)
    #expect(!draft.canSave)
    #expect(draft.problem != nil)
    draft.input = "socks5://example.invalid:1080"
    #expect(draft.name == "Manual")
    #expect(draft.canSave)
}

@Test(arguments: ["wg://fixture@example.invalid:51820", "[Interface]\n[Peer]\n"])
func wireGuardDraftEnablesCoreValidation(_ input: String) {
    var draft = AddProfileDraft()
    draft.input = input
    #expect(draft.isWireGuardInput)
    #expect(draft.canSave)
    #expect(!draft.needsPurpose)
}

@Test(arguments: ["\n", "\r\n", " \n\t"])
func trailingWhitespacePreservesAccessLinkClassification(_ suffix: String) {
    var draft = AddProfileDraft()
    draft.input = "vmess://fixture" + suffix
    #expect(draft.isLink)
    #expect(!draft.isWireGuardInput)
    draft.input = "https://example.invalid/profile" + suffix
    draft.name = "Fixture"
    #expect(draft.needsPurpose)
    #expect(!draft.isWireGuardInput)
    #expect(!draft.canSave)
    draft.purpose = .subscription
    #expect(draft.subscriptionURL == URL(string: "https://example.invalid/profile"))
}

@Test(arguments: ["json", "JSONC"])
func localXrayPathEnablesReview(_ extensionName: String) {
    var draft = AddProfileDraft()
    let file = URL(fileURLWithPath: "/tmp/example profile." + extensionName)
    draft.input = file.path
    #expect(draft.xrayFile == file)
    #expect(draft.problem == nil)
    #expect(draft.canSave)
    draft.chooseFile(file)
    #expect(draft.xrayFile == file)
    draft.chooseFile(nil)
    #expect(draft.xrayFile == file)
}

@Test func subscriptionChoiceRequiresValidURLAndName() {
    var draft = AddProfileDraft()
    draft.input = "https://example.invalid/list"
    draft.name = "Atlas"
    draft.nameEdited = true
    #expect(draft.subscriptionURL == nil)
    #expect(!draft.canSave)
    draft.purpose = .subscription
    #expect(draft.subscriptionURL?.absoluteString == draft.input)
    #expect(draft.canSave)
    draft.name = ""
    #expect(!draft.canSave)
    draft.purpose = .proxy
    #expect(draft.subscriptionURL == nil)
}

@Test(arguments: ["json", "JSONC"])
@MainActor func clipboardSuggestionAcceptsLocalXrayPaths(_ extensionName: String) {
    let file = URL(fileURLWithPath: "/tmp/example profile." + extensionName)
    #expect(AddProfileView.accepts(file.path))
    #expect(AddProfileView.accepts(file.absoluteString))
    #expect(!AddProfileView.accepts("file://example.invalid/tmp/example." + extensionName))
}

@Test func addActionSeparatesFileReviewAndHTTPSIntent() {
    var draft = AddProfileDraft()
    let file = URL(fileURLWithPath: "/tmp/Atlas.jsonc")
    draft.chooseFile(file)
    #expect(draft.action == .reviewXray(file))
    draft.input = "https://example.invalid/list"
    draft.name = "Atlas"
    #expect(draft.action == nil)
    draft.purpose = .subscription
    #expect(draft.action == .downloadSubscription(URL(string: "https://example.invalid/list")!))
    draft.purpose = .proxy
    #expect(draft.action == .saveProfile)
    draft.input = "https://example.invalid/another"
    #expect(draft.action == nil)
}

@Test func emptyAddProfileDraftWaitsForInput() {
    var draft = AddProfileDraft()
    draft.chooseFile(nil)
    #expect(draft.input.isEmpty)
    #expect(draft.name.isEmpty)
    #expect(draft.problem == nil)
    #expect(!draft.showsName)
    #expect(draft.action == nil)
}

@Test @MainActor func creationSheetFitsDefaultAndMinimumWindows() {
    #expect(MainWindow.creationSheetWidth(for: 855) == 800)
    #expect(MainWindow.creationSheetWidth(for: 760) == 720)
    #expect(MainWindow.creationSheetWidth(for: 720) == 680)
}

@Test(arguments: ["", "Jc = 4\nJmin = 40\nJmax = 70\n"])
func wireGuardTextHonorsManagedSourceByteLimit(_ awgFields: String) {
    var draft = AddProfileDraft()
    let config = "[Interface]\nPrivateKey = fixture\n" + awgFields
        + "[Peer]\nPublicKey = fixture\nEndpoint = 192.0.2.1:51820\nAllowedIPs = 192.0.2.0/24\n# "
    let padding = String(repeating: "a", count: ConfigDocument.sizeLimit - config.utf8.count - "é".utf8.count)
    draft.input = config + padding + "é"
    #expect(draft.input.utf8.count == ConfigDocument.sizeLimit)
    #expect(draft.action == .saveProfile)
    draft.input += "a"
    #expect(draft.input.utf8.count == ConfigDocument.sizeLimit + 1)
    #expect(draft.action == nil)
    #expect(draft.problem == "Profile exceeds 65,536 UTF-8 bytes.")
    #expect(draft.input.hasSuffix("éa"))
    draft.input.removeLast()
    #expect(draft.action == .saveProfile)
}
