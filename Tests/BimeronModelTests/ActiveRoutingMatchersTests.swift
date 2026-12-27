import Testing
@testable import BimeronModel

@Test func activeRoutingMatchersTreatCommentedHeadersAsComments() throws {
    let document = try ConfigDocument("""
    [Routing]
    Default = proxy
    # [Rule]
    # GeoSite = disabled
    [Rule]
    Domain = example.org
    # [Rule]
    GeoIP = zz
    Action = direct
    [Rule]
    # [Rule]
    GeoSite = example
    Action = block
    [Interface]
    Name = Fixture
    """)
    #expect(document.activeRoutingMatchers == [["Domain", "GeoIP"], ["GeoSite"]])
    #expect(document.rules.filter(\.enabled).first?.type == "Domain")
}
