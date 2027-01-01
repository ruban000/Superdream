import Foundation

// One probe process per test. Requests are sequential.
private final class InterruptedDownload: URLProtocol {
  static var archive = Data()
  static var attempts = 0
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func stopLoading() {}
  override func startLoading() {
    Self.attempts += 1
    let status = Self.attempts == 2 ? 503 : 200
    let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    if Self.attempts == 1 {
      client?.urlProtocol(self, didLoad: Self.archive.prefix(16))
      client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
    } else {
      if status == 200 { client?.urlProtocol(self, didLoad: Self.archive) }
      client?.urlProtocolDidFinishLoading(self)
    }
  }
}


@main enum ContentStoreProbe {
  static func main() async {
    do { try await run() } catch {
      FileHandle.standardError.write(Data("Installation failed: \(error)\n".utf8))
      exit(1)
    }
  }

  static func run() async throws {
    let args = Array(CommandLine.arguments.dropFirst())
    let store = ContentStore(storage: URL(fileURLWithPath: args[0], isDirectory: true))
    let revision = args[1]
    let mode = args[2]
    func validate(_ root: URL) throws {
      if mode == "reject" { throw CocoaError(.fileReadCorruptFile) }
      if mode == "full" { throw CocoaError(.fileWriteOutOfSpace) }
      guard try root.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true,
            InstalledContent.digest(root.lastPathComponent) else { throw ContentStore.Failure.invalid }
      if mode == "replaceStagedBase" {
        // Same bytes, different inode between archive verification and publication.
        let file = root.appendingPathComponent("model/body.bin")
        try Data(contentsOf: file).write(to: file, options: .atomic)
      }
      // Enforce the same identity rule as the single-file homebrew.
      if FileManager.default.fileExists(atPath: root.appendingPathComponent("flowers.json").path) {
        let bytes = try Data(contentsOf: root.appendingPathComponent("flowers.json"))
        guard let data = try JSONSerialization.jsonObject(with: bytes) as? [String:Int],
          data["version"] == 1 else { throw ContentStore.Failure.invalid }
      }
    }
    switch mode {
    case "retry":
      InterruptedDownload.archive = try Data(contentsOf: URL(fileURLWithPath: args[3]))
      let pack = PackDownload(url: "https://example.org/base", sha256: args[4],
                              bytes: Int64(InterruptedDownload.archive.count))
      _ = try await pack.install(in: store, for: revision, directory: FileManager.default.temporaryDirectory,
                                 protocolClass: InterruptedDownload.self, validate: validate)
      precondition(InterruptedDownload.attempts == 3)
    case "changedBase":
      let input = URL(fileURLWithPath: args[3], isDirectory: true)
      let output = URL(fileURLWithPath: args[5])
      try store.makePersonal(input, for: revision, expectedGeneration: args[4], to: output)
      guard let root = try InstalledContent.root(for: revision, storage: store.storage) else {
        throw ContentStore.Failure.missing
      }
      let file = root.appendingPathComponent("model/body.bin")
      let stamp = try file.resourceValues(forKeys: [.contentModificationDateKey])
      try Data("edit".utf8).write(to: file)
      if let before = stamp.contentModificationDate {
        try FileManager.default.setAttributes([.modificationDate: before], ofItemAtPath: file.path)
      }
      try store.install(output, for: revision, validate: validate)
    case "make", "makeCancel", "makeChange", "makeReplace", "makeTarget", "makeSwitch":
      let folder = URL(fileURLWithPath: args[3], isDirectory: true)
      let output = URL(fileURLWithPath: args[5])
      let info = try store.makePersonal(
        folder, for: revision, expectedGeneration: args[4],
        to: output
      ) { done, total in
        precondition((1...total).contains(done))
        guard done == 1 else { return }
        let first = folder.appendingPathComponent("a.json")
        switch mode {
        case "makeCancel": withUnsafeCurrentTask { $0?.cancel() }
        case "makeChange": try? Data("[]".utf8).write(to: first)
        case "makeReplace": try? Data("{}".utf8).write(to: first, options: .atomic)
        case "makeTarget": try? Data("keep".utf8).write(to: output, options: .withoutOverwriting)
        case "makeSwitch": try? store.deactivate(for: revision)
        default: break
        }
      }
      let actual = try ContentStore.inspect(output)
      guard actual.kind == .overlay, actual.revision == revision, actual.bytes == info.bytes,
        actual.generation == info.generation, actual.base == info.base
      else {
        throw ContentStore.Failure.invalid
      }
      print(info.generation, info.base ?? "", info.bytes)
      return
    case "apply":
      try store.install(
        URL(fileURLWithPath: args[3]), for: revision, expectedKind: .overlay,
        expectedGeneration: args[4], validate: validate)
    case "install", "reject", "full", "basePicker", "personalPicker", "replaceStagedBase":
      let path = URL(fileURLWithPath: args[3])
      let summary = try ContentStore.inspect(path)
      guard summary.revision == revision, summary.bytes > 0 else { throw ContentStore.Failure.revision }
      let kind: ContentStore.Kind? = mode == "basePicker" ? .base : mode == "personalPicker" ? .overlay : nil
      let root = try store.install(path, for: revision, expectedSHA256: args.count > 4 ? args[4] : nil,
                                   expectedKind: kind, validate: validate)
      guard try root == InstalledContent.root(for: revision, storage: store.storage) else { throw ContentStore.Failure.invalid }
    case "artwork":
      let rows = try store.artworkLayers(for: revision, generation: args[3]).map { layer in
        [
          "id": layer.id, "label": layer.label?.filename ?? "", "paths": layer.paths.sorted(),
          "removed": layer.removed.sorted(), "origin": layer.origin ?? "", "files": layer.filenames,
        ] as [String: Any]
      }
      FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: rows))
      return
    case "label":
      if let label = store.label(for: args[3], revision: revision) {
        print(label.filename, label.archiveBytes)
      } else { print("unlabelled") }
      return
    case "reimport":
      // Exercise one URL value across a replacement, including cached resource values.
      let fm = FileManager.default
      let path = store.storage.appendingPathComponent(UUID().uuidString + ".prismpack")
      try fm.copyItem(at: URL(fileURLWithPath: args[3]), to: path)
      defer { try? fm.removeItem(at: path) }
      _ = try path.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
      try store.install(path, for: revision, validate: validate)
      try fm.removeItem(at: path)
      try fm.copyItem(at: URL(fileURLWithPath: args[4]), to: path)
      let root = try store.install(path, for: revision, validate: validate)
      guard try ContentStore.inspect(path).generation == root.lastPathComponent else {
        throw ContentStore.Failure.invalid
      }
    case "remove":
      try store.removeOverlay(for: revision, id: args.count > 3 ? args[3] : nil, validate: validate)
    case "rollback":
      try store.rollback(for: revision, validate: validate)
    case "deactivate":
      try store.deactivate(for: revision)
    case "reactivate":
      try store.reactivate(for: revision, validate: validate)
    case "prune":
      try store.pruneRetired(for: revision)
    case "metadata", "unstable", "resize", "cached":
      var visits = 0
      defer { print("visits", visits) }
      _ = try InstalledContent.validatedRoot(for: revision, storage: store.storage) { root in
        visits += 1
        try validate(root)
        let file = root.appendingPathComponent("room.json")
        if mode == "resize" {
          try Data("[1]".utf8).write(to: file)
        } else if mode == "unstable" || (mode == "metadata" && visits == 1) {
          // Restore permissions so only ctime changes.
          let fm = FileManager.default
          let saved = try fm.attributesOfItem(atPath: file.path)[.posixPermissions]!
          usleep(2000)
          try fm.setAttributes([.posixPermissions: 0o400], ofItemAtPath: file.path)
          try fm.setAttributes([.posixPermissions: saved], ofItemAtPath: file.path)
        }
      }
    case "check":
      _ = try InstalledContent.root(for: revision, storage: store.storage)
    default:
      throw ContentStore.Failure.invalid
    }
    if let selected = try store.status(for: revision), !selected.isDisabled {
      print(selected.generation,selected.base,selected.hasOverlay,selected.canRollback,
            selected.overlays.joined(separator:" "))
    } else {
      guard try InstalledContent.root(for: revision, storage: store.storage) == nil else { throw ContentStore.Failure.invalid }
      print("classic")
    }
  }
}
