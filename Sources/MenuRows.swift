import SwiftUI

struct KeepAwakeRow: View {
    @ObservedObject var controller: SleepController
    @ObservedObject var highlight: MenuHighlight

    var body: some View {
        MenuRow(isHighlighted: highlight.item == StatusMenu.keepAwakeItem) {
            BadgeRow(
                symbol: "sun.max.fill",
                tint: .orange,
                title: "Keep Awake",
                subtitle: (controller.keepAwake ? "On · display stays on" : "Off") + (controller.batteryPercent.map { " · \($0)%" } ?? ""),
                isOn: controller.keepAwake
            )
        }
    }
}

struct LidClosedRow: View {
    @ObservedObject var controller: SleepController
    @ObservedObject var highlight: MenuHighlight

    var body: some View {
        MenuRow(isHighlighted: highlight.item == StatusMenu.lidClosedItem) {
            BadgeRow(
                symbol: "laptopcomputer",
                tint: .accentColor,
                title: "Keep Running While Locked",
                subtitle: subtitle,
                isOn: controller.pendingLidClosed ?? controller.lidClosed
            )
        }
    }

    private var subtitle: String {
        if controller.awaitingApproval { return "Turn on Amped under Background App Activity" }
        if let pending = controller.pendingLidClosed { return pending ? "Turning on…" : "Turning off…" }
        if controller.lidClosed { return "On · locks when the lid closes" }
        if controller.helperState == .needsApproval { return "Off · allow Amped under Background App Activity" }
        return "Off"
    }
}

struct SwitchRow: View {
    @ObservedObject var controller: SleepController
    @ObservedObject var highlight: MenuHighlight
    let id: NSUserInterfaceItemIdentifier
    let title: String
    let isOn: KeyPath<SleepController, Bool>

    var body: some View {
        MenuRow(isHighlighted: highlight.item == id) {
            HStack {
                Text(title)
                Spacer(minLength: 8)
                MenuSwitch(title: title, isOn: controller[keyPath: isOn], isHighlighted: highlight.item == id)
            }
        }
    }
}

private struct BadgeRow: View {
    let symbol: String
    let tint: Color
    let title: String
    let subtitle: String
    let isOn: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .resizable()
                .scaledToFit()
                .fontWeight(.semibold)
                .frame(width: 14, height: 14)
                .foregroundStyle(isOn ? Color.white : .primary)
                .frame(width: StatusMenu.badgeSize, height: StatusMenu.badgeSize)
                .background(isOn ? tint : .primary.opacity(0.1), in: .circle)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct MenuRow<Content: View>: View {
    let isHighlighted: Bool
    @ViewBuilder let content: Content

    var body: some View {
        content
            .foregroundStyle(isHighlighted ? Color(nsColor: .selectedMenuItemTextColor) : .primary)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isHighlighted ? Color(nsColor: .selectedContentBackgroundColor) : .clear, in: .rect(cornerRadius: 8))
            .padding(.horizontal, 5)
            .frame(width: StatusMenu.width)
    }
}

// NSSwitch (behind SwiftUI's .switch style) draws its track grey whenever its window isn't key in the active app, which a status item's menu never is.
private struct MenuSwitch: View {
    let title: String
    let isOn: Bool
    let isHighlighted: Bool

    var body: some View {
        Capsule()
            .fill(track)
            .frame(width: 28, height: 16)
            .overlay(alignment: isOn ? .trailing : .leading) {
                Circle()
                    .fill(.white)
                    .shadow(color: .black.opacity(0.25), radius: 1, y: 0.5)
                    .padding(2)
            }
            .accessibilityRepresentation {
                Toggle(title, isOn: .constant(isOn))
            }
    }

    private var track: Color {
        if isHighlighted { return .white.opacity(isOn ? 0.5 : 0.2) }
        return isOn ? .accentColor : .primary.opacity(0.1)
    }
}
