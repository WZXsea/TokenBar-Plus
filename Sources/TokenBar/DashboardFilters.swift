import Observation
import TokenBarCore
#if DEBUG
import Foundation
#endif

/// NSMenu rebuilds its hosting views on every open. Keep only deliberate
/// selections in the controller, separately for each platform. Hover remains local.
@MainActor
final class DashboardFilterStore {
    private var selections: [DashboardScope: DashboardFilters] = [:]

    subscript(scope: DashboardScope) -> DashboardFilters {
        if let existing = self.selections[scope] { return existing }
        let filters = DashboardFilters()
        self.selections[scope] = filters
        return filters
    }
}

@MainActor @Observable
final class DashboardFilters {
    var speedScope: SpeedAgentScope = .main {
        didSet { if oldValue != self.speedScope { self.speedModel = nil } }
    }
    var speedModel: String?
    var range: ActivityHistoryRange = .month {
        didSet { if oldValue != self.range { self.selectedID = nil } }
    }
    var hiddenModels = Set<String>()
    var selectedID: String?

    init() {
        #if DEBUG
        let environment = ProcessInfo.processInfo.environment
        self.speedModel = environment["TOKENBAR_DEMO_SPEED_MODEL"]
        self.range = environment["TOKENBAR_DEMO_HISTORY_RANGE"].flatMap(ActivityHistoryRange.init(rawValue:)) ?? .month
        self.hiddenModels = Set((environment["TOKENBAR_DEMO_HIDDEN_MODELS"] ?? "").split(separator: ",").map(String.init))
        #endif
    }
}
