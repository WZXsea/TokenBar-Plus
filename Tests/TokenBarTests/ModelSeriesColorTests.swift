import SwiftUI
import Testing
import TokenBarCore
@testable import TokenBar

struct ModelSeriesColorTests {
    @Test("History assigns a different swatch to each series and leads with the theme palette")
    func historyKeepsModelSwatchesDistinct() throws {
        let models = ["gpt-6.1-sol", "gpt-6-astra", "gpt-6.1-terra", "未分类"]
        for id: TokenBarSkinID in [.graphite, .paper, .amber, .celadon, .pop] {
            let skin = TokenBarSkinStyle(id: id, systemDark: false)
            let colors = skin.modelSeriesColors(models, classicAccent: .blue)
            #expect(Set(colors.values).count == models.count)
            #expect(colors[models[0]] == skin.series.first)
            #expect(colors["未分类"] == skin.secondary)
        }
    }

    @Test("Speed keeps the lead line and still differentiates models beyond the base palette")
    func speedStartsWithThemeLine() {
        let models = (1 ... 18).map { "model-\($0)" }
        for id: TokenBarSkinID in [.graphite, .paper, .amber, .celadon, .pop] {
            let skin = TokenBarSkinStyle(id: id, systemDark: false)
            let colors = skin.modelSeriesColors(models, classicAccent: .blue, lead: skin.line)
            let single = skin.modelSeriesColors(Array(models.prefix(1)), classicAccent: .blue, lead: skin.line)
            #expect(colors[models[0]] == skin.line)
            #expect(single[models[0]] == skin.line)
            #expect(Set(colors.values).count == models.count)
        }
    }
}
