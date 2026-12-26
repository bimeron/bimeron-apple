import BimeronCoreCLI
import Foundation
import Security

enum DistributionCore {
    // App Store signing changes the Mach-O signature after the development manifest is sealed.
    // Pin the helper to the exact CodeDirectory sealed by the signed host.
    static func validate(in app: URL) throws {
        let contents = app.appending(path: "Contents")
        let path = "MacOS/bimeron-core"
        let executable = contents.appending(path: path)
        let seal = contents.appending(path: "_CodeSignature/CodeResources")
        let resources = try Data(contentsOf: seal)
        let identifier = Bundle.main.bundleIdentifier == "com.noob-rp.bimeron.direct"
            ? "com.noob-rp.bimeron.direct" : "com.noob-rp.bimeron"
        let signature = """
            anchor apple generic and identifier "\(identifier)" and
            entitlement["com.apple.application-identifier"] = "9K98XY9KHA.\(identifier)" and
            (anchor apple or certificate leaf[subject.OU] = "9K98XY9KHA")
            """
        try validate(app, requirement: signature)
        guard let dictionary = try PropertyListSerialization.propertyList(from: resources, format: nil) as? [String: Any],
              let files = dictionary["files2"] as? [String: [String: Any]],
              let cdhash = files[path]?["cdhash"] as? Data, cdhash.count == 20,
              try Data(contentsOf: seal) == resources else { throw XrayAdmissionError.unavailable }
        let hash = cdhash.map { String(format: "%02x", $0) }.joined()
        try validate(executable, requirement: "cdhash H\"\(hash)\"")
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
