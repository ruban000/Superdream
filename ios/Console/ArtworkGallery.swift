import SwiftUI

/// Load only the portraits that are on screen. The URL includes the installed
/// generation, so a quick replacement cannot reuse an old model's image.
private struct ModelPortrait: View {
  let url: URL
  let personal: Bool
  let side: CGFloat
  @State private var portrait: UIImage?
  @State private var missing = false

  var body: some View {
    ZStack {
      let tone: Color = personal ? .artworkMint : .indigo
      LinearGradient(
        colors: [tone.opacity(personal ? 0.24 : 0.33), .white.opacity(0.035)],
        startPoint: .topLeading, endPoint: .bottomTrailing)
      if let portrait {
        Image(uiImage: portrait).resizable().scaledToFit().padding(side * 0.075)
      } else if missing {
        Image(systemName: "photo").foregroundStyle(.secondary)
      } else if side >= 76 {
        ProgressView().controlSize(.small)
      }
    }
    .frame(width: side, height: side)
    .clipShape(RoundedRectangle(cornerRadius: min(20, side * 0.24), style: .continuous))
    .overlay {
      RoundedRectangle(cornerRadius: min(20, side * 0.24), style: .continuous)
        .stroke(.white.opacity(0.11), lineWidth: 1)
    }
    .accessibilityHidden(true)
    .task(id: url) {
      portrait = nil
      missing = false
      let image = await Task.detached(priority: .userInitiated) { [url] in
        UIImage(contentsOfFile: url.path)?.preparingForDisplay()
      }.value
      guard !Task.isCancelled else { return }
      portrait = image
      missing = image == nil
    }
  }
}

struct ArtworkPair: View {
  let model: InstalledModel
  let side: CGFloat
  var labelled = true

  private func side(_ url: URL, personal: Bool) -> some View {
    VStack(spacing: 6) {
      ModelPortrait(url: url, personal: personal, side: side)
      if labelled {
        Text(personal ? "Yours" : "Public")
          .font(.caption.weight(.semibold))
          .foregroundStyle(personal ? Color.artworkMint : Color.secondary)
      }
    }
  }

  var body: some View {
    HStack(spacing: labelled ? 12 : 5) {
      side(model.original, personal: false)
      if model.personal {
        Image(systemName: "arrow.right").font(labelled ? .subheadline.bold() : .caption.bold())
          .foregroundStyle(.secondary).padding(.bottom, labelled ? 18 : 0)
        side(model.portrait, personal: true)
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(
      model.personal
        ? "Public and personal artwork for \(model.slot.name)"
        : "Public artwork for \(model.slot.name)"
    )
    .accessibilityAddTraits(.isImage)
  }
}

struct ArtworkSummary: View {
  let review: ArtworkReview
  let active: Bool
  let browse: () -> Void

  var body: some View {
    if let model = review.featured {
      VStack(alignment: .leading, spacing: 12) {
        if review.personal > 0 {
          VStack(alignment: .leading, spacing: 4) {
            Text("\(review.standard) of \(review.standardTotal) regular models replaced")
              .font(.headline).monospacedDigit()
            let variants = review.personal - review.standard
            if variants > 0 {
              Text(
                variants == 1
                  ? "Plus 1 alternate appearance" : "Plus \(variants) alternate appearances"
              )
              .font(.subheadline).foregroundStyle(.secondary)
            }
          }
          VStack(spacing: 9) {
            ArtworkPair(model: model, side: 90).accessibilityIdentifier("pack.example")
            Text(model.slot.name + "  ·  " + model.slot.detail).font(.subheadline.weight(.semibold))
              .multilineTextAlignment(.center)
          }.frame(maxWidth: .infinity).padding(.vertical, 5)
          if !active {
            Text("Classic is on. Switch to 3D to use your models.").font(.subheadline)
          }
        } else {
          HStack(spacing: 14) {
            ArtworkPair(model: model, side: 76, labelled: false)
              .accessibilityIdentifier("pack.example")
            VStack(alignment: .leading, spacing: 4) {
              Text(model.slot.name + " · Public substitute").font(.subheadline.weight(.semibold))
              Text("Add your own models to replace the public characters. The rest stay playable.")
                .font(.subheadline).foregroundStyle(.secondary)
            }
          }
        }
        Button(action: browse) {
          HStack {
            Label(
              review.personal > 0 ? "Compare models" : "Browse public models",
              systemImage: "square.grid.2x2")
            Spacer()
            Image(systemName: "chevron.right").font(.caption.bold())
          }
          .font(.subheadline.weight(.semibold))
          .padding(.horizontal, 14).frame(minHeight: 46)
          .background(Color.artworkMint.opacity(0.12), in: RoundedRectangle(cornerRadius: 15))
        }.buttonStyle(.plain).foregroundStyle(Color.artworkMint).accessibilityIdentifier(
          "pack.compare")
      }
    }
  }
}

struct ArtworkGallery: View {
  private enum Selection { case personal, original, all }
  let review: ArtworkReview
  let active: Bool
  private let package: ArtworkReview.Package?
  @Environment(\.dismiss) private var dismiss
  @State private var selection: Selection
  @State private var query = ""
  @State private var preview: ArtworkPreview?
  @State private var unavailable = false

  init(review: ArtworkReview, package: ArtworkReview.Package? = nil, active: Bool) {
    self.review = review
    self.package = package
    self.active = active
    _selection = State(initialValue: review.personal == 0 ? .all : .personal)
  }

  private var visible: [InstalledModel] {
    let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
    return review.models.filter { model in
      if let package {
        guard package.models.contains(model.id) else { return false }
      } else {
        switch selection {
        case .personal: guard model.personal else { return false }
        case .original: guard !model.personal else { return false }
        case .all: break
        }
      }
      if term.isEmpty { return true }
      return model.slot.name.localizedStandardContains(term)
        || model.slot.detail.localizedStandardContains(term)
        || (package ?? review.source(model))?.layer.filenames[model.id]?.localizedStandardContains(
          term) == true
    }
  }

  var body: some View {
    NavigationStack {
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 12) {
          if let package {
            Text(package.title).font(.headline).lineLimit(3).truncationMode(.middle)
            if !package.models.isEmpty {
              Text("\(package.active) of \(package.models.count) models selected")
                .font(.subheadline).foregroundStyle(.secondary)
            }
            if !package.groups.isEmpty {
              ForEach(package.groups.keys.sorted(), id: \.self) { name in
                let n = package.groups[name] ?? 0
                LabeledContent(name, value: n == 1 ? "1 file" : "\(n) files")
                  .font(.subheadline).padding(.vertical, 3)
              }
              Divider()
            }
          } else {
            Picker("Which models", selection: $selection) {
              Text("Yours \(review.personal)").tag(Selection.personal)
              Text("Public \(review.models.count - review.personal)").tag(Selection.original)
              Text("All").tag(Selection.all)
            }.pickerStyle(.segmented)
            Text("Regular models and alternate appearances are listed separately.")
              .font(.footnote).foregroundStyle(.secondary)
          }
          if !active {
            Label(
              "Classic is on. Your artwork is saved for enhanced play.", systemImage: "pause.circle"
            )
            .font(.subheadline).foregroundStyle(Color.artworkMint)
          }
          let rows = visible
          if let package,
            review.models.isEmpty || (package.models.isEmpty && package.groups.isEmpty)
          {
            let files = package.layer.paths.sorted().filter {
              query.isEmpty || $0.localizedStandardContains(query)
            }
            if files.isEmpty { ContentUnavailableView.search(text: query) }
            ForEach(files, id: \.self) { name in
              Text(name).font(.subheadline.monospaced()).textSelection(.enabled)
            }
          } else if rows.isEmpty && (package?.groups.isEmpty != false || !query.isEmpty) {
            ContentUnavailableView(
              query.isEmpty ? "No models here" : "No matching models",
              systemImage: "magnifyingglass",
              description: Text(
                query.isEmpty
                  ? "Choose another filter to see your models." : "Try a name or number."))
          }
          ForEach(rows) { model in row(model) }
        }.padding(16).frame(maxWidth: 590).frame(maxWidth: .infinity)
      }
      .navigationTitle(package == nil ? "Models" : "Pack contents")
      .navigationBarTitleDisplayMode(.inline)
      .background(
        AppTheme.current.background.ignoresSafeArea()
      )
      .searchable(text: $query, prompt: "Name, number or file")
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") { dismiss() }.accessibilityIdentifier("artwork.done")
        }
      }
    }
    .preferredColorScheme(.dark).tint(.artworkMint)
    .sheet(item: $preview) { $0 }
    .alert("Preview unavailable", isPresented: $unavailable) {
      Button("OK", role: .cancel) {}
    } message: {
      Text("The model is installed, but its preview couldn’t open.")
    }
  }

  private func row(_ model: InstalledModel) -> some View {
    let source = review.source(model)
    let covered = package != nil && package?.id != source?.id
    let supplied = package ?? source
    return VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 12) {
        if !covered {
          ArtworkPair(model: model, side: 51, labelled: false)
        }
        VStack(alignment: .leading, spacing: 4) {
          Text(model.slot.name).font(.headline)
          Text(model.slot.detail).font(.caption).foregroundStyle(.secondary)
          if covered {
            Text(source.map { "Overridden by \($0.title)" } ?? "Not selected")
              .font(.caption.weight(.medium)).foregroundStyle(.orange)
          } else {
            Text(
              model.personal ? (active ? "Yours · In use" : "Yours · Saved") : "Public substitute"
            )
            .font(.caption.bold()).foregroundStyle(
              model.personal ? Color.artworkMint : Color.secondary)
          }
        }
        Spacer(minLength: 0)
      }
      if let name = supplied?.layer.filenames[model.id] {
        Text(name).font(.caption.monospaced()).lineLimit(2).truncationMode(.middle).foregroundStyle(
          .secondary)
      }
      if package == nil, let source {
        Text(source.title).font(.caption).lineLimit(1).truncationMode(.middle).foregroundStyle(
          .secondary)
      }
      if !covered, let report = model.motion {
        HStack {
          Text(report.status == .staticPose ? "Original pose" : "Battle motion")
            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
          Spacer()
          if let folder = model.preview {
            Button {
              guard let controller = review.adapter?.preview(model.id, in: folder) else {
                unavailable = true
                return
              }
              preview = ArtworkPreview(
                name: model.slot.name, report: report, controller: controller)
            } label: {
              Label("Preview", systemImage: "viewfinder")
                .font(.subheadline.weight(.semibold)).frame(minHeight: 32)
            }.buttonStyle(.bordered).accessibilityLabel(
              "Preview \(model.slot.name) \(model.slot.detail)")
          }
        }
      }
    }
    .padding(14).frame(maxWidth: .infinity, alignment: .leading)
    .background(.white.opacity(0.065), in: RoundedRectangle(cornerRadius: 20))
  }
}
