import Testing
import TokenBarCore
@testable import TokenBar

struct WorkBuddyBalanceFaceTests {
    @Test("Source shares use the official balance and expose any unclassified remainder")
    func sourceShares() {
        let sources = Self.sources(200, [
            ("平台奖励积分", 50), ("plan_base", 40), ("套餐基础积分", 30), ("addon", 20), ("model_exclusive", 0),
        ])
        #expect(sources.map(\.name) == ["套餐基础积分", "平台奖励积分", "购买积分", "未分类"])
        #expect(sources.map(\.compactName) == ["套餐基础", "奖励", "购买", "未分类"])
        #expect(sources.map(\.amount) == [70, 50, 20, 60])
        #expect(sources.map(\.fraction) == [0.35, 0.25, 0.10, 0.30])
        #expect(WorkBuddyBalanceFace.preferredHeight(for: sources) == 48)
    }

    @Test("Exact and two-decimal rounding differences preserve the source amounts")
    func roundedBalance() {
        let exact = Self.sources(0.3, [("套餐基础积分", 0.1), ("平台奖励积分", 0.2)])
        #expect(exact.count == 2)
        #expect(WorkBuddyBalanceFace.preferredHeight(for: exact) == 45)

        let rounded = Self.sources(100, [("套餐基础积分", 80.004), ("平台奖励积分", 20)])
        #expect(rounded.map(\.amount) == [80.004, 20])
        #expect(rounded.map(\.fraction) == [80.004 / 100, 20 / 100])
        #expect(Self.sources(100, [("套餐基础积分", 100.006)]).isEmpty)
        #expect(Self.sources(0.01, [("套餐基础积分", 0.007), ("平台奖励积分", 0.007)]).isEmpty)
    }

    @Test("Invalid or entirely unclassified balances do not produce source shares")
    func uncertainComposition() {
        #expect(Self.sources(200, []).isEmpty)
        #expect(Self.sources(200, [(" \n", 100), ("套餐赠送积分", 0)]).isEmpty)
        #expect(Self.sources(0, [("套餐基础积分", 1)]).isEmpty)
        #expect(Self.sources(.nan, [("套餐基础积分", 40)]).isEmpty)
        #expect(Self.sources(200, [("套餐基础积分", 40), ("平台奖励积分", .infinity)]).isEmpty)
        #expect(Self.sources(200, [("套餐基础积分", 40), ("平台奖励积分", -1)]).isEmpty)
        #expect(Self.sources(200, [("套餐基础积分", 40), ("", 210)]).isEmpty)
    }

    @Test("Additional portal categories retain their names and colors across groups and refreshes")
    func sourceColors() {
        let first = Self.sources(30, [("合作活动积分", 20), ("model_exclusive", 10)])
        let refreshed = Self.sources(35, [("模型专属积分", 8), ("合作活动积分", 12), ("套餐赠送积分", 15)])
        #expect(first.map(\.name) == ["模型专属积分", "合作活动积分"])
        #expect(refreshed.map(\.name) == ["套餐赠送积分", "模型专属积分", "合作活动积分"])
        #expect(first[0].color == refreshed[1].color)
        #expect(first[1].color == refreshed[2].color)
        #expect(first[0].color != first[1].color)
    }

    private static func sources(_ remaining: Double, _ groups: [(String, Double)]) -> [WorkBuddySandSource] {
        WorkBuddySandSource.sources(for: WorkBuddyAccountCredits(remaining: remaining, groups: groups.map { name, amount in
            WorkBuddyCreditGroup(name: name, remaining: amount, expiresAt: nil)
        }))
    }
}
