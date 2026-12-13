import AppKit
import SwiftUI

@MainActor
protocol TokenMenuHighlighting: AnyObject {
    func setMenuHighlighted(_ highlighted: Bool)
}

@MainActor
final class TokenMenuRowView: NSView, TokenMenuHighlighting, TokenBarSkinRow {
    static let rowHeight: CGFloat = 42
    static let compactRowHeight: CGFloat = 26

    var onActivate: (() -> Void)?

    private let fixedWidth: CGFloat
    private let compact: Bool
    private let titleField = NSTextField(labelWithString: "")
    private let badgeField = NSTextField(labelWithString: "")
    private let costField = NSTextField(labelWithString: "")
    private let detailField = NSTextField(labelWithString: "")
    private let rateField = NSTextField(labelWithString: "")
    private let trailingField = NSTextField(labelWithString: "")
    private let chevronView = NSImageView()
    private var showsChevron = false
    private var isMenuHighlighted = false
    private var skin = TokenBarSkinStyle.classic
    private var isPressed = false

    init(width: CGFloat, compact: Bool = false) {
        self.fixedWidth = width
        self.compact = compact
        super.init(frame: NSRect(
            x: 0, y: 0, width: width,
            height: compact ? Self.compactRowHeight : Self.rowHeight))

        self.autoresizingMask = [.width]
        self.configureLabel(
            self.titleField,
            font: .systemFont(ofSize: 12.5, weight: .medium))
        self.configureLabel(
            self.badgeField,
            font: .systemFont(ofSize: 8.5, weight: .bold))
        self.badgeField.alignment = .center
        self.badgeField.lineBreakMode = .byClipping
        self.badgeField.cell?.truncatesLastVisibleLine = false
        self.badgeField.drawsBackground = true
        self.badgeField.wantsLayer = true
        self.badgeField.layer?.cornerRadius = 4
        self.badgeField.layer?.borderWidth = 0.5
        self.badgeField.layer?.masksToBounds = true
        self.badgeField.isHidden = true
        self.configureLabel(
            self.costField,
            font: .monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold))
        self.costField.lineBreakMode = .byClipping
        self.costField.cell?.truncatesLastVisibleLine = false
        self.configureLabel(
            self.detailField,
            font: .monospacedDigitSystemFont(ofSize: 10.5, weight: .regular))
        self.configureLabel(
            self.rateField,
            font: .monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold))
        self.rateField.alignment = .right
        self.rateField.isHidden = true
        self.configureLabel(
            self.trailingField,
            font: .monospacedDigitSystemFont(ofSize: 10.5, weight: .regular))
        self.trailingField.alignment = .right

        self.chevronView.image = NSImage(
            systemSymbolName: "chevron.right",
            accessibilityDescription: nil)?.withSymbolConfiguration(
                NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold))
        self.chevronView.imageScaling = .scaleProportionallyDown

        self.addSubview(self.titleField)
        self.addSubview(self.badgeField)
        self.addSubview(self.costField)
        self.addSubview(self.detailField)
        self.addSubview(self.rateField)
        self.addSubview(self.trailingField)
        self.addSubview(self.chevronView)
        self.setAccessibilityElement(true)
        self.setAccessibilityRole(.menuItem)
        self.updateColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var allowsVibrancy: Bool { self.skin.isClassic }

    func applySkin(_ skin: TokenBarSkinStyle) {
        guard self.skin != skin else { return }
        self.skin = skin
        self.updateColors()
        self.needsDisplay = true
    }

    func menuPreview() -> NSView {
        let row = TokenMenuRowView(width: self.fixedWidth, compact: self.compact)
        row.configure(title: self.titleField.stringValue, cost: nil, detail: "",
                      trailing: self.trailingField.stringValue, showsChevron: self.showsChevron,
                      badge: self.badgeField.isHidden ? nil : self.badgeField.stringValue)
        row.applySkin(self.skin)
        return row
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: self.fixedWidth, height: self.compact ? Self.compactRowHeight : Self.rowHeight)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        self.updateColors()
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard self.onActivate != nil, self.bounds.contains(point) else {
            return super.hitTest(point)
        }
        return self
    }

    override func layout() {
        super.layout()
        if self.compact {
            self.layoutCompactRow()
            return
        }

        let leading: CGFloat = 16
        let trailing: CGFloat = 14
        let chevronWidth: CGFloat = self.showsChevron ? 8 : 0
        let chevronGap: CGFloat = self.showsChevron ? 10 : 0
        let chevronX = self.bounds.width - trailing - chevronWidth
        self.chevronView.frame = NSRect(
            x: chevronX,
            y: 15,
            width: chevronWidth,
            height: 12)

        let availableRight = self.bounds.width - trailing - chevronWidth - chevronGap
        let measuredTrailingWidth = ceil(
            (self.trailingField.stringValue as NSString).size(withAttributes: [
                .font: self.trailingField.font ?? NSFont.systemFont(ofSize: 10.5),
            ]).width)
        let trailingWidth = min(112, measuredTrailingWidth + 6)
        let trailingX = availableRight - trailingWidth
        self.trailingField.frame = NSRect(
            x: trailingX,
            y: 22,
            width: trailingWidth,
            height: 16)

        let titleRight = self.trailingField.stringValue.isEmpty
            ? availableRight
            : trailingX - 8
        let titleAreaWidth = max(0, titleRight - leading)
        if self.badgeField.isHidden {
            self.titleField.frame = NSRect(
                x: leading,
                y: 21,
                width: titleAreaWidth,
                height: 17)
            self.badgeField.frame = .zero
        } else {
            let badgeHorizontalPadding: CGFloat = 14
            let measuredBadgeWidth = ceil(
                (self.badgeField.stringValue as NSString).size(withAttributes: [
                    .font: self.badgeField.font ?? NSFont.systemFont(ofSize: 8.5),
                ]).width) + badgeHorizontalPadding
            let badgeWidth = min(50, measuredBadgeWidth)
            let badgeGap: CGFloat = 6
            let maxTitleWidth = max(0, titleAreaWidth - badgeWidth - badgeGap)
            let measuredTitleWidth = ceil(
                (self.titleField.stringValue as NSString).size(withAttributes: [
                    .font: self.titleField.font ?? NSFont.systemFont(ofSize: 12.5),
                ]).width) + 6
            let titleWidth = min(maxTitleWidth, measuredTitleWidth)
            self.titleField.frame = NSRect(
                x: leading,
                y: 21,
                width: titleWidth,
                height: 17)
            self.badgeField.frame = NSRect(
                x: leading + titleWidth + badgeGap,
                y: 23,
                width: badgeWidth,
                height: 13)
        }
        let hasCost = !self.costField.stringValue.isEmpty
        let measuredCostWidth = hasCost
            ? ceil((self.costField.stringValue as NSString).size(withAttributes: [
                .font: self.costField.font ?? NSFont.systemFont(ofSize: 10.5),
            ]).width) + 8
            : 0
        if !self.rateField.isHidden {
            let lineWidth = max(0, availableRight - leading)
            let measuredRateWidth = ceil(
                (self.rateField.stringValue as NSString).size(withAttributes: [
                    .font: self.rateField.font ?? NSFont.systemFont(ofSize: 11.5),
                ]).width) + 6
            let rateWidth = min(measuredRateWidth, lineWidth * 0.6)
            let rateX = leading + lineWidth - rateWidth
            self.rateField.frame = NSRect(
                x: rateX,
                y: 3,
                width: rateWidth,
                height: 17)

            let rateGap = min(10, max(0, lineWidth - rateWidth))
            let detailRight = rateX - rateGap
            let infoWidth = max(0, detailRight - leading)
            let costWidth = min(72, measuredCostWidth, infoWidth * 0.45)
            self.costField.frame = NSRect(
                x: leading,
                y: 4,
                width: costWidth,
                height: 15)
            let costGap = hasCost ? min(4, max(0, infoWidth - costWidth)) : 0
            let detailX = leading + costWidth + costGap
            self.detailField.frame = NSRect(
                x: detailX,
                y: 4,
                width: max(0, detailRight - detailX),
                height: 15)
            return
        }

        self.rateField.frame = .zero
        let costWidth = min(72, measuredCostWidth)
        self.costField.frame = NSRect(
            x: leading,
            y: 4,
            width: costWidth,
            height: 15)
        let detailX = hasCost ? leading + costWidth - 6 : leading
        self.detailField.frame = NSRect(
            x: detailX,
            y: 4,
            width: max(0, availableRight - detailX),
            height: 15)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        self.skin.drawMenuBase(in: self.bounds, selected: self.isMenuHighlighted, insetY: 2)
    }

    override func mouseDown(with event: NSEvent) {
        guard event.type == .leftMouseDown, self.onActivate != nil else {
            super.mouseDown(with: event)
            return
        }
        self.isPressed = self.bounds.contains(self.convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        guard event.type == .leftMouseUp, let onActivate = self.onActivate else {
            super.mouseUp(with: event)
            return
        }
        let point = self.convert(event.locationInWindow, from: nil)
        let shouldActivate = self.isPressed && self.bounds.contains(point)
        self.isPressed = false
        if shouldActivate {
            onActivate()
        }
    }

    override func accessibilityPerformPress() -> Bool {
        guard let onActivate = self.onActivate else {
            return super.accessibilityPerformPress()
        }
        onActivate()
        return true
    }

    func configure(
        title: String,
        cost: String?,
        detail: String,
        trailing: String,
        showsChevron: Bool,
        badge: String? = nil,
        rate: String? = nil)
    {
        self.titleField.stringValue = title
        self.badgeField.stringValue = badge ?? ""
        self.badgeField.isHidden = badge == nil
        self.costField.stringValue = cost ?? ""
        self.costField.isHidden = self.compact || cost == nil
        let trimmedRate = rate?.trimmingCharacters(in: .whitespacesAndNewlines)
        let visibleRate = trimmedRate.flatMap { $0.isEmpty ? nil : $0 }
        self.rateField.stringValue = visibleRate ?? ""
        self.rateField.isHidden = self.compact || visibleRate == nil
        self.costField.lineBreakMode = visibleRate == nil ? .byClipping : .byTruncatingTail
        self.costField.cell?.truncatesLastVisibleLine = visibleRate != nil
        self.detailField.stringValue = cost == nil ? detail : "· \(detail)"
        self.detailField.isHidden = self.compact
        self.trailingField.stringValue = trailing
        self.showsChevron = showsChevron
        self.chevronView.isHidden = !showsChevron
        self.setAccessibilityLabel(
            [title, badge, visibleRate.map { "生成速率 \($0)" }]
                .compactMap { $0 }
                .joined(separator: ", "))
        let accessibleDetail = [cost, detail, trailing].compactMap { $0 }.joined(separator: ". ")
        self.setAccessibilityHelp(accessibleDetail)
        self.needsLayout = true
    }

    private func layoutCompactRow() {
        let leading: CGFloat = 16
        let trailing: CGFloat = 14
        let chevronWidth: CGFloat = self.showsChevron ? 8 : 0
        let chevronGap: CGFloat = self.showsChevron ? 10 : 0
        let availableRight = max(leading, self.bounds.width - trailing - chevronWidth - chevronGap)
        let lineWidth = availableRight - leading
        self.chevronView.frame = NSRect(
            x: max(leading, self.bounds.width - trailing - chevronWidth),
            y: (self.bounds.height - 12) / 2,
            width: chevronWidth, height: 12)

        let measuredTrailingWidth = ceil(
            (self.trailingField.stringValue as NSString).size(withAttributes: [
                .font: self.trailingField.font ?? NSFont.systemFont(ofSize: 10.5),
            ]).width) + 6
        let trailingWidth = self.trailingField.stringValue.isEmpty
            ? 0 : min(112, measuredTrailingWidth, lineWidth * 0.4)
        let trailingX = availableRight - trailingWidth
        self.trailingField.frame = NSRect(
            x: trailingX, y: (self.bounds.height - 16) / 2,
            width: trailingWidth, height: 16)

        let titleAreaWidth = max(0, lineWidth - trailingWidth - (trailingWidth > 0 ? 8 : 0))
        var titleWidth = titleAreaWidth
        if self.badgeField.isHidden {
            self.badgeField.frame = .zero
        } else {
            let measuredBadgeWidth = ceil(
                (self.badgeField.stringValue as NSString).size(withAttributes: [
                    .font: self.badgeField.font ?? NSFont.systemFont(ofSize: 8.5),
                ]).width) + 14
            let badgeWidth = min(50, measuredBadgeWidth, titleAreaWidth * 0.4)
            let badgeGap = min(6, max(0, titleAreaWidth - badgeWidth))
            let measuredTitleWidth = ceil(
                (self.titleField.stringValue as NSString).size(withAttributes: [
                    .font: self.titleField.font ?? NSFont.systemFont(ofSize: 12.5),
                ]).width) + 6
            titleWidth = min(measuredTitleWidth, max(0, titleAreaWidth - badgeWidth - badgeGap))
            self.badgeField.frame = NSRect(
                x: leading + titleWidth + badgeGap, y: (self.bounds.height - 13) / 2,
                width: badgeWidth, height: 13)
        }
        self.titleField.frame = NSRect(
            x: leading, y: (self.bounds.height - 17) / 2,
            width: titleWidth, height: 17)
        self.costField.frame = .zero
        self.detailField.frame = .zero
        self.rateField.frame = .zero
    }

    func setMenuHighlighted(_ highlighted: Bool) {
        guard self.isMenuHighlighted != highlighted else { return }
        self.isMenuHighlighted = highlighted
        self.updateColors()
        self.needsDisplay = true
    }

    private func configureLabel(_ field: NSTextField, font: NSFont) {
        field.font = font
        field.lineBreakMode = .byTruncatingTail
        field.maximumNumberOfLines = 1
        field.cell?.usesSingleLineMode = true
        field.cell?.truncatesLastVisibleLine = true
    }

    private func updateColors() {
        if !self.skin.isClassic {
            let ink = NSColor(self.isMenuHighlighted ? self.skin.onSelected : self.skin.primary)
            let detail = self.isMenuHighlighted ? ink : NSColor(self.skin.secondary)
            let badge = self.isMenuHighlighted ? ink : NSColor(self.skin.badge)
            self.titleField.textColor = ink
            self.badgeField.textColor = badge
            self.badgeField.backgroundColor = badge.withAlphaComponent(0.085)
            self.badgeField.layer?.borderColor = badge.withAlphaComponent(0.42).cgColor
            self.costField.textColor = self.isMenuHighlighted ? ink : NSColor(self.skin.cost)
            self.rateField.textColor = self.isMenuHighlighted ? ink : NSColor(self.skin.speed)
            self.detailField.textColor = detail
            self.trailingField.textColor = detail
            self.chevronView.contentTintColor = detail
        } else if self.isMenuHighlighted {
            self.titleField.textColor = .selectedMenuItemTextColor
            self.badgeField.textColor = .selectedMenuItemTextColor
            self.badgeField.backgroundColor = .selectedMenuItemTextColor.withAlphaComponent(0.16)
            self.badgeField.layer?.borderColor = NSColor.selectedMenuItemTextColor.withAlphaComponent(0.28).cgColor
            self.costField.textColor = .selectedMenuItemTextColor
            self.detailField.textColor = .selectedMenuItemTextColor.withAlphaComponent(0.78)
            self.rateField.textColor = .selectedMenuItemTextColor
            self.trailingField.textColor = .selectedMenuItemTextColor.withAlphaComponent(0.78)
            self.chevronView.contentTintColor = .selectedMenuItemTextColor
        } else {
            self.titleField.textColor = .labelColor
            let badgeAccent = TokenBarVisualStyle.tierBadgeAccentNSColor
            self.badgeField.textColor = badgeAccent
            self.badgeField.backgroundColor = badgeAccent.withAlphaComponent(0.13)
            self.badgeField.layer?.borderColor = badgeAccent.withAlphaComponent(0.26).cgColor
            self.costField.textColor = TokenBarVisualStyle.costAccentNSColor
            self.detailField.textColor = .secondaryLabelColor
            self.rateField.textColor = .labelColor
            self.trailingField.textColor = .secondaryLabelColor
            self.chevronView.contentTintColor = .tertiaryLabelColor
        }
    }
}
