import CryptoKit
import Darwin
import Foundation

// Only use with the cartridge closed. Session owns both live paths while mGBA is open.
// Unlike a save state, the portable file is exactly the battery image. Its filename
// carries the binding since raw SRAM/flash has no universal game ID or checksum.
struct SaveBackup: Sendable {
  enum Failure: LocalizedError {
    case wrongGame, preview, missing, unmarked, damaged, unsafe, changed, interrupted, busy
    case storage, unsynced

    var errorDescription: String? {
      switch self {
      case .wrongGame:
        "The cartridge and save don’t match. Select the exact game and revision you exported from."
      case .preview:
        "Practice and study slots use separate checkpoints. Select the main cartridge to manage saves."
      case .missing:
        "No battery save yet. Save inside the game first."
      case .unmarked:
        "Choose a .sav exported here with its original filename. An unmarked save can’t be matched to a cartridge."
      case .damaged:
        "The save is incomplete or its checksum doesn’t match. Try another copy."
      case .unsafe:
        "This path isn’t a regular local file or folder. Linked files can’t be used."
      case .changed:
        "Progress changed since you opened this sheet. Review the latest save and try again."
      case .interrupted:
        "Recovery is pending. Keep the app installed and free up space if needed. Reopen this cartridge to retry."
      case .busy:
        "Another save operation is in progress. Try again shortly."
      case .storage:
        "There isn’t enough space for a safe backup. Free up space and try again."
      case .unsynced:
        "The change was made, but storage couldn’t confirm it. Check the save and its backup before playing."
      }
    }
  }

  struct Stamp: Codable, Equatable, Sendable {
    let bytes: Int
    let hash: String

    init(_ data: Data) {
      bytes = data.count
      hash = SaveBackup.hex(SHA256.hash(data: data))
    }
  }

  struct Revision: Codable, Equatable, Sendable {
    let battery: Stamp?
    let resume: Stamp?
  }

  private struct Image {
    let battery: Data?
    let resume: Data?
    var revision: Revision {
      Revision(battery: battery.map(Stamp.init), resume: resume.map(Stamp.init))
    }
  }

  enum Reason: String, Codable, Sendable {
    case manual = "Manual backup"
    case beforeImport = "Before import"
    case beforeRestore = "Before restore"
  }

  struct Record: Codable, Equatable, Identifiable, Sendable {
    let version: Int
    let id: UUID
    let digest: String
    let date: Date
    let reason: Reason
    let saved: Revision
    let installing: Revision?
  }

  struct Inventory: Sendable {
    let current: Revision
    let exportOnly: Bool
    let records: [Record]
    let unreadable: Int
  }

  struct Transfer: Sendable {
    let filename: String
    let data: Data
    fileprivate let digest: String
  }

  private let root: URL
  private let rom: URL
  let digest: String
  private var battery: String { digest + ".sav" }
  private var resume: String { digest + "-v1.state" }
  // Preserve RTC trailers and unusual mapper save sizes. Never pad or truncate.
  private static let maxBattery = 2 * 1024 * 1024
  private static let maxResume = 16 * 1024 * 1024

  init(root: URL, rom: URL, digest: String, slot: String) throws {
    guard slot == digest else { throw Failure.preview }
    guard digest.utf8.count == 40,
      digest.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
      ["gb", "gbc", "gba"].contains(rom.pathExtension.lowercased())
    else { throw Failure.wrongGame }
    self.root = root
    self.rom = rom
    self.digest = digest
  }

  private static func hex(_ bytes: some Sequence<UInt8>) -> String {
    bytes.map { String(format: "%02x", $0) }.joined()
  }

  private func tag(_ data: Data) -> String {
    var hash = SHA256()
    hash.update(data: Data(digest.utf8))
    hash.update(data: data)
    return digest + "-" + Self.hex(hash.finalize())
  }

  // Portable imports are deliberately narrower than local rollback. Keep even
  // unusual or empty original files intact in history. Allow clock trailers
  // on the corresponding RAM sizes without stripping or interpreting them.
  private func canImport(_ data: Data) -> Bool {
    let gba = rom.pathExtension.lowercased() == "gba"
    let sizes =
      gba
      ? [512, 8192, 32768, 65536, 131072]
      : [0, 256, 512, 2048, 8192, 16384, 32768, 65536, 131072]
    let trailers = gba ? [0, 16] : [0, 44, 48]
    return trailers.contains(where: { sizes.contains(data.count - $0) })
      && !data.allSatisfy({ $0 == 0xff }) && !data.allSatisfy({ $0 == 0 })
  }

  func export(title: String) throws -> Transfer {
    try access { live, _ in
      guard let data = try live.read(battery, limit: Self.maxBattery), !data.isEmpty else {
        throw Failure.missing
      }
      let name = String(
        title.unicodeScalars.filter {
          CharacterSet.alphanumerics.contains($0) || $0 == " " || $0 == "-"
        }.prefix(30)
      ).trimmingCharacters(in: .whitespaces)
      return Transfer(
        filename: "\(name.isEmpty ? "Game" : name) \(tag(data)).sav", data: data, digest: digest)
    }
  }

  // Read once into a bounded, immutable buffer. The picker URL is never reopened
  // after confirmation. A renamed or foreign raw save must fail closed.
  func inspect(_ url: URL) throws -> Transfer {
    guard url.pathExtension.lowercased() == "sav" else { throw Failure.unmarked }
    let parts = url.deletingPathExtension().lastPathComponent.split(separator: " ")
    // Files can append a number when copying into a folder containing the same name.
    let fields = parts.last?.allSatisfy(\.isNumber) == true ? parts.dropLast() : parts[...]
    guard let mark = fields.last, mark.utf8.count == 105, mark.dropFirst(40).first == "-" else {
      throw Failure.unmarked
    }
    guard mark.prefix(40) == digest else { throw Failure.wrongGame }
    guard let data = try Folder.readFile(url, limit: Self.maxBattery),
      mark == tag(data), canImport(data)
    else { throw Failure.damaged }
    return Transfer(filename: url.lastPathComponent, data: data, digest: digest)
  }

  func inventory() throws -> Inventory {
    try access { live, history in
      var records = [Record]()
      var unreadable = 0
      for name in try history.names() {
        guard let id = UUID(uuidString: name), id.uuidString == name else { continue }
        do {
          let folder = try history.child(name)
          let record = try readRecord(folder)
          guard record.id == id else { throw Failure.damaged }
          records.append(record)
        } catch { unreadable += 1 }
      }
      let image = try current(live)
      return Inventory(
        current: image.revision,
        exportOnly: image.battery.map { !$0.isEmpty && !canImport($0) } ?? false,
        records: records.sorted { $0.date > $1.date },
        unreadable: unreadable)
    }
  }

  func backup() throws {
    try access { live, history in
      let image = try current(live)
      guard image.battery != nil || image.resume != nil else { throw Failure.missing }
      try publish(live, history, image, replacingWith: nil, reason: .manual)
    }
  }

  func install(_ file: Transfer, replacing expected: Revision) throws {
    guard file.digest == digest else { throw Failure.wrongGame }
    guard canImport(file.data) else { throw Failure.damaged }
    try access { live, history in
      let old = try current(live)
      guard old.revision == expected else { throw Failure.changed }
      try publish(
        live, history, old, replacingWith: Image(battery: file.data, resume: nil),
        reason: .beforeImport)
    }
  }

  func restore(_ record: Record, replacing expected: Revision, includeResume: Bool) throws {
    guard record.digest == digest else { throw Failure.wrongGame }
    try access { live, history in
      let folder = try history.child(record.id.uuidString)
      guard try readRecord(folder) == record else { throw Failure.damaged }
      let image = try saved(folder, record)
      let old = try current(live)
      guard old.revision == expected else { throw Failure.changed }
      let target = Image(battery: image.battery, resume: includeResume ? image.resume : nil)
      try publish(live, history, old, replacingWith: target, reason: .beforeRestore)
    }
  }

  private func current(_ live: Folder) throws -> Image {
    try Image(
      battery: live.read(battery, limit: Self.maxBattery),
      resume: live.read(resume, limit: Self.maxResume))
  }

  private func saved(_ folder: Folder, _ record: Record) throws -> Image {
    let image = try Image(
      battery: folder.read("battery", limit: Self.maxBattery),
      resume: folder.read("resume", limit: Self.maxResume))
    guard image.revision == record.saved else { throw Failure.damaged }
    return image
  }

  private func readRecord(_ folder: Folder) throws -> Record {
    guard let bytes = try folder.read("record", limit: 8192), bytes.count > 32,
      SHA256.hash(data: bytes.dropFirst(32)).elementsEqual(bytes.prefix(32)),
      let record = try? JSONDecoder().decode(Record.self, from: bytes.dropFirst(32)),
      record.version == 1, record.digest == digest,
      (record.reason == .manual) == (record.installing == nil)
    else { throw Failure.damaged }
    return record
  }

  // Call before Session.init, including on cold launch. Never boot over a failed recovery.
  func recover() throws {
    let live = try Folder(root)
    guard try live.contains("SaveBackups") else { return }
    let backups = try live.child("SaveBackups")
    guard try backups.contains(digest) else { return }
    try access { _, _ in }
  }

  private func access<T>(_ body: (Folder, Folder) throws -> T) throws -> T {
    let live = try Folder(root)
    guard let bytes = try Folder.readFile(rom, limit: 33_554_432), bytes.count >= 192,
      Self.hex(Insecure.SHA1.hash(data: bytes)) == digest
    else { throw Failure.wrongGame }
    let history = try live.child("SaveBackups", create: true).child(digest, create: true)
    try history.lock()
    if try history.contains(".pending") {
      do { try rollback(live, history) } catch { throw Failure.interrupted }
    }
    try discardStaging(history)
    return try body(live, history)
  }

  // Flush the verified original and replacement files before the first live
  // change. The pending directory is the journal. Renaming it to
  // the permanent backup UUID commits both paths together for the next opener.
  private func publish(
    _ live: Folder, _ history: Folder, _ old: Image, replacingWith next: Image?, reason: Reason
  ) throws {
    let record = Record(
      version: 1, id: UUID(), digest: digest, date: Date(), reason: reason,
      saved: old.revision, installing: next?.revision)
    let json = try JSONEncoder().encode(record)
    let stage = try history.child(".staging", create: true)
    var staged = true
    defer { if staged { try? discardStaging(history) } }
    try stage.write("battery", old.battery)
    try checkpoint(.copying)
    try stage.write("resume", old.resume)
    try stage.write("newBattery", next?.battery)
    try stage.write("newResume", next?.resume)
    try stage.write("record", Data(SHA256.hash(data: json)) + json)
    try stage.sync()
    guard try readRecord(stage) == record else { throw Failure.damaged }
    _ = try saved(stage, record)
    guard try current(live).revision == record.saved else { throw Failure.changed }
    guard let next else {
      try history.move(".staging", to: history, as: record.id.uuidString)
      staged = false
      do { try history.sync() } catch { throw Failure.unsynced }
      return
    }
    try history.move(".staging", to: history, as: ".pending")
    staged = false
    do {
      try history.sync()
      try checkpoint(.prepared)
      guard try current(live).revision == record.saved else { throw Failure.changed }
      // Retire the old quick resume FIRST. A crash can never load it with the new battery.
      try live.remove(resume)
      try live.sync()
      try checkpoint(.invalidated)
      guard try live.read(battery, limit: Self.maxBattery).map(Stamp.init) == record.saved.battery,
        try !live.contains(resume)
      else { throw Failure.changed }
      if next.battery != nil {
        try stage.move("newBattery", to: live, as: battery, replace: true)
      } else {
        try live.remove(battery)
      }
      try live.sync()
      try checkpoint(.battery)
      if next.resume != nil {
        try stage.move("newResume", to: live, as: resume)
      }
      try stage.sync()
      try live.sync()
      try checkpoint(.resume)
      guard try current(live).revision == record.installing else { throw Failure.damaged }
      try history.move(".pending", to: history, as: record.id.uuidString)
    } catch {
      do { try rollback(live, history) } catch { throw Failure.interrupted }
      throw error
    }
    // A failure past this point cannot be reported as a rolled-back import.
    do { try history.sync() } catch { throw Failure.unsynced }
    try checkpoint(.committed)
  }

  // Restoring uses renames of existing copies, even on a full volume. Each step
  // can be repeated if recovery itself was interrupted. Never overwrite progress
  // that doesn't match either side of the recorded operation.
  private func rollback(_ live: Folder, _ history: Folder) throws {
    let stage = try history.child(".pending")
    let record = try readRecord(stage)
    guard let next = record.installing else { throw Failure.damaged }
    let old = record.saved
    let now = try current(live).revision
    guard now.battery == old.battery || now.battery == next.battery,
      now.resume == nil || now.resume == old.resume || now.resume == next.resume
    else { throw Failure.changed }
    let changeBattery = now.battery != old.battery
    let changeResume = now.resume != old.resume
    if changeBattery && old.battery != nil {
      try stage.verify("battery", old.battery, limit: Self.maxBattery)
    }
    if changeResume && old.resume != nil {
      try stage.verify("resume", old.resume, limit: Self.maxResume)
    }
    if changeResume {
      try live.remove(resume)
      try live.sync()
    }
    if changeBattery {
      if old.battery != nil {
        try stage.move("battery", to: live, as: battery, replace: true)
      } else {
        try live.remove(battery)
      }
      try live.sync()
    }
    try checkpoint(.rollingBack)
    if changeResume && old.resume != nil {
      try stage.move("resume", to: live, as: resume)
    }
    try live.sync()
    guard try current(live).revision == old else { throw Failure.damaged }
    try history.move(".pending", to: history, as: ".staging")
    try history.sync()
    try discardStaging(history)
  }

  private func discardStaging(_ history: Folder) throws {
    guard try history.contains(".staging") else { return }
    let stage = try history.child(".staging")
    for name in ["newBattery", "newResume", "battery", "resume", "record"] {
      try stage.remove(name)
    }
    try history.remove(".staging", directory: true)
  }

  enum Step: String { case copying, prepared, invalidated, battery, resume, rollingBack, committed }
  #if os(macOS)
    var onStep: (@Sendable (Step) throws -> Void)?
  #endif
  private func checkpoint(_ step: Step) throws {
    #if os(macOS)
      try onStep?(step)
    #endif
  }
}

// Pin directories with descriptors. Only fixed leaf names, a verified SHA-1,
// and generated UUIDs reach the mutating operations. No recursive deletion.
private final class Folder {
  private typealias Failure = SaveBackup.Failure
  private let fd: Int32
  private static let flags = O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK

  private static func path(_ url: URL) throws -> String {
    guard url.isFileURL, !url.path.utf8.contains(0) else { throw Failure.unsafe }
    // Apple's temporary and sandbox URLs sometimes use these system aliases.
    let value = url.path
    return value.hasPrefix("/var/") || value.hasPrefix("/tmp/") ? "/private" + value : value
  }

  private static func error() -> Error {
    if errno == ELOOP || errno == ENOTDIR { return Failure.unsafe }
    if errno == ENOSPC || errno == EDQUOT { return Failure.storage }
    return POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
  }

  private init(_ descriptor: Int32) throws {
    guard descriptor >= 0 else { throw Self.error() }
    fd = descriptor
  }

  convenience init(_ url: URL) throws {
    try self.init(open(Self.path(url), Self.flags | O_DIRECTORY))
  }

  deinit { close(fd) }

  func lock() throws {
    guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw Failure.busy }
  }

  func sync() throws {
    guard fsync(fd) == 0 else { throw Self.error() }
  }

  func child(_ name: String, create: Bool = false) throws -> Folder {
    if create {
      if mkdirat(fd, name, 0o700) == 0 {
        try sync()
      } else if errno != EEXIST {
        throw Self.error()
      }
    }
    return try Folder(openat(fd, name, Self.flags | O_DIRECTORY))
  }

  func contains(_ name: String) throws -> Bool {
    var status = stat()
    if fstatat(fd, name, &status, AT_SYMLINK_NOFOLLOW) == 0 { return true }
    if errno == ENOENT { return false }
    throw Self.error()
  }

  func names() throws -> [String] {
    let copy = dup(fd)
    guard copy >= 0 else { throw Self.error() }
    guard let stream = fdopendir(copy) else {
      let error = Self.error()
      close(copy)
      throw error
    }
    defer { closedir(stream) }
    var result = [String]()
    while true {
      errno = 0
      guard let entry = readdir(stream) else {
        guard errno == 0 else { throw Self.error() }
        return result
      }
      let count = Int(entry.pointee.d_namlen)
      result.append(
        withUnsafeBytes(of: entry.pointee.d_name) {
          String(decoding: $0.prefix(count), as: UTF8.self)
        })
    }
  }

  private static func contents(_ file: Int32, limit: Int) throws -> Data? {
    guard file >= 0 else {
      if errno == ENOENT { return nil }
      throw error()
    }
    let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
    defer { try? handle.close() }
    var info = stat()
    guard fstat(file, &info) == 0 else { throw error() }
    guard (info.st_mode & S_IFMT) == S_IFREG, info.st_nlink == 1 else { throw Failure.unsafe }
    guard info.st_size >= 0, info.st_size <= limit else { throw Failure.damaged }
    let data = try handle.read(upToCount: Int(info.st_size) + 1) ?? Data()
    guard data.count == info.st_size else { throw Failure.changed }
    return data
  }

  static func readFile(_ url: URL, limit: Int) throws -> Data? {
    try contents(open(path(url), flags), limit: limit)
  }

  func read(_ name: String, limit: Int) throws -> Data? {
    try Self.contents(openat(fd, name, Self.flags), limit: limit)
  }

  func verify(_ name: String, _ stamp: SaveBackup.Stamp?, limit: Int) throws {
    guard try read(name, limit: limit).map(SaveBackup.Stamp.init) == stamp else {
      throw Failure.damaged
    }
  }

  func write(_ name: String, _ data: Data?) throws {
    guard let data else { return }
    let file = openat(fd, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard file >= 0 else { throw Self.error() }
    let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
    try handle.write(contentsOf: data)
    try handle.synchronize()
    try handle.close()
    guard try read(name, limit: data.count) == data else { throw Failure.damaged }
  }

  func move(_ name: String, to target: Folder, as dest: String, replace: Bool = false) throws {
    let flags: UInt32 = replace ? 0 : UInt32(RENAME_EXCL)
    guard renameatx_np(fd, name, target.fd, dest, flags) == 0 else { throw Self.error() }
  }

  func remove(_ name: String, directory: Bool = false) throws {
    if unlinkat(fd, name, directory ? AT_REMOVEDIR : 0) != 0 && errno != ENOENT {
      throw Self.error()
    }
  }
}

#if os(iOS)
  import SwiftUI
  import UniformTypeIdentifiers

  extension SaveBackup {
    init(_ game: Cartridge) throws {
      guard !game.study && !game.rescuePreview else { throw Failure.preview }
      try self.init(root: Library.directory, rom: game.url, digest: game.digest, slot: game.slot)
    }

    // In GameController.start, after gameClose() and before creating Session:
    // try SaveBackup.recover(item)
    static func recover(_ game: Cartridge) throws {
      guard !game.study && !game.rescuePreview else { return }
      try SaveBackup(game).recover()
    }

    fileprivate func pick(_ url: URL) throws -> Transfer {
      let scoped = url.startAccessingSecurityScopedResource()
      defer { if scoped { url.stopAccessingSecurityScopedResource() } }
      var error: NSError?
      var file: Result<Transfer, Error>?
      NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { local in
        file = Result { try inspect(local) }
      }
      if let error { throw error }
      guard let file else { throw Failure.missing }
      return try file.get()
    }
  }

  @MainActor protocol SaveShelf: AnyObject {
    var current: String? { get }
    func closedForSaveManagement()
  }

  extension Shelf: SaveShelf {}

  extension SaveShelf where Self: UIViewController {
    // Call from a row action. If provided, closeActive must suspend, release the
    // Session and call gameClose() synchronously. Disable closing an empty shelf
    // until the next launch. Merely pausing the display link is insufficient.
    func presentSaveBackups(for game: Cartridge, closeActive: (() throws -> Void)? = nil) {
      do {
        let store = try SaveBackup(game)
        if current == game.slot {
          let alert = UIAlertController(
            title: closeActive == nil ? "Game is open" : "Close \(game.title)?",
            message: closeActive == nil
              ? "Open another cartridge first. This game still has its save open."
              : "Your quick resume will be saved. Only progress saved inside the game goes into an exported file.",
            preferredStyle: .alert)
          if let closeActive {
            alert.addAction(
              UIAlertAction(title: "Close and manage saves", style: .default) { [weak self] _ in
                guard let self else { return }
                do {
                  try closeActive()
                  self.closedForSaveManagement()
                  self.presentSaveBackups(for: game)
                } catch { self.saveError(error) }
              })
          }
          alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
          present(alert, animated: true)
          return
        }
        let panel = SaveBackupSheet(store: store, name: game.title, console: game.console)
        let controller = UIHostingController(rootView: panel)
        controller.modalPresentationStyle = .pageSheet
        controller.sheetPresentationController?.prefersGrabberVisible = true
        present(controller, animated: true)
      } catch { saveError(error) }
    }

    private func saveError(_ error: Error) {
      let alert = UIAlertController(
        title: "Save unavailable", message: error.localizedDescription, preferredStyle: .alert)
      alert.addAction(UIAlertAction(title: "OK", style: .cancel))
      present(alert, animated: true)
    }
  }

  extension SaveBackup.Transfer: Transferable {
    static var transferRepresentation: some TransferRepresentation {
      DataRepresentation(exportedContentType: .data) { $0.data }
        .suggestedFileName { $0.filename }
    }
  }

  extension SaveBackup.Revision {
    fileprivate var detail: String {
      var parts = [String]()
      if let battery {
        parts.append(
          battery.bytes == 0 ? "Empty battery file" : "\(battery.bytes.formatted()) bytes")
      }
      if resume != nil { parts.append("Quick resume") }
      return parts.isEmpty ? "Empty slot" : parts.joined(separator: " · ")
    }
  }

  private struct SaveBackupSheet: View {
    let store: SaveBackup
    let name: String
    let console: String
    @Environment(\.dismiss) private var dismiss
    @State private var inventory: SaveBackup.Inventory?
    @State private var busy = false
    @State private var exporting = false
    @State private var importing = false
    @State private var output: SaveBackup.Transfer?
    @State private var prompt: Prompt?
    @State private var notice: String?

    private enum Prompt {
      case install(SaveBackup.Transfer, SaveBackup.Revision)
      case restore(SaveBackup.Record, SaveBackup.Revision)
      case error(String)

      var title: String {
        switch self {
        case .install: "Import battery save?"
        case .restore: "Restore this backup?"
        case .error: "Save operation interrupted"
        }
      }
    }

    private let mint = Color(red: 0.49, green: 1, blue: 0.861)
    private let pearl = Color(red: 0.965, green: 0.943, blue: 1)
    private let silver = Color(red: 0.765, green: 0.746, blue: 0.86)

    var body: some View {
      NavigationStack {
        ZStack {
          AppTheme.current.background.ignoresSafeArea()
          if let inventory {
            ScrollView {
              VStack(alignment: .leading, spacing: 22) {
                cartridge(inventory.current, exportOnly: inventory.exportOnly)
                history(inventory)
              }
              .frame(maxWidth: 560, alignment: .leading)
              .padding(20)
              .frame(maxWidth: .infinity)
            }
            .disabled(busy)
            .safeAreaInset(edge: .bottom) {
              if let notice {
                Label(notice, systemImage: "checkmark.circle.fill")
                  .font(.callout).foregroundStyle(mint)
                  .padding(14).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
                  .padding(.horizontal)
              }
            }
          } else if !busy {
            ContentUnavailableView {
              Label("Saves unavailable", systemImage: "externaldrive.badge.exclamationmark")
            } actions: {
              Button("Try again") { refresh() }
            }
          }
          if busy {
            ProgressView("Checking saves…")
              .padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
          }
        }
        .navigationTitle("Game saves")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .confirmationAction) {
            Button("Done") { dismiss() }.disabled(busy)
          }
        }
      }
      .foregroundStyle(pearl)
      .tint(mint)
      .preferredColorScheme(.dark)
      .interactiveDismissDisabled(busy)
      .onAppear { if inventory == nil { refresh() } }
      .fileExporter(
        isPresented: $exporting, item: output, defaultFilename: output?.filename,
        onCompletion: { result in
          output = nil
          switch result {
          case .success: announce("Battery save exported.")
          case .failure(let error): show(error)
          }
        }, onCancellation: { output = nil }
      )
      .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
        guard let revision = inventory?.current else { return }
        run({ try $0.pick(result.get()) }) { prompt = .install($0, revision) }
      }
      .alert(
        prompt?.title ?? "",
        isPresented: Binding(get: { prompt != nil }, set: { if !$0 { prompt = nil } }),
        presenting: prompt, actions: actions, message: message)
    }

    private func cartridge(_ revision: SaveBackup.Revision, exportOnly: Bool) -> some View {
      VStack(alignment: .leading, spacing: 16) {
        HStack(spacing: 14) {
          Image(systemName: "memorychip.fill")
            .font(.title).foregroundStyle(mint)
            .frame(width: 54, height: 54)
            .background(mint.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
            .accessibilityHidden(true)
          VStack(alignment: .leading, spacing: 4) {
            Text(name).font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Text("\(console) · \(store.digest.prefix(12))")
              .font(.footnote.monospaced()).foregroundStyle(silver)
          }
        }
        Divider()
        VStack(alignment: .leading, spacing: 6) {
          Text("Battery save").font(.headline)
          if let battery = revision.battery, battery.bytes > 0 {
            Text("\(battery.bytes.formatted()) bytes · \(battery.hash.prefix(10))")
              .font(.footnote.monospaced()).foregroundStyle(mint)
          } else {
            Text("Save inside the game to enable export.").foregroundStyle(silver).font(.callout)
          }
          Label(
            revision.resume == nil ? "No quick resume" : "Quick resume saved separately",
            systemImage: "clock.arrow.circlepath"
          ).font(.footnote).foregroundStyle(silver)
        }
        ViewThatFits(in: .horizontal) {
          HStack(spacing: 12) { fileActions(revision) }.fixedSize(horizontal: true, vertical: false)
          VStack(spacing: 8) { fileActions(revision) }
        }
        if exportOnly {
          Label(
            "This file appears blank or has an unusual size. You can export it, but this app can’t import it.",
            systemImage: "exclamationmark.triangle"
          )
          .font(.footnote).foregroundStyle(.orange)
        } else {
          Text(
            "Keep the full .sav filename. It identifies this cartridge and lets the app check the file before import."
          )
          .font(.footnote).foregroundStyle(silver)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(20)
      .background(.white.opacity(0.075), in: RoundedRectangle(cornerRadius: 24))
      .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(pearl.opacity(0.16)))
    }

    @ViewBuilder private func fileActions(_ revision: SaveBackup.Revision) -> some View {
      Button {
        let title = name
        run({ try $0.export(title: title) }) { file in
          output = file
          exporting = true
        }
      } label: {
        Label("Export .sav", systemImage: "square.and.arrow.up")
          .font(.headline).padding(.horizontal, 16).frame(minHeight: 48)
      }
      .foregroundStyle(Color(red: 0.04, green: 0.10, blue: 0.14))
      .background(mint, in: Capsule())
      .disabled((revision.battery?.bytes ?? 0) == 0)
      .opacity((revision.battery?.bytes ?? 0) == 0 ? 0.42 : 1)
      .accessibilityIdentifier("save.export")
      Button {
        importing = true
      } label: {
        Label("Import .sav", systemImage: "square.and.arrow.down")
          .font(.headline).padding(.horizontal, 16).frame(minHeight: 48)
      }
      .foregroundStyle(pearl)
      .background(pearl.opacity(0.11), in: Capsule())
      .accessibilityIdentifier("save.import")
    }

    private func history(_ inventory: SaveBackup.Inventory) -> some View {
      VStack(alignment: .leading, spacing: 10) {
        Text("Local backups").font(.title3.bold()).accessibilityAddTraits(.isHeader)
        Text(
          "Each import or restore keeps a copy of the previous save and quick resume on this device."
        )
        .font(.callout).foregroundStyle(silver)
        Button {
          run({ try $0.backup() }) { refresh("Backup created.") }
        } label: {
          Label("Back up now", systemImage: "plus.circle.fill")
            .font(.headline).frame(minHeight: 44)
        }
        .disabled(inventory.current.battery == nil && inventory.current.resume == nil)
        .accessibilityIdentifier("save.backup")
        if inventory.unreadable > 0 {
          Label(
            "Some backups couldn’t be read. Their files are still on this device.",
            systemImage: "exclamationmark.triangle"
          )
          .font(.footnote).foregroundStyle(.orange)
        }
        ForEach(inventory.records) { record in
          Button {
            prompt = .restore(record, inventory.current)
          } label: {
            HStack(spacing: 14) {
              Image(systemName: "clock.arrow.circlepath").font(.title3).foregroundStyle(mint)
              VStack(alignment: .leading, spacing: 4) {
                Text(record.reason.rawValue).font(.headline)
                Text(record.date.formatted(date: .abbreviated, time: .standard))
                Text(record.saved.detail)
              }
              .font(.footnote)
              .frame(maxWidth: .infinity, alignment: .leading)
              Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(silver)
            }
            .multilineTextAlignment(.leading)
            .padding(16)
            .background(.white.opacity(0.065), in: RoundedRectangle(cornerRadius: 18))
          }
          .buttonStyle(.plain)
          .accessibilityHint("Review restore options")
        }
      }
    }

    @ViewBuilder private func actions(_ prompt: Prompt) -> some View {
      switch prompt {
      case .error:
        Button("OK", role: .cancel) {}
      case .install(let file, let revision):
        Button("Import", role: .destructive) {
          run({ try $0.install(file, replacing: revision) }) {
            refresh("Save imported. The game will start without quick resume.")
          }
        }
        Button("Cancel", role: .cancel) {}
      case .restore(let record, let revision):
        if record.saved.resume != nil {
          Button("Restore with quick resume", role: .destructive) {
            restore(record, revision, resume: true)
          }
        }
        if record.saved.battery != nil || record.saved.resume == nil {
          Button(
            record.saved.battery == nil ? "Return to empty slot" : "Restore battery only",
            role: .destructive
          ) {
            restore(record, revision, resume: false)
          }
        }
        Button("Cancel", role: .cancel) {}
      }
    }

    private func message(_ prompt: Prompt) -> Text {
      switch prompt {
      case .error(let message):
        return Text(message)
      case .install(let file, let revision):
        let size = file.data.count.formatted()
        let check = SaveBackup.Stamp(file.data).hash.prefix(10)
        return Text(
          "\(name) · \(size) bytes · \(check)\n\nCurrent slot · \(revision.detail)\n\nYour current progress will be backed up. Import replaces the battery save and clears quick resume."
        )
      case .restore(let record, _):
        let effect =
          record.saved.battery == nil || record.saved.battery?.bytes == 0
          ? "This backup has no battery progress. Restoring it clears the current battery save."
          : "Restoring the battery alone starts the game without quick resume."
        return Text(
          "\(name) · \(record.date.formatted())\n\(record.saved.detail)\n\n\(effect) Your current save and quick resume will be backed up first."
        )
      }
    }

    private func restore(_ record: SaveBackup.Record, _ revision: SaveBackup.Revision, resume: Bool)
    {
      run {
        try $0.restore(record, replacing: revision, includeResume: resume)
      } then: {
        refresh("Backup restored.")
      }
    }

    private func show(_ error: Error) {
      if (error as? CocoaError)?.code == .userCancelled { return }
      prompt = .error(error.localizedDescription)
    }

    private func announce(_ text: String) {
      notice = text
      UIAccessibility.post(notification: .announcement, argument: text)
    }

    private func refresh(_ message: String? = nil) {
      run {
        try $0.inventory()
      } then: { value in
        inventory = value
        if let message { announce(message) }
      }
    }

    private func run<T: Sendable>(
      _ work: @escaping @Sendable (SaveBackup) throws -> T, then: @escaping (T) -> Void
    ) {
      guard !busy else { return }
      busy = true
      notice = nil
      let store = store
      Task {
        do {
          let value = try await Task.detached(priority: .userInitiated) { try work(store) }.value
          busy = false
          then(value)
        } catch {
          busy = false
          show(error)
          if let failure = error as? SaveBackup.Failure, failure == .changed || failure == .unsynced
          {
            refresh()
          }
        }
      }
    }
  }
#endif
