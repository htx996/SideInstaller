import Foundation

/// Shortcuts restores connectivity between actions. Only the original process
/// may consume a successful preparation, once, against the same device tunnel.
struct CellularRefreshSession {
    static let preference = "allowCellularRefreshShortcuts"
    @TaskLocal static var requiredTunnel: UUID?

    enum RefreshNetwork: String { case wifi, cellular, unavailable }

    static func network(online: Bool, wifi: Bool, mobile: Bool, usesMobile: Bool) -> RefreshNetwork {
        guard online else { return .unavailable }
        if wifi { return usesMobile ? .unavailable : .wifi }
        return mobile && usesMobile ? .cellular : .unavailable
    }

    enum Route: Equatable { case normal, cellular, unavailable }

    static func route(wifi: Bool, direct: Bool, mobile: Bool, localVPN: Bool,
                      allowed: Bool) -> Route {
        if wifi || direct { return .normal }
        return mobile && localVPN && allowed ? .cellular : .unavailable
    }

    /// An interface with an address isn't proof that cellular data is usable.
    /// Give the switch time to settle, then verify the paired tunnel itself.
    enum Readiness: Equatable { case wait, verify, wifi, vpn }

    static func readiness(wifi: Bool, mobile: Bool, localVPN: Bool, elapsed: Duration) -> Readiness {
        if wifi { return elapsed < .seconds(6) ? .wait : .wifi }
        if !localVPN { return elapsed < .seconds(6) ? .wait : .vpn }
        if mobile && elapsed < .seconds(2) { return .wait }
        return .verify
    }

    /// Carry only fixed reason codes across the offline step, never a raw
    /// error, a device identifier or a user-supplied string.
    enum Problem: String, Error, CaseIterable {
        case disabled, busy, pairing, wifi, vpn, tunnel, interrupted
        case installing, refreshing, readingApps, importingPairing, mobilePrompt
        case opening, waitingForFinish

        var output: String { "failed:" + rawValue }

        init?(output: String) {
            guard output.hasPrefix("failed:") else { return nil }
            self.init(rawValue: String(output.dropFirst("failed:".count)))
        }
    }

    /// A read started by the apps page or by the previous run's final
    /// inventory refresh can outlive that run. Only wait for reads, never
    /// for a prompt, install or another signing operation while offline.
    @MainActor
    static func settledBlocker(until deadline: ContinuousClock.Instant,
                               poll: Duration = .milliseconds(200),
                               check: () -> Problem?) async throws -> Problem? {
        while true {
            try Task.checkCancellation()
            guard let problem = check() else { return nil }
            let now = ContinuousClock.now
            guard problem == .readingApps, now < deadline else { return problem }
            try await Task.sleep(for: min(poll, now.duration(to: deadline)))
        }
    }

    private enum Phase {
        case idle
        case opening(UUID)
        case ready(UUID, UUID, ContinuousClock.Instant)
        case refreshing(UUID)
    }

    private var phase = Phase.idle

    func conflict(now: ContinuousClock.Instant = .now) -> Problem? {
        switch phase {
        case .idle: return nil
        case .opening: return .opening
        case .ready(_, _, let deadline): return now < deadline ? .waitingForFinish : nil
        case .refreshing: return .refreshing
        }
    }

    mutating func begin(now: ContinuousClock.Instant = .now) -> UUID? {
        guard conflict(now: now) == nil else { return nil }
        let id = UUID()
        phase = .opening(id)
        return id
    }

    mutating func prepared(_ id: UUID, tunnel: UUID,
                           now: ContinuousClock.Instant = .now) -> Bool {
        guard case .opening(id) = phase else { return false }
        phase = .ready(id, tunnel, now.advanced(by: .seconds(45)))
        return true
    }

    mutating func consume(_ id: UUID, now: ContinuousClock.Instant = .now) -> UUID? {
        guard case .ready(id, let tunnel, let deadline) = phase else { return nil }
        guard now < deadline else {
            phase = .idle
            return nil
        }
        phase = .refreshing(id)
        return tunnel
    }

    mutating func end(_ id: UUID) {
        switch phase {
        case .opening(id), .ready(id, _, _), .refreshing(id): phase = .idle
        default: break
        }
    }

    /// A synchronous FFI call cannot be cancelled by Swift. Stop waiting for
    /// it so the next shortcut action can restore the radio. A late answer
    /// cannot create a usable session or finish a newer attempt.
    static func open(within timeout: Duration,
                     start: (@escaping @Sendable (UUID?) -> Void) -> Void) async -> UUID? {
        let (stream, output) = AsyncStream<UUID>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let timer = Task {
            try? await Task.sleep(for: timeout)
            output.finish()
        }
        defer {
            timer.cancel()
            output.finish()
        }
        start { value in
            if let value { output.yield(value) }
            output.finish()
        }
        for await id in stream { return Task.isCancelled ? nil : id }
        return nil
    }
}
