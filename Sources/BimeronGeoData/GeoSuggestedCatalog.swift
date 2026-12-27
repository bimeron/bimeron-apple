/// Common IDs for drafting rules before a database catalog is available.
public enum GeoSuggestedCatalog {
    public static func groups(for kind: GeoDataKind) -> [GeoGroup] {
        switch kind {
        case .geoip:
            [("ca", "Canada"), ("us", "United States"), ("de", "Germany"),
             ("cloudflare", "Cloudflare"), ("private", "Private and special networks")]
                .map { GeoGroup(id: $0.0, name: $0.1, topic: "Countries and networks") }
        case .geosite:
            [
                GeoGroup(id: "openai", name: "ChatGPT / OpenAI", topic: "AI tools"),
                GeoGroup(id: "anthropic", name: "Claude / Anthropic", topic: "AI tools"),
                GeoGroup(id: "google", name: "Google", topic: "Technology and access"),
                GeoGroup(id: "googlefcm", name: "Firebase Cloud Messaging", topic: "Technology and access"),
                GeoGroup(id: "grafanalabs", name: "Grafana Labs", topic: "Other")
            ]
        }
    }
}
