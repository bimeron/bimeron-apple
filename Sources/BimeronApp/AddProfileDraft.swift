import BimeronModel
import Foundation

struct AddProfileDraft {
    enum Purpose { case undecided, subscription, proxy }

    var input = "" {
        didSet {
            guard input != oldValue else { return }
            purpose = .undecided
            if !nameEdited {
                name = isLink && !normalized.lowercased().hasPrefix("socks5://")
                    ? ConfigDocument.suggestedName(for: normalized) ?? "" : ""
            }
        }
    }
    var purpose = Purpose.undecided
    var name = ""
    var nameEdited = false

    private var normalized: String { ProfileInput.normalized(input) }
    var isFile: Bool {
        guard let url = ProfileInput.fileURL(input) else { return false }
        return url.pathExtension.lowercased() == "conf" && (url.host ?? "").isEmpty
    }
    var xrayFile: URL? {
        Self.xrayFile(ProfileInput.fileURL(input))
    }

    static func xrayFile(_ url: URL?) -> URL? {
        guard let url, url.isFileURL, (url.host ?? "").isEmpty,
              ["json", "jsonc"].contains(url.pathExtension.lowercased()) else { return nil }
        return url
    }

    var isLink: Bool {
        let value = normalized
        return value.utf8.count <= ConfigDocument.sizeLimit && (try? ConfigDocument.validateKey(value)) != nil
    }
    enum WireGuardInput { case link, document }

    static func wireGuardInput(_ input: String) -> WireGuardInput? {
        let value = ProfileInput.normalized(input).trimmingCharacters(in: .whitespacesAndNewlines)
        let firstLine = value.prefix(while: { !$0.isNewline })
        if let scheme = URLComponents(string: String(firstLine))?.scheme?.lowercased() {
            return ["vpn", "wireguard", "wg"].contains(scheme) ? .link : nil
        }
        // Core detects and validates the document. Only internal newlines
        // distinguish pasted text from a single-line access key here.
        return value.contains(where: \.isNewline) ? .document : nil
    }

    var isWireGuardInput: Bool { Self.wireGuardInput(input) != nil }
    var needsPurpose: Bool { isLink && normalized.lowercased().hasPrefix("https://") }
    var subscriptionURL: URL? {
        guard needsPurpose, purpose == .subscription, let url = URL(string: normalized),
              (try? SubscriptionDownload.validate(url)) != nil else { return nil }
        return url
    }
    var showsName: Bool { isWireGuardInput || (isLink && (!needsPurpose || purpose != .undecided)) }
    var problem: String? {
        if normalized.isEmpty { return nil }
        if needsPurpose && purpose == .subscription {
            return subscriptionURL == nil ? "Enter an HTTPS subscription URL without credentials or a fragment." : nil
        }
        if isFile || xrayFile != nil { return nil }
        if Self.wireGuardInput(input) == .document {
            return input.utf8.count > ConfigDocument.sizeLimit ? "Profile exceeds 65,536 UTF-8 bytes." : nil
        }
        if isWireGuardInput { return nil }
        if normalized.utf8.count > ConfigDocument.sizeLimit { return "Profile exceeds 65,536 UTF-8 bytes." }
        guard isLink else { return "Enter a supported link or choose a Bimeron .conf file." }
        if showsName && !name.isEmpty {
            do { _ = try ConfigDocument.new(name: name, key: normalized) }
            catch ProfileError.tooLarge { return "Profile exceeds 65,536 UTF-8 bytes." }
            catch { return "Check the profile name and access link." }
        }
        return nil
    }
    var canSave: Bool {
        problem == nil && (isFile || xrayFile != nil || (isWireGuardInput && !normalized.isEmpty) || (showsName && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
    }

    enum Action: Equatable {
        case saveProfile
        case reviewXray(URL)
        case downloadSubscription(URL)
    }

    var action: Action? {
        guard canSave else { return nil }
        if let xrayFile { return .reviewXray(xrayFile) }
        if let subscriptionURL { return .downloadSubscription(subscriptionURL) }
        return .saveProfile
    }

    mutating func chooseFile(_ selection: URL?) {
        guard let selection else { return }
        input = selection.absoluteString
    }
}
