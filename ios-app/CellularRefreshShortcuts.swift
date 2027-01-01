import AppIntents
import Foundation
import Network

// Unlike a URL callback into Shortcuts, these actions let a single shortcut
// own BOTH radio changes. Never throw a preparation error while offline.
struct NeedsCellularRefreshIntent: AppIntent {
    static let title: LocalizedStringResource = "Needs Cellular Refresh"
    static let description = IntentDescription(
        "Run before switching mobile data off. False on Wi-Fi or a direct route. On mobile data, checks permission, pairing and LocalDevVPN first.",
        categoryName: "Sideloaded Apps", searchKeywords: ["cellular", "mobile data"])

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<Bool> {
        let needsPreparation = try await Shortcuts.run("Needs Cellular Refresh") {
            let engine = Engine.shared
            await engine.settleNetworkStatus()
            let links = NetworkStatus.links()
            let route = CellularRefreshSession.route(
                wifi: links.wifi, direct: engine.directConnectionAvailable, mobile: links.mobileData,
                localVPN: CellularRefresh.localVPN, allowed: CellularRefresh.allowed)
            if route == .normal { return false }
            try CellularRefresh.check()
            guard route == .cellular else { throw CellularRefresh.offline }
            return true
        }
        return .result(value: needsPreparation)
    }
}

struct PrepareCellularRefreshIntent: AppIntent {
    static let title: LocalizedStringResource = "Prepare Cellular Refresh"
    static let description = IntentDescription(
        "With LocalDevVPN connected and both Wi-Fi and mobile data off, open the device link. Always restore mobile data next, then pass this result to Finish Cellular Refresh.",
        categoryName: "Sideloaded Apps", searchKeywords: ["cellular", "prepare", "LocalDevVPN"])

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let result: String
        do {
            result = try await Shortcuts.run("Prepare Cellular Refresh") {
                try await CellularRefresh.prepare()
            }
        } catch {
            // Nonempty output even on failure. A thrown error would prevent
            // the following Set Cellular Data / Set Airplane Mode action.
            result = "failed"
        }
        return .result(value: result)
    }
}

struct FinishCellularRefreshIntent: AppIntent, ForegroundContinuableIntent {
    static let title: LocalizedStringResource = "Finish Cellular Refresh"
    static let description = IntentDescription(
        "After restoring mobile data, use the result of Prepare Cellular Refresh. Leave App empty to refresh all eligible apps, or choose one app.",
        categoryName: "Sideloaded Apps", searchKeywords: ["cellular", "refresh", "renew"])

    @Parameter(title: "Preparation Result")
    var preparation: String

    @Parameter(title: "App")
    var app: SideloadedAppEntity?

    static var parameterSummary: some ParameterSummary {
        Summary("Finish cellular refresh with \(\.$preparation)") {
            \.$app
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let selection = app.map { Set([$0.id]) }
        let report = try await Shortcuts.run("Finish Cellular Refresh") {
            try await CellularRefresh.finish(preparation) {
                let outcome = try await Shortcuts.answeringSignIn(for: self) {
                    try await SideloadedAppsManager.shared.refreshForShortcut(selection)
                }
                return try Shortcuts.report(outcome)
            }
        }
        return .result(value: report, dialog: Shortcuts.dialog(report))
    }
}

@MainActor
private enum CellularRefresh {
    private static var session = CellularRefreshSession()

    static var allowed: Bool { UserDefaults.standard.bool(forKey: CellularRefreshSession.preference) }
    static var localVPN: Bool { Loopback.current(deviceIP: Engine.shared.deviceHost) == .localDevVPN }
    static var offline: ShortcutError {
        ShortcutError(L("SideInstaller can't reach Apple: this iPhone has no internet connection. Connect to Wi-Fi or turn on cellular data, then try again."))
    }
    static var unavailable: ShortcutError {
        ShortcutError(L("Cellular refresh failed or expired. Restore mobile data and check the activity log."))
    }

    static func check() throws {
        try Shortcuts.requireNoInstall()
        let engine = Engine.shared
        let apps = SideloadedAppsManager.shared
        guard allowed, !apps.isRefreshing, !apps.isWorking, !engine.isImportingPairing,
              MobileDataMode.shared.prompt == nil else {
            engine.log("Cellular refresh: check Settings > Cellular refresh in Shortcuts and wait for other operations to finish.")
            throw unavailable
        }
        guard engine.hasPairingFile else {
            throw ShortcutError(L("Pairing file missing — pairing must run first."))
        }
        guard localVPN else {
            throw ShortcutError(L("LocalDevVPN isn't connected. Connect it, then try again."))
        }
    }

    static func prepare() async throws -> String {
        guard let id = session.begin() else { throw unavailable }
        do {
            let deadline = ContinuousClock.now.advanced(by: .seconds(4))
            while true {
                try Task.checkCancellation()
                let links = NetworkStatus.links()
                if !links.wifi && !links.mobileData && localVPN { break }
                guard .now < deadline else {
                    Engine.shared.log("Cellular refresh: Wi-Fi or mobile data still on, or LocalDevVPN unavailable.")
                    throw unavailable
                }
                try await Task.sleep(for: .milliseconds(200))
            }
            try check()
            guard let tunnel = await Engine.shared.prepareCellularTunnel(),
                  !Task.isCancelled, allowed, localVPN, session.prepared(id, tunnel: tunnel) else {
                Engine.shared.log("Cellular refresh: no verified tunnel before the deadline.")
                throw unavailable
            }
            return id.uuidString
        } catch {
            session.end(id)
            throw error
        }
    }

    static func finish(_ result: String, refresh: () async throws -> String) async throws -> String {
        guard let id = UUID(uuidString: result), let tunnel = session.consume(id) else {
            throw unavailable
        }
        defer { session.end(id) }
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while true {
            try Task.checkCancellation()
            let links = NetworkStatus.links()
            if (links.mobileData || links.wifi), await NetworkStatus.internetPath().status == .satisfied {
                break
            }
            guard .now < deadline else { throw offline }
            try await Task.sleep(for: .milliseconds(250))
        }
        try check()
        return try await CellularRefreshSession.$requiredTunnel.withValue(tunnel) {
            try await refresh()
        }
    }
}
