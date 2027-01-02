import AppIntents
import Foundation
import Network

/// A stable value for an If action before either shortcut touches the VPN.
/// Only an online mobile path may enter the data-off/data-on sequence.
/// A stale pdp_ip address by itself is not evidence that data was enabled.
struct RefreshNetworkIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Refresh Network"
    static let description = IntentDescription(
        "Returns wifi, cellular or unavailable before a scheduled refresh. Does not switch networks.",
        categoryName: "Sideloaded Apps", searchKeywords: ["refresh", "Wi-Fi", "cellular"])

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let network = try await Shortcuts.run("Get Refresh Network") {
            let path = await NetworkStatus.internetPath()
            let links = NetworkStatus.links()
            let mode = CellularRefreshSession.network(
                online: path.status == .satisfied, wifi: links.wifi,
                mobile: links.mobileData, usesMobile: path.usesInterfaceType(.cellular))
            Engine.shared.log("Shortcuts: refresh network = \(mode.rawValue)")
            return mode.rawValue
        }
        return .result(value: network)
    }
}

// Unlike a URL callback into Shortcuts, these actions let a single shortcut
// own BOTH radio changes. Never throw a preparation error while offline.
struct NeedsCellularRefreshIntent: AppIntent {
    static let title: LocalizedStringResource = "Needs Cellular Refresh"
    static let description = IntentDescription(
        "Run before switching mobile data off. False on Wi-Fi or a direct route. On mobile data, checks permission, pairing and LocalDevVPN first.",
        categoryName: "Sideloaded Apps", searchKeywords: ["cellular", "mobile data"])

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<Bool> {
        let needsPreparation = try await RefreshNotice.run("Needs Cellular Refresh", source: .cellular) {
            let engine = Engine.shared
            await engine.settleNetworkStatus()
            let links = NetworkStatus.links()
            let route = CellularRefreshSession.route(
                wifi: links.wifi, direct: engine.directConnectionAvailable, mobile: links.mobileData,
                localVPN: CellularRefresh.localVPN, allowed: CellularRefresh.allowed)
            if route == .normal { return false }
            try await CellularRefresh.check(stage: "preflight", starting: true)
            guard route == .cellular else { throw CellularRefresh.offline }
            return true
        }
        return .result(value: needsPreparation)
    }
}

struct PrepareCellularRefreshIntent: AppIntent {
    static let title: LocalizedStringResource = "Prepare Cellular Refresh"
    static let description = IntentDescription(
        "Keep Wi-Fi off and LocalDevVPN connected. Turn off mobile data or use Airplane Mode to open the device link. Always restore mobile data next, then pass this result to Finish Cellular Refresh.",
        categoryName: "Sideloaded Apps", searchKeywords: ["cellular", "prepare", "LocalDevVPN"])

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let result: String
        do {
            result = try await Shortcuts.run("Prepare Cellular Refresh") {
                do {
                    return try await CellularRefresh.prepare()
                } catch let problem as CellularRefreshSession.Problem {
                    Engine.shared.log("Cellular refresh: preparation failed (\(problem.rawValue)). Restore mobile data next.")
                    return problem.output
                }
            }
        } catch {
            // Nonempty output even on failure. A thrown error would prevent
            // the following Set Cellular Data / Set Airplane Mode action.
            result = CellularRefreshSession.Problem.interrupted.output
        }
        return .result(value: result)
    }
}

struct FinishCellularRefreshIntent: AppIntent, ForegroundContinuableIntent {
    static let title: LocalizedStringResource = "Finish Cellular Refresh"
    static let description = IntentDescription(
        "Restore mobile data or turn off Airplane Mode first. Use the result of Prepare Cellular Refresh. Leave App empty to refresh all eligible apps, or choose one app.",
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
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let selection = app.map { Set([$0.id]) }
        let result = try await RefreshNotice.run("Finish Cellular Refresh", source: .cellular) {
            try await CellularRefresh.finish(preparation) {
                let outcome = try await Shortcuts.answeringSignIn(for: self) {
                    try await SideloadedAppsManager.shared.refreshForShortcut(selection)
                }
                return try ShortcutRefreshResult(outcome)
            }
        }
        Engine.shared.log("Shortcuts: Finish Cellular Refresh completed. \(result.report)")
        await result.notice.post(for: .cellular)
        return .result(value: result.report)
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

    typealias Problem = CellularRefreshSession.Problem

    static func error(_ problem: Problem) -> ShortcutError {
        switch problem {
        case .disabled: return ShortcutError(L("Enable cellular refresh in SI Cellular settings first."))
        case .busy: return ShortcutError(L("Another task is running. Wait for it to finish, then run the whole shortcut."))
        case .installing: return ShortcutError(L("An install is already running. Wait for it to finish, then try again."))
        case .refreshing: return ShortcutError(L("Apps are already being refreshed. Wait for that refresh to finish."))
        case .readingApps: return ShortcutError(L("SI Cellular is still reading the app list. Retry when it finishes."))
        case .importingPairing: return ShortcutError(L("Wait for the pairing file import to finish."))
        case .mobilePrompt: return ShortcutError(L("Return to SI Cellular and finish or cancel Mobile Data Mode first."))
        case .opening: return ShortcutError(L("Another shortcut is preparing the device connection. Let it finish first."))
        case .waitingForFinish: return ShortcutError(L("A previous Prepare is waiting for Finish. If interrupted, wait 45 seconds before restarting the shortcut."))
        case .pairing: return ShortcutError(L("Pairing file missing — pairing must run first."))
        case .wifi: return ShortcutError(L("Wi-Fi is still connected. Turn it off before running the cellular shortcut."))
        case .vpn: return ShortcutError(L("LocalDevVPN isn't connected. Connect it, then try again."))
        case .tunnel: return ShortcutError(L("The paired device did not respond through LocalDevVPN. Restore mobile data and check the activity log."))
        case .interrupted: return unavailable
        }
    }

    static func blocker(starting: Bool) -> Problem? {
        let engine = Engine.shared
        let apps = SideloadedAppsManager.shared
        if !allowed { return .disabled }
        if starting, let conflict = session.conflict() { return conflict }
        if engine.isRunning { return .installing }
        if engine.isImportingPairing { return .importingPairing }
        // The "you can turn Airplane Mode off" notice owns no device work.
        if let prompt = MobileDataMode.shared.prompt, prompt != .canTurnOff { return .mobilePrompt }
        if apps.isRefreshing { return .refreshing }
        if !engine.hasPairingFile { return .pairing }
        if apps.isWorking { return .readingApps }
        return nil
    }

    static func waitForAccess(stage: String, starting: Bool,
                              until deadline: ContinuousClock.Instant) async throws {
        var waiting = false
        let problem = try await CellularRefreshSession.settledBlocker(until: deadline) {
            let reason = blocker(starting: starting)
            if reason == .readingApps && !waiting {
                waiting = true
                Engine.shared.log("Cellular refresh: \(stage) waiting for app inventory.")
            }
            return reason
        }
        // A different main-actor task can resume across any suspension.
        if let reason = problem ?? blocker(starting: starting) {
            Engine.shared.log("Cellular refresh: \(stage) blocked (\(reason.rawValue)).")
            throw reason
        }
        if waiting { Engine.shared.log("Cellular refresh: \(stage) app inventory released.") }
    }

    static func check(stage: String, starting: Bool) async throws {
        do {
            try await waitForAccess(stage: stage, starting: starting,
                                    until: ContinuousClock.now.advanced(by: .seconds(4)))
        } catch let problem as Problem {
            throw error(problem)
        }
        guard localVPN else { throw error(.vpn) }
    }

    static func prepare() async throws -> String {
        // Both checks share one allowance, so the radio is not left off for
        // two full waits. Never replace a pending token or interrupt a signer.
        let deadline = ContinuousClock.now.advanced(by: .seconds(4))
        try await waitForAccess(stage: "prepare", starting: true, until: deadline)
        guard let id = session.begin() else { throw session.conflict() ?? Problem.busy }
        do {
            let start = ContinuousClock.now
            var previous: String?
            while true {
                try Task.checkCancellation()
                let links = NetworkStatus.links()
                let vpn = localVPN
                let state = "Wi-Fi=\(links.wifi), cellularInterface=\(links.mobileData), LocalDevVPN=\(vpn)"
                if state != previous {
                    Engine.shared.log("Cellular refresh: " + state)
                    previous = state
                }
                switch CellularRefreshSession.readiness(wifi: links.wifi, mobile: links.mobileData,
                                                        localVPN: vpn, elapsed: start.duration(to: .now)) {
                case .wait:
                    try await Task.sleep(for: .milliseconds(200))
                    continue
                case .wifi: throw Problem.wifi
                case .vpn: throw Problem.vpn
                case .verify: break
                }
                break
            }
            try await waitForAccess(stage: "before tunnel", starting: false, until: deadline)
            let tunnel = await Engine.shared.prepareCellularTunnel()
            try Task.checkCancellation()
            guard allowed else { throw Problem.disabled }
            guard localVPN else { throw Problem.vpn }
            guard !NetworkStatus.links().wifi else { throw Problem.wifi }
            guard let tunnel, session.prepared(id, tunnel: tunnel) else {
                Engine.shared.log("Cellular refresh: no verified tunnel before the deadline.")
                throw Problem.tunnel
            }
            Engine.shared.log("Cellular refresh: paired device responded. Restore mobile data.")
            return id.uuidString
        } catch {
            session.end(id)
            throw error
        }
    }

    static func finish(_ result: String, refresh: () async throws -> ShortcutRefreshResult) async throws -> ShortcutRefreshResult {
        let value = result.trimmingCharacters(in: .whitespacesAndNewlines)
        if let problem = Problem(output: value) { throw error(problem) }
        guard let id = UUID(uuidString: value), let tunnel = session.consume(id) else {
            Engine.shared.log("Cellular refresh: no matching live preparation. Run the whole shortcut within 45 seconds.")
            throw unavailable
        }
        defer { session.end(id) }
        // Rejoining a carrier after Airplane Mode can take longer than a data toggle.
        let deadline = ContinuousClock.now.advanced(by: .seconds(25))
        while true {
            try Task.checkCancellation()
            let links = NetworkStatus.links()
            if (links.mobileData || links.wifi), localVPN, await NetworkStatus.internetPath().status == .satisfied {
                Engine.shared.log("Cellular refresh: internet restored (\(links.summary)), LocalDevVPN connected.")
                break
            }
            guard .now < deadline else { throw (localVPN ? offline : error(.vpn)) }
            try await Task.sleep(for: .milliseconds(250))
        }
        try await check(stage: "finish", starting: false)
        return try await CellularRefreshSession.$requiredTunnel.withValue(tunnel) {
            try await refresh()
        }
    }
}
