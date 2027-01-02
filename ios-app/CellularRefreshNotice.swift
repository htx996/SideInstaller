import Foundation
import UserNotifications

/// Only counts and fixed messages may appear on a lock screen. The detailed
/// report stays in Shortcuts and goes through the regular log redactor.
enum RefreshNotice: Equatable {
    enum Source: String {
        case wifi, cellular

        var title: String {
            switch self {
            case .wifi: return L("Wi-Fi refresh")
            case .cellular: return L("Cellular refresh")
            }
        }

        var failure: String {
            switch self {
            case .wifi: return L("Wi-Fi refresh failed. Check the activity log.")
            case .cellular: return L("Cellular refresh failed. Check the activity log.")
            }
        }
    }

    // Keep the opt-in from builds that only notified for cellular refresh.
    static let preference = "cellularRefreshResultNotifications"
    case completed(refreshed: Int, total: Int)
    case failed

    func body(for source: Source) -> String {
        switch self {
        case let .completed(count, total):
            let summary = L("Refreshed %d of %d apps.", count, total)
            return count < total ? summary + " " + L("Check the activity log for details.") : summary
        case .failed:
            return source.failure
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
    func post(for source: Source) async {
        guard !Task.isCancelled, UserDefaults.standard.bool(forKey: Self.preference) else { return }
        let center = UNUserNotificationCenter.current()
        let status = await center.notificationSettings().authorizationStatus
        guard Self.canDeliver(status), !Task.isCancelled else { return }
        let content = UNMutableNotificationContent()
        content.title = source.title
        content.body = body(for: source)
        let request = UNNotificationRequest(identifier: source.rawValue + "-refresh-" + UUID().uuidString,
                                            content: content, trigger: nil)
        do {
            try await center.add(request)
        } catch {
            Engine.shared.log("Shortcuts: \(source.rawValue) refresh notification delivery failed.")
        }
    }

    /// Only wrap the online actions. Prepare must always return its token so
    /// Shortcuts can restore the radio first, even after a failed preparation.
    @MainActor
    static func run<T>(_ action: String, source: Source, _ work: () async throws -> T) async throws -> T {
        do {
            return try await Shortcuts.run(action, work)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            await Self.failed.post(for: source)
            throw error
        }
    }
}

struct ShortcutRefreshResult {
    let report: String
    let summary: String
    let notice: RefreshNotice

    @MainActor
    init(_ outcome: SideloadedAppsManager.RefreshOutcome) throws {
        report = try Shortcuts.report(outcome)
        summary = L("Refreshed %d of %d apps.", outcome.refreshed, outcome.jobs.count)
        notice = .completed(refreshed: outcome.refreshed, total: outcome.jobs.count)
    }
}
