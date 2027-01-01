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

  func open(from owner: UIViewController, themeChanged: @escaping (AppTheme) -> Void) {
    guard owner.presentedViewController == nil else { return }
    let sheet = UIHostingController(
      rootView: AppSettings(updates: AppUpdates.shared, themeChanged: themeChanged))
    sheet.overrideUserInterfaceStyle = .dark
    sheet.sheetPresentationController?.prefersGrabberVisible = true
    owner.present(sheet, animated: true)
  }
}

private struct AppSettings: View {
  @ObservedObject var updates: AppUpdates
  let themeChanged: (AppTheme) -> Void
  @AppStorage(AppTheme.key) private var theme = AppTheme.violet
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      Form {
        Section("App Theme") {
          Picker("App Theme", selection: $theme) {
            ForEach(AppTheme.allCases, id: \.self) { theme in
              Text(theme.rawValue.capitalized).tag(theme)
            }
          }
          .pickerStyle(.segmented)
          .onChange(of: theme) { _, value in themeChanged(value) }
        }
        Section("Controller Skin") { SkinPicker() }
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
      .scrollContentBackground(.hidden)
      .background(theme.background.ignoresSafeArea())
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

private struct SkinPicker: View {
  @AppStorage(ControllerSkin.key) private var selection = ControllerSkin.violet
  @State private var previews = [ControllerSkin: UIImage]()

  var body: some View {
    HStack(spacing: 12) {
      ForEach(ControllerSkin.allCases, id: \.self) { skin in
        let selected = skin == selection
        Button {
          selection = skin
        } label: {
          VStack(spacing: 8) {
            let frame = RoundedRectangle(cornerRadius: 12)
            frame.fill(.black)
              .aspectRatio(1.5, contentMode: .fit)
              .overlay {
                if let image = previews[skin] {
                  Image(uiImage: image).resizable().clipShape(frame)
                }
              }
              .overlay { frame.strokeBorder(selected ? .mint : .white.opacity(0.1), lineWidth: 2) }
            HStack(spacing: 3) {
              if selected { Image(systemName: "checkmark").accessibilityHidden(true) }
              Text(skin.rawValue.capitalized)
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(selected ? .mint : .primary)
          }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
      }
    }
    .onChange(of: selection) { _, _ in
      NotificationCenter.default.post(name: ControllerSkin.changed, object: nil)
    }
    .task { previews = await Task.detached(priority: .userInitiated) { thumbnails() }.value }
  }

  private nonisolated func thumbnails() -> [ControllerSkin: UIImage] {
    let file = Library.hardware.appendingPathComponent("deck/tall/rest.heic")
    guard let image = UIImage(contentsOfFile: file.path) else { return [:] }
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let renderer = UIGraphicsImageRenderer(size: CGSize(width: 336, height: 224), format: format)
    let height = 336 * image.size.height / image.size.width
    guard let grip = renderer.image(actions: { _ in
      image.draw(in: CGRect(x: 0, y: -height / 4, width: 336, height: height))
    }).cgImage else { return [:] }
    return Dictionary(uniqueKeysWithValues: ControllerSkin.allCases.map { ($0, UIImage(cgImage: $0.render(grip))) })
  }
}
