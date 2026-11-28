import AppKit
import Combine
import SwiftUI

@MainActor
final class MenuHighlight: ObservableObject {
    @Published var item: NSUserInterfaceItemIdentifier?
}

@MainActor
final class StatusMenu: NSObject, NSMenuDelegate {
    static let width: CGFloat = 300
    static let badgeSize: CGFloat = 26
    static let keepAwakeItem = NSUserInterfaceItemIdentifier("keepAwake")
    static let lidClosedItem = NSUserInterfaceItemIdentifier("lidClosed")
    static let autoOffItem = NSUserInterfaceItemIdentifier("autoOff")
    static let launchAtLoginItem = NSUserInterfaceItemIdentifier("launchAtLogin")

    private static let dimmedPills = NSImage(systemSymbolName: "pills.fill", accessibilityDescription: nil)!
        .withSymbolConfiguration(.preferringHierarchical())!

    let menu = NSMenu()
    let highlight = MenuHighlight()
    private let controller: SleepController
    private var statusItem: NSStatusItem?
    private var subscriptions: [AnyCancellable] = []

    init(controller: SleepController) {
        self.controller = controller
        super.init()
        menu.delegate = self
        menu.autoenablesItems = false
        menu.minimumWidth = Self.width
    }

    func install() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.menu = menu
        statusItem = item
        updateImage()
        updateVisibility()
        subscriptions = [
            controller.objectWillChange
                .receive(on: DispatchQueue.main)
                .sink { [weak self] in self?.updateImage() },
            NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification, object: SettingsView.store)
                .sink { [weak self] _ in self?.updateVisibility() },
        ]
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        var items = [
            rowItem(Self.keepAwakeItem, "Keep Awake", #selector(toggleKeepAwake), KeepAwakeRow(controller: controller, highlight: highlight)),
            rowItem(Self.lidClosedItem, "Keep Running While Locked", #selector(toggleLidClosed), LidClosedRow(controller: controller, highlight: highlight)),
            .separator(),
            rowItem(Self.autoOffItem, "Auto-off at 20% Battery", #selector(toggleAutoOff), SwitchRow(controller: controller, highlight: highlight, id: Self.autoOffItem, title: "Auto-off at 20% Battery", isOn: \.autoOff)),
            rowItem(Self.launchAtLoginItem, "Launch at Login", #selector(toggleLaunchAtLogin), SwitchRow(controller: controller, highlight: highlight, id: Self.launchAtLoginItem, title: "Launch at Login", isOn: \.launchAtLogin)),
        ]
        if NSEvent.modifierFlags.contains(.option) {
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
            let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
            let info = NSMenuItem(title: "Amped \(version) (\(build))", action: nil, keyEquivalent: "")
            info.isEnabled = false
            items += [.separator(), info]
        }
        items += [
            .separator(),
            actionItem("Amped Settings…", #selector(openSettings), key: ","),
            actionItem("Quit Amped", #selector(NSApplication.terminate(_:)), key: "q", target: NSApp),
        ]
        menu.items = items
    }

    func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
        highlight.item = item?.identifier
    }

    func menuDidClose(_ menu: NSMenu) {
        highlight.item = nil
    }

    private func updateImage() {
        let image = controller.lidClosed && !controller.keepAwake
            ? Self.dimmedPills
            : NSImage(systemSymbolName: controller.menuBarSymbolName, accessibilityDescription: nil)
        image?.accessibilityDescription = "Amped"
        statusItem?.button?.image = image
    }

    private func updateVisibility() {
        statusItem?.isVisible = SettingsView.store.object(forKey: SettingsView.showMenuBarItemKey) as? Bool ?? true
    }

    private func rowItem<Content: View>(_ id: NSUserInterfaceItemIdentifier, _ title: String, _ action: Selector, _ row: Content) -> NSMenuItem {
        let view = MenuRowHostingView(rootView: row)
        view.setFrameSize(view.fittingSize)
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.view = view
        item.identifier = id
        item.target = self
        return item
    }

    private func actionItem(_ title: String, _ action: Selector, key: String, target: AnyObject? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = target ?? self
        // macOS assigns symbols to items like Settings… and Quit, and 27 shows only some of them; Wi-Fi's menu shows none.
        if #available(macOS 27, *) { item.preferredImageVisibility = .hidden }
        return item
    }

    @objc private func toggleKeepAwake() {
        controller.setKeepAwake(!controller.keepAwake)
    }

    @objc private func toggleLidClosed() {
        // Without a ready helper this path shows an alert or the admin password prompt, which can't sit over an open menu.
        if HelperClient.shared.registrationState != .ready || controller.helperState == .unresponsive { menu.cancelTracking() }
        Task { await controller.setLidClosed(!controller.lidClosed) }
    }

    @objc private func toggleAutoOff() {
        controller.setAutoOff(!controller.autoOff)
    }

    @objc private func toggleLaunchAtLogin() {
        controller.setLaunchAtLogin(!controller.launchAtLogin)
    }

    @objc private func openSettings() {
        showSettingsWindow()
    }
}

// Custom menu item views get mouse events but no action; sending it here matches a standard item's click.
private final class MenuRowHostingView<Content: View>: NSHostingView<Content> {
    override func hitTest(_ point: NSPoint) -> NSView? {
        frame.contains(point) ? self : nil
    }

    override func mouseUp(with event: NSEvent) {
        guard let item = enclosingMenuItem, item.isEnabled, let action = item.action else { return }
        NSApp.sendAction(action, to: item.target, from: item)
    }
}
