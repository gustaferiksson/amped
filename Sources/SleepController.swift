import Foundation
import Combine
import CoreGraphics
import IOKit.pwr_mgt
import WidgetKit

@MainActor
final class SleepController: ObservableObject {
    static let shared = SleepController()

    @Published private(set) var keepAwake = false {
        didSet { mirrorControlState() }
    }

    @Published private(set) var lidClosed = false {
        didSet { mirrorControlState() }
    }

    @Published private(set) var autoOff: Bool {
        didSet { mirrorControlState() }
    }

    @Published private(set) var helperState = HelperClient.shared.registrationState

    @Published private(set) var launchAtLogin: Bool = LoginItem.isEnabled

    @Published private(set) var batteryPercent: Int?
    @Published private(set) var onBattery = false

    private let systemAssertion = PowerAssertion(type: kIOPMAssertionTypePreventUserIdleSystemSleep)
    private let displayAssertion = PowerAssertion(type: kIOPMAssertionTypePreventUserIdleDisplaySleep)
    private let lidMonitor = LidMonitor()
    private var batteryTimer: Timer?
    private lazy var lidQueue = LatestWinsQueue<LidRequest> { [weak self] in await self?.applyLid($0) }
    private var terminationWaiter: CheckedContinuation<Void, Never>?
    private(set) var terminating = false

    private static let autoOffKey = "autoOffEnabled"
    private static let helperPromptedKey = "helperPrompted"
    private static let lastKeepAwakeKey = "lastActiveKeepAwake"
    private static let lastLidClosedKey = "lastActiveLidClosed"
    private let autoOffThreshold = 20

    private struct LidRequest {
        let on: Bool
        let allowPrompt: Bool
    }

    private var helperPrompted: Bool {
        get { UserDefaults.standard.bool(forKey: Self.helperPromptedKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.helperPromptedKey) }
    }

    private init() {
        UserDefaults.standard.register(defaults: [Self.lastKeepAwakeKey: true])
        autoOff = UserDefaults.standard.bool(forKey: Self.autoOffKey)
        refreshBattery()
        batteryTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        lidMonitor.start { [weak self] in
            MainActor.assumeIsolated { self?.handleLidClosed() }
        }
        mirrorControlState()
    }

    func setKeepAwake(_ on: Bool) {
        keepAwake = on
        syncAssertion()
        if on { rememberActiveCombination() }
    }

    func setActive(_ on: Bool) async {
        guard on else {
            keepAwake = false
            syncAssertion()
            await setLidClosed(false)
            return
        }
        let restoreKeepAwake = UserDefaults.standard.bool(forKey: Self.lastKeepAwakeKey)
        let restoreLidClosed = UserDefaults.standard.bool(forKey: Self.lastLidClosedKey)
        keepAwake = restoreKeepAwake
        syncAssertion()
        if restoreLidClosed { await setLidClosed(true) }
    }

    private func rememberActiveCombination() {
        UserDefaults.standard.set(keepAwake, forKey: Self.lastKeepAwakeKey)
        UserDefaults.standard.set(lidClosed, forKey: Self.lastLidClosedKey)
    }

    private func mirrorControlState() {
        let group = UserDefaults(suiteName: AmpedDefaults.suiteName)
        group?.set(keepAwake || lidClosed, forKey: AmpedDefaults.isActiveKey)
        group?.set(lidClosed, forKey: AmpedDefaults.lidClosedKey)
        group?.set(autoOff, forKey: AmpedDefaults.autoOffKey)
        ControlCenter.shared.reloadAllControls()
    }

    func setLidClosed(_ on: Bool) async {
        await lidQueue.submit(LidRequest(on: on, allowPrompt: true)).value
    }

    private func applyLid(_ request: LidRequest) async {
        guard request.on != lidClosed else { return }

        guard request.on else {
            guard await Privileged.setDisableSleep(false, helperState: helperState, allowPrompt: request.allowPrompt) else { return }
            lidClosed = false
            syncAssertion()
            return
        }

        guard !terminating else { return }
        await refreshHelper()
        if helperState == .ready { helperPrompted = false }

        if (helperState == .needsApproval || helperState == .notRegistered) && !helperPrompted {
            switch Prompts.offerHelperSetup(for: helperState) {
            case .cancel:
                return
            case .setUpHelper:
                setUpHelper()
                // Not marked prompted, so the offer reappears until the daemon is approved.
                return
            case .justThisTime:
                helperPrompted = true
            }
        }

        guard !terminating else { return }
        guard await Privileged.setDisableSleep(true, helperState: helperState) else { return }
        lidClosed = true
        syncAssertion()
        rememberActiveCombination()
    }

    var hasLidChangeInFlight: Bool { lidQueue.pending > 0 }

    func finishLidChangesBeforeQuit() async {
        terminating = true
        await withCheckedContinuation { continuation in
            terminationWaiter = continuation
            Task {
                await lidQueue.waitUntilIdle()
                terminationWaiter?.resume()
                terminationWaiter = nil
            }
            Task {
                try? await Task.sleep(for: .seconds(12))
                terminationWaiter?.resume()
                terminationWaiter = nil
            }
        }
    }

    // Lid-closed needs the system assertion too: a shut lid under disablesleep still idle-sleeps without it.
    private func syncAssertion() {
        if keepAwake || lidClosed {
            systemAssertion.enable()
        } else {
            systemAssertion.disable()
        }
        if keepAwake {
            displayAssertion.enable()
        } else {
            displayAssertion.disable()
        }
    }

    func setAutoOff(_ on: Bool) {
        autoOff = on
        UserDefaults.standard.set(on, forKey: Self.autoOffKey)
        if on { tick() }
    }

    private func handleLidClosed() {
        guard lidClosed else { return }
        var count: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &count)
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetActiveDisplayList(count, &displays, &count)
        guard displays.allSatisfy({ CGDisplayIsBuiltin($0) != 0 }) else { return }
        ScreenLock.lock()
        _ = try? Process.run(URL(fileURLWithPath: "/usr/bin/pmset"), arguments: ["displaysleepnow"])
    }

    func setUpHelper() {
        HelperClient.shared.register()
        helperState = HelperClient.shared.registrationState
        guard helperState != .ready else {
            helperPrompted = false
            return
        }
        HelperClient.shared.openSettings()
        Prompts.explainHelperApproval()
    }

    func setLaunchAtLogin(_ on: Bool) {
        if LoginItem.setEnabled(on) {
            launchAtLogin = on
        } else {
            launchAtLogin = LoginItem.isEnabled
        }
    }

    private func tick() {
        refreshBattery()
        let registration = HelperClient.shared.registrationState
        if registration != .ready || helperState != .unresponsive { helperState = registration }
        guard autoOff, onBattery, let percent = batteryPercent, percent <= autoOffThreshold else { return }
        guard keepAwake || lidClosed else { return }

        keepAwake = false
        syncAssertion()
        // Without the helper, clamshell mode can't be dropped unattended, so lidClosed stays true if this fails.
        if lidClosed { lidQueue.submit(LidRequest(on: false, allowPrompt: false)) }
    }

    private func refreshBattery() {
        if let info = Battery.read() {
            batteryPercent = info.percent
            onBattery = info.isOnBattery
        } else {
            batteryPercent = nil
            onBattery = false
        }
    }

    func refreshHelper() async {
        helperState = await HelperClient.shared.checkForThisBuild()
    }

    func cleanup() {
        lidMonitor.stop()
        systemAssertion.disable()
        displayAssertion.disable()
        if lidClosed { _ = Privileged.setDisableSleepBlocking(false, helperState: helperState) }
        keepAwake = false
        lidClosed = false
    }

    var menuBarSymbolName: String {
        if lidClosed { return "pills.fill" }
        if keepAwake { return "pill.fill" }
        return "pill"
    }

    var statusText: String {
        let battery = batteryPercent.map { " · \($0)%" } ?? ""
        if lidClosed { return "Awake, even with the lid closed\(battery)" }
        if keepAwake { return "Awake\(battery)" }
        return "Sleep allowed\(battery)"
    }
}
