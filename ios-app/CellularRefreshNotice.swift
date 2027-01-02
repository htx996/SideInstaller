import Foundation
import UserNotifications

/// Only counts and fixed messages may appear on a lock screen. The detailed
/// report stays in Shortcuts and goes through the regular log redactor.
enum CellularRefreshNotice: Equatable {
    static let preference = "cellularRefreshResultNotifications"
    case completed(refreshed: Int, total: Int)
    case failed

    var body: String {
        switch self {
        case let .completed(count, total):
            let summary = L("Refreshed %d of %d apps.", count, total)
            return count < total ? summary + " " + L("Check the activity log for details.") : summary
        case .failed:
            return L("Cellular refresh failed. Check the activity log.")
        }
    }

    static func canDeliver(_ status: UNAuthorizationStatus) -> Bool {
        switch status {
        case .authorized, .provisional, .ephemeral: return true
        default: return false
        }
    }

    /// Never prompt in an intent. A notification failure cannot undo a
    /// successful renewal or change the error that Shortcuts receives.
    @MainActor
    func post() async {
        guard !Task.isCancelled, UserDefaults.standard.bool(forKey: Self.preference) else { return }
        let center = UNUserNotificationCenter.current()
        let status = await center.notificationSettings().authorizationStatus
        guard Self.canDeliver(status), !Task.isCancelled else { return }
        let content = UNMutableNotificationContent()
        content.title = L("Cellular refresh")
        content.body = body
        let request = UNNotificationRequest(identifier: "cellular-refresh-" + UUID().uuidString,
                                            content: content, trigger: nil)
        do {
            try await center.add(request)
        } catch {
            Engine.shared.log("Cellular refresh: notification delivery failed.")
        }
    }

    /// Only wrap the online actions. Prepare must always return its token so
    /// Shortcuts can restore the radio first, even after a failed preparation.
    @MainActor
    static func run<T>(_ action: String, _ work: () async throws -> T) async throws -> T {
        do {
            return try await Shortcuts.run(action, work)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            await Self.failed.post()
            throw error
        }
    }
}

struct CellularRefreshResult {
    let report: String
    let notice: CellularRefreshNotice

    @MainActor
    init(_ outcome: SideloadedAppsManager.RefreshOutcome) throws {
        report = try Shortcuts.report(outcome)
        notice = .completed(refreshed: outcome.refreshed, total: outcome.jobs.count)
    }
}
