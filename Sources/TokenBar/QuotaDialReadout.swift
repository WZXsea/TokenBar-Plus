import SwiftUI
import TokenBarCore

struct QuotaDialReadout: View {
    let snapshot: QuotaSnapshot
    let days: WeeklyQuotaDayBreakdown?
    let weekdaysOnly: Bool
    let settings: TokenBarSettings
    let entrance: Date?
    let showsCachedReset: Bool
    let distinguishesExpiredReset: Bool

    var body: some View {
        let entries = QuotaDialLegend.entries(weekly: self.snapshot.weekly, days: self.days)
        let pacing = self.pacing
        let size = DashboardLayout.gaugeSize(for: self.snapshot)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                if self.snapshot.weekly?.gaugeUsedPercent != nil || self.snapshot.session?.gaugeUsedPercent != nil {
                    QuotaPaceGauge(
                        segments: entries.map { QuotaGaugeSegment(percent: $0.percent, color: $0.color) },
                        showsWeekly: self.snapshot.weekly?.gaugeUsedPercent != nil,
                        sessionUsedPercent: self.snapshot.session?.gaugeUsedPercent,
                        expectedPercent: pacing?.expectedUsedPercent,
                        pointer: self.settings.quotaGaugePointer, mount: self.settings.quotaGaugeMount,
                        outline: self.settings.quotaGaugeOutline, entrance: self.entrance)
                        .frame(width: size, height: size)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 4) {
                    if let weekly = self.snapshot.weekly {
                        self.balanceRow("本周剩余", window: weekly, tint: .blue, primary: true)
                        if let used = weekly.gaugeUsedPercent {
                            HStack(spacing: 6) {
                                Text("已用 " + Self.percent(used))
                                if let pacing {
                                    Text("·")
                                    Text("匀速 " + Self.percent(pacing.expectedUsedPercent))
                                        .help(self.weekdaysOnly ? "截至本次采样，按工作日计算的周期进度" : "截至本次采样，整个额度周期经过的时间比例")
                                }
                            }
                            .foregroundStyle(.secondary)
                        }
                        if let pacing {
                            let delta = pacing.deltaPercentagePoints
                            Text(Self.paceComparison(delta))
                                .foregroundStyle(delta > 5 ? Color.pink : delta < -5 ? Color.mint : Color.secondary)
                        }
                        Text(self.resetText(weekly)).foregroundStyle(.secondary)
                    }
                    if let session = self.snapshot.session {
                        if self.snapshot.weekly != nil { Divider() }
                        self.balanceRow("5 小时剩余", window: session,
                            tint: Color(red: 0.06, green: 0.73, blue: 0.51), primary: self.snapshot.weekly == nil)
                            .help("内环表示 5 小时窗口内的已用比例")
                        Text(self.resetText(session)).foregroundStyle(.secondary)
                    }
                }
                .font(.system(size: 10))
                .monospacedDigit()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: size)
            if !entries.isEmpty {
                ViewThatFits(in: .horizontal) {
                    self.legend(entries, showsValues: true)
                    self.legend(entries, showsValues: false)
                }
                .frame(height: 14, alignment: .leading)
            }
        }
    }

    private var pacing: WeeklyQuotaPacing? {
        let now = Date()
        guard !self.showsCachedReset, self.snapshot.updatedAt <= now,
              let weekly = self.snapshot.weekly, let reset = weekly.resetsAt, reset > now
        else { return nil }
        return weekly.weeklyPacing(at: self.snapshot.updatedAt, weekdaysOnly: self.weekdaysOnly)
    }

    private func balanceRow(_ title: String, window: QuotaWindowSnapshot, tint: Color, primary: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Circle().fill(tint)
                .frame(width: 6, height: 6).accessibilityHidden(true)
            Text(title).font(.system(size: 11, weight: .medium))
            Spacer(minLength: 4)
            if let used = window.gaugeUsedPercent {
                Text(Self.percent(100 - used))
                    .font(.system(size: primary ? 18 : 14, weight: .semibold, design: .rounded))
            } else {
                Text("用量待获取").foregroundStyle(.secondary)
            }
        }
    }

    private func resetText(_ window: QuotaWindowSnapshot) -> String {
        guard let reset = window.resetsAt else { return "重置时间待获取" }
        if reset <= Date() {
            return self.distinguishesExpiredReset ? "已到记录的重置时间 · 待确认" : "重置时间待获取"
        }
        return self.showsCachedReset ? "记录的重置时间 " + reset.compactQuotaTimeText : reset.compactFutureText + "重置"
    }

    private func legend(_ entries: [QuotaDialLegend], showsValues: Bool) -> some View {
        HStack(spacing: showsValues ? 10 : 5) {
            ForEach(entries) { entry in
                HStack(spacing: 3) {
                    Circle().fill(entry.color).frame(width: 5, height: 5)
                    Text(showsValues ? entry.label + " " + entry.valueText : entry.label)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(entry.help)
                .help(entry.help)
            }
        }
        .font(.system(size: 9.5)).monospacedDigit()
        .foregroundStyle(.secondary)
        .fixedSize()
    }

    private static func percent(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0 ... 1))) + "%"
    }

    private static func paceComparison(_ delta: Double) -> String {
        if abs(delta) <= 5 { return "贴合匀速" }
        let difference = abs(delta).formatted(.number.precision(.fractionLength(0 ... 1)))
        return (delta > 0 ? "超前 " : "节余 ") + difference + " 个百分点"
    }
}

private extension QuotaWindowSnapshot {
    var gaugeUsedPercent: Double? {
        self.usageKnown && self.usedPercent.isFinite ? self.usedPercent.clamped(to: 0...100) : nil
    }
}

struct QuotaDialLegend: Identifiable {
    let id: String
    let label: String
    let percent: Double
    let color: Color
    let valueText: String
    let help: String

    static func entries(weekly: QuotaWindowSnapshot?, days: WeeklyQuotaDayBreakdown?) -> [Self] {
        guard let total = weekly?.gaugeUsedPercent, total > 0 else { return [] }
        var entries: [Self] = []
        let remainder = days?.unattributedUsedPercentagePoints ?? total
        if remainder > 1e-9 {
            let value = Self.value(remainder)
            entries.append(Self(id: "unattributed", label: "未分日", percent: remainder, color: .secondary,
                valueText: value, help: "未分日 " + value + "，包括开始记录前的累计用量。"))
        }
        if let days {
            entries += days.days.map { day in
                let today = day.date == days.todayDateKey
                let prefix = day.usedPercentagePoints < 0.1 ? "" : days.wasAdjustedForQuotaCorrection ? "≈" : day.isPartial ? "≥" : ""
                let value = prefix + Self.value(day.usedPercentagePoints)
                let correction = days.wasAdjustedForQuotaCorrection ? "已按服务商修正后的总量折算。" : ""
                let label = today ? "今天" : String(day.date.suffix(5)).replacingOccurrences(of: "-", with: "/")
                return Self(id: day.date, label: label, percent: day.usedPercentagePoints,
                    color: today ? Color(red: 0.961, green: 0.620, blue: 0.043) : Self.dayColor(day.date),
                    valueText: value, help: value + "。" + day.menuHelpText + correction)
            }
        }
        return entries
    }

    private static func value(_ percent: Double) -> String {
        percent > 0 && percent < 0.1 ? "<0.1%" : percent.formatted(.number.precision(.fractionLength(0 ... 1))) + "%"
    }

    // The seven historical colors follow calendar weekdays so a late sample never recolors adjacent dates.
    private static func dayColor(_ dateKey: String) -> Color {
        let format = Date.ISO8601FormatStyle(timeZone: .gmt).year().month().day()
        guard let date = try? format.parse(dateKey) else { return .blue }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        switch calendar.component(.weekday, from: date) {
        case 2: return Color(red: 0.376, green: 0.647, blue: 0.980)
        case 3: return Color(red: 0.145, green: 0.388, blue: 0.922)
        case 4: return Color(red: 0.659, green: 0.333, blue: 0.969)
        case 5: return Color(red: 0.086, green: 0.620, blue: 0.651)
        case 6: return Color(red: 0.855, green: 0.329, blue: 0.541)
        case 7: return Color(red: 0.408, green: 0.565, blue: 0.251)
        default: return Color(red: 0.494, green: 0.459, blue: 0.871)
        }
    }
}
