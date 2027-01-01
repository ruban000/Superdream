import Combine
import SwiftUI
import UIKit

/// The library owns this button. An update never presents itself over a game.
final class AppSettingsButton: UIButton {
  private var subscription: AnyCancellable?

  override init(frame: CGRect) {
    super.init(frame: frame)
    let dot = UIView(frame: CGRect(x: 32, y: 2, width: 12, height: 12))
    dot.backgroundColor = .systemMint
    dot.isUserInteractionEnabled = false
    dot.layer.cornerRadius = 6
    dot.layer.borderWidth = 1.5
    dot.layer.borderColor = UIColor(red: 0.14, green: 0.10, blue: 0.24, alpha: 1).cgColor
    addSubview(dot)
    accessibilityIdentifier = "Settings"
    subscription = AppUpdates.shared.$badge.sink { [weak self] offered in
      dot.isHidden = !offered
      self?.accessibilityValue = offered ? "App update available" : nil
    }
  }

  required init?(coder: NSCoder) { fatalError() }

  func open(from owner: UIViewController) {
    guard owner.presentedViewController == nil else { return }
    let sheet = UIHostingController(rootView: AppSettings(updates: AppUpdates.shared))
    sheet.overrideUserInterfaceStyle = .dark
    sheet.sheetPresentationController?.prefersGrabberVisible = true
    owner.present(sheet, animated: true)
  }
}

private struct AppSettings: View {
  @ObservedObject var updates: AppUpdates
  @AppStorage("classicTV") private var classicTV = true
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      Form {
        if let release = updates.release {
          Section {
            Label(
              "Version \(release.version.description) available",
              systemImage: "arrow.up.circle.fill"
            )
            .font(.headline)
            .foregroundStyle(.mint)
            Text(verbatim: release.notes)
              .fixedSize(horizontal: false, vertical: true)
              .textSelection(.enabled)
            Link(destination: release.page) {
              Label("Get Update", systemImage: "arrow.up.right.square")
            }
            DisclosureGroup("Update instructions") {
              Text(
                "Open the release on your Mac and unzip its source. Run ./setup, then open the project in Xcode."
              )
              Text(
                "Keep the app installed. Choose the same team and bundle identifier, then run it on this iPhone to keep your games and saves."
              )
            }
            if updates.badge {
              Button("Remind Me Later") {
                updates.remindLater()
                dismiss()
              }
            }
          } header: {
            Text("What’s new")
          } footer: {
            if !updates.badge {
              Text("These notes stay here. The badge will return for a newer version.")
            }
          }
        }
        if updates.canCheck {
          Section {
            Toggle(
              "Check automatically",
              isOn: Binding(
                get: { updates.automatic },
                set: { enabled in
                  updates.setAutomatic(enabled)
                  if enabled { Task { await updates.check() } }
                }))
            Button {
              Task { await updates.check(manual: true) }
            } label: {
              HStack {
                Text("Check for Updates")
                Spacer()
                if updates.status == .checking { ProgressView() }
              }
            }
            .disabled(updates.status == .checking)
            if updates.status == .unavailable {
              Text("Couldn’t check GitHub. Try again later.")
                .foregroundStyle(.secondary)
            } else if updates.status == .checked && updates.release == nil {
              Text("You have the latest compatible version.")
                .foregroundStyle(.secondary)
            }
          } header: {
            Text("App updates")
          } footer: {
            Text(
              "Check GitHub at launch up to once a day. A badge appears here when a stable release is available. You choose when to update."
            )
          }
        }
        if #available(iOS 27, *) {
          Section {
            Toggle(isOn: $classicTV) {
              Label("Hide Classic controls on TV", systemImage: "airplayvideo")
            }
          } header: {
            Text("AirPlay")
          } footer: {
            Text(
              "Choose your TV in Control Center under Screen Mirroring. Enhanced games mirror the full screen."
            )
          }
        }
        Section(ConsoleBrand.title) {
          if let installed = updates.installed {
            LabeledContent("Version", value: installed.description)
          }
          LabeledContent("Build", value: updates.build)
          if updates.channel == .development {
            Text("Development build").foregroundStyle(.secondary)
          }
        }
      }
      .tint(.mint)
      .navigationTitle("Settings")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") { dismiss() }
        }
      }
    }
  }
}
