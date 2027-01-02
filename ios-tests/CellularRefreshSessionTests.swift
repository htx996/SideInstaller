import Foundation
import Testing
@testable import SideInstaller

@Suite("Cellular refresh handoff")
struct CellularRefreshSessionTests {
    @Test("The scheduled shortcuts never both run or enable data from a stale address")
    func scheduledNetworks() {
        for mask in 0..<16 {
            let online = mask & 1 != 0, wifi = mask & 2 != 0
            let mobile = mask & 4 != 0, usesMobile = mask & 8 != 0
            let mode = CellularRefreshSession.network(online: online, wifi: wifi,
                                                       mobile: mobile, usesMobile: usesMobile)
            switch mask {
            case 3, 7: #expect(mode.rawValue == "wifi")
            case 13: #expect(mode.rawValue == "cellular")
            default: #expect(mode.rawValue == "unavailable")
            }
        }
    }

    @Test("An address on the cellular interface cannot veto a paired device check forever")
    func switchingRadios() {
        typealias Session = CellularRefreshSession
        #expect(Session.readiness(wifi: false, mobile: false, localVPN: true, elapsed: .zero) == .verify)
        #expect(Session.readiness(wifi: false, mobile: true, localVPN: true, elapsed: .seconds(1)) == .wait)
        #expect(Session.readiness(wifi: false, mobile: true, localVPN: true, elapsed: .seconds(2)) == .verify)
        for mobile in [true, false] {
            #expect(Session.readiness(wifi: false, mobile: mobile, localVPN: false, elapsed: .seconds(3)) == .wait)
            #expect(Session.readiness(wifi: false, mobile: mobile, localVPN: false, elapsed: .seconds(6)) == .vpn)
            #expect(Session.readiness(wifi: true, mobile: mobile, localVPN: true, elapsed: .seconds(6)) == .wifi)
        }
    }

    @Test("Preparation problems survive restoring the radio and cannot become session IDs")
    func preparationProblems() {
        typealias Problem = CellularRefreshSession.Problem
        for problem in Problem.allCases {
            #expect(Problem(output: problem.output) == problem)
            #expect(UUID(uuidString: problem.output) == nil)
        }
        #expect(Problem(output: UUID().uuidString) == nil)
        #expect(Problem(output: "failed:unknown") == nil)
    }

    @Test("Wi-Fi and direct routes win. Cellular needs both opt-in and LocalDevVPN.")
    func routes() {
        for flags in 0..<32 {
            let wifi = flags & 1 != 0, direct = flags & 2 != 0, mobile = flags & 4 != 0
            let vpn = flags & 8 != 0, allowed = flags & 16 != 0
            let route = CellularRefreshSession.route(wifi: wifi, direct: direct, mobile: mobile,
                                                     localVPN: vpn, allowed: allowed)
            if wifi || direct { #expect(route == .normal) }
            else if flags == 28 { #expect(route == .cellular) }
            else { #expect(route == .unavailable) }
        }
    }

    @Test("Only the right token can consume the verified connection, exactly once")
    func handoff() throws {
        var state = CellularRefreshSession()
        let idAttempt = state.begin()
        let id = try #require(idAttempt)
        let tunnel = UUID()
        #expect(state.consume(id) == nil)
        #expect(state.begin() == nil)
        #expect(state.prepared(UUID(), tunnel: tunnel) == false)
        #expect(state.prepared(id, tunnel: tunnel) == true)
        #expect(state.consume(UUID()) == nil)
        #expect(state.consume(id) == tunnel)
        #expect(state.consume(id) == nil)
        state.end(UUID())
        #expect(state.begin() == nil)
        state.end(id)
        #expect(state.begin() != nil)
    }

    @Test("Expired tokens, a fresh process and abandoned preparations cannot resume")
    func expiry() throws {
        var state = CellularRefreshSession()
        let now = ContinuousClock.now
        let firstAttempt = state.begin(now: now)
        let first = try #require(firstAttempt)
        #expect(state.prepared(first, tunnel: UUID(), now: now) == true)
        var restarted = CellularRefreshSession()
        #expect(restarted.consume(first) == nil)
        let later = now.advanced(by: .seconds(45))
        #expect(state.consume(first, now: later) == nil)
        let nextAttempt = state.begin(now: later)
        let next = try #require(nextAttempt)
        state.end(next)
        let lastAttempt = state.begin(now: later)
        let last = try #require(lastAttempt)
        #expect(state.prepared(next, tunnel: UUID()) == false)
        #expect(state.prepared(last, tunnel: UUID(), now: later) == true)
        #expect(state.begin(now: later.advanced(by: .seconds(46))) != nil)
    }

    @Test("An immediate retry cannot steal a pending or a running refresh")
    func pendingPreparation() throws {
        var state = CellularRefreshSession()
        let now = ContinuousClock.now
        let retry = now.advanced(by: .milliseconds(20_234))
        let idAttempt = state.begin(now: now)
        let id = try #require(idAttempt)
        #expect(state.conflict(now: now) == .opening)
        let tunnel = UUID()
        #expect(state.prepared(id, tunnel: tunnel, now: now) == true)
        #expect(state.conflict(now: retry) == .waitingForFinish)
        #expect(state.begin(now: retry) == nil)
        #expect(state.consume(id, now: retry) == tunnel)
        let later = now.advanced(by: .seconds(60))
        #expect(state.conflict(now: later) == .refreshing)
        #expect(state.begin(now: later) == nil)
        state.end(id)
        #expect(state.conflict(now: later) == nil)
    }

    @Test("An abandoned prepared session expires without extending on a retry")
    func abandonedPreparation() throws {
        var state = CellularRefreshSession()
        let now = ContinuousClock.now
        let idAttempt = state.begin(now: now)
        let id = try #require(idAttempt)
        #expect(state.prepared(id, tunnel: UUID(), now: now) == true)
        #expect(state.begin(now: now.advanced(by: .milliseconds(20_234))) == nil)
        let deadline = now.advanced(by: .seconds(45))
        #expect(state.conflict(now: deadline) == nil)
        #expect(state.begin(now: deadline) != nil)
        #expect(state.consume(id, now: deadline) == nil)
    }

    @MainActor
    @Test("A transient inventory read can release the device before the deadline")
    func inventoryWait() async throws {
        var checks = 0
        let result = try await CellularRefreshSession.settledBlocker(
            until: ContinuousClock.now.advanced(by: .seconds(2)), poll: .milliseconds(1)
        ) {
            checks += 1
            return checks == 1 ? .readingApps : nil
        }
        #expect(checks == 2)
        #expect(result == nil)
    }

    @MainActor
    @Test("A stuck read stops at the deadline and other conflicts never wait")
    func inventoryDeadline() async throws {
        let timeout = try await CellularRefreshSession.settledBlocker(until: .now) { .readingApps }
        #expect(timeout == .readingApps)
        for problem in CellularRefreshSession.Problem.allCases where problem != .readingApps {
            var checks = 0
            let result = try await CellularRefreshSession.settledBlocker(
                until: ContinuousClock.now.advanced(by: .seconds(1))
            ) {
                checks += 1
                return checks == 1 ? problem : nil
            }
            #expect(result == problem)
            #expect(checks == 1)
        }
    }

    @MainActor
    @Test("A new signing operation takes priority over an inventory wait")
    func inventoryThenRefresh() async throws {
        var checks = 0
        let result = try await CellularRefreshSession.settledBlocker(
            until: ContinuousClock.now.advanced(by: .seconds(2)), poll: .milliseconds(1)
        ) {
            checks += 1
            return checks == 1 ? .readingApps : .refreshing
        }
        #expect(result == .refreshing)
        #expect(checks == 2)
    }

    @MainActor
    @Test("Two consecutive renewals finish their reads before releasing the VPN")
    func consecutiveRenewals() async throws {
        let manager = SideloadedAppsManager()
        var state = CellularRefreshSession()
        var reads = 0
        for iteration in 1...2 {
            let attempt = state.begin()
            let id = try #require(attempt)
            let tunnel = UUID()
            #expect(state.prepared(id, tunnel: tunnel) == true)
            #expect(state.consume(id) == tunnel)
            await CellularRefreshSession.$requiredTunnel.withValue(tunnel) {
                await manager.reloadShortcutInventory {
                    #expect(manager.isWorking)
                    await Task.yield()
                    #expect(CellularRefreshSession.requiredTunnel == tunnel)
                    reads += 1
                }
            }
            #expect(reads == iteration)
            #expect(!manager.isWorking)
            state.end(id)
            #expect(state.conflict() == nil)
        }
    }

    @MainActor
    @Test("An interrupted read after signing releases inventory ownership")
    func interruptedRead() async {
        let manager = SideloadedAppsManager()
        await manager.reloadShortcutInventory { throw CancellationError() }
        #expect(!manager.isWorking)
        var completed = false
        await manager.reloadShortcutInventory { completed = true }
        #expect(completed)
        #expect(!manager.isWorking)
    }

    @Test("A dial can fail or time out without throwing before the radio is restored")
    func dial() async {
        let tunnel = UUID()
        let success = await CellularRefreshSession.open(within: .seconds(1)) { reply in reply(tunnel) }
        let failure = await CellularRefreshSession.open(within: .seconds(1)) { reply in reply(nil) }
        let timeout = await CellularRefreshSession.open(within: .milliseconds(15)) { _ in }
        #expect(success == tunnel)
        #expect(failure == nil)
        #expect(timeout == nil)
    }

    @Test("Cancellation releases the waiter and discards a late device reply")
    func cancellation() async {
        let waiter = Task {
            await CellularRefreshSession.open(within: .seconds(5)) { reply in
                Task {
                    try? await Task.sleep(for: .milliseconds(50))
                    reply(UUID())
                }
            }
        }
        waiter.cancel()
        let value = await waiter.value
        #expect(value == nil)
    }

    @Test("Child refresh jobs inherit the tunnel but other requests do not")
    func isolation() async {
        let tunnel = UUID()
        await CellularRefreshSession.$requiredTunnel.withValue(tunnel) {
            let inherited = await Task { CellularRefreshSession.requiredTunnel }.value
            let isolated = await Task.detached { CellularRefreshSession.requiredTunnel }.value
            #expect(inherited == tunnel)
            #expect(isolated == nil)
        }
        #expect(CellularRefreshSession.requiredTunnel == nil)
    }
}
