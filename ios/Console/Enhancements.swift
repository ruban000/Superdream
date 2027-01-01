import SwiftUI
import UniformTypeIdentifiers

/// Use the same two panes on a wide phone and on either side of a Duo fold.
/// Keep the position in window coordinates so the safe area is counted once.
@MainActor final class EnhancementSheet: UIHostingController<Enhancements> {
  final class Layout: ObservableObject { @Published var fold: CGRect? }

  override func viewDidLoad() {
    super.viewDidLoad()
    if #available(iOS 27.1, *) {
      view.addInteraction(UIHingeInteraction { [weak self] _, _ in self?.view.setNeedsLayout() })
    }
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    if #available(iOS 27.1, *) {
      let fold = view.reservedRegions(kind: .division).first.map { view.convert($0.frame, to: nil) }
      if rootView.layout.fold != fold { rootView.layout.fold = fold }
    }
  }
}

/// The receipt and the cartridge's long-press menu share one revision-scoped
/// installer. The cartridge can be played without any network request.
struct Enhancements: View {
  let item: Cartridge
  let package: GamePackage.Type?
  let stage: HoloStage?
  let store: ContentStore
  let download: PackDownload?
  let imported: Bool
  let runningGame: Bool
  let initialRoot: URL?
  let validationError: String?
  let play: @MainActor () -> Void
  let beforeChange: @MainActor () throws -> Void
  let changed: @MainActor (URL?) -> Void

  @ObservedObject var layout = EnhancementSheet.Layout()
  @Environment(\.dismiss) private var dismiss
  @State private var portrait: UIImage?
  private struct ReviewSelection: Equatable {
    let generation, base: String
    let layers: [String]
    let disabled: Bool
    let mounted: URL?
    let imports: Int
  }
  private struct GalleryRequest: Identifiable {
    let review: ArtworkReview
    let package: ArtworkReview.Package?
    var id: String { package?.id ?? review.id }
  }
  @State private var review: ArtworkReview?
  @State private var gallery: GalleryRequest?
  @State private var reviewFailed = false
  @State private var imports = 0
  @State private var status: ContentStore.Status?
  @State private var mounted: URL?
  @State private var labels = [String: ContentStore.LayerLabel]()
  @State private var fileKind = ContentStore.Kind.base
  @State private var picking = false
  private struct ImportRequest: Identifiable {
    let id: String
    let adapter: any PersonalArtwork
  }
  @State private var importRequest: ImportRequest?
  @State private var openingModels = false
  @State private var removing: String?
  @State private var request: PackRequest?
  @State private var offer: PackDownload?
  @State private var catalogMessage: String?
  @State private var failure: String?
  @State private var action: Action?
  @State private var operation: Task<Void, Never>?
  @State private var transferred: Int64 = 0
  @State private var launchWhenStopped = false
  @State private var stopping = false
  @State private var appeared = false
  @State private var showPreferences = false
  @AppStorage("downloadGraphicsOnImport") private var autoInstall = PackRequest.automaticByDefault
  @AppStorage("updateGraphicsOnWiFi") private var autoUpdates = true
  @AppStorage("autoCheckGraphicsPacks") private var autoCheck = false

  private var revision: String { item.digest }
  private var active: Bool { mounted != nil }
  private var supported: Bool { package != nil }
  private var canImportModels: Bool { package?.canImportModels == true }
  private var reviewSelection: ReviewSelection? {
    guard let status else { return nil }
    return ReviewSelection(
      generation: status.generation, base: status.base, layers: status.overlays,
      disabled: status.isDisabled, mounted: mounted, imports: imports)
  }

  private var canPlay: Bool {
    !stopping && (action == nil || (action?.transfer != nil && status == nil))
  }
  private var accent: Color { Color(red: 0.48, green: 0.98, blue: 0.83) }
  private var details: String {
    let system: String
    switch item.console {
    case "GBA": system = "Game Boy Advance"
    case "GBC": system = "Game Boy Color"
    default: system = "Game Boy"
    }
    guard let count = try? item.url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return system }
    return system + " · " + size(Int64(count))
  }

  var body: some View {
    GeometryReader { geo in
      let frame = geo.frame(in: .global)
      let fold = layout.fold.flatMap { frame.intersects($0) ? $0 : nil }
      if let fold, fold.width > fold.height {
        VStack(spacing: 0) {
          header
          heroPane
        }.frame(height: max(1, fold.minY - frame.minY - 8))
        settingsPane
          .frame(height: max(1, frame.maxY - fold.maxY - 8))
          .offset(y: fold.maxY - frame.minY + 8)
      } else if fold != nil || geo.size.width >= 590 {
        let left = (fold?.minX ?? (frame.minX + frame.width * 0.44)) - frame.minX
        HStack(spacing: fold?.width ?? 0) {
          heroPane.frame(width: max(1, left))
          VStack(spacing: 0) { header; settingsPane }
        }
      } else {
        VStack(spacing: 0) {
          header
          ScrollView {
            VStack(spacing: 20) {
              hero(height: min(155, max(85, geo.size.height * 0.18)))
              controls
            }.padding(.horizontal, 20).padding(.bottom, 28)
          }.scrollBounceBehavior(.basedOnSize)
        }
      }
    }
    .background {
      LinearGradient(colors: [Color(red: 0.20, green: 0.14, blue: 0.34),
        Color(red: 0.075, green: 0.055, blue: 0.135), Color(red: 0.045, green: 0.04, blue: 0.08)],
        startPoint: .topLeading, endPoint: .bottomTrailing).ignoresSafeArea()
    }
    .preferredColorScheme(.dark)
    .tint(accent)
    .interactiveDismissDisabled(action != nil)
    .onAppear(perform: prepare)
    .task(id: mounted) { [root = mounted] in
      let image = await stage?.cartridgePortrait(item, archive: root.flatMap { package?.projectionURL(in: $0) },
                                                supportsEnhancements: supported)
      if !Task.isCancelled { portrait = image }
    }
    .task(id: reviewSelection) { [selection = reviewSelection] in
      await loadArtwork(selection)
    }
    .task(id: request) { [check = request] in
      if let check { await lookUp(check) }
    }
    .sheet(item: $gallery) { request in
      ArtworkGallery(review: request.review, package: request.package, active: active)
    }
    .sheet(item: $importRequest) { request in
      PersonalImport(
        adapter: request.adapter, store: store, revision: revision, generation: request.id,
        beforeChange: beforeChange
      ) { root in
        // Reimporting an identical layer can still update its local source name.
        imports += 1
        if mounted != root { portrait = nil }
        mounted = root
        changed(root)
        do { try refreshStatus() } catch { failure = error.localizedDescription }
      }
    }
    .fileImporter(isPresented: $picking, allowedContentTypes: Self.packTypes) { result in
      do { run(.file(try result.get(), fileKind)) }
      catch { failure = error.localizedDescription }
    }
    .confirmationDialog("Remove this personal pack?", isPresented: Binding(
      get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible,
      presenting: removing
    ) { id in
      Button("Remove pack", role: .destructive) { run(.remove(id)) }
      Button("Cancel", role: .cancel) {}
    } message: { id in
      let name =
        review?.packages.first { $0.id == id }?.title ?? labels[id]?.filename ?? "this pack"
      Text("Artwork underneath \(name) will return. Your save and original file stay intact.")
    }
  }

  private static let packTypes = ["dreampack", "prismpack"].compactMap {
    UTType(filenameExtension: $0, conformingTo: .data)
  }

  private var header: some View {
    HStack {
      if imported {
        Label("Added to Library", systemImage: "checkmark.circle.fill").foregroundStyle(accent)
      } else {
        Text("Enhancements")
      }
      Spacer(minLength: 6)
      Button {
        request = nil
        dismiss()
      } label: {
        Text("Done").frame(minWidth: 50, minHeight: 44).contentShape(Rectangle())
      }.disabled(action != nil)
    }
    .font(.headline).padding(.horizontal, 20).padding(.vertical, 5)
  }

  private var heroPane: some View {
    GeometryReader { geo in
      ScrollView {
        hero(height: min(205, max(70, geo.size.height * 0.35)))
          .padding(.horizontal, 16).padding(.vertical, 10)
          .frame(minHeight: geo.size.height)
      }.scrollBounceBehavior(.basedOnSize)
    }
  }

  private var settingsPane: some View {
    ScrollView {
      controls.padding(.horizontal, 18).padding(.top, 8).padding(.bottom, 24)
    }.scrollBounceBehavior(.basedOnSize)
  }

  private func hero(height: CGFloat) -> some View {
    VStack(spacing: 12) {
      ZStack {
        if let portrait {
          Image(uiImage: portrait).resizable().scaledToFit()
            .shadow(color: .black.opacity(0.55), radius: 12, y: 11)
        } else {
          Image(systemName: "gamecontroller.fill").font(.largeTitle).foregroundStyle(.secondary)
        }
      }
      .frame(height: height)
      .background {
        if supported {
          RadialGradient(colors: [accent.opacity(0.20), .clear], center: .center, startRadius: 0, endRadius: height)
            .frame(width: height * 2, height: height * 1.7)
        }
      }
      .accessibilityHidden(true)
      VStack(spacing: 5) {
        Text(item.title).font(.title2.bold()).lineLimit(3).minimumScaleFactor(0.8).multilineTextAlignment(.center)
          .accessibilityAddTraits(.isHeader).accessibilityIdentifier("pack.title")
        Text(details).font(.subheadline).foregroundStyle(.secondary)
      }
      Button {
        request = nil
        if action == nil { play() }
        else { launchWhenStopped = true; cancel() }
      } label: {
        Label(active ? "Play Enhanced" : "Play Classic", systemImage: "play.fill")
          .font(.headline).frame(maxWidth: .infinity, minHeight: 24)
      }
      .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.large)
      .foregroundStyle(Color(red: 0.04, green: 0.12, blue: 0.12))
      .disabled(!canPlay)
      .accessibilityIdentifier("pack.play")
      if action?.transfer != nil && status == nil {
        Text("Playing now stops the download.").font(.footnote).foregroundStyle(.secondary)
      }
    }
    .multilineTextAlignment(.center)
    .frame(maxWidth: 420)
  }

  @ViewBuilder private var controls: some View {
    VStack(alignment: .leading, spacing: 16) {
      if supported {
        graphics
        if let status { personal(status) }
        if download == nil { preferences }
        if runningGame {
          Text("Changing graphics saves and closes this game. Your save stays on this device.")
            .font(.footnote).foregroundStyle(.secondary)
        }
      } else {
        VStack(alignment: .leading, spacing: 10) {
          Label("Classic", systemImage: "gamecontroller").font(.headline)
          Text("Play the original game offline. This edition doesn’t support enhanced graphics.")
            .font(.subheadline).foregroundStyle(.secondary)
        }.panel()
      }
    }.frame(maxWidth: 540, alignment: .leading).frame(maxWidth: .infinity)
  }

  private var graphicsTitle: String {
    let name = canImportModels ? "3D graphics" : "Enhanced graphics"
    if active { return name + " installed" }
    if status != nil { return name + " off" }
    if offer != nil || download != nil { return name + " available" }
    return canImportModels ? "Supports 3D graphics" : "Supports enhanced graphics"
  }

  private var graphics: some View {
    VStack(alignment: .leading, spacing: 6) {
      Label(graphicsTitle, systemImage: "sparkles")
        .font(.headline).accessibilityAddTraits(.isHeader).padding(.bottom, 4)
      if let label = package?.label, label != "Enhanced", label != item.title {
        Text(label).font(.subheadline)
      }
      if status == nil, canImportModels {
        Text("The public pack uses substitute characters in place of the originals. You can replace any of them with your own models.")
          .font(.subheadline).foregroundStyle(.secondary)
      }
      if let failure {
        Label(failure, systemImage: "exclamationmark.circle").font(.subheadline).foregroundStyle(.orange)
      }
      if let action {
        progress(for: action)
      } else {
        if let status {
          if active {
            Button("Use Classic") { run(.disable) }
          } else {
            Button("Use enhanced graphics") { run(.enable) }
          }
          Divider()
          if status.canRollback {
            Button("Restore previous version") { run(.rollback) }
          }
        }
        if request != nil {
          HStack {
            ProgressView()
            Text("Checking GitHub…").font(.subheadline)
            Spacer()
            Button("Cancel") { request = nil }
          }
        } else {
          if offer == nil,
            let note = UserDefaults.standard.string(forKey: GraphicsUpdates.message(revision))
          {
            Text(note).font(.subheadline)
          }
          if let catalogMessage { Text(catalogMessage).font(.subheadline).foregroundStyle(.secondary) }
          if let pack = download ?? offer { downloadRow(pack) }
          if download == nil && offer == nil {
            Button {
              request = .manual
            } label: {
              Label(catalogMessage == nil ? (status == nil ? "Check GitHub" : "Check for updates") : "Retry check",
                systemImage: "arrow.clockwise")
            }.accessibilityIdentifier("pack.check")
          }
        }
        if status?.hasOverlay != true {
          Button { pick(.base) } label: {
            Label(status == nil ? "Import from Files" : "Import another public pack", systemImage: "folder")
          }.accessibilityIdentifier("pack.import")
        }
      }
    }.buttonStyle(PackActionStyle()).panel()
  }

  private func openModels(_ generation: String) {
    guard let package, let root = mounted, !openingModels else { return }
    if let adapter = review?.adapter, review?.id == generation {
      importRequest = ImportRequest(id: generation, adapter: adapter)
      return
    }
    openingModels = true
    Task {
      defer { openingModels = false }
      do {
        let adapter = try await Task.detached(priority: .userInitiated) {
          [rom = item.url, store, revision] in
          let base = try store.publicRoot(for: revision, generation: generation)
          return try package.personalArtwork(rom: rom, root: base)
        }.value
        guard let adapter, mounted == root, status?.generation == generation, action == nil else {
          return
        }
        importRequest = ImportRequest(id: generation, adapter: adapter)
      } catch { failure = error.localizedDescription }
    }
  }

  private func loadArtwork(_ selection: ReviewSelection?) async {
    guard selection == reviewSelection else { return }
    review = nil
    reviewFailed = false
    guard let selection, let status, let package,
      canImportModels || status.hasOverlay
    else { return }
    do {
      let loaded = try await ArtworkReview.load(
        package: package, rom: item.url, revision: revision, store: store,
        status: status, mounted: selection.mounted)
      guard !Task.isCancelled, selection == reviewSelection else { return }
      review = loaded
    } catch {
      if !Task.isCancelled, selection == reviewSelection { reviewFailed = true }
    }
  }

  private func layerRow(_ id: String) -> some View {
    let entry = review?.packages.first { $0.id == id }
    let label = entry?.layer.label ?? labels[id]
    let title = entry?.title ?? label?.filename ?? "Personal pack · \(id.prefix(8))"
    return VStack(alignment: .leading, spacing: 4) {
      Text(title).font(.subheadline.weight(.semibold)).lineLimit(2).truncationMode(.middle)
      if let entry {
        let count = entry.models.count
        if count > 0 {
          let models = count == 1 ? "model" : "models"
          Text("\(entry.active) of \(count) \(models) " + (active ? "in use" : "selected for 3D"))
            .font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
        } else {
          let files = entry.layer.paths.count
          Text(files == 1 ? "1 artwork file" : "\(files) artwork files")
            .font(.subheadline).foregroundStyle(.secondary)
        }
      }
      if let label {
        let source = entry?.layer.origin == nil ? "" : label.filename + " · "
        Text(source + size(label.archiveBytes))
          .font(.footnote).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
      }
      HStack {
        if let review, let entry {
          Button {
            gallery = GalleryRequest(review: review, package: entry)
          } label: {
            Label("Pack contents", systemImage: "list.bullet")
          }
          .accessibilityLabel("Pack contents for \(title)")
          .accessibilityIdentifier("pack.contents.\(id)")
        }
        Spacer()
        Button("Remove", role: .destructive) { removing = id }
          .accessibilityLabel("Remove \(title)")
          .accessibilityIdentifier("Remove")
      }.font(.subheadline.weight(.semibold))
    }
  }

  private func personal(_ status: ContentStore.Status) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Personal artwork").font(.headline).accessibilityAddTraits(.isHeader)
      if let review, canImportModels, review.featured != nil {
        ArtworkSummary(review: review, active: active) {
          gallery = GalleryRequest(review: review, package: nil)
        }
      } else if reviewFailed {
        Label("Couldn’t read the installed artwork.", systemImage: "exclamationmark.circle")
          .font(.footnote).foregroundStyle(.orange)
      } else if review == nil && (canImportModels || status.hasOverlay) {
        HStack {
          ProgressView().controlSize(.small)
          Text("Reading artwork…").font(.subheadline).foregroundStyle(.secondary)
        }
      }
      if status.overlays.isEmpty {
        Text("No personal artwork installed").font(.footnote).foregroundStyle(.secondary)
      } else {
        ForEach(status.overlays.reversed(), id: \.self) { id in
          Divider()
          layerRow(id)
        }
        Text("Newer packs take priority. Remove one to reveal the artwork underneath.")
          .font(.footnote).foregroundStyle(.secondary)
      }
      if canImportModels, active {
        Button {
          openModels(status.generation)
        } label: {
          if openingModels {
            ProgressView()
          } else {
            Label("Import models", systemImage: "cube.transparent")
          }
        }.disabled(openingModels).accessibilityIdentifier("pack.models")
        Text(
          "Choose your own GitHub repository, ZIP, folder or GLB files. Review the models before installing."
        )
        .font(.footnote).foregroundStyle(.secondary)
      }
      Button { pick(.overlay) } label: {
        Label("Open a personal pack", systemImage: "plus.circle")
      }.accessibilityIdentifier("pack.personal")
      Text("Choose a .dreampack or .prismpack made for this public pack. Your files stay on this device.")
        .font(.footnote).foregroundStyle(.secondary)
      if canImportModels {
        Text("We can’t help you find game models.").font(.footnote).foregroundStyle(.secondary)
      }
    }.buttonStyle(PackActionStyle()).panel().disabled(action != nil)
  }

  private var preferences: some View {
    DisclosureGroup(isExpanded: $showPreferences) {
      VStack(alignment: .leading, spacing: 10) {
        Toggle("Download on import", isOn: $autoInstall)
          .accessibilityIdentifier("pack.automatic")
          .onChange(of: autoInstall) { _, enabled in
            if !enabled {
              if request == .firstInstall { request = nil }
              if case .download(_, true) = action { cancel() }
            }
          }
        Text("Install the first compatible public pack on unmetered Wi-Fi.")
          .font(.footnote).foregroundStyle(.secondary)
        Toggle("Update graphics on Wi-Fi", isOn: $autoUpdates)
        Text(
          "Download updates on unmetered Wi-Fi and apply them next launch. Your personal artwork stays in place."
        )
          .font(.footnote).foregroundStyle(.secondary)
        Toggle("Check on open", isOn: $autoCheck)
          .onChange(of: autoCheck) { _, enabled in
            if enabled, request == nil, action == nil { request = .check }
            if !enabled, request == .check { request = nil }
          }
        Text("Check GitHub when you open this page. Your game is matched on this device.")
          .font(.footnote).foregroundStyle(.secondary)
      }.padding(.trailing, 6)
    } label: {
      Label("Download settings", systemImage: "gearshape").font(.subheadline.weight(.medium))
        .frame(minHeight: 44)
    }.padding(.horizontal, 16)
  }

  @ViewBuilder private func downloadRow(_ pack: PackDownload) -> some View {
    if let status, pack.generation == status.base {
      Label("Latest public pack installed", systemImage: "checkmark.circle").foregroundStyle(accent)
    } else if status?.hasOverlay == true && pack.graphicsVersion == 0 {
      Text("This older release cannot carry your artwork forward. Your graphics are unchanged.")
        .font(.subheadline)
    } else {
      if status != nil && pack.graphicsVersion > 0 {
        Text("Graphics update · Version \(pack.graphicsVersion)").font(.headline)
        if status?.hasOverlay == true {
          Text("Your personal artwork will be checked before anything changes.").font(.footnote)
        }
      }
      Button { run(.download(pack, false)) } label: {
        Label("\(failure == nil ? "Download" : "Retry download") · \(size(pack.transferBytes))",
          systemImage: "arrow.down.circle")
      }.accessibilityIdentifier("pack.download")
      Text("Allow about \(size(pack.spaceBytes)) free during installation. Manual downloads can use cellular data.")
        .font(.footnote).foregroundStyle(.secondary)
    }
  }

  private func progress(for action: Action) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        if let transfer = action.transfer, transferred < transfer.transferBytes, !stopping {
          VStack(alignment: .leading, spacing: 4) {
            Text("Downloading graphics").fontWeight(.semibold)
            Text("\(size(transferred)) of \(size(transfer.transferBytes))").monospacedDigit()
          }
        } else {
          ProgressView()
          Text(stopping ? "Stopping…" : "Checking artwork…")
        }
        Spacer()
        Button("Cancel", action: cancel).disabled(stopping)
      }.font(.subheadline)
      if let pack = action.transfer, transferred < pack.transferBytes, !stopping {
        ProgressView(value: Double(transferred), total: Double(pack.transferBytes))
          .accessibilityLabel("Downloading graphics")
        Text("Keep this screen open. Allow about \(size(pack.spaceBytes)) free during installation.")
          .font(.footnote).foregroundStyle(.secondary)
      }
    }
  }

  private func size(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
  }

  private func pick(_ kind: ContentStore.Kind) {
    request = nil
    fileKind = kind
    picking = true
  }

  private func refreshStatus() throws {
    status = try store.status(for: revision)
    labels = [:]
    for id in status?.overlays ?? [] { labels[id] = store.label(for: id, revision: revision) }
  }

  private func prepare() {
    guard !appeared else { return }
    appeared = true
    guard supported else { return }
    mounted = initialRoot
    do {
      try refreshStatus()
      failure = validationError
    } catch { failure = error.localizedDescription }
    // A different cartridge may have been running at app startup. Inspect
    // only this installation before promising a mode or showing its artwork.
    if status?.isDisabled == false, mounted == nil, failure == nil, !runningGame {
      run(.inspect)
      return
    }
    if download == nil {
      request = PackRequest.onOpen(imported: imported, hasInstallation: status != nil || failure != nil,
        running: runningGame, downloadOnImport: autoInstall, checkOnOpen: autoCheck)
    }
  }

  private func lookUp(_ check: PackRequest) async {
    offer = nil
    catalogMessage = nil
    do {
      let match = try await PackCatalog.lookup(for: revision, automatic: check != .manual)
      try Task.checkCancellation()
      guard request == check, !picking, action == nil else { return }
      offer = match
      request = nil
      if let match {
        if check == .firstInstall, autoInstall, status == nil, failure == nil { run(.download(match, true)) }
      } else {
        catalogMessage = "No public download for this edition yet. You can still import a pack from Files."
      }
    } catch {
      guard !Task.isCancelled, request == check else { return }
      request = nil
      catalogMessage = (error as? PackCatalog.Failure)?.errorDescription ??
        (check == .manual ? "Can’t reach GitHub. Check your connection and try again." :
          "Automatic checks need unmetered Wi-Fi. Retry manually on this network or play offline.")
    }
  }

  private enum Action: Sendable {
    case file(URL, ContentStore.Kind), download(PackDownload, Bool), remove(String), rollback, disable, enable, inspect

    var transfer: PackDownload? {
      if case .download(let pack, _) = self { return pack }
      return nil
    }

    var changesPack: Bool {
      if case .inspect = self { return false }
      return true
    }

    func perform(_ store: ContentStore, _ revision: String,
                 _ validate: @Sendable (URL) throws -> Void,
                 progress: @escaping @Sendable (Int64) -> Void) async throws -> URL? {
      defer {
        // An inspection is read-only. Mutations run with the game stopped.
        if changesPack {
          do { try store.pruneRetired(for: revision) }
          catch { NSLog("Retired graphics cleanup deferred: %@", error.localizedDescription) }
        }
      }
      switch self {
      case .inspect:
        return try InstalledContent.validatedRoot(for: revision, storage: store.storage, validate: validate)
      case .file(let file, let kind):
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        return try store.install(file, for: revision, expectedKind: kind, validate: validate)
      case .download(let pack, let automatic):
        return try await pack.install(in: store, for: revision, automatic: automatic, progress: progress, validate: validate)
      case .remove(let id): return try store.removeOverlay(for: revision, id: id, validate: validate)
      case .rollback: return try store.rollback(for: revision, validate: validate)
      case .disable: try store.deactivate(for: revision); return nil
      case .enable: return try store.reactivate(for: revision, validate: validate)
      }
    }
  }

  private func cancel() {
    stopping = true
    operation?.cancel()
  }

  @MainActor private func run(_ next: Action) {
    guard action == nil, let package else { return }
    if next.changesPack {
      do { try beforeChange() } catch { failure = error.localizedDescription; return }
    }
    failure = nil
    request = nil
    catalogMessage = nil
    transferred = 0
    action = next
    // Locking the phone suspends the app and its transfer.
    let awake = next.transfer != nil && !UIApplication.shared.isIdleTimerDisabled
    if awake { UIApplication.shared.isIdleTimerDisabled = true }
    operation = Task {
      defer {
        if awake { UIApplication.shared.isIdleTimerDisabled = false }
        action = nil
        operation = nil
        stopping = false
      }
      do {
        var root = try await next.perform(store, revision, { try package.validate($0) }) { bytes in
          Task { @MainActor in transferred = max(transferred, bytes) }
        }
        // A first install may have committed just as Play Classic cancelled
        // the transfer. Keep that installation but respect the selected mode.
        if launchWhenStopped, root != nil {
          do {
            try await Task.detached { [store, revision] in try store.deactivate(for: revision) }.value
            root = nil
          } catch {
            launchWhenStopped = false
            failure = error.localizedDescription
          }
        }
        if mounted != root { portrait = nil }
        changed(root)
        mounted = root
        try refreshStatus()
      } catch {
        if case .inspect = next { changed(nil) }
        if !Task.isCancelled {
          if let pack = next.transfer, (error as? CocoaError)?.code == .fileWriteOutOfSpace {
            failure = "Free up about \(size(pack.spaceBytes)) for installation and retry."
          } else if case .download(_, true) = next, error is URLError {
            failure = "The download stopped. Connect to unmetered Wi-Fi or retry manually on this network."
          } else { failure = error.localizedDescription }
        }
      }
      if case .inspect = next, !Task.isCancelled, autoCheck, download == nil { request = .check }
      if launchWhenStopped { play() }
    }
  }
}

private struct PackActionStyle: ButtonStyle {
  @Environment(\.isEnabled) private var enabled
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.frame(minWidth: 44, minHeight: 44, alignment: .leading)
      .contentShape(Rectangle())
      .foregroundStyle(configuration.role == .destructive ? AnyShapeStyle(.red) : AnyShapeStyle(.tint))
      .opacity(enabled ? (configuration.isPressed ? 0.55 : 1) : 0.4)
  }
}

private extension View {
  func panel() -> some View {
    padding(16)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(.white.opacity(0.075), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
  }
}
