import SwiftUI

struct AboutView: View {
    @Bindable var model: AppModel
    @Environment(\.colorScheme) private var colorScheme
    private let versions: AboutVersions

    init(model: AppModel, versions: AboutVersions = AboutVersions()) {
        self.model = model
        self.versions = versions
    }

    private var productVersion: String {
        if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
            return version
        }
        guard let url = Bundle.bimeronResources.url(forResource: "ProductVersion", withExtension: "txt"),
              let version = try? String(contentsOf: url, encoding: .utf8) else { return model.t("Unavailable") }
        return version.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(model.t("About"))
                    .font(.system(size: 24, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)

                VStack(alignment: .leading, spacing: 6) {
                    Text("Bimeron \(versions.app ?? productVersion)")
                        .font(.headline)
                    Text(model.t("Core version") + ": " + (versions.provider ?? model.t("Unavailable")))
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 5) {
                    Text(model.t("Country and site databases:"))
                        .foregroundStyle(.secondary)
                    Text("Loyalsoldier/v2ray-rules-dat")
                        .foregroundStyle(AppPalette.blue)
                    Text("· GPL-3.0")
                        .foregroundStyle(.secondary)
                }
            }
            .textSelection(.enabled)
            .frame(maxWidth: 560, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 28)
            .padding(.bottom, 28)
            .padding(.top, 27)
        }
    }
}
