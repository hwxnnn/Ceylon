// Simulates helper and backlight failures while checking the app's real IOKit assertion.
import AppKit
import IOKit.pwr_mgt
import ServiceManagement

@MainActor
private final class TestHelper: ClosedLidHelper {
    let status = SMAppService.Status.enabled
    var onConnectionLoss: (() -> Void)?
    var failRenewal = true
    var attempts = 0
    var ends = 0
    var disconnects = 0

    func register() throws {}
    func unregister() async throws {}
    func renew() async throws {
        attempts += 1
        if failRenewal { throw failure("Simulated helper timeout") }
    }
    func end() async throws { ends += 1 }
    func disconnect() { disconnects += 1 }
}

private final class TestPanel: DisplayBrightness {
    var offline = true
    func brightness() throws -> Float { 0.5 }
    func setBrightness(_ value: Float) throws {
        if offline { throw failure("Simulated offline panel") }
    }
}

private func failure(_ message: String) -> NSError {
    NSError(domain: "Ceylon.VerifyReliability", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
}

@main
@MainActor
struct VerifyReliability {
    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        try await verifyLease()
        try await verifyScans()
        print("Keep-awake reliability checks passed.")
    }

    private static func verifyLease() async throws {
        let suite = "Ceylon.Reliability.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "closedLidEnabled")
        defaults.set(0.5, forKey: ClosedLidDisplay.defaultsKey)
        let helper = TestHelper()
        let panel = TestPanel()
        let model = AwakeModel(defaults: defaults, monitorAutomatically: false, helper: helper, display: panel)
        model.setAwake(true)
        try require(model.waitingForLidProtection, "The menu claimed lid protection before the helper replied.")
        try require(ownsSystemAssertion() && model.isAwake, "A backlight failure dropped idle-sleep protection.")
        try await waitUntil { helper.attempts > 0 && model.errorMessage == "Simulated helper timeout" }
        try require(model.closedLidEnabled && defaults.bool(forKey: "closedLidEnabled") && helper.disconnects == 0,
                    "A timeout disabled lid protection or abandoned a possible lease.")
        try require(model.waitingForLidProtection && ownsSystemAssertion(), "A failed renewal incorrectly changed protection.")
        helper.failRenewal = false
        // Exercise the real periodic renewal without forcing a wake or changing the session.
        try await waitUntil { !model.waitingForLidProtection }
        try require(helper.attempts >= 2 && helper.ends == 0, "Periodic recovery released the lease.")
        helper.onConnectionLoss?()
        try require(model.waitingForLidProtection, "A lost connection continued to show lid protection.")
        try await waitUntil { !model.waitingForLidProtection }
        try require(ownsSystemAssertion() && helper.ends == 0, "Backlight retries interrupted the session.")
        panel.offline = false
        model.keepDisplayOn = false
        try require(defaults.object(forKey: ClosedLidDisplay.defaultsKey) == nil, "The brightness restoration didn't retry.")
        await model.shutdown()
        try require(helper.ends == 1 && !ownsSystemAssertion(), "Shutdown didn't release the recovered session.")
    }

    private static func verifyScans() async throws {
        let suite = "Ceylon.Reliability.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = AwakeModel(defaults: defaults, monitorAutomatically: false)
        model.automation.gracePeriod = .immediately
        model.duration = .automatic
        model.setAwake(true)
        let app = AutomationMatch(id: "app:editor", title: "Editor")
        let command = AutomationMatch(id: "command:job", title: "Job")
        let error = failure("Simulated process scan failure")
        model.applyAutomaticScan(matches: [command], error: nil, uptime: 0)
        model.applyAutomaticScan(matches: [app], error: error, uptime: 2)
        try require(model.automaticMatches == [app, command] && ownsSystemAssertion(), "A scan error discarded a match.")
        model.applyAutomaticScan(matches: [app], error: error, uptime: 12)
        try require(model.automaticMatches == [app] && ownsSystemAssertion(), "A persistent process error affected an app rule.")
        model.applyAutomaticScan(matches: [], error: error, uptime: 14)
        try require(!ownsSystemAssertion(), "A terminated app kept an immediate-release session active.")
        model.automation.gracePeriod = .thirtySeconds
        model.applyAutomaticScan(matches: [command], error: nil, uptime: 16)
        model.applyAutomaticScan(matches: [], error: error, uptime: 18)
        model.applyAutomaticScan(matches: [], error: error, uptime: 28)
        try require(model.automaticMatches.isEmpty && ownsSystemAssertion(), "The retry window bypassed the user's release delay.")
        model.applyAutomaticScan(matches: [command], error: nil, uptime: 30)
        try require(model.automaticMonitoringError == nil && model.automaticMatches == [command], "Monitoring didn't recover.")
        await model.shutdown()
    }

    private static func ownsSystemAssertion() -> Bool {
        var result: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&result) == kIOReturnSuccess,
              let owners = result?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return false }
        return (owners[NSNumber(value: getpid())] ?? []).contains {
            $0[kIOPMAssertionTypeKey] as? String == kIOPMAssertionTypePreventUserIdleSystemSleep
        }
    }

    private static func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(15)
        while !condition() {
            try require(ContinuousClock.now < deadline, "Timed out waiting for the helper state.")
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private static func require(_ value: Bool, _ message: String) throws {
        if !value { throw failure(message) }
    }
}
