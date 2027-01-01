import CryptoKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers

enum AppTheme: String, CaseIterable {
  case violet, lagoon
  static let key = "appTheme"
  static var current: Self {
    Self(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .violet
  }

  var sky: [UIColor] {
    switch self {
    case .violet:
      [
        UIColor(red: 0.21, green: 0.168, blue: 0.355, alpha: 1),
        UIColor(red: 0.066, green: 0.058, blue: 0.117, alpha: 1),
        UIColor(red: 0.041, green: 0.039, blue: 0.082, alpha: 1),
      ]
    case .lagoon:
      [
        UIColor(red: 0.035, green: 0.36, blue: 0.39, alpha: 1),
        UIColor(red: 0.025, green: 0.12, blue: 0.17, alpha: 1),
        UIColor(red: 0.015, green: 0.055, blue: 0.09, alpha: 1),
      ]
    }
  }

  var background: LinearGradient {
    LinearGradient(colors: sky.map { Color($0) }, startPoint: .topLeading, endPoint: .bottomTrailing)
  }
}

enum ConsoleBrand {
  static let title =
    Bundle.main.object(forInfoDictionaryKey: "ConsoleTitle") as? String ?? "Console"
  static let libraryLabel = title + " library"
}

public struct Cartridge {
  public let url: URL, digest: String, title: String
  public internal(set) var study = false
  public internal(set) var rescuePreview = false
  #if CONSOLE_MODULE
    public var slot: String { study ? "study" : digest }
    var recognized: Bool { Library.recognizes(digest) }
    var label: String? { Library.label(digest) }
    var coverTitle: String { title }
    var previewSubtitle: String { "" }
  #else
    var recognized: Bool { Profiles.registry[digest] != nil }
    var label: String? { enhancement?.label }
    var coverTitle: String { Profiles.previewTitle(self) }
    var previewSubtitle: String { Profiles.previewSubtitle(self) }
  #endif
  var console: String { url.pathExtension.uppercased() }
}
public enum Library {
  static var projections = [String: URL]()
  #if CONSOLE_MODULE
    static var recognizes: (String) -> Bool = { _ in false }
    static var label: (String) -> String? = { _ in nil }
  #endif
  public static let directory: URL = {
    #if DEBUG && CONSOLE_MODULE && targetEnvironment(simulator)
      let args = CommandLine.arguments
      if args.contains("-UITest"), let index = args.firstIndex(of: "-TestSlot"), index + 1 < args.count,
        UUID(uuidString: args[index + 1]) != nil {
        return URL.applicationSupportDirectory.appendingPathComponent("Trials/" + args[index + 1])
      }
    #elseif DEBUG && !CONSOLE_MODULE
      if ProcessInfo.processInfo.arguments.contains("-UITest") {
        return URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      }
    #endif
    return URL.applicationSupportDirectory
  }()
  #if CONSOLE_MODULE
    static let hardware = Bundle.main.bundleURL.appendingPathComponent(
      "Hardware", isDirectory: true)
  #else
    static var hardware: URL { content }
  #endif
  static let folder = directory.appendingPathComponent("Games", isDirectory: true)
  static let formats = ["gba", "gb", "gbc"]
  public enum Failure: LocalizedError {
    case unsupported
    public var errorDescription: String? {
      "Choose an uncompressed Game Boy, Game Boy Color, or Game Boy Advance cartridge recognized by mGBA."
    }
  }
  public static func identify(_ data: Data) -> String {
    Insecure.SHA1.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }
  // Installations restored without preferences can recover the cartridge
  // title from its header. Never expose the save directory key as its name.
  private static func headerTitle(at url: URL) -> String? {
    guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? file.close() }
    let advance = url.pathExtension == "gba"
    let start = advance ? 0xa0 : 0x134
    guard let data = try? file.read(upToCount: start + 16), data.count == start + 16 else {
      return nil
    }
    let label = data.dropFirst(start).prefix(advance ? 12 : 15).prefix(while: {
      (32...126).contains($0)
    })
    let title = String(decoding: label, as: UTF8.self).trimmingCharacters(in: .whitespaces)
    return title.isEmpty ? nil : title
  }
  static func entries() throws -> [Cartridge] {
    let fm = FileManager.default
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    var games = [Cartridge]()
    #if DEBUG
      if ProcessInfo.processInfo.arguments.contains("-UITest")
        && ProcessInfo.processInfo.arguments.contains("-Empty")
      {
        return []
      }
    #endif
    #if !CONSOLE_MODULE
      games = Profiles.previews()
    #endif
    let urls = try fm.contentsOfDirectory(
      at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
    for url in urls.sorted(by: { $0.lastPathComponent < $1.lastPathComponent })
    where formats.contains(url.pathExtension) {
      let id = url.deletingPathExtension().lastPathComponent
      guard !games.contains(where: { $0.slot == id }) else { continue }
      let name =
        UserDefaults.standard.string(forKey: "title." + id) ?? headerTitle(at: url)
        ?? "Untitled game"
      games.append(Cartridge(url: url, digest: id, title: name))
    }
    return games
  }
  static func importROM(_ url: URL) throws -> Cartridge {
    let access = url.startAccessingSecurityScopedResource()
    defer { if access { url.stopAccessingSecurityScopedResource() } }
    let ext = url.pathExtension.lowercased()
    guard formats.contains(ext),
      let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
      (192...33_554_432).contains(size)
    else { throw Failure.unsupported }
    let data = try Data(contentsOf: url)
    let id = identify(data)
    if let existing = try entries().first(where: { $0.slot == id }) { return existing }
    let dest = folder.appendingPathComponent(id + "." + ext)
    let tmp = folder.appendingPathComponent("." + UUID().uuidString + "." + ext)
    try data.write(to: tmp, options: .atomic)
    defer { try? FileManager.default.removeItem(at: tmp) }
    guard gameRecognizes(tmp.path) else { throw Failure.unsupported }
    try FileManager.default.moveItem(at: tmp, to: dest)
    let name = url.deletingPathExtension().lastPathComponent
    UserDefaults.standard.set(name, forKey: "title." + id)
    return Cartridge(url: dest, digest: id, title: name)
  }
}

private let pearl = UIColor(red: 0.965, green: 0.943, blue: 1, alpha: 1)
private let silver = UIColor(red: 0.735, green: 0.714, blue: 0.829, alpha: 1)
private let mintLight = UIColor(red: 0.49, green: 1, blue: 0.861, alpha: 1)

private final class GameRow: UITableViewCell {
  let plate = UIView(), name = UILabel(), detail = UILabel(), icon = UIImageView(),
    play = UIImageView()
  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    backgroundColor = .clear
    selectionStyle = .none
    contentView.addSubview(plate)
    plate.layer.cornerRadius = 19
    plate.layer.cornerCurve = .continuous
    plate.layer.borderWidth = 1
    for v in [name, detail, icon, play] { plate.addSubview(v) }
    name.font = .preferredFont(forTextStyle: .headline)
    detail.font = .preferredFont(forTextStyle: .footnote)
    name.adjustsFontForContentSizeCategory = true
    detail.adjustsFontForContentSizeCategory = true
    detail.textColor = silver
    icon.contentMode = .scaleAspectFit
    play.contentMode = .scaleAspectFit
    play.image = UIImage(systemName: "play.circle.fill")
    play.tintColor = mintLight
  }
  required init?(coder: NSCoder) { fatalError() }
  override func layoutSubviews() {
    super.layoutSubviews()
    plate.frame = contentView.bounds.insetBy(dx: 0, dy: 3)
    let b = plate.bounds
    icon.frame = CGRect(x: 15, y: b.midY - 12, width: 24, height: 24)
    play.frame = CGRect(x: b.maxX - 46, y: b.midY - 15, width: 30, height: 30)
    let h = name.font.lineHeight
    let h2 = detail.font.lineHeight
    name.frame = CGRect(
      x: 53, y: b.midY - (h + h2) / 2 - 2, width: max(1, b.width - 105), height: h)
    detail.frame = CGRect(x: 53, y: name.frame.maxY + 4, width: max(1, b.width - 105), height: h2)
  }
  func highlight(_ on: Bool) {
    plate.backgroundColor = UIColor.white.withAlphaComponent(on ? 0.106 : 0)
    plate.layer.borderColor = pearl.withAlphaComponent(on ? 0.17 : 0).cgColor
    icon.tintColor = on ? mintLight : silver
    name.textColor = on ? pearl : silver
    play.isHidden = !on
    accessibilityTraits = on ? [.button, .selected] : [.button]
  }
}
final class Shelf: UIViewController, UITableViewDataSource, UITableViewDelegate,
  UIDocumentPickerDelegate
{
  var games = [Cartridge]()
  var current: String?
  var closed: (() -> Void)?
  var closeActive: (() throws -> Void)?
  var choose: ((Cartridge) -> Void)?
  #if CONSOLE_MODULE
    private let settings = AppSettingsButton()
    weak var console: ConsoleController?
    private func manage(_ game: Cartridge, imported: Bool = false) {
      console?.manage(game, from: self, imported: imported) { [weak self] closed in
        if closed { self?.closedForSaveManagement() }
        self?.reload(slot: game.slot)
      }
    }
  #endif
  private let table = UITableView(frame: .zero, style: .plain)
  private let edges = CAGradientLayer()
  private let sky = CAGradientLayer(), titleLabel = UILabel(), count = UILabel()
  private let closeButton = UIButton(type: .system), addButton = UIButton(type: .system)
  private let stage = CartridgeStage()
  private var index = 0, arranging = false, anchor: CGFloat = 0
  private let feedback = UISelectionFeedbackGenerator()

  override func viewDidLoad() {
    super.viewDidLoad()
    navigationController?.setNavigationBarHidden(true, animated: false)
    view.backgroundColor = .black
    sky.colors = AppTheme.current.sky.map(\.cgColor)
    sky.startPoint = CGPoint(x: 0.86, y: 0)
    sky.endPoint = CGPoint(x: 0.33, y: 1)
    view.layer.addSublayer(sky)
    for v: UIView in [stage, table, titleLabel, count, closeButton, addButton] {
      view.addSubview(v)
    }
    stage.addTarget(self, action: #selector(launch), for: .touchUpInside)
    titleLabel.text = ConsoleBrand.title
    titleLabel.accessibilityLabel = ConsoleBrand.libraryLabel
    let brand = UIFont.systemFont(ofSize: 32, weight: .heavy).fontDescriptor
    titleLabel.font = UIFont(descriptor: brand.withDesign(.rounded) ?? brand, size: 32)
    titleLabel.adjustsFontSizeToFitWidth = true
    titleLabel.minimumScaleFactor = 0.65
    titleLabel.textColor = pearl
    titleLabel.accessibilityTraits = .header
    count.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
    count.textColor = silver
    table.backgroundColor = .clear
    edges.colors = [
      UIColor.clear.cgColor, UIColor.black.cgColor, UIColor.black.cgColor, UIColor.clear.cgColor,
    ]
    edges.locations = [0, 0.108, 0.892, 1]
    table.layer.mask = edges
    table.dataSource = self
    table.delegate = self
    table.separatorStyle = .none
    table.register(GameRow.self, forCellReuseIdentifier: "game")
    table.contentInsetAdjustmentBehavior = .never
    table.showsVerticalScrollIndicator = false
    table.decelerationRate = .fast
    table.alwaysBounceVertical = false
    var buttons = [
      (addButton, "plus", "Import from Files"), (closeButton, "xmark", "Close"),
    ]
    #if CONSOLE_MODULE
      view.addSubview(settings)
      buttons.append((settings, "gearshape", "Settings"))
      settings.addAction(
        UIAction { [weak self] _ in
          guard let self else { return }
          settings.open(from: self) { [weak self] theme in
            self?.sky.colors = theme.sky.map(\.cgColor)
          }
        }, for: .touchUpInside)
    #endif
    for (button, symbol, label) in buttons {
      button.accessibilityLabel = label
      button.tintColor = pearl
      button.backgroundColor = pearl.withAlphaComponent(0.09)
      button.setImage(UIImage(systemName: symbol), for: .normal)
      button.layer.cornerRadius = 22
    }
    closeButton.isHidden = current == nil
    closeButton.addAction(
      UIAction { [weak self] _ in
        guard let self else { return }
        self.dismiss(animated: true, completion: self.closed)
      }, for: .touchUpInside)
    addButton.addAction(UIAction { [weak self] _ in self?.pick() }, for: .touchUpInside)
    if #available(iOS 27.1, *) {
      view.addInteraction(UIHingeInteraction { [weak self] _, _ in self?.view.setNeedsLayout() })
    }
    reload(slot: current)
  }
  private func reload(slot: String?) {
    arranging = true
    index = games.firstIndex(where: { $0.slot == slot }) ?? 0
    count.text =
      games.isEmpty ? "GB · GBC · GBA" : "\(games.count) game" + (games.count == 1 ? "" : "s")
    stage.show(games.isEmpty ? nil : games[index], animated: false)
    table.reloadData()
    view.setNeedsLayout()
  }
  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    sky.frame = view.bounds
    CATransaction.commit()
    let safe = view.bounds.inset(by: view.safeAreaInsets)
    var bounds = safe.insetBy(dx: min(28, safe.width * 0.043), dy: 8)
    var theater = bounds
    var hinge: CGRect?
    if #available(iOS 27.1, *) { hinge = view.reservedRegions(kind: .division).first?.frame }
    let wide = hinge.map { $0.height > $0.width } ?? (safe.width > safe.height * 1.09)
    if wide {
      let split = hinge?.minX ?? (bounds.minX + bounds.width * 0.44)
      let right = hinge?.maxX ?? split
      bounds.size.width = max(1, split - bounds.minX - 12)
      theater = CGRect(
        x: right + 10, y: theater.minY, width: max(1, theater.maxX - right - 10),
        height: theater.height)
    } else if let hinge {
      theater.size.height = max(1, hinge.minY - theater.minY - 8)
      let y = hinge.maxY + 8
      bounds = CGRect(x: bounds.minX, y: y, width: bounds.width, height: max(1, bounds.maxY - y))
    }
    let controlsWidth: CGFloat = current == nil ? 44 : 96
    var labelWidth = bounds.width - controlsWidth
    #if CONSOLE_MODULE
      labelWidth -= 52
      settings.frame = CGRect(
        x: bounds.minX + labelWidth, y: bounds.minY + 4, width: 44, height: 44)
    #endif
    titleLabel.frame = CGRect(
      x: bounds.minX, y: bounds.minY, width: max(0, labelWidth), height: 38)
    count.frame = CGRect(
      x: bounds.minX + 2, y: bounds.minY + 38, width: max(0, labelWidth), height: 18)
    addButton.frame = CGRect(
      x: bounds.maxX - controlsWidth, y: bounds.minY + 4, width: 44, height: 44)
    closeButton.frame = CGRect(x: bounds.maxX - 44, y: bounds.minY + 4, width: 44, height: 44)
    var y = bounds.minY + 66
    if !wide && hinge == nil {
      let height = min(bounds.width * 1.02, max(115, (bounds.height - 66) * 0.52))
      theater = CGRect(x: bounds.minX, y: y, width: bounds.width, height: height)
      y += height + 8
    }
    stage.frame = theater
    let target = CGRect(x: bounds.minX, y: y, width: bounds.width, height: max(1, bounds.maxY - y))
    let row = max(
      78,
      ceil(
        UIFont.preferredFont(forTextStyle: .headline).lineHeight
          + UIFont.preferredFont(forTextStyle: .footnote).lineHeight) + 30)
    guard arranging || table.frame != target || table.rowHeight != row else { return }
    arranging = true
    table.frame = target
    table.rowHeight = row
    anchor = max(0, (target.height - row) / 2)
    table.contentInset = .init(top: anchor, left: 0, bottom: anchor, right: 0)
    table.layoutIfNeeded()
    table.contentOffset = CGPoint(x: 0, y: CGFloat(index) * row - anchor)
    updateEdges()
    arranging = false
  }
  private func updateEdges() {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    edges.frame = table.bounds
    CATransaction.commit()
  }
  func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
    max(games.count, 1)
  }
  func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath) -> UITableViewCell {
    let cell = tableView.dequeueReusableCell(withIdentifier: "game", for: path) as! GameRow
    #if CONSOLE_MODULE
      cell.accessoryView = nil
    #endif
    if games.isEmpty {
      cell.name.text = "Import from Files"
      cell.icon.image = UIImage(systemName: "square.and.arrow.down")
      cell.detail.text = "Choose a .gba, .gb or .gbc file"
      cell.highlight(false)
    } else {
      let game = games[path.row]
      #if CONSOLE_MODULE
        if game.recognized && !game.study && !game.rescuePreview {
          let button = UIButton(type: .system, primaryAction: UIAction { [weak self] _ in self?.manage(game) })
          button.setImage(UIImage(systemName: "sparkles"), for: .normal)
          button.tintColor = mintLight
          button.frame.size = CGSize(width: 44, height: 44)
          button.accessibilityLabel = "Enhancements for " + game.title
          button.accessibilityIdentifier = "pack.settings." + game.digest
          cell.accessoryView = button
        }
      #endif
      cell.name.text = game.title
      cell.detail.text =
        game.study
        ? game.previewSubtitle
        : game.console + " · " + (game.label ?? "Original")
      cell.icon.image = UIImage(systemName: game.study ? "leaf.fill" : "gamecontroller.fill")
      cell.highlight(path.row == index)
    }
    return cell
  }
  private func row(at y: CGFloat) -> Int {
    min(max(0, games.count - 1), max(0, Int(((y + anchor) / table.rowHeight).rounded())))
  }
  func scrollViewDidScroll(_ scrollView: UIScrollView) {
    updateEdges()
    guard !arranging, !games.isEmpty else { return }
    let next = row(at: scrollView.contentOffset.y)
    guard next != index else { return }
    index = next
    for case let cell as GameRow in table.visibleCells {
      cell.highlight(table.indexPath(for: cell)?.row == next)
    }
    stage.show(games[next], animated: true)
    feedback.selectionChanged()
  }
  func scrollViewWillEndDragging(
    _ scrollView: UIScrollView, withVelocity velocity: CGPoint,
    targetContentOffset target: UnsafeMutablePointer<CGPoint>
  ) {
    target.pointee.y = CGFloat(row(at: target.pointee.y)) * table.rowHeight - anchor
  }
  func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt path: IndexPath)
    -> UISwipeActionsConfiguration?
  {
    guard games.indices.contains(path.row) else { return nil }
    let game = games[path.row]
    guard !game.study && !game.rescuePreview else { return nil }
    let saves = UIContextualAction(style: .normal, title: "Saves") { [weak self] _, _, finish in
      finish(true)
      guard let self else { return }
      self.presentSaveBackups(for: game, closeActive: closeActive)
    }
    saves.backgroundColor = UIColor(red: 0.31, green: 0.23, blue: 0.56, alpha: 1)
    saves.image = UIImage(systemName: "externaldrive")
    let actions = UISwipeActionsConfiguration(actions: [saves])
    actions.performsFirstActionWithFullSwipe = false
    return actions
  }
  func closedForSaveManagement() {
    current = nil
    closeButton.isHidden = true
    navigationController?.isModalInPresentation = true
    view.setNeedsLayout()
  }
  @objc private func launch() { if games.isEmpty { pick() } else { open(games[index]) } }
  func tableView(_ tableView: UITableView, didSelectRowAt path: IndexPath) {
    tableView.deselectRow(at: path, animated: false)
    if games.isEmpty { pick() } else { open(games[path.row]) }
  }
  private func open(_ game: Cartridge) {
    let action = choose
    dismiss(animated: true) { action?(game) }
  }
  #if CONSOLE_MODULE
    func launchFromImport(_ game: Cartridge) { open(game) }
  #endif
  private func pick() {
    let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.data], asCopy: true)
    picker.delegate = self
    present(picker, animated: true)
  }
  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL])
  {
    guard let url = urls.first else { return }
    do {
      let game = try Library.importROM(url)
      games = try Library.entries()
      reload(slot: game.slot)
      #if CONSOLE_MODULE
        controller.dismiss(animated: true) { [weak self] in self?.manage(game, imported: true) }
      #endif
    } catch {
      let alert = UIAlertController(
        title: "Couldn’t import game", message: error.localizedDescription, preferredStyle: .alert)
      alert.addAction(UIAlertAction(title: "OK", style: .cancel))
      controller.dismiss(animated: true) { [weak self] in self?.present(alert, animated: true) }
    }
  }
}
