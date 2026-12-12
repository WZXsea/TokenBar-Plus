import SwiftUI
import TokenBarCore

struct QuotaDialReadout: View {
    @Environment(\.tokenBarSkin) private var skin
    let snapshot: QuotaSnapshot
    let days: WeeklyQuotaDayBreakdown?
    let weekdaysOnly: Bool
    let settings: TokenBarSettings
    let entrance: Date?
    let showsCachedReset: Bool
    let distinguishesExpiredReset: Bool

    var body: some View {
        let history = QuotaDialHistory(weekly: self.snapshot.weekly, days: self.days, skin: self.skin)
        let pacing = self.pacing
        let size = DashboardLayout.gaugeSize(for: self.snapshot)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                if self.snapshot.weekly?.gaugeUsedPercent != nil || self.snapshot.session?.gaugeUsedPercent != nil {
                    QuotaPaceGauge(
                        segments: history.segments,
                        undatedPercent: history.undatedPercent,
                        showsWeekly: self.snapshot.weekly?.gaugeUsedPercent != nil,
                        sessionUsedPercent: self.snapshot.session?.gaugeUsedPercent,
                        expectedPercent: pacing?.expectedUsedPercent,
                        pointer: self.settings.quotaGaugePointer, mount: self.settings.quotaGaugeMount,
                        outline: self.settings.quotaGaugeOutline, entrance: self.entrance)
                        .frame(width: size, height: size)
                        .help(history.gaugeHelp)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(history.gaugeHelp)
                }
                VStack(alignment: .leading, spacing: 4) {
                    if let weekly = self.snapshot.weekly {
                        self.balanceRow("本周剩余", window: weekly, tint: self.skin.weeklyQuotaColor, primary: true)
                        self.resetRow(weekly, tint: self.skin.weeklyQuotaColor)
                    }
                    if let session = self.snapshot.session {
                        if self.snapshot.weekly != nil { DashboardSeparator() }
                        self.balanceRow("5 小时剩余", window: session,
                            tint: self.skin.sessionQuotaColor, primary: self.snapshot.weekly == nil)
                            .help("内环表示 5 小时窗口内的已用比例")
                        self.resetRow(session, tint: self.skin.isClassic
                            ? Color(red: 0.06, green: 0.64, blue: 0.45) : self.skin.sessionQuotaColor)
                    }
                }
                .font(self.skin.body(10))
                .monospacedDigit()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: size)
            if !history.dates.isEmpty {
                self.legend(history.dates)
                    .frame(height: DashboardLayout.dayLegendHeight)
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
            RoundedRectangle(cornerRadius: self.skin.usesSquareLegend ? 0 : 3).fill(tint)
                .frame(width: 6, height: 6).accessibilityHidden(true)
            Text(title).font(self.skin.body(11, weight: .medium))
            Spacer(minLength: 4)
            if let used = window.gaugeUsedPercent {
                Text(Self.percent(100 - used))
                    .font(self.skin.dashboardMetric(primary ? 18 : 14))
                    .foregroundStyle(self.skin.isClassic ? self.skin.primary : tint)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            } else {
                Text("用量待获取").foregroundStyle(self.skin.secondary)
            }
        }
    }

    private func resetRow(_ window: QuotaWindowSnapshot, tint: Color) -> some View {
        TimelineView(.everyMinute) { timeline in
            HStack(spacing: 5) {
                Image(systemName: "calendar")
                    .font(self.skin.body(10, weight: .medium))
                    .foregroundStyle(tint)
                    .frame(width: 17, height: 17)
                    .background(tint.opacity(0.1),
                        in: TokenBarSkinShape(skin: self.skin, radius: self.skin.isClassic ? 4 : self.skin.controlRadius))
                    .accessibilityHidden(true)
                if let reset = window.resetsAt, reset > timeline.date || self.distinguishesExpiredReset {
                    let expired = reset <= timeline.date
                    Text(expired || self.showsCachedReset ? "记录" : "重置").foregroundStyle(self.skin.secondary)
                    Text(Self.resetTime(reset))
                        .font(self.skin.dashboardMetric(10, weight: .medium, classicDesign: .default)).monospacedDigit()
                    Spacer(minLength: 2)
                    Text(expired ? "待确认" : Self.resetCountdown(reset.timeIntervalSince(timeline.date)))
                        .font(self.skin.dashboardMetric(9.5, weight: .medium, classicDesign: .default)).monospacedDigit()
                        .padding(.horizontal, 5).padding(.vertical, 2)
                        .foregroundStyle(expired && !self.skin.isClassic ? self.skin.warning : self.skin.primary)
                        .background((expired ? (self.skin.isClassic ? Color.orange : self.skin.warning) : tint).opacity(0.12),
                            in: TokenBarSkinShape(skin: self.skin, radius: self.skin.isClassic ? 12 : self.skin.controlRadius))
                        .accessibilityLabel(expired ? "已到记录的重置时间，待确认" : Self.resetCountdown(reset.timeIntervalSince(timeline.date)))
                } else {
                    Text("重置时间待获取").foregroundStyle(self.skin.secondary)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            .accessibilityElement(children: .combine)
        }
    }

    private static func resetTime(_ date: Date) -> String {
        date.formatted(.verbatim(
            "\(month: .twoDigits)/\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
            locale: Locale(identifier: "en_GB"), timeZone: .autoupdatingCurrent,
            calendar: Calendar(identifier: .gregorian)))
    }

    private func legend(_ entries: [QuotaDialHistory.DateItem]) -> some View {
        HStack(spacing: 2) {
            ForEach(entries) { entry in
                HStack(spacing: 3) {
                    let indicator = RoundedRectangle(cornerRadius: self.skin.usesSquareLegend ? 0 : 2.5)
                    if let value = entry.value {
                        indicator.fill(entry.color.opacity(value > 0 ? 1 : 0.40))
                            .frame(width: 5, height: 5)
                    } else {
                        indicator.strokeBorder(entry.color, lineWidth: 1)
                            .frame(width: 5, height: 5)
                    }
                    Text(entry.label)
                        .font(self.skin.body(10, weight: entry.isToday ? .semibold : .regular))
                        .foregroundStyle(entry.isToday ? self.skin.primary : self.skin.secondary)
                        .monospacedDigit()
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 2)
                .background {
                    if entry.isToday {
                        TokenBarSkinShape(skin: self.skin, radius: self.skin.isClassic ? 12 : self.skin.controlRadius)
                            .fill(entry.color.opacity(0.13))
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(entry.help)
                .help(entry.help)
            }
        }
    }

    private static func percent(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0 ... 1))) + "%"
    }

    private static func resetCountdown(_ interval: TimeInterval) -> String {
        let minutes = Int(interval / 60)
        switch minutes {
        case ..<1: return "1 分钟内"
        case 1..<60: return "余 \(minutes) 分钟"
        case 60..<1_440:
            let remainder = minutes % 60
            return "余 \(minutes / 60) 小时" + (remainder > 0 ? " \(remainder) 分" : "")
        default:
            let hours = (minutes % 1_440) / 60
            return "余 \(minutes / 1_440) 天" + (hours > 0 ? " \(hours) 小时" : "")
        }
    }
}

private extension QuotaWindowSnapshot {
    var gaugeUsedPercent: Double? {
        self.usageKnown && self.usedPercent.isFinite ? self.usedPercent.clamped(to: 0...100) : nil
    }
}

struct QuotaDialHistory {
    struct DateItem: Identifiable {
        let id: String
        let label: String
        let color: Color
        let isToday: Bool
        let value: Double?
        let help: String
    }

    let segments: [QuotaGaugeSegment]
    let dates: [DateItem]
    let undatedPercent: Double

    var gaugeHelp: String {
        var text = "外环彩色胶囊按日期显示本周期已记录的额度增量。"
        if self.undatedPercent > 1e-9 {
            text += "细线表示累计额度，其中 " + Self.value(self.undatedPercent) + " 缺少分日记录。"
        }
        return text
    }

    init(weekly: QuotaWindowSnapshot?, days: WeeklyQuotaDayBreakdown?, skin: TokenBarSkinStyle = .classic) {
        guard let total = weekly?.gaugeUsedPercent else {
            self.segments = []
            self.dates = []
            self.undatedPercent = 0
            return
        }
        self.undatedPercent = days?.unattributedUsedPercentagePoints ?? total
        guard let days else {
            self.segments = []
            self.dates = []
            return
        }
        func color(_ date: String) -> Color {
            if date == days.todayDateKey {
                return skin.isClassic ? Color(red: 0.961, green: 0.620, blue: 0.043) : skin.warning
            }
            guard let weekday = Self.weekday(date) else { return skin.weeklyQuotaColor }
            return skin.isClassic ? Self.dayColor(weekday) : skin.seriesColor(weekday - 1)
        }
        self.segments = days.days.map { QuotaGaugeSegment(percent: $0.usedPercentagePoints, color: color($0.date)) }
        self.dates = days.statisticsDays.map { day in
            let today = day.date == days.todayDateKey
            let description: String
            if let value = day.usedPercentagePoints {
                description = "本周期已记录 " + Self.value(value)
            } else {
                description = "用量待记录"
            }
            let detail = day.isPartial ? "，记录不完整" : ""
            let correction = day.usedPercentagePoints != nil && days.wasAdjustedForQuotaCorrection ? "，已按服务商总量校正" : ""
            return DateItem(id: day.date,
                label: today ? "今天" : String(day.date.suffix(5)).replacingOccurrences(of: "-", with: "/"),
                color: color(day.date), isToday: today, value: day.usedPercentagePoints,
                help: day.date + " · " + description + detail + correction)
        }
    }

    private static func value(_ percent: Double) -> String {
        percent > 0 && percent < 0.1 ? "<0.1%" : percent.formatted(.number.precision(.fractionLength(0 ... 1))) + "%"
    }

    // The seven historical colors follow calendar weekdays so a late sample never recolors adjacent dates.
    private static func weekday(_ dateKey: String) -> Int? {
        let format = Date.ISO8601FormatStyle(timeZone: .gmt).year().month().day()
        guard let date = try? format.parse(dateKey) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar.component(.weekday, from: date)
    }

    private static func dayColor(_ weekday: Int) -> Color {
        switch weekday {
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
