import BimeronCoreCLI
import CryptoKit
import Foundation
import Security

enum DistributionCore {
    @discardableResult
    static func validate(
        in app: URL, direct: Bool = Bundle.main.bundleIdentifier == "com.noob-rp.bimeron.direct"
    ) throws -> ExecutableIdentity {
        let contents = app.appending(path: "Contents")
        let path = "MacOS/bimeron-core"
        let executable = contents.appending(path: path)
        let seal = contents.appending(path: "_CodeSignature/CodeResources")
        let resources = try Data(contentsOf: seal)
        let identity = try ExecutableIdentity(executable)
        let identifier = direct
            ? "com.noob-rp.bimeron.direct" : "com.noob-rp.bimeron"
        let signature = """
            anchor apple generic and identifier "\(identifier)" and
            entitlement["com.apple.application-identifier"] = "9K98XY9KHA.\(identifier)" and
            (anchor apple or certificate leaf[subject.OU] = "9K98XY9KHA")
            """
        try validate(app, requirement: signature)
        guard let dictionary = try PropertyListSerialization.propertyList(from: resources, format: nil) as? [String: Any],
              let files = dictionary["files2"] as? [String: [String: Any]],
              try Data(contentsOf: seal) == resources else { throw XrayAdmissionError.unavailable }
        if direct {
            // A nested cdhash identifies only one slice. Direct seals the entire signed file.
            let manifest = "Resources/CoreInstall/manifest.json"
            guard let hash = files[manifest]?["hash2"] as? Data,
                  let data = try? Data(contentsOf: contents.appending(path: manifest)) else {
                throw XrayAdmissionError.unavailable
            }
            try checkManifest(data, sealedHash: hash, coreDigest: identity.digest)
            try validate(executable, requirement: """
                anchor apple generic and identifier "bimeron-core" and
                certificate leaf[subject.OU] = "9K98XY9KHA"
                """)
        } else {
            // App Store export re-signs the helper after the development manifest is written.
            guard let cdhash = files[path]?["cdhash"] as? Data, cdhash.count == 20 else {
                throw XrayAdmissionError.unavailable
            }
            let hash = cdhash.map { String(format: "%02x", $0) }.joined()
            try validate(executable, requirement: "cdhash H\"\(hash)\"")
        }
        return identity
    }

    static func checkManifest(_ data: Data, sealedHash: Data, coreDigest: String) throws {
        guard Data(SHA256.hash(data: data)) == sealedHash,
              let manifest = try? JSONDecoder().decode(BundledCoreManifest.self, from: data),
              manifest.sha256 == coreDigest else { throw XrayAdmissionError.unavailable }
    }

    private static func validate(_ url: URL, requirement: String) throws {
        var code: SecStaticCode?
        var rule: SecRequirement?
        let flags = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures | kSecCSCheckNestedCode)
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(requirement as CFString, [], &rule) == errSecSuccess, let rule,
              SecStaticCodeCheckValidity(code, flags, rule) == errSecSuccess else {
            throw XrayAdmissionError.unavailable
        }
    }
}
