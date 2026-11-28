import SwiftUI
import AppKit

struct MenuContent: View {
    @ObservedObject var controller: SleepController
    @State private var showsVersion = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Amped")
                .font(.headline)
                .padding(.horizontal, 4)

            VStack(spacing: 8) {
                MenuTile(
                    symbol: "sun.max",
                    title: "Keep Awake",
                    subtitle: (controller.keepAwake ? "On · display stays on" : "Off") + (controller.batteryPercent.map { " · \($0)%" } ?? ""),
                    isOn: controller.keepAwake
                ) {
                    controller.setKeepAwake(!controller.keepAwake)
                }

                MenuTile(
                    symbol: "laptopcomputer",
                    title: "Keep Running While Locked",
                    subtitle: controller.lidClosed ? "On · locks when the lid closes" : "Off",
                    isOn: controller.lidClosed
                ) {
                    Task { await controller.setLidClosed(!controller.lidClosed) }
                }
            }

            Divider()

            VStack(spacing: 6) {
                Toggle(isOn: Binding(
                    get: { controller.autoOff },
                    set: { controller.setAutoOff($0) }
                )) {
                    Text("Auto-off at 20% Battery").frame(maxWidth: .infinity, alignment: .leading)
                }

                Toggle(isOn: Binding(
                    get: { controller.launchAtLogin },
                    set: { controller.setLaunchAtLogin($0) }
                )) {
                    Text("Launch at Login").frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .toggleStyle(.switch)
            .controlSize(.mini)
            .padding(.horizontal, 4)

            if showsVersion {
                Text("Amped \(Self.version) (\(Self.build))")
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
            }

            Divider()

            VStack(spacing: 0) {
                SettingsLink { MenuRow(title: "Amped Settings…", shortcut: "⌘,") }
                    .keyboardShortcut(",")

                Button { NSApp.terminate(nil) } label: { MenuRow(title: "Quit Amped", shortcut: "⌘Q") }
                    .keyboardShortcut("q")
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .frame(width: 300)
        .onAppear { showsVersion = NSEvent.modifierFlags.contains(.option) }
    }

    private static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    private static let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
}

private struct MenuTile: View {
    let symbol: String
    let title: String
    let subtitle: String
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(isOn ? Color.white : Color.primary)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(isOn ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.quaternary)))

                VStack(alignment: .leading, spacing: 1) {
                    Text(title).fontWeight(.semibold)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }

                Spacer(minLength: 0)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 12))
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
    }
}

private struct MenuRow: View {
    let title: String
    let shortcut: String
    @State private var hovering = false

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Text(shortcut).foregroundStyle(hovering ? Color.white.opacity(0.8) : Color.secondary)
        }
        .foregroundStyle(hovering ? Color.white : Color.primary)
        .padding(.horizontal, 8)
        .frame(height: 22)
        .background(hovering ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 5))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }
}
