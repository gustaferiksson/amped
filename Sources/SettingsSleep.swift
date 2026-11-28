import SwiftUI

struct SleepSettings: View {
    @ObservedObject var controller: SleepController

    var body: some View {
        Form {
            Section {
                Toggle("Keep awake", isOn: Binding(
                    get: { controller.keepAwake },
                    set: { controller.setKeepAwake($0) }
                ))
            } footer: {
                Text("Stops your Mac from sleeping when idle while the lid is open. Always off when Amped starts, and released when it quits.")
            }

            Section {
                Toggle("Keep running while locked", isOn: Binding(
                    get: { controller.lidClosed },
                    set: { on in Task { await controller.setLidClosed(on) } }
                ))

                LabeledContent("Helper") {
                    HStack(spacing: 8) {
                        if controller.helperState == .ready {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        } else if controller.helperState != .notRegistered {
                            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
                        }
                        Text(helperStatus).foregroundStyle(.secondary)
                        if controller.helperState != .ready {
                            Button(controller.helperState == .notRegistered ? "Set Up…" : "Open System Settings…") { controller.setUpHelper() }
                                .controlSize(.small)
                        }
                    }
                }
            } footer: {
                Text("Keeps your Mac and everything on it running even with the lid closed. When you close the lid without an external display connected, Amped locks the screen and turns off the display. This changes a system power setting through Amped’s helper, which you allow once under Background App Activity in System Settings, and Amped turns it back off when it quits.")
            }

            Section {
                Toggle("Auto-off at 20% battery", isOn: Binding(
                    get: { controller.autoOff },
                    set: { controller.setAutoOff($0) }
                ))
            } footer: {
                Text("Turns off keep awake and lid-closed mode when your Mac is on battery power at 20% or less, so it can still sleep before the battery runs out.")
            }
        }
        .formStyle(.grouped)
        .frame(height: 400)
    }

    private var helperStatus: String {
        if controller.helperState == .ready { return "Approved" }
        if controller.helperState == .needsApproval { return "Needs approval" }
        if controller.helperState == .notRegistered { return "Not set up" }
        return "Not responding"
    }
}
