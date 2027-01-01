import SwiftUI
import UniformTypeIdentifiers

struct PersonalImport: View {
  let adapter: any PersonalArtwork
  let store: ContentStore
  let revision: String
  let generation: String
  let beforeChange: @MainActor () throws -> Void
  let installed: @MainActor (URL) -> Void
  @State private var session: PersonalSession?

  var body: some View {
    Group {
      if let session {
        PersonalBrowser(session: session)
      } else {
        ProgressView()
      }
    }
    .onAppear {
      guard session == nil else { return }
      let new = PersonalSession(
        adapter: adapter, store: store, revision: revision, generation: generation,
        beforeChange: beforeChange, installed: installed)
      session = new
      new.prepare()
    }
    .preferredColorScheme(.dark)
    .tint(.artworkMint)
    .interactiveDismissDisabled(session?.activity != nil)
  }
}

extension Color {
  static let artworkMint = Color(red: 0.48, green: 0.98, blue: 0.83)
}

extension View {
  @ViewBuilder fileprivate func artworkCard() -> some View {
    let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
    if #available(iOS 26, *) {
      self.padding(18).glassEffect(.regular, in: shape)
    } else {
      self.padding(18).background(.white.opacity(0.08), in: shape)
    }
  }

  fileprivate func artworkAction() -> some View {
    self.buttonStyle(.borderedProminent)
      .foregroundStyle(Color(red: 0.04, green: 0.12, blue: 0.12))
      .controlSize(.large)
      .font(.headline)
  }
}

private func artworkSize(_ bytes: Int64) -> String {
  ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}

private struct PersonalBrowser: View {
  @Environment(\.dismiss) private var dismiss
  let session: PersonalSession
  @State private var picker = PersonalInput.Kind.files
  @State private var picking = false
  @State private var repository = false
  @State private var discard = false
  @State private var exporting = false
  @State private var showModels = false
  @State private var preview: ArtworkPreview?

  var body: some View {
    NavigationStack {
      ZStack {
        AppTheme.current.background.ignoresSafeArea()
        if session.activity == nil || session.previewing {
          content.frame(maxWidth: 660)
            .opacity(session.previewing ? 0 : 1)
            .disabled(session.previewing)
            .accessibilityHidden(session.previewing)
        }
        if let activity = session.activity { busy(activity) }
      }
      .navigationTitle(title)
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        if session.activity == nil {
          if session.stage != .source && session.stage != .installed {
            ToolbarItem(placement: .cancellationAction) {
              Button("Back", systemImage: "chevron.left", action: session.back)
            }
          }
          ToolbarItem(placement: .confirmationAction) {
            Button(session.stage == .installed ? "Done" : "Close") { dismiss() }
          }
        }
      }
    }
    .fileImporter(
      isPresented: $picking, allowedContentTypes: types,
      allowsMultipleSelection: picker == .files
    ) { result in
      do {
        let urls = try result.get()
        if !urls.isEmpty { session.scan(picker, urls: urls) }
      } catch {
        if (error as? CocoaError)?.code != .userCancelled {
          session.message = error.localizedDescription
        }
      }
    }
    .sheet(isPresented: $repository) {
      RepositoryEntry { session.scan(.github, urls: [$0]) }
    }
    .sheet(item: $preview) { $0 }
    .sheet(isPresented: $exporting) {
      if let archive = session.archive {
        ArtworkExport(archive: archive) { success in
          if success { session.saved = true }
          exporting = false
        }
      }
    }
    .alert(
      "Personal artwork",
      isPresented: Binding(
        get: { session.message != nil }, set: { if !$0 { session.message = nil } }
      )
    ) {
      Button("OK", role: .cancel) {}
    } message: {
      Text(session.message ?? "")
    }
  }

  private var title: String {
    switch session.stage {
    case .source: "Add personal artwork"
    case .matches: "Review matches"
    case .motion: "Review motion"
    case .archive: "Personal pack"
    case .installed: "Pack installed"
    }
  }

  private var types: [UTType] {
    switch picker {
    case .zip: return [.zip]
    case .folder: return [.folder]
    case .files, .github:
      // Providers may have no registered GLB type. The inventory still
      // enforces the extension and the reader verifies each selected GLB.
      let glb = UTType(filenameExtension: "glb", conformingTo: .data) ?? .data
      return [glb.isDynamic ? .data : glb]
    }
  }

  @ViewBuilder private var content: some View {
    switch session.stage {
    case .source: sources
    case .matches: MatchBrowser(session: session)
    case .motion: MotionBrowser(session: session) { preview = $0 }
    case .archive, .installed:
      if let archive = session.archive { summary(archive) }
    }
  }

  private func busy(_ title: String) -> some View {
    VStack(spacing: 16) {
      ProgressView(value: session.fraction).frame(maxWidth: 270)
      Text(session.cancelling ? "Stopping…" : title).font(.headline)
      if let detail = session.detail { Text(detail).font(.subheadline).foregroundStyle(.secondary) }
      if !session.slots.isEmpty {
        Button("Cancel", action: session.cancel).buttonStyle(.bordered).disabled(session.cancelling)
      }
    }
    .multilineTextAlignment(.center).padding()
  }

  private var sources: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 20) {
        if let plan = session.job {
          VStack(alignment: .leading, spacing: 8) {
            Label("Continue your import", systemImage: "clock.arrow.circlepath").font(.headline)
            Text("\(plan.name) · \(plan.choices.count) selected").font(.subheadline)
              .foregroundStyle(.secondary)
            HStack {
              Button("Resume", action: session.resume).artworkAction()
              Spacer()
              Button("Discard", role: .destructive) { discard = true }
                .confirmationDialog(
                  "Discard the saved selections and converted models?", isPresented: $discard,
                  titleVisibility: .visible
                ) {
                  Button("Discard saved work", role: .destructive, action: session.discard)
                  Button("Cancel", role: .cancel) {}
                } message: {
                  Text("Your original files and installed packs will stay in place.")
                }
            }
          }.artworkCard()
        }
        VStack(alignment: .leading, spacing: 8) {
          Text("Choose your models").font(.title2.bold())
          Text(
            "Use GLB models you have permission to use. Review the matches and preview the results before installing."
          )
          .foregroundStyle(.secondary)
        }
        VStack(spacing: 0) {
          source("GLB files", "doc.on.doc", .files)
          Divider()
          source("ZIP archive", "doc.zipper", .zip)
          Divider()
          source("Folder", "folder", .folder)
          Divider()
          source("GitHub repository", "link", .github)
        }.artworkCard()
        Text(
          "Conversion happens on this device. Only the models you choose are downloaded from GitHub."
        )
        .font(.footnote).foregroundStyle(.secondary)
      }.padding(20)
    }
  }

  private func source(_ name: String, _ icon: String, _ kind: PersonalInput.Kind) -> some View {
    Button {
      if kind == .github {
        repository = true
      } else {
        picker = kind
        picking = true
      }
    } label: {
      HStack(spacing: 14) {
        Image(systemName: icon).frame(width: 26)
        Text(name).foregroundStyle(.white).multilineTextAlignment(.leading)
        Spacer()
        Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.secondary)
      }.frame(minHeight: 54).contentShape(Rectangle())
    }
  }

  private func packDetails(_ pack: PersonalArchive) -> some View {
    let included = session.included
    let models = session.job?.choices.filter { included.contains($0.slot) } ?? []
    let names = models.prefix(3).compactMap { session.titles[$0.slot]?.name }
    let uniqueNames = Set(names).count == models.count
    let poses = models.filter { session.results[$0.slot]?.report.status == .staticPose }.count
    let count = pack.count == 1 ? "1 model" : "\(pack.count) models"
    return VStack(alignment: .leading, spacing: 10) {
      if let origin = pack.source?.origin {
        Text(origin).font(.headline).lineLimit(2).truncationMode(.middle)
      }
      Text(count + " · " + artworkSize(pack.bytes)).font(.headline).monospacedDigit()
      if uniqueNames && !names.isEmpty {
        Text(names.formatted(.list(type: .and)))
          .font(.subheadline).foregroundStyle(.secondary)
      }
      if !models.isEmpty {
        Text("\(models.count - poses) animated · \(poses) fixed pose")
          .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
        DisclosureGroup("Included models", isExpanded: $showModels) {
          LazyVStack(alignment: .leading, spacing: 10) {
            ForEach(models, id: \.slot) { choice in
              Divider()
              let slot = session.titles[choice.slot]
              Text(slot?.name ?? choice.slot).font(.subheadline.bold())
              let details = [slot?.detail, session.results[choice.slot]?.report.status.label]
              Text(details.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.caption).foregroundStyle(.secondary)
              if let filename = pack.source?.filenames[choice.slot] {
                Text(filename).lineLimit(2).truncationMode(.middle).font(.caption.monospaced())
              }
            }
          }
        }
        .accessibilityIdentifier("models.included")
      }
    }
    .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading).artworkCard()
  }

  private func summary(_ pack: PersonalArchive) -> some View {
    let done = session.stage == .installed
    return ScrollView {
      VStack(spacing: 20) {
        Image(systemName: done ? "checkmark.seal.fill" : "shippingbox.fill")
          .font(.system(size: 50)).foregroundStyle(Color.artworkMint).accessibilityHidden(true)
        Text(done ? "Your models are installed" : "Ready to install").font(.title.bold())
        packDetails(pack)
        Text(
          done
            ? "In Enhancements, choose Compare models to see your artwork beside the public models. Remove this pack there to restore earlier artwork."
            : "These models take priority over earlier packs. Other artwork and your save stay in place."
        )
        .foregroundStyle(.secondary)
        if !done {
          Button(action: session.install) {
            Label("Install pack", systemImage: "square.and.arrow.down").frame(maxWidth: .infinity)
          }.artworkAction()
        }
        Button {
          exporting = true
        } label: {
          Label(
            session.saved ? "Save another copy" : "Save to Files",
            systemImage: "square.and.arrow.up"
          )
          .frame(maxWidth: .infinity)
        }.buttonStyle(.bordered).controlSize(.large)
        Text(
          session.saved
            ? "A copy was saved to Files."
            : "Save a copy before closing if you want to keep the .dreampack file."
        )
        .font(.footnote).foregroundStyle(.secondary)
      }.multilineTextAlignment(.center).padding(20)
    }
  }
}

private struct RepositoryEntry: View {
  @Environment(\.dismiss) private var dismiss
  @State private var address = ""
  @FocusState private var focused: Bool
  let scan: (URL) -> Void

  private var url: URL? {
    let value = address.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let url = URL(string: value), url.scheme?.lowercased() == "https",
      url.host?.lowercased() == "github.com", url.user == nil, url.password == nil,
      url.pathComponents.count >= 3
    else { return nil }
    return url
  }

  var body: some View {
    NavigationStack {
      Form {
        Section {
          TextField("Paste a GitHub URL", text: $address).keyboardType(.URL)
            .textInputAutocapitalization(.never).autocorrectionDisabled().focused($focused)
        } footer: {
          Text(
            "Use the HTTPS link to a public repository or a folder inside it. GitHub receives the request for the file list. No sign-in is needed."
          )
        }
        Button("Scan repository") {
          if let url {
            dismiss()
            scan(url)
          }
        }.disabled(url == nil)
      }
      .navigationTitle("GitHub repository").navigationBarTitleDisplayMode(.inline)
      .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
      .onAppear { focused = true }
    }.presentationDetents([.medium, .large])
  }
}

private struct ArtworkExport: UIViewControllerRepresentable {
  let archive: PersonalArchive
  let finished: (Bool) -> Void

  final class Coordinator: NSObject, UIDocumentPickerDelegate {
    let finished: (Bool) -> Void
    init(_ finished: @escaping (Bool) -> Void) { self.finished = finished }
    func documentPicker(
      _ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]
    ) {
      finished(!urls.isEmpty)
    }
    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
      finished(false)
    }
  }

  func makeCoordinator() -> Coordinator { Coordinator(finished) }

  func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
    let picker = UIDocumentPickerViewController(forExporting: [archive.file], asCopy: true)
    picker.delegate = context.coordinator
    return picker
  }

  func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}
}

private struct MatchBrowser: View {
  enum Filter: String, CaseIterable {
    case all = "All files"
    case chosen = "Selected"
    case conflict = "Conflicts"
    case unmatched = "Unmatched"
  }

  let session: PersonalSession
  @State private var filter = Filter.all
  @State private var search = ""
  @State private var editing: PersonalCandidate?
  @State private var limit = 24
  @State private var replacing = false

  private var summary: String {
    let count = session.candidates.count
    let conflicts = session.matches.conflicts
    let unmatched = session.matches.unmatched
    var details = [count == 1 ? "1 file" : "\(count) files", "\(session.selected.count) selected"]
    if conflicts > 0 { details.append(conflicts == 1 ? "1 conflict" : "\(conflicts) conflicts") }
    if unmatched > 0 { details.append("\(unmatched) unmatched") }
    return details.joined(separator: " · ")
  }

  var body: some View {
    let rows = session.candidates
    let selected = session.selected
    let targets = session.targets
    let matches = rows.lazy.filter { item in
      let slot = targets[item.path]
      switch filter {
      case .all: break
      case .chosen: if slot.flatMap({ selected[$0] }) != item.path { return false }
      case .conflict: if !item.conflict { return false }
      case .unmatched: if !item.suggestions.isEmpty { return false }
      }
      return search.isEmpty || item.path.localizedStandardContains(search)
        || (slot.flatMap { session.titles[$0] }?.name.localizedStandardContains(search) == true)
    }
    let shown = Array(matches.prefix(limit + 1))
    let sizes = session.matches.sizes
    let bytes = selected.values.reduce(Int64(0)) { $0 + Int64(sizes[$1] ?? 0) }
    return ScrollView {
      LazyVStack(alignment: .leading, spacing: 12) {
        VStack(alignment: .leading, spacing: 6) {
          Text(session.input?.source.name ?? "Models").font(.headline).lineLimit(2).truncationMode(
            .middle)
          Text(summary)
          Text(
            "We selected clear matches. Tap a name to change where a model appears."
          )
            .foregroundStyle(.secondary)
        }.font(.subheadline)
        HStack {
          Picker("Filter", selection: $filter) {
            ForEach(Filter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
          }.pickerStyle(.menu)
          Spacer()
          Menu("Select") {
            Button("Select clear matches", action: session.selectMatches)
            Button("Clear selection", action: session.clearSelection)
          }
        }
        Divider()
        if shown.isEmpty {
          Text("No files match this filter.").foregroundStyle(.secondary)
        }
        ForEach(shown.prefix(limit)) { item in
          row(item)
          Divider()
        }
        if shown.count > limit { Button("Show more files") { limit += 24 }.frame(minHeight: 44) }
      }.padding(.horizontal, 20).padding(.vertical, 12)
    }
    .searchable(text: $search, prompt: "Name or filename")
    .onChange(of: filter) { limit = 24 }
    .onChange(of: search) { limit = 24 }
    .sheet(item: $editing) { item in
      AppearancePicker(item: item, session: session)
    }
    .safeAreaInset(edge: .bottom) {
      VStack(spacing: 8) {
        Text("\(selected.count) selected · \(artworkSize(bytes))").font(
          .subheadline.monospacedDigit())
        Button {
          if session.job == nil { session.convert() } else { replacing = true }
        } label: {
          Text(session.input?.reference.kind == .github ? "Download and prepare" : "Prepare models")
            .frame(maxWidth: .infinity)
        }.artworkAction().disabled(selected.isEmpty)
          .confirmationDialog(
            "Replace your saved selections?", isPresented: $replacing, titleVisibility: .visible
          ) {
            Button("Prepare these models", action: session.convert)
            Button("Cancel", role: .cancel) {}
          } message: {
            Text("Completed conversions can still be reused. Your installed packs stay in place.")
          }
      }.padding().background(.thinMaterial)
    }
  }

  private func row(_ item: PersonalCandidate) -> some View {
    let target = session.targets[item.path]
    let chosen = session.picked(item)
    let title = target.flatMap { session.titles[$0] }
    return HStack(alignment: .top, spacing: 8) {
      Button {
        if chosen {
          session.assign(item, to: nil)
        } else if let target, session.selected[target] == nil {
          session.assign(item, to: target)
        } else {
          editing = item
        }
      } label: {
        Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
          .font(.title2).frame(width: 44, height: 44)
      }
      .accessibilityLabel((chosen ? "Deselect " : "Select ") + item.filename)
      Button {
        editing = item
      } label: {
        HStack {
          VStack(alignment: .leading, spacing: 4) {
            Text(title?.name ?? "Choose appearance").font(.headline).foregroundStyle(.white)
            if let title, !title.detail.isEmpty { Text(title.detail).font(.caption) }
            Text(item.path).lineLimit(2).truncationMode(.middle).font(.caption).foregroundStyle(
              .secondary)
            Text(artworkSize(Int64(item.size))).font(.caption.monospacedDigit()).foregroundStyle(
              .secondary)
            if !item.supportedSize {
              Text(item.size < 20 ? "Incomplete file" : "Over the 64 MiB limit")
                .font(.caption).foregroundStyle(.orange)
            } else if item.conflict && !chosen {
              Text(
                item.suggestions.count > 1
                  ? "Multiple possible matches" : "Other files match this appearance"
              )
              .font(.caption).foregroundStyle(.orange)
            }
          }
          Spacer()
          Image(systemName: "chevron.right").font(.footnote)
        }.contentShape(Rectangle()).multilineTextAlignment(.leading)
      }
    }.disabled(!item.supportedSize)
  }
}

private struct AppearancePicker: View {
  @Environment(\.dismiss) private var dismiss
  let item: PersonalCandidate
  let session: PersonalSession
  @State private var search = ""
  @State private var replacement: PersonalSlot?

  var body: some View {
    let suggested = item.suggestions.compactMap { session.titles[$0] }
    let slots = session.slots.filter { slot in
      if search.isEmpty { return !item.suggestions.contains(slot.id) }
      return slot.name.localizedStandardContains(search)
        || slot.detail.localizedStandardContains(search)
        || slot.id.localizedStandardContains(search)
    }
    return NavigationStack {
      List {
        Section {
          Text(item.path).font(.footnote).foregroundStyle(.secondary)
          if session.picked(item) {
            Button("Leave this file out") {
              session.assign(item, to: nil)
              dismiss()
            }
          }
        }
        if search.isEmpty && !suggested.isEmpty {
          Section("Suggested") { ForEach(suggested) { option($0) } }
        }
        Section("Appearances") { ForEach(slots) { option($0) } }
      }
      .navigationTitle("Choose appearance").navigationBarTitleDisplayMode(.inline)
      .searchable(text: $search, prompt: "Find an appearance")
      .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
      .confirmationDialog(
        "Replace the selected file?",
        isPresented: Binding(
          get: { replacement != nil }, set: { if !$0 { replacement = nil } }
        ), titleVisibility: .visible, presenting: replacement
      ) { slot in
        Button("Replace selection") {
          session.assign(item, to: slot.id)
          dismiss()
        }
        Button("Cancel", role: .cancel) {}
      } message: { slot in
        Text(
          "Use \(item.filename) for \(slot.name) in place of \(session.selected[slot.id] ?? "the existing file")?"
        )
      }
    }
  }

  private func option(_ slot: PersonalSlot) -> some View {
    let assigned = session.selected[slot.id]
    return Button {
      if let assigned, assigned != item.path {
        replacement = slot
      } else {
        session.assign(item, to: slot.id)
        dismiss()
      }
    } label: {
      HStack {
        VStack(alignment: .leading, spacing: 3) {
          Text(slot.name).foregroundStyle(.primary)
          if !slot.detail.isEmpty { Text(slot.detail).font(.caption).foregroundStyle(.secondary) }
          if let assigned, assigned != item.path {
            Text(assigned).lineLimit(1).truncationMode(.middle).font(.caption).foregroundStyle(
              .orange)
          }
        }
        Spacer()
        if assigned == item.path { Image(systemName: "checkmark") }
      }.multilineTextAlignment(.leading)
    }
  }
}

extension MotionReport.Status {
  fileprivate var label: String {
    switch self {
    case .full: "Full motion"
    case .partial: "Partial animation"
    case .staticPose: "Static pose"
    case .unsupported: "Unsupported"
    }
  }
}

private struct MotionBrowser: View {
  let session: PersonalSession
  let show: (ArtworkPreview) -> Void
  @State private var issuesOnly = false
  @State private var limit = 24
  @State private var search = ""

  var body: some View {
    let choices = session.job?.choices ?? []
    let included = session.included
    let results = session.results
    let pending = choices.count - results.count
    let bytes = included.compactMap { results[$0]?.bytes }.reduce(0, +)
    let issues = choices.filter { !included.contains($0.slot) }
    let still = included.filter { results[$0]?.report.status == .staticPose }.count
    let usable = results.values.filter { $0.report.status != .unsupported }
    let animated = usable.filter { $0.report.status != .staticPose }.count
    let visible = (issuesOnly ? issues : choices).filter { item in
      search.isEmpty || item.path.localizedStandardContains(search)
        || session.titles[item.slot]?.name.localizedStandardContains(search) == true
    }
    return ScrollView {
      LazyVStack(alignment: .leading, spacing: 14) {
        VStack(alignment: .leading, spacing: 8) {
          Text("\(included.count) of \(choices.count) models selected").font(.headline)
          Text("\(included.count - still) animated · \(still) fixed pose · \(issues.count) skipped")
            .font(.subheadline.monospacedDigit())
          Text(
            "Fixed poses use your model without body animation. Skipped models keep your current artwork."
          )
          .font(.subheadline).foregroundStyle(.secondary)
          if pending > 0 {
            Button(action: session.retry) {
              if pending > session.failures.count {
                Text("Continue preparing (\(pending))")
              } else {
                Text("Retry failed files (\(pending))")
              }
            }.buttonStyle(.bordered)
          }
        }
        HStack {
          if !issues.isEmpty {
            Toggle("Skipped only", isOn: $issuesOnly).toggleStyle(.button)
          }
          Spacer()
          Menu("Select") {
            Button("All usable (\(usable.count))") { session.selectUsable(animatedOnly: false) }
            Button("Animated only (\(animated))") { session.selectUsable(animatedOnly: true) }
              .disabled(animated == 0)
          }.disabled(usable.isEmpty)
        }.font(.subheadline)
        Divider()
        ForEach(visible.prefix(limit), id: \.slot) { item in
          row(item)
          Divider()
        }
        if visible.isEmpty { Text("No models match this filter.").foregroundStyle(.secondary) }
        if visible.count > limit { Button("Show more models") { limit += 24 }.frame(minHeight: 44) }
      }.padding(.horizontal, 20).padding(.vertical, 12)
    }
    .searchable(text: $search, prompt: "Name or filename")
    .onChange(of: issuesOnly) { limit = 24 }
    .onChange(of: issues.isEmpty) { if issues.isEmpty { issuesOnly = false } }
    .onChange(of: search) { limit = 24 }
    .safeAreaInset(edge: .bottom) {
      VStack(spacing: 8) {
        Text("\(included.count) included · \(artworkSize(bytes)) before packing").font(
          .subheadline.monospacedDigit())
        Button(action: session.build) {
          Text("Create personal pack").frame(maxWidth: .infinity)
        }.artworkAction().disabled(included.isEmpty)
      }.padding().background(.thinMaterial)
    }
  }

  private func row(_ item: PersonalJob.Choice) -> some View {
    let slot = item.slot
    let name = session.titles[slot]?.name ?? slot
    let model = session.results[slot]
    let chosen = session.included.contains(slot)
    return VStack(alignment: .leading, spacing: 6) {
      HStack {
        VStack(alignment: .leading, spacing: 3) {
          Text(name).font(.headline)
          if let detail = session.titles[slot]?.detail, !detail.isEmpty {
            Text(detail).font(.caption).foregroundStyle(.secondary)
          }
        }
        Spacer()
        if let model, model.report.status != .unsupported {
          Button {
            session.toggle(model)
          } label: {
            Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
              .font(.title2).frame(width: 44, height: 44)
          }.accessibilityLabel((chosen ? "Exclude " : "Include ") + name)
        }
      }
      Text(item.path).lineLimit(2).truncationMode(.middle).font(.caption).foregroundStyle(
        .secondary)
      if let model {
        Text(model.report.status.label).font(.subheadline.bold())
          .foregroundStyle(model.report.status == .full ? Color.artworkMint : Color.orange)
        if !model.report.note.isEmpty {
          Text(model.report.note).font(.subheadline).foregroundStyle(.secondary)
        }
        if model.report.status != .unsupported {
          HStack {
            Button("Preview", systemImage: "eye") {
              session.preview(model) { folder in
                guard let controller = session.adapter.preview(slot, in: folder) else {
                  session.message = "This model has no preview available."
                  return
                }
                show(ArtworkPreview(name: name, report: model.report, controller: controller))
              }
            }.buttonStyle(.bordered).accessibilityLabel("Preview \(name)")
            Spacer()
            Text(artworkSize(model.bytes)).font(.caption.monospacedDigit()).foregroundStyle(
              .secondary)
          }
        }
      } else {
        Text(session.failures[slot] ?? "Waiting to convert").font(.subheadline).foregroundStyle(
          .orange)
      }
    }
  }
}

struct ArtworkPreview: Identifiable, View {
  let id = UUID()
  let name: String
  let report: MotionReport
  let controller: UIViewController
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      PreviewCanvas(controller: controller)
        .safeAreaInset(edge: .bottom) {
          VStack(spacing: 4) {
            Text(report.status.label).font(.headline)
            if !report.note.isEmpty { Text(report.note).font(.subheadline) }
          }.frame(maxWidth: .infinity).multilineTextAlignment(.center).padding().background(
            .thinMaterial)
        }
        .navigationTitle(name).navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .confirmationAction) {
            Button("Done") { dismiss() }.accessibilityIdentifier("models.closePreview")
          }
        }
    }
  }
}

private struct PreviewCanvas: UIViewControllerRepresentable {
  let controller: UIViewController
  func makeUIViewController(context: Context) -> UIViewController { controller }
  func updateUIViewController(_ controller: UIViewController, context: Context) {}
}
