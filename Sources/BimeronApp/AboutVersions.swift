import Foundation

struct AboutVersions {
    let app: String?
    let provider: String?

    private struct Component: Decodable {
        let version: String
        let revision: String
    }

    init(bundle: Bundle = .main) {
        self.init(info: bundle.infoDictionary ?? [:], resources: bundle.resourceURL)
    }

    init(info: [String: Any], resources: URL?) {
        if let version = info["CFBundleShortVersionString"] as? String, !version.isEmpty,
           let build = info["CFBundleVersion"] as? String, !build.isEmpty {
            app = "\(version) (\(build))"
        } else {
            app = nil
        }

        guard let url = resources?.appending(path: "PacketTunnelCore/manifest.json"),
              let data = try? Data(contentsOf: url),
              let component = try? JSONDecoder().decode(Component.self, from: data),
              !component.version.isEmpty, component.revision.count == 40,
              component.revision.allSatisfy({ "0123456789abcdef".contains($0) }) else {
            provider = nil
            return
        }
        provider = "\(component.version) (\(component.revision.prefix(8)))"
    }
}
