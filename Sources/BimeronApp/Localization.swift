import Foundation

extension Bundle {
    static let bimeronResources: Bundle = {
        // SwiftPM searches the app root and the build directory, skipping Contents/Resources.
        guard main.bundleURL.pathExtension == "app" else { return .module }
        return main.url(forResource: "Bimeron_BimeronApp", withExtension: "bundle")
            .flatMap(Bundle.init(url:)) ?? main
    }()
}

enum Localization {
    static func text(_ key: String, language: String) -> String {
        guard let path = Bundle.bimeronResources.path(forResource: language, ofType: "lproj"), let bundle = Bundle(path: path) else { return key }
        return bundle.localizedString(forKey: key, value: key, table: nil)
    }
}
