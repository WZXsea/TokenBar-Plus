import Foundation

public enum TokenBarSkinID: String, CaseIterable, Identifiable, Codable, Sendable {
    case glass, graphite, midnight, paper, amber
    case vfd, swiss, cyber, celadon, pop, abyss

    public var id: Self { self }
    public var displayName: String { self.definition?.name ?? "经典毛玻璃" }
    public var englishName: String { self.definition?.englishName ?? "Frosted Glass" }
    public var summary: String { self.definition?.summary ?? "跟随系统外观与原有强调色" }
    public var isDark: Bool? { self.definition?.dark }
    public var supportsTransparency: Bool { self == .glass }
    public var definition: TokenBarSkinDefinition? { TokenBarSkinDefinition.builtIns[self] }
}

public struct TokenBarAppearancePreferences: Codable, Hashable, Sendable {
    public static let currentVersion = 1
    public private(set) var version = Self.currentVersion
    public var skin: TokenBarSkinID = .graphite
    public var followsSystem = false
    public var lightSkin: TokenBarSkinID = .paper
    public var darkSkin: TokenBarSkinID = .graphite
    public var textureEnabled = true
    public var compact = false
    public var glassOpacity: Double = 0 {
        didSet { self.glassOpacity = Self.clamp(self.glassOpacity) }
    }

    public init(skin: TokenBarSkinID = .graphite) { self.skin = skin }

    public func resolvedID(isDark: Bool) -> TokenBarSkinID {
        self.followsSystem ? (isDark ? self.darkSkin : self.lightSkin) : self.skin
    }

    public mutating func select(_ id: TokenBarSkinID, isDark: Bool) {
        if !self.followsSystem {
            self.skin = id
        } else if isDark {
            self.darkSkin = id
        } else {
            self.lightSkin = id
        }
    }

    private static func clamp(_ value: Double) -> Double {
        value.isFinite ? min(1, max(0, value)) : 0
    }

    public init(from decoder: Decoder) throws {
        self.init()
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        if fields.contains(.version), (try? fields.decode(Int.self, forKey: .version)) != Self.currentVersion {
            return
        }
        self.skin = (try? fields.decode(TokenBarSkinID.self, forKey: .skin)) ?? self.skin
        self.followsSystem = (try? fields.decode(Bool.self, forKey: .followsSystem)) ?? self.followsSystem
        self.lightSkin = (try? fields.decode(TokenBarSkinID.self, forKey: .lightSkin)) ?? self.lightSkin
        self.darkSkin = (try? fields.decode(TokenBarSkinID.self, forKey: .darkSkin)) ?? self.darkSkin
        self.textureEnabled = (try? fields.decode(Bool.self, forKey: .textureEnabled)) ?? self.textureEnabled
        self.compact = (try? fields.decode(Bool.self, forKey: .compact)) ?? self.compact
        self.glassOpacity = Self.clamp((try? fields.decode(Double.self, forKey: .glassOpacity)) ?? 0)
    }

    static func load(from defaults: UserDefaults, key: String, prefix: String) -> Self {
        if let data = defaults.data(forKey: key) {
            return (try? JSONDecoder().decode(Self.self, from: data)) ?? Self()
        }
        let existing = defaults.dictionaryRepresentation().keys.contains { $0.hasPrefix(prefix + ".") && $0 != key }
        let initial = Self(skin: existing ? .glass : .graphite)
        initial.store(in: defaults, key: key)
        return initial
    }

    func store(in defaults: UserDefaults, key: String) {
        if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: key)
        }
    }
}

/// Portable, data-only theme catalogue. A malformed entry cannot prevent
/// other installed definitions from loading or select a material at runtime.
public struct TokenBarSkinDefinition: Decodable, Sendable {
    public let id: TokenBarSkinID
    public let version: Int
    public let name: String
    public let englishName: String
    public let summary: String
    public let dark: Bool?
    public let colors: [String: String]
    public let series: [String]
    public let typeface: String
    public let texture: String
    public let decoration: String
    public let chart: String
    public let selection: String
    public let sections: String
    public let windowRadius: Double
    public let cardRadius: Double
    public let controlRadius: Double
    public let barRadius: Double
    public let stroke: Double
    public let glow: Double
    public let textureOpacity: Double

    public static let builtIns: [TokenBarSkinID: Self] = {
        var bundle = Bundle.main.url(forResource: "TokenBar_TokenBarCore", withExtension: "bundle")
            .flatMap(Bundle.init(url:))
        if bundle == nil && Bundle.main.bundleURL.pathExtension != "app" { bundle = Bundle.module }
        guard let url = bundle?.url(forResource: "TokenBarSkins", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return [:] }
        return TokenBarSkinDefinition.catalog(from: data)
    }()

    private struct Entry: Decodable {
        let value: TokenBarSkinDefinition?
        init(from decoder: Decoder) throws { self.value = try? TokenBarSkinDefinition(from: decoder) }
    }

    static func catalog(from data: Data) -> [TokenBarSkinID: Self] {
        let entries = (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
        var result: [TokenBarSkinID: Self] = [:]
        for entry in entries {
            if let definition = entry.value, definition.isValid, result[definition.id] == nil {
                result[definition.id] = definition
            }
        }
        return result
    }

    private var isValid: Bool {
        let required = ["background", "surface", "elevated", "primary", "secondary", "accent",
                        "warning", "danger", "success", "border", "divider", "selected", "speed", "line", "badge"]
        return self.version == 1 && !self.name.isEmpty && !self.englishName.isEmpty
            && (self.id == .glass) == (self.dark == nil)
            && required.allSatisfy { self.colors[$0] != nil }
            && (4...16).contains(self.series.count)
            && (Array(self.colors.values) + self.series).allSatisfy {
                $0.utf8.count == 7 && $0.first == "#" && $0.dropFirst().allSatisfy(\.isHexDigit)
            }
            && ["system", "rounded", "mono", "serif", "song", "poster"].contains(self.typeface)
            && ["none", "grain", "paper", "scan", "grid", "dots"].contains(self.texture)
            && ["plain", "highlight", "halo", "rule", "stripes", "led", "index", "chamfer", "seal", "zine", "rim"].contains(self.decoration)
            && ["standard", "line", "steps", "dots", "ink", "prism", "sonar"].contains(self.chart)
            && ["native", "fill", "underline", "outline", "sticker"].contains(self.selection)
            && ["plain", "cards", "sticker"].contains(self.sections)
            && (0...30).contains(self.windowRadius) && (0...22).contains(self.cardRadius)
            && (0...20).contains(self.controlRadius) && (0...12).contains(self.barRadius)
            && (0.5...2.5).contains(self.stroke) && (0...10).contains(self.glow)
            && (0...0.2).contains(self.textureOpacity)
    }
}
