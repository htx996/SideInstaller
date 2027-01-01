import Foundation
import Testing
@testable import SideInstaller

@Suite("Cellular refresh handoff")
struct CellularRefreshSessionTests {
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
