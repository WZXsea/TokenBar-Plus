import SwiftUI
import TokenBarCore

struct WorkBuddyCreditsSection: View {
    let state: DashboardSourceState<QuotaSnapshot>
    let reading: WorkBuddyCreditReading?
    let menuOpenedAt: Date?
    let dailyCharges: [WorkBuddyDailyCharge]
    let statisticsTimeZone: TimeZone
    let accentColor: Color
    let expanded: Bool
    let onConnect: (() -> Void)?
    let onToggle: () -> Void

    @Environment(\.tokenBarSkin) private var skin
    @State private var showsSources = false
    @State private var shakeToken = 0

    private static let headerHeight: CGFloat = 20
    private static let glassSize = CGSize(width: 91, height: 112)
    private static let disclosureHeight: CGFloat = 24
    private static let expiryHeight: CGFloat = 16
    private static let verticalInset: CGFloat = 6

    static func preferredHeight(for credits: WorkBuddyAccountCredits?, expanded: Bool) -> CGFloat {
        guard let credits else { return 48 }
        let footer = credits.groups.isEmpty ? 0 : self.disclosureHeight
        let detail = expanded ? credits.groups.reduce(CGFloat.zero) { $0 + self.rowHeight($1) } : 0
        return self.verticalInset * 2 + self.headerHeight + self.gaugeHeight(for: WorkBuddySandSource.sources(for: credits)) + WorkBuddyDailyChargesSection.preferredHeight
            + footer + detail
            + (self.nextExpiry(in: credits) == nil ? 0 : self.expiryHeight)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            self.header.frame(height: Self.headerHeight)
            if let snapshot = self.state.value, let credits = snapshot.accountCredits {
                let sources = WorkBuddySandSource.sources(for: credits)
                if let reading = self.reading {
                    self.balanceRow(reading, sources: sources)
                }
                if let expiry = Self.nextExpiry(in: credits), let date = expiry.expiresAt {
                    Label(Self.name(of: expiry) + " · 最近到期 " + date.compactQuotaTimeText, systemImage: "clock")
                        .font(self.skin.body(10)).foregroundStyle(self.labelColor)
                        .lineLimit(1).frame(height: Self.expiryHeight)
                }
                WorkBuddyDailyChargesSection(days: self.dailyCharges, asOf: credits.ledger?.asOf,
                    timeZone: self.statisticsTimeZone, accentColor: self.accentColor)
                if !credits.groups.isEmpty {
                    self.disclosure
                    if self.expanded {
                        let ordered = credits.groups.filter { $0.remaining > 0 } + credits.groups.filter { $0.remaining == 0 }
                        ForEach(ordered.indices, id: \.self) { index in
                            let group = ordered[index]
                            let sourceName = WorkBuddySandSource.sourceName(group.name)
                            self.detail(group, color: sources.first { $0.name == sourceName }?.color)
                        }
                    }
                }
            } else {
                Text(self.state.isRefreshing ? "正在获取积分余额…" : "积分快照待获取")
                    .font(self.skin.body(10.5)).foregroundStyle(self.labelColor)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, Self.verticalInset)
    }

    private var header: some View {
        HStack(spacing: 7) {
            Text("积分用量").font(self.skin.title(12)).skinSectionTitle()
            if let plan = QuotaPlanBadgePresentation(snapshot: self.state.value) {
                QuotaPlanBadge(presentation: plan).frame(height: 14)
            }
            Spacer()
            if let error = self.state.errorMessage {
                let login = error == WorkBuddyQuotaServiceError.authorizationRequired.localizedDescription
                if let date = self.state.value?.updatedAt {
                    Text("上次采样 " + date.compactQuotaTimeText).foregroundStyle(self.labelColor)
                }
                Text(login ? "待连接" : "刷新失败")
                    .foregroundStyle(login ? self.labelColor : (self.skin.isClassic ? .orange : self.skin.warning))
                    .help(error)
            } else if self.state.isRefreshing {
                ProgressView().controlSize(.mini)
            } else if let date = self.state.value?.updatedAt {
                Text("采样于 " + date.compactQuotaTimeText).foregroundStyle(self.labelColor)
            }
            if let onConnect, !self.state.isRefreshing,
               self.state.value?.accountCredits == nil || self.state.errorMessage != nil {
                Button("连接 WorkBuddy 官网", action: onConnect).buttonStyle(.plain)
                    .foregroundStyle(.tint)
            }
        }
        .font(self.skin.body(10))
    }

    private static func gaugeHeight(for sources: [WorkBuddySandSource]) -> CGFloat {
        Self.glassSize.height + 22 + WorkBuddyBalanceFace.preferredHeight(for: sources) - 45
    }

    private func balanceRow(_ reading: WorkBuddyCreditReading, sources: [WorkBuddySandSource]) -> some View {
        let today = self.dailyCharges.last
        let stale = !reading.isCurrentDay || self.state.errorMessage != nil
        let showParts = self.showsSources && !sources.isEmpty
        let faceHeight = WorkBuddyBalanceFace.preferredHeight(for: sources)
        let height = Self.gaugeHeight(for: sources)
        return HStack(alignment: .bottom, spacing: 8) {
            Button {
                self.shakeToken &+= 1
            } label: {
                WorkBuddyHourglass(reading: reading, menuOpenedAt: self.menuOpenedAt,
                    sources: sources, todayCharge: today, shakeToken: self.shakeToken)
                    .frame(width: Self.glassSize.width, height: Self.glassSize.height)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("轻碰积分沙漏")
            .help("轻碰沙漏，让沙面轻颤")

            VStack(spacing: 0) {
                Button {
                    self.showsSources.toggle()
                    self.shakeToken &+= 1
                } label: {
                    HStack(spacing: 3) {
                        WorkBuddyBalanceFace(balance: reading.balance, sources: sources,
                            showsSources: showParts, isStale: stale)
                        if !sources.isEmpty {
                            Image(systemName: showParts ? "chevron.left" : "chevron.right")
                                .font(.system(size: 8, weight: .medium)).foregroundStyle(self.labelColor)
                                .offset(y: showParts ? 0 : (faceHeight - 28) / 2)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: faceHeight)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(sources.isEmpty)
                .accessibilityLabel(showParts ? "积分构成，切回总额" : "剩余积分")
                .accessibilityValue(showParts ? sources.map {
                    "\($0.name) \(Self.points($0.amount)) 分，占 \($0.percentText)"
                }.joined(separator: "，") : Self.points(reading.balance) + " 分")
                .help(sources.isEmpty ? "当前余额暂无可核实的来源构成" : showParts ? "点击切回总额" : "点击查看各来源的余额和占比")
                Spacer(minLength: 3)
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(today?.coverage == .partial ? "今日消耗（部分）" : "今日消耗")
                        .font(self.skin.body(10.5)).foregroundStyle(self.labelColor)
                    Spacer(minLength: 2)
                    WorkBuddyNumberText(value: today.map(WorkBuddyDailyChargesSection.amountText) ?? "—",
                                        size: 18, weight: .medium, design: .rounded)
                        .foregroundStyle(self.skin.isClassic ? Color.primary
                            : (today?.amount == nil ? self.labelColor : self.skin.cost))
                    if today?.amount != nil {
                        Text("积分").font(self.skin.body(10)).foregroundStyle(self.labelColor)
                    }
                }
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
                .accessibilityElement(children: .combine)
                .help("按统计时区归日的官网扣费，横线表示暂无可核实的账单记录。")
                .padding(.bottom, 36)
            }
        }
        .frame(height: height)
        .overlayPreferenceValue(WorkBuddyVisibleSand.self) { anchors in
            WorkBuddySandLeaders(anchors: anchors,
                                 glassSize: Self.glassSize, upperBaseline: faceHeight + 2,
                                 lowerBaseline: height - 32, menuOpenedAt: self.menuOpenedAt)
                .allowsHitTesting(false)
        }
        .onChange(of: self.menuOpenedAt) { self.showsSources = false }
    }

    private var disclosure: some View {
        VStack(alignment: .leading, spacing: 0) {
            WorkBuddyCreditsRule()
            Button(action: self.onToggle) {
                HStack(spacing: 5) {
                    Image(systemName: self.expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 8, weight: .semibold)).frame(width: 9)
                    Text("积分来源与到期时间")
                    Spacer()
                }
                .frame(maxHeight: .infinity).contentShape(Rectangle())
            }
            .buttonStyle(.plain).foregroundStyle(self.labelColor).font(self.skin.body(10.5))
            .accessibilityValue(self.expanded ? "已展开" : "已折叠")
        }
        .frame(height: Self.disclosureHeight)
    }

    private func detail(_ group: WorkBuddyCreditGroup, color: Color?) -> some View {
        HStack(spacing: 7) {
            WorkBuddySandSwatch(color: color ?? self.labelColor.opacity(0.4))
            VStack(alignment: .leading, spacing: 2) {
                Text(Self.name(of: group)).lineLimit(1)
                if let date = group.expiresAt {
                    Text([group.dateLabel, date.compactQuotaTimeText].compactMap { $0 }.joined(separator: " "))
                        .font(self.skin.body(9.5)).foregroundStyle(self.labelColor)
                }
            }
            Spacer()
            WorkBuddyNumberText(value: Self.points(group.remaining), size: 10.5)
        }
        .font(self.skin.body(10.5))
        .foregroundStyle(group.remaining == 0 ? self.labelColor : (self.skin.isClassic ? .primary : self.skin.primary))
        .frame(height: Self.rowHeight(group)).accessibilityElement(children: .combine)
    }

    private var labelColor: Color { self.skin.isClassic ? .secondary : self.skin.secondary }

    fileprivate static func points(_ value: Double) -> String {
        if value > 0, value < 0.01 { return "<0.01" }
        return value.formatted(.number.precision(.fractionLength(0...2)))
    }

    private static func rowHeight(_ group: WorkBuddyCreditGroup) -> CGFloat {
        group.expiresAt == nil ? 18 : 32
    }

    private static func name(of group: WorkBuddyCreditGroup) -> String {
        group.name == "model_exclusive" ? "模型专属积分" : group.name
    }

    private static func isExpiry(_ group: WorkBuddyCreditGroup) -> Bool {
        group.dateLabel?.contains("到期") == true
    }

    private static func nextExpiry(in credits: WorkBuddyAccountCredits) -> WorkBuddyCreditGroup? {
        credits.groups.filter { $0.remaining > 0 && $0.expiresAt != nil && self.isExpiry($0) }
            .min { ($0.expiresAt ?? .distantFuture) < ($1.expiresAt ?? .distantFuture) }
    }
}

struct WorkBuddyDailyChargesSection: View {
    static let dayCount = 7
    static let preferredHeight: CGFloat = 75

    let days: [WorkBuddyDailyCharge]
    let asOf: Date?
    let timeZone: TimeZone
    var accentColor: Color = .accentColor

    @Environment(\.tokenBarSkin) private var skin

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            WorkBuddyCreditsRule().frame(height: 1)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 4) {
                    Text("近 7 天积分消耗").font(self.skin.title(11, weight: .medium))
                    Spacer()
                    Text("官网账单 · " + self.timeZoneName)
                        .font(self.skin.body(9.5)).foregroundStyle(self.labelColor)
                        .help("按统计时区划分日期：" + self.timeZoneName)
                }
                .frame(height: 15)

                HStack(spacing: 2) {
                    ForEach(self.days, id: \.date) { day in
                        self.cell(day, isToday: day.date == self.days.last?.date)
                    }
                }
                .frame(height: 28)

                HStack(spacing: 4) {
                    Text(self.cutoffText)
                    Spacer(minLength: 2)
                    if let coverageText = self.coverageText {
                        Text(coverageText).fixedSize()
                    }
                }
                .font(self.skin.body(9)).foregroundStyle(self.labelColor).monospacedDigit()
                .frame(height: 13)
            }
            .lineLimit(1).minimumScaleFactor(0.8)
            .padding(.vertical, 5)
        }
        .frame(height: Self.preferredHeight)
    }

    var cutoffText: String {
        guard let asOf else { return "官网账单待获取" }
        let cutoff = asOf.formatted(.verbatim(
            "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
            locale: Locale(identifier: "en_GB"), timeZone: self.timeZone,
            calendar: Calendar(identifier: .gregorian)))
        let label = self.days.last?.amount == nil ? "账单截至 " : "今日累计至 "
        return label + cutoff
    }

    var coverageText: String? {
        guard self.asOf != nil else { return nil }
        let partial = self.days.contains { $0.coverage == .partial }
        let missing = self.days.contains { $0.amount == nil }
        switch (partial, missing) {
        case (true, true): return "* 部分覆盖 · — 缺少记录"
        case (true, false): return "* 部分覆盖"
        case (false, true): return "— 缺少记录"
        case (false, false): return nil
        }
    }

    static func dateText(_ date: Date, timeZone: TimeZone) -> String {
        date.formatted(.verbatim("\(month: .twoDigits)/\(day: .twoDigits)",
            locale: Locale(identifier: "en_GB"), timeZone: timeZone,
            calendar: Calendar(identifier: .gregorian)))
    }

    static func amountText(_ day: WorkBuddyDailyCharge) -> String {
        day.amount.map(WorkBuddyCreditsSection.points) ?? "—"
    }

    private var timeZoneName: String {
        self.timeZone.identifier == "GMT" ? "UTC" : self.timeZone.identifier
    }

    private func cell(_ day: WorkBuddyDailyCharge, isToday: Bool) -> some View {
        let date = Self.dateText(day.date, timeZone: self.timeZone)
        let amount = Self.amountText(day)
        let label = (isToday ? "今天 " : "") + date
        let detail = day.amount == nil ? "缺少账单记录" : amount + " 积分"
        let description = label + "，" + detail + (day.coverage == .partial ? "，仅覆盖部分时段" : "")
        let selectedInk = isToday && !self.skin.isClassic && !self.skin.usesUnderline ? self.skin.onSelected : nil
        let dateInk = !self.skin.isClassic && day.coverage == .partial ? self.skin.warning : self.labelColor
        let amountInk = day.amount == nil ? self.labelColor : (self.skin.isClassic ? .primary : self.skin.primary)
        return VStack(spacing: 2) {
            Text(date + (day.coverage == .partial ? "*" : ""))
                .font(self.skin.body(9.5))
                .foregroundStyle(selectedInk ?? dateInk)
            WorkBuddyNumberText(value: amount, size: 11, weight: .medium)
                .foregroundStyle(selectedInk ?? amountInk)
        }
        .monospacedDigit()
        .padding(.horizontal, 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            if isToday {
                self.currentDayHighlight
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(description)
        .help(description)
    }

    private var labelColor: Color { self.skin.isClassic ? .secondary : self.skin.secondary }

    @ViewBuilder
    private var currentDayHighlight: some View {
        if self.skin.isClassic {
            RoundedRectangle(cornerRadius: 4).fill(self.accentColor.opacity(0.10))
        } else if self.skin.usesUnderline {
            Rectangle().fill(self.skin.surface)
                .overlay(alignment: .bottom) {
                    Rectangle().fill(self.skin.accent).frame(height: max(1, self.skin.borderWidth))
                }
        } else {
            TokenBarSkinShape(skin: self.skin, radius: min(4, self.skin.controlRadius))
                .fill(self.skin.selected)
                .overlay {
                    TokenBarSkinShape(skin: self.skin, radius: min(4, self.skin.controlRadius))
                        .strokeBorder(self.skin.accent.opacity(0.55), lineWidth: max(0.5, self.skin.borderWidth))
                }
        }
    }
}

private struct WorkBuddyCreditsRule: View {
    @Environment(\.tokenBarSkin) private var skin

    var body: some View {
        if self.skin.isClassic {
            Divider()
        } else {
            Rectangle().fill(self.skin.divider).frame(height: 1)
        }
    }
}
