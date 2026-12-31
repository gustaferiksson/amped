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

    @Published private(set) var pendingLidClosed: Bool?
    @Published private(set) var awaitingApproval = false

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
    private lazy var lidQueue = LatestWinsQueue<Bool> { [weak self] in await self?.applyLid($0) }
    private var approvalWait: Task<Void, Never>?
    private var terminationWaiter: CheckedContinuation<Void, Never>?
    private(set) var terminating = false

    private static let lastKeepAwakeKey = "lastActiveKeepAwake"
    private static let lastLidClosedKey = "lastActiveLidClosed"
    private static let sleepDisabledKey = "sleepDisabled"
    nonisolated static let resumeKeepAwakeKey = "resumeKeepAwake"
    nonisolated static let resumeLidClosedKey = "resumeLidClosed"
    private let autoOffThreshold = 20

    private init() {
        UserDefaults.standard.register(defaults: [Self.lastKeepAwakeKey: true])
        autoOff = UserDefaults.standard.bool(forKey: AmpedDefaults.autoOffSettingKey)
        refreshBattery()
        let batteryTimer = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        // A scheduled timer pauses while a dialog or menu is open.
        RunLoop.main.add(batteryTimer, forMode: .common)
        self.batteryTimer = batteryTimer
        lidMonitor.start { [weak self] in
            MainActor.assumeIsolated { self?.handleLidClosed() }
        }
        mirrorControlState()
        if sleepDisabled { lidQueue.submit(false) }
    }

    // Outlives the process like disablesleep does, so a launch after a crash or power loss knows to clear it.
    private var sleepDisabled: Bool {
        get { UserDefaults.standard.bool(forKey: Self.sleepDisabledKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.sleepDisabledKey) }
    }

    func setKeepAwake(_ on: Bool) {
        keepAwake = on
        syncAssertion()
        if on { rememberActiveCombination() }
    }

    @discardableResult
    func setActive(_ on: Bool) async -> Bool {
        guard on else {
            keepAwake = false
            syncAssertion()
            return await setLidClosed(false)
        }
        let restoreKeepAwake = UserDefaults.standard.bool(forKey: Self.lastKeepAwakeKey)
        let restoreLidClosed = UserDefaults.standard.bool(forKey: Self.lastLidClosedKey)
        keepAwake = restoreKeepAwake
        syncAssertion()
        return restoreLidClosed ? await setLidClosed(true) : true
    }

    // Set only as launch arguments by the updater's relaunch, so any other launch still starts off.
    func resumeAfterUpdate() async {
        if UserDefaults.standard.bool(forKey: Self.resumeKeepAwakeKey) { setKeepAwake(true) }
        if UserDefaults.standard.bool(forKey: Self.resumeLidClosedKey) { await setLidClosed(true) }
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

    @discardableResult
    func setLidClosed(_ on: Bool) async -> Bool {
        approvalWait?.cancel()
        pendingLidClosed = on
        await lidQueue.submit(on).value
        if !hasLidChangeInFlight { pendingLidClosed = nil }
        return lidClosed == on
    }

    private func applyLid(_ on: Bool) async {
        guard on ? !lidClosed : lidClosed || sleepDisabled else { return }

        guard on else {
            await refreshHelper()
            guard await HelperClient.shared.setDisableSleep(false) else { return }
            sleepDisabled = false
            lidClosed = false
            syncAssertion()
            return
        }

        guard !terminating else { return }
        await refreshHelper()
        if helperState == .notRegistered {
            HelperClient.shared.register()
            helperState = HelperClient.shared.registrationState
        }

        guard helperState == .ready else {
            HelperClient.shared.openSettings()
            enableOnceApproved()
            return
        }

        guard !terminating else { return }
        sleepDisabled = true
        guard await HelperClient.shared.setDisableSleep(true) else {
            helperState = .unresponsive
            return
        }
        lidClosed = true
        syncAssertion()
        rememberActiveCombination()
    }

    private func enableOnceApproved() {
        awaitingApproval = true
        approvalWait = Task {
            defer { awaitingApproval = false }
            for _ in 0..<180 {
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
                guard HelperClient.shared.registrationState == .ready else { continue }
                helperState = .ready
                awaitingApproval = false
                await setLidClosed(true)
                return
            }
        }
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
        UserDefaults.standard.set(on, forKey: AmpedDefaults.autoOffSettingKey)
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
        guard helperState != .ready else { return }
        HelperClient.shared.openSettings()
        approvalWait = Task {
            while !Task.isCancelled, HelperClient.shared.registrationState != .ready {
                try? await Task.sleep(for: .seconds(1))
            }
            if !Task.isCancelled { helperState = .ready }
        }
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
        if lidClosed { lidQueue.submit(false) }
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
        if lidClosed, HelperClient.shared.setDisableSleepBlocking(false) { sleepDisabled = false }
        keepAwake = false
        lidClosed = false
    }

    var menuBarSymbolName: String {
        if lidClosed { return "pills.fill" }
        if keepAwake { return "pill.fill" }
        return "pill"
    }
}
