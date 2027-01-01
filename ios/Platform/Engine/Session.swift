@_implementationOnly import CartridgeCore
import CryptoKit
import Foundation
import simd

public protocol Enhancement: AnyObject {
  static var contract: Contract { get }
  init(_ snapshot: Snapshot, cartridge: Data)
  var cue: StageCue? { get }
  var panel: StagePanel? { get }
  func field() -> FieldView?
  func frame() -> [Instance]
  func controllerIntent(physical: Int32) -> Int32
}

public extension Enhancement {
  var cue: StageCue? { nil }
  var panel: StagePanel? { nil }
  func field() -> FieldView? { nil }
  func controllerIntent(physical: Int32) -> Int32 { physical }
}

public struct Instance {
  public let id: Int
  public let model: Model
  public let transform: simd_float4x4
  public let palette: [simd_float4x4]
  public let offsets: [Int: SIMD2<Float>]
  public let flash: Float
  public init(_ id: Int, model: Model, transform: simd_float4x4, palette: [simd_float4x4],
              offsets: [Int: SIMD2<Float>] = [:], flash: Float = 0) {
    self.offsets = offsets
    self.flash = flash
    self.id = id
    self.model = model
    self.transform = transform
    self.palette = palette
  }
}

public struct Cartridge: Identifiable {
  public let id: String, url: URL, title: String
  public let adapter: Enhancement.Type?
}

private func identity(_ file: URL) throws -> String {
  let info = try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
  guard info.isRegularFile == true, (192...33_554_432).contains(info.fileSize ?? 0) else {
    throw ImportError.unsupported
  }
  let bytes = try Data(contentsOf: file, options: .mappedIfSafe)
  return Insecure.SHA1.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
}

@MainActor public struct Library {
  public let root: URL
  let adapters: [String: Enhancement.Type]
  let fm = FileManager.default
  private var games: URL { root.appendingPathComponent("Games") }
  private let formats = ["gb", "gbc", "gba"]
  public init(directory: URL, adapters: [Enhancement.Type]) {
    root = directory
    self.adapters = Dictionary(uniqueKeysWithValues: adapters.map { ($0.contract.revision, $0) })
  }
  public func entries() throws -> [Cartridge] {
    try fm.createDirectory(at: games, withIntermediateDirectories: true)
    let files = try fm.contentsOfDirectory(at: games, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
    return files.sorted { $0.path < $1.path }.compactMap { file in
      let key = file.deletingPathExtension().lastPathComponent
      guard formats.contains(file.pathExtension), key.range(of: "^[0-9a-f]{40}$", options: .regularExpression) != nil else { return nil }
      let title = (try? String(contentsOf: file.appendingPathExtension("title"), encoding: .utf8)) ?? String(key.prefix(10))
      return Cartridge(id: key, url: file, title: title, adapter: adapters[key])
    }
  }
  public func add(_ url: URL) throws -> Cartridge {
    let ext = url.pathExtension.lowercased()
    guard formats.contains(ext) else { throw ImportError.unsupported }
    let existing = try entries()
    let temp = games.appendingPathComponent("." + UUID().uuidString + "." + ext)
    guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
      (192...33_554_432).contains(size) else { throw ImportError.unsupported }
    try Data(contentsOf: url).write(to: temp, options: .atomic)
    defer { try? fm.removeItem(at: temp) }
    guard gameRecognizes(temp.path) else { throw ImportError.unsupported }
    let key = try identity(temp)
    if let item = existing.first(where: { $0.id == key }) { return item }
    let file = games.appendingPathComponent(key + "." + ext)
    let title = url.deletingPathExtension().lastPathComponent
    try title.write(to: file.appendingPathExtension("title"), atomically: true, encoding: .utf8)
    try fm.moveItem(at: temp, to: file)
    return Cartridge(id: key, url: file, title: title, adapter: adapters[key])
  }
  public func store(for item: Cartridge) -> PackStore? {
    adapters[item.id].map { PackStore(directory: root, contract: $0.contract) }
  }
  public func open(_ item: Cartridge, classic: Bool = false) throws -> Session {
    guard try identity(item.url) == item.id else { throw ImportError.unsupported }
    return try Session(item, directory: root, store: classic ? nil : store(for: item))
  }
}

@MainActor public final class Session {
  private static weak var owner: Session?
  private let resume, battery: URL, size: Int
  private var saved: Data?
  private var sinceResume = 0
  private var view: Enhancement?
  public private(set) var warnings: [String] = []
  public private(set) var field: FieldView?
  public private(set) var instances: [Instance] = []
  public var cue: StageCue? { view?.cue }
  public private(set) var panel: StagePanel?
  private var selection: GridSelection?
  public func select(_ choice: Int) {
    guard let panel, selection == nil else { return }
    selection = GridSelection(choice, panel: panel)
  }
  public let rate: Double, width: Int, height: Int
  public var display: Data {
    precondition(Self.owner === self)
    return Data(bytes: gameVideo(), count: width * height * 4)
  }
  public nonisolated static func drain(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>, _ count: UInt32) {
    gameAudio(left, right, count)
  }
  fileprivate init(_ item: Cartridge, directory: URL, store: PackStore?) throws {
    guard Self.owner == nil else { throw ImportError.occupied }
    resume = directory.appendingPathComponent(item.id + "-v1.state")
    battery = directory.appendingPathComponent(item.id + ".sav")
    // Check before opening the core, which can create or resize the battery file.
    let found = FileManager.default.fileExists(atPath: resume.path)
    let current = try found && QuickResume.matches(resume, battery: battery)
    size = Int(gameBoot(item.url.path, battery.path))
    guard size > 0 else { throw ImportError.unsupported }
    rate = gameRate()
    width = Int(gameWidth())
    height = Int(gameHeight())
    var notice: String?
    if found, !current {
      notice =
        "Your quick resume was older than your in-game save, so the game started from your in-game save."
    }
    do {
      if current {
        let data = try Data(contentsOf: resume)
        if data.count != size
          || !data.withUnsafeBytes({ gameRestore($0.baseAddress, $0.count) })
        {
          // A damaged resume, or one from another core version, must not lock the
          // player out of the cartridge. Start again from the battery save.
          guard Int(gameBoot(item.url.path, battery.path)) == size else {
            throw ImportError.snapshot
          }
          notice =
            "Your quick resume couldn’t be opened, so the game started from your in-game save."
        }
      }
    } catch {
      gameClose()
      throw error
    }
    do {
      if let adapter = item.adapter, let pack = try store?.snapshot() {
        warnings = pack.warnings
        view = try adapter.init(pack, cartridge: Data(contentsOf: item.url, options: .mappedIfSafe))
      }
    } catch { warnings = ["Using original video. " + error.localizedDescription] }
    if let notice { warnings.insert(notice, at: 0) }
    saved = try? QuickResume.digest(battery)
    Self.owner = self
  }
  public func step(_ keys: Int32) {
    precondition(Self.owner === self)
    if keys != 0 { selection = nil }
    let mask = selection?.next(panel) ?? keys
    if selection?.done == true { selection = nil }
    gameStep(view?.controllerIntent(physical: mask) ?? mask)
    instances = view?.frame() ?? []
    field = instances.isEmpty ? view?.field() : nil
    panel = instances.isEmpty && field == nil ? nil : view?.panel
    followBattery()
  }

  /// The core writes battery RAM straight to its file, which makes the last quick
  /// resume outdated. Replace it, so a crash doesn't cost the progress since then.
  /// Some games use battery RAM as scratch space, so leave about five seconds
  /// between replacements.
  private func followBattery() {
    sinceResume += 1
    guard sinceResume >= 300, sinceResume.isMultiple(of: 30),
      let now = try? QuickResume.digest(battery), now != saved
    else { return }
    do { try save() } catch { NSLog("Quick resume deferred: %@", error.localizedDescription) }
  }

  public func save() throws {
    precondition(Self.owner === self)
    sinceResume = 0
    let now = try QuickResume.digest(battery)
    var data = Data(count: size)
    guard data.withUnsafeMutableBytes({ gameSave($0.baseAddress) }) else { throw ImportError.snapshot }
    try QuickResume.write(data, to: resume, battery: now)
    saved = now
  }
  public func close() throws {
    guard Self.owner === self else { return }
    try save()
    gameClose()
    Self.owner = nil
  }
}

/// A quick resume belongs to the battery save it was made with. Over a newer save
/// it would bring back older progress, and the next in-game save would overwrite
/// the newer one. An extended attribute on the resume records that save, so the
/// state format stays the same and replacing the file replaces both together.
private enum QuickResume {
  private static let attribute = "com.superdream.battery"

  /// Battery sizes are multiples of 512 bytes. Cartridges with a clock keep it
  /// after that, and it changes without an in-game save.
  static func digest(_ battery: URL) throws -> Data {
    var data = Data()
    if FileManager.default.fileExists(atPath: battery.path) { data = try Data(contentsOf: battery) }
    return Data(SHA256.hash(data: data.prefix(data.count & ~511)))
  }

  static func matches(_ resume: URL, battery: URL) throws -> Bool {
    var recorded = Data(count: SHA256.Digest.byteCount)
    let count = recorded.withUnsafeMutableBytes {
      getxattr(resume.path, attribute, $0.baseAddress, $0.count, 0, 0)
    }
    if count == recorded.count { return try recorded == digest(battery) }
    // Earlier versions recorded nothing. Closing a game wrote the resume and then,
    // at once, any unfinished battery save. A later save makes the resume outdated.
    func modified(_ url: URL) -> Date? {
      (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }
    guard let made = modified(resume), let saved = modified(battery) else { return true }
    return saved.timeIntervalSince(made) < 1
  }

  static func write(_ data: Data, to resume: URL, battery: Data) throws {
    let draft = resume.appendingPathExtension("new")
    try data.write(to: draft, options: .atomic)
    // Without the attribute, the modification times still identify an outdated resume.
    _ = battery.withUnsafeBytes {
      setxattr(draft.path, attribute, $0.baseAddress, $0.count, 0, 0)
    }
    guard rename(draft.path, resume.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
  }
}

public struct StageCue {
  public let actor, target, kind: Int
  public let phase, contact: Float
  public init(actor: Int, target: Int, kind: Int, phase: Float, contact: Float) {
    self.actor = actor
    self.target = target
    self.kind = kind
    self.phase = phase
    self.contact = contact
  }
}

public struct StagePanel: Equatable {
  public struct Meter: Equatable {
    public let title: String
    public let level, value, maximum, side: Int
    public init(title: String, level: Int, value: Int, maximum: Int, side: Int) {
      self.title = title
      self.level = level
      self.value = value
      self.maximum = maximum
      self.side = side
    }
  }
  public let fighters: [Meter], text: String, choices: [String], cursor: Int
  public init(fighters: [Meter], text: String, choices: [String], cursor: Int) {
    self.fighters = fighters
    self.text = text
    self.choices = choices
    self.cursor = cursor
  }
}

// Taps request a destination. Wait for an observed move and release before
// sending another direction. Discard stale requests when the owner changes.
struct GridSelection {
  let goal: Int, choices: [String], names: [String]
  var ticks = 0, last = -1, released = true, done = false
  init?(_ index: Int, panel: StagePanel) {
    guard panel.choices.count == 4, (0..<4).contains(index), !panel.choices[index].isEmpty,
          (0..<4).contains(panel.cursor) else { return nil }
    choices = panel.choices
    goal = index
    names = panel.fighters.map { $0.title }
  }
  mutating func next(_ panel: StagePanel?) -> Int32 {
    ticks += 1
    guard ticks <= 36, let panel, panel.choices == choices, names == panel.fighters.map({ $0.title }),
          (0..<4).contains(panel.cursor) else { done = true; return 0 }
    if !released { released = true; return 0 }
    let pos = panel.cursor
    guard pos != last else { return 0 }
    if pos == goal { done = true; return 1 }
    last = pos
    released = false
    if (pos ^ goal) & 1 != 0 && !choices[pos ^ 1].isEmpty { return pos & 1 == 0 ? 16 : 32 }
    if (pos ^ goal) & 2 != 0 && !choices[pos ^ 2].isEmpty { return pos < 2 ? 128 : 64 }
    done = true
    return 0
  }
}
