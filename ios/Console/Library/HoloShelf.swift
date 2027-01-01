import MetalKit
import UIKit
import UniformTypeIdentifiers
import simd

/// There is one cartridge slot. The rear face and the printed cartridge move
/// in the same projection as the front, including during interactive turns.
final class HoloShelf: UIViewController, UIDocumentPickerDelegate, SaveShelf {
  #if CONSOLE_MODULE
    private let settings = AppSettingsButton()

    @objc private func openSettings() {
      guard canTouch else { return }
      settings.open(from: self) { [weak self] theme in
        self?.applyTheme(theme)
        self?.updateActions()
      }
    }

    weak var console: ConsoleController?
    private func manage(_ game: Cartridge, imported: Bool = false) {
      console?.manage(game, from: self, imported: imported) { [weak self] closed in
        if closed { self?.closedForSaveManagement() }
        self?.renew()
      }
    }
  #endif
  var games = [Cartridge]()
  var current: String?
  var closed: (() -> Void)?
  var closeActive: (() throws -> Void)?
  /// Starts the game beneath. False: it did not open and has said so.
  var choose: ((Cartridge) -> Bool)?
  var source: (() -> ShelfCamera?)?
  var unavailable: (() -> Void)?
  var returning = false
  var returned: (() -> Void)?
  private(set) var stage: HoloStage?
  private final class Plate: UIView {
    override class var layerClass: AnyClass { CAMetalLayer.self }
  }
  private let plate = Plate()
  private var metal: CAMetalLayer { plate.layer as! CAMetalLayer }
  private let backdrop = UIView()
  private let glow = CAGradientLayer()
  private let shadow = CAGradientLayer()
  private let controls = UIView()
  private let heading = UILabel()
  private let titleLabel = UILabel()
  private let detail = UILabel()
  private let add = UIButton(type: .system)
  private let closeKey = UIButton(type: .system)
  private let flip = UIButton(type: .system)
  private let more = UIButton(type: .system)
  private let action = UIButton(type: .system)
  private let left = UIButton(type: .system)
  private let right = UIButton(type: .system)
  private let spinner = UIActivityIndicatorView(style: .medium)
  private let knock = UIImpactFeedbackGenerator(style: .rigid)
  private let tick = UISelectionFeedbackGenerator()
  private var link: CADisplayLink?
  private var scene = CGRect.zero
  private var selected = 0
  private var item: Cartridge? { games.indices.contains(selected) ? games[selected] : nil }
  private var screen: MTLTexture?
  private var card: MTLTexture?
  private var artwork: Task<Void, Never>?
  private var calm: Bool { UIAccessibility.isReduceMotionEnabled }
  private var isVisible = false
  private var elapsed: Float = 0
  private var last: CFTimeInterval = 0
  private var idle: Float = 0
  private enum Transit {
    case browsing, returning, waiting, playing
  }
  private var transit = Transit.browsing
  var openingGame: Bool { transit == .waiting || transit == .playing }
  private var rear = false
  private var ejected = false
  private var yaw: Float = 0
  private var lift: Float = 0
  private var slide: Float = 0
  private var pending: Int?
  private var insertAndPlay = false
  private var turnAfterInsert = false
  private var dragging = false
  private var dragOrigin: Float = 0
  private var inputDirection: Direction?
  private enum Direction { case turn, lift, browse }

  override var prefersStatusBarHidden: Bool { true }
  override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

  override func viewDidLoad() {
    super.viewDidLoad()
    if #available(iOS 27.1, *) {
      view.addInteraction(UIHingeInteraction { [weak self] _, _ in self?.view.setNeedsLayout() })
    }
    overrideUserInterfaceStyle = .dark
    navigationController?.setNavigationBarHidden(true, animated: false)
    navigationController?.view.backgroundColor = .clear
    view.accessibilityViewIsModal = true
    let preferred = current ?? UserDefaults.standard.string(forKey: "current")
    selected = games.firstIndex { $0.slot == preferred } ?? 0
    if current != nil || returning { transit = .returning }

    guard let device = MTLCreateSystemDefaultDevice(), let surface = HoloStage(device) else {
      DispatchQueue.main.async { [weak self] in self?.unavailable?() }
      return
    }
    metal.device = device
    metal.pixelFormat = .bgra8Unorm
    metal.isOpaque = false
    metal.maximumDrawableCount = 3
    metal.backgroundColor = UIColor.clear.cgColor
    for v in [backdrop, plate, controls] { view.addSubview(v) }
    controls.isUserInteractionEnabled = false
    for lamp in [glow, shadow] {
      lamp.type = .radial
      lamp.startPoint = CGPoint(x: 0.5, y: 0.5)
      lamp.endPoint = CGPoint(x: 1, y: 1)
      backdrop.layer.addSublayer(lamp)
    }
    applyTheme(.current)
    glow.locations = [0, 0.4, 0.68, 1]
    shadow.colors = [
      UIColor.black.withAlphaComponent(0.66).cgColor, UIColor.black.withAlphaComponent(0).cgColor,
    ]
    heading.font = rounded(21, .heavy)
    heading.text = ConsoleBrand.title
    heading.accessibilityLabel = ConsoleBrand.libraryLabel
    titleLabel.textAlignment = .center
    titleLabel.numberOfLines = 2
    titleLabel.minimumScaleFactor = 0.68
    titleLabel.adjustsFontSizeToFitWidth = true
    titleLabel.accessibilityTraits = .header
    detail.textAlignment = .center
    detail.font = rounded(15, .medium)
    detail.minimumScaleFactor = 0.8
    detail.adjustsFontSizeToFitWidth = true
    heading.textColor = .white
    titleLabel.textColor = .white
    for label in [heading, titleLabel, detail] { controls.addSubview(label) }
    #if CONSOLE_MODULE
      icon(settings, "gearshape", "Settings", #selector(openSettings))
    #endif
    icon(add, "plus", "Import from Files", #selector(pick))
    icon(closeKey, "xmark", "Close", #selector(close))
    icon(flip, "arrow.triangle.2.circlepath", "Turn over", #selector(turn))
    icon(more, "ellipsis", "Game options", #selector(menu))
    icon(left, "chevron.left", "Previous cartridge", #selector(previous))
    icon(right, "chevron.right", "Next cartridge", #selector(nextCartridge))
    view.addSubview(action)
    action.addTarget(self, action: #selector(activate), for: .touchUpInside)
    action.addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(hold)))
    let tap = UITapGestureRecognizer(target: self, action: #selector(touch))
    let hold = UILongPressGestureRecognizer(target: self, action: #selector(hold))
    tap.require(toFail: hold)
    plate.addGestureRecognizer(tap)
    plate.addGestureRecognizer(hold)
    plate.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(drag)))
    plate.accessibilityIdentifier = "console.hologram"
    plate.isAccessibilityElement = true
    plate.accessibilityTraits = .image
    spinner.hidesWhenStopped = true
    view.addSubview(spinner)
    view.isUserInteractionEnabled = false
    if transit == .returning { setAppearance(1) } else { spinner.startAnimating() }
    updateActions()
    Task { [weak self] in
      do {
        try await Task.detached(priority: .userInitiated) { try surface.load() }.value
        guard let self else { return }
        stage = surface
        renew()
        if transit == .browsing { view.isUserInteractionEnabled = true }
        spinner.stopAnimating()
        begin()
      } catch {
        NSLog("Handheld unavailable: %@", error.localizedDescription)
        self?.unavailable?()
      }
    }
  }

  private func applyTheme(_ theme: AppTheme) {
    let lagoon = theme == .lagoon
    backdrop.backgroundColor = lagoon ? theme.sky.last : UIColor(red: 0.046, green: 0.034, blue: 0.087, alpha: 1)
    detail.textColor = lagoon
      ? UIColor(red: 0.76, green: 0.91, blue: 0.94, alpha: 0.88)
      : UIColor(red: 0.82, green: 0.78, blue: 0.94, alpha: 0.88)
    glow.colors = lagoon ? [
      UIColor(red: 0.12, green: 0.64, blue: 0.63, alpha: 1).cgColor,
      UIColor(red: 0.035, green: 0.36, blue: 0.39, alpha: 1).cgColor,
      UIColor(red: 0.025, green: 0.17, blue: 0.22, alpha: 0.76).cgColor,
      UIColor(red: 0.015, green: 0.055, blue: 0.09, alpha: 0).cgColor,
    ] : [
      UIColor(red: 0.41, green: 0.30, blue: 0.62, alpha: 1).cgColor,
      UIColor(red: 0.22, green: 0.15, blue: 0.37, alpha: 1).cgColor,
      UIColor(red: 0.11, green: 0.075, blue: 0.20, alpha: 0.76).cgColor,
      UIColor(red: 0.06, green: 0.04, blue: 0.12, alpha: 0).cgColor,
    ]
  }

  private func rounded(_ size: CGFloat, _ weight: UIFont.Weight) -> UIFont {
    let font = UIFont.systemFont(ofSize: size, weight: weight)
    return UIFont(
      descriptor: font.fontDescriptor.withDesign(.rounded) ?? font.fontDescriptor, size: size)
  }

  private func style(_ primary: Bool) -> UIButton.Configuration {
    var config: UIButton.Configuration
    if #available(iOS 26, *) {
      config = primary ? .prominentGlass() : .glass()
    } else {
      config = .filled()
      config.baseBackgroundColor = UIColor.white.withAlphaComponent(0.12)
      config.background.strokeColor = UIColor.white.withAlphaComponent(0.15)
      config.background.strokeWidth = 0.6
    }
    config.cornerStyle = .capsule
    if primary {
      config.baseBackgroundColor = AppTheme.current == .lagoon
        ? UIColor(red: 0, green: 0.45, blue: 0.48, alpha: 1)
        : UIColor(red: 0.40, green: 0.22, blue: 0.86, alpha: 1)
    }
    config.baseForegroundColor = .white
    config.contentInsets = .zero
    config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(
      pointSize: primary ? 15 : 18, weight: .semibold)
    return config
  }

  private func icon(_ button: UIButton, _ symbol: String, _ label: String, _ selector: Selector) {
    var config = style(false)
    config.image = UIImage(systemName: symbol)
    button.configuration = config
    button.accessibilityIdentifier = label
    button.accessibilityLabel = label
    button.addTarget(self, action: selector, for: .touchUpInside)
    view.addSubview(button)
  }

  private func updateActions() {
    let empty = games.isEmpty
    let browsing = ejected && games.count > 1
    let key: (String, String)
    if empty {
      key = ("folder", "Choose game")
    } else if ejected {
      key = ("arrow.down", "Insert")
    } else if rear {
      key = ("eject.fill", "Eject")
    } else {
      key = ("play.fill", item?.slot == current ? "Resume" : "Play")
    }
    var config = style(true)
    config.image = UIImage(systemName: key.0)
    config.imagePadding = 9
    var text = AttributedString(key.1)
    text.font = rounded(18, .bold)
    config.attributedTitle = text
    action.configuration = config
    let name = item?.coverTitle ?? "Add your first game"
    action.accessibilityLabel = empty ? key.1 : (rear ? key.1 : "Play") + " " + name
    action.accessibilityIdentifier = action.accessibilityLabel
    plate.accessibilityLabel =
      empty
      ? "Empty handheld"
      : ejected ? "Cartridge out" : rear ? "Cartridge in slot" : "Handheld, " + name
    titleLabel.text = name
    if empty {
      detail.text = "Select your ROM in Files."
    } else if browsing {
      detail.text = String(selected + 1) + " of " + String(games.count)
    } else if ejected {
      detail.text = "Tap + to add another game."
    } else if rear {
      detail.text = "Slide the cartridge up to remove it."
    } else {
      detail.text = nil
    }
    flip.accessibilityLabel = rear ? "Show screen" : "Turn over"
    flip.isHidden = empty || browsing
    more.isHidden = empty || browsing || item?.study == true || item?.rescuePreview == true
    left.isHidden = !browsing
    right.isHidden = !browsing
    closeKey.isHidden = current == nil
    view.setNeedsLayout()
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    let bounds = view.bounds
    let header = bounds.inset(by: view.safeAreaInsets)
    // On the cover display, the camera cuts into one corner. Only keep
    // the header out of that area, so the console stays centred on the LCD.
    let insets = view.safeAreaInsets
    let corner = insets.left != insets.right && min(insets.left, insets.right) == 0
    let safe =
      corner && bounds.width < bounds.height
      ? bounds.inset(
        by: UIEdgeInsets(top: insets.top, left: 0, bottom: insets.bottom, right: 0)) : header
    guard safe.width > 0, safe.height > 0 else { return }
    plate.frame = bounds
    controls.frame = bounds
    backdrop.frame = bounds
    let scale = min(traitCollection.displayScale, 2.5)
    metal.contentsScale = scale
    let size = CGSize(
      width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
    if metal.drawableSize != size { metal.drawableSize = size }
    let wide = safe.width > safe.height * 1.14
    let margin = min(30, max(14, safe.width * 0.042))
    let top = safe.minY + (safe.height < 420 ? 6 : 12)
    add.frame = CGRect(x: header.maxX - margin - 46, y: top, width: 46, height: 46)
    closeKey.frame = CGRect(x: header.minX + margin, y: top, width: 46, height: 46)
    heading.textAlignment = closeKey.isHidden ? .left : .center
    let leftEdge = closeKey.isHidden ? closeKey.frame.minX : closeKey.frame.maxX + 4
    #if CONSOLE_MODULE
      settings.frame = add.frame.offsetBy(dx: -54, dy: 0)
      let rightEdge = settings.frame.minX - 4
    #else
      let rightEdge = add.frame.minX - 4
    #endif
    let room = min(rightEdge - safe.midX, safe.midX - leftEdge)
    heading.adjustsFontSizeToFitWidth = true
    heading.minimumScaleFactor = 0.75
    if !closeKey.isHidden && room >= 58 {
      heading.frame = CGRect(x: safe.midX - room, y: top, width: room * 2, height: 46)
    } else {
      heading.frame = CGRect(x: leftEdge, y: top, width: max(0, rightEdge - leftEdge), height: 46)
    }
    let h = min(58, max(48, safe.width * 0.135))
    let hasDetail = detail.text != nil
    let compact = safe.height < 620
    let sizeTitle: CGFloat = compact ? 23 : min(32, max(24, safe.width / 16))
    titleLabel.font = rounded(sizeTitle, .bold)
    let interval: CGFloat = compact ? 12 : 20
    let minY = add.frame.maxY + 8
    let maxY = safe.maxY - (compact ? 10 : 18)
    let rightPanel = wide ? min(395, safe.width * 0.48) : min(490, safe.width - 2 * margin)
    let middle = wide ? safe.maxX - margin - rightPanel * 0.5 : safe.midX
    let titleWidth = max(124, rightPanel)
    let titleSize = titleLabel.sizeThatFits(
      CGSize(width: titleWidth, height: .greatestFiniteMagnitude))
    let titleHeight = min(
      2 * titleLabel.font.lineHeight, max(titleLabel.font.lineHeight, ceil(titleSize.height)))
    let caption: CGFloat = hasDetail ? 25 : 0
    let panelH = titleHeight + caption + interval + h
    let textY = wide ? (minY + maxY - panelH) * 0.5 : maxY - panelH
    titleLabel.frame =
      CGRect(x: middle - titleWidth / 2, y: textY, width: titleWidth, height: titleHeight).integral
    detail.frame = CGRect(
      x: titleLabel.frame.minX, y: titleLabel.frame.maxY + 4, width: titleWidth, height: 21)
    let gutter: CGFloat = min(16, max(9, rightPanel * 0.037))
    let buttonRow = games.isEmpty ? min(238, rightPanel) : min(rightPanel, 374)
    let offset = games.isEmpty ? 0 : h + gutter
    let buttonY = textY + panelH - h
    action.frame =
      CGRect(
        x: middle - buttonRow * 0.5 + offset, y: buttonY, width: buttonRow - 2 * offset, height: h
      ).integral
    flip.frame = CGRect(x: middle - buttonRow * 0.5, y: buttonY, width: h, height: h).integral
    more.frame = CGRect(x: middle + buttonRow * 0.5 - h, y: buttonY, width: h, height: h).integral
    left.frame = flip.frame
    right.frame = more.frame
    let sceneStart = wide ? safe.minY + 6 : minY
    let maxX = wide ? titleLabel.frame.minX - margin * 0.5 : safe.maxX
    let endY = wide ? safe.maxY - 6 : textY - interval
    let minX = safe.minX + margin * 0.66 + (wide && !closeKey.isHidden ? 42 : 0)
    scene = CGRect(
      x: minX, y: sceneStart, width: max(10, maxX - minX - margin * 0.66),
      height: max(10, endY - sceneStart))
    if wide {
      heading.frame = CGRect(
        x: titleLabel.frame.minX, y: top, width: max(0, rightEdge - 4 - titleLabel.frame.minX),
        height: 46)
    }
    spinner.center = CGPoint(x: scene.midX, y: scene.midY)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    let halo = min(1230, max(scene.width, scene.height) * 1.55)
    glow.frame = CGRect(
      x: scene.midX - halo * 0.5, y: scene.midY - halo * 0.53, width: halo, height: halo)
    CATransaction.commit()
    wake()
  }

  private func box(zoom: CGFloat) -> CGRect {
    let isTall = item.map { Cartridges.shell($0) != .gba } ?? false
    let clearance = CGFloat(lift) * 206 + (isTall ? 114 : 0)
    let scale = min(1.1, min(scene.width / 498, scene.height / (740 + clearance)))
    let y = scene.midY - (678 - clearance) * 0.5 * scale
    var box = CGRect(x: scene.midX - scale * 233, y: y, width: 466 * scale, height: 678 * scale)
    if !calm {
      let z = max(view.bounds.width / 432, view.bounds.height / 288) * 1.025
      let end = CGRect(
        x: view.bounds.midX - z * 233, y: view.bounds.midY - z * 207,
        width: z * 466, height: z * 678)
      let s = scale * pow(z / max(0.001, scale), zoom)
      let amount = (s - scale) / max(0.001, z - scale)
      box.origin.x += (end.minX - box.minX) * amount
      box.origin.y += (end.minY - box.minY) * amount
      box.size = CGSize(width: s * 466, height: s * 678)
    }
    return box
  }

  private func setAppearance(_ progress: CGFloat) {
    let content = 1 - min(1, progress * 3.3)
    for v in [controls, add, closeKey, more, flip, action, left, right] { v.alpha = content }
    #if CONSOLE_MODULE
      settings.alpha = content
    #endif
    let fade = calm ? progress : max(0, min(1, (progress - 0.51) / 0.49))
    plate.alpha = 1 - fade
    backdrop.alpha = 1 - min(1, fade * 1.3)
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    isVisible = true
    begin()
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    isVisible = false
    stop()
  }

  private func stop() {
    link?.invalidate()
    link = nil
  }

  private func begin() {
    guard link == nil, stage != nil, isVisible else { return }
    let timer = CADisplayLink(target: self, selector: #selector(step))
    timer.preferredFramesPerSecond = 60
    timer.add(to: .main, forMode: .common)
    link = timer
    last = 0
  }

  private func wake() {
    if link?.isPaused == true { last = 0 }
    link?.isPaused = false
    link?.preferredFramesPerSecond = 60
  }

  private func renew() {
    artwork?.cancel()
    card = nil
    stage?.show(nil)
    updateActions()
    guard let stage else { return }
    screen = idleScreen(stage)
    wake()
    guard let game = item else { return }
    artwork = Task { [weak self] in
      #if CONSOLE_MODULE
        if game.libraryProjection == nil, game.recognized {
          await self?.console?.previewArtwork(game)
          guard !Task.isCancelled else { return }
        }
      #endif
      let archive = game.libraryProjection
      let picture = Task.detached(priority: .userInitiated) {
        try archive.map { try stage.picture($0) }
      }
      let card = await stage.cartridge(
        game, archive: archive, enhanced: game.recognized, flat: true)
      if !Task.isCancelled {
        self?.card = card
        if card == nil { self?.slide = 0 }
        self?.wake()
      }
      do {
        let image = try await picture.value
        guard !Task.isCancelled else { return }
        stage.show(image)
        self?.wake()
      } catch {
        NSLog("Game preview unavailable: %@", error.localizedDescription)
      }
    }
  }

  // Always give the LCD something to display, even for unenhanced games.
  // This is the idle screen of the hardware, never a stand-in game cartridge.
  private func idleScreen(_ stage: HoloStage) -> MTLTexture? {
    let w: CGFloat = 864
    let h: CGFloat = 576
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    format.opaque = true
    let image = UIGraphicsImageRenderer(size: CGSize(width: w, height: h), format: format).image {
      renderer in
      let c = renderer.cgContext
      let colors =
        [
          UIColor(red: 0.05, green: 0.17, blue: 0.42, alpha: 1).cgColor,
          UIColor(red: 0.13, green: 0.68, blue: 0.77, alpha: 1).cgColor,
          UIColor(red: 0.78, green: 0.96, blue: 0.80, alpha: 1).cgColor,
        ] as CFArray
      if let g = CGGradient(
        colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 0.72, 1])
      {
        c.drawLinearGradient(
          g, start: .zero, end: CGPoint(x: 0, y: 445), options: [.drawsAfterEndLocation])
      }
      c.setFillColor(UIColor(red: 1, green: 0.96, blue: 0.71, alpha: 1).cgColor)
      c.fillEllipse(in: CGRect(x: 591, y: 179, width: 155, height: 155))
      let mountains: [[CGFloat]] = [
        [275, 218, 246, 302, 280, 292, 272, 302, 306, 285, 229, 260, 273],
        [259, 325, 346, 336, 373, 355, 343, 353, 341, 361, 335, 277, 263],
        [335, 346, 394, 404, 408, 420, 413, 389, 393, 427, 402, 389, 348],
        [415, 440, 445, 470, 486, 472, 471, 461, 466, 457, 431, 394, 380],
      ]
      for (i, ridge) in mountains.enumerated() {
        let u = CGFloat(i) / 3
        c.setFillColor(
          UIColor(red: 0.17 - 0.14 * u, green: 0.68 - 0.52 * u, blue: 0.65 - 0.35 * u, alpha: 1)
            .cgColor)
        c.move(to: CGPoint(x: 0, y: h))
        for (index, y) in ridge.enumerated() {
          c.addLine(to: CGPoint(x: CGFloat(index) * w / CGFloat(ridge.count - 1), y: y))
        }
        c.addLine(to: CGPoint(x: w, y: h))
        c.fillPath()
      }
      let p = NSMutableParagraphStyle()
      p.alignment = .center
      p.lineBreakMode = .byTruncatingTail
      let name = item?.coverTitle ?? ConsoleBrand.title
      let font = rounded(min(72, max(37, 1250 / CGFloat(max(1, name.count)))), .heavy)
      (name as NSString).draw(
        in: CGRect(x: 30, y: 96 - font.lineHeight / 2, width: w - 60, height: 120),
        withAttributes: [.foregroundColor: UIColor.white, .paragraphStyle: p, .font: font])
    }
    guard let cg = image.cgImage else { return nil }
    return try? MTKTextureLoader(device: stage.device).newTexture(
      cgImage: cg, options: [.SRGB: false, .origin: MTKTextureLoader.Origin.topLeft])
  }

  // MARK: Movement

  private func ease(_ value: Float) -> Float {
    let s = max(0, min(1, value))
    return s * s * (3 - 2 * s)
  }

  private func towards(_ x: Float, _ target: Float, _ stride: Float) -> Float {
    if calm || abs(x - target) <= stride { return target }
    return x + (x < target ? stride : -stride)
  }

  private func advance(_ dt: Float) {
    switch inputDirection {
    case .turn: return
    case .lift: return
    default: break
    }
    let before = lift
    lift = towards(lift, ejected ? 1 : 0, dt / 0.32)
    if before > 0 && lift == 0 && !ejected { knock.impactOccurred() }
    if lift == 0 && turnAfterInsert {
      turnAfterInsert = false
      rear = false
      updateActions()
    }
    yaw = towards(yaw, rear ? 1 : 0, dt / 0.5)
    if yaw == 0 && insertAndPlay && !rear {
      insertAndPlay = false
      play()
    }
    if dragging { return }
    if let step = pending {
      let target: Float = step > 0 ? -2 : 2
      slide = towards(slide, target, dt * 11)
      if slide == target {
        pending = nil
        selected = (selected + step + games.count) % games.count
        slide = calm ? 0 : -target
        tick.selectionChanged()
        renew()
        UIAccessibility.post(notification: .announcement, argument: item?.coverTitle)
      }
    } else if slide != 0 && (card != nil || artwork == nil) {
      slide = towards(slide, 0, dt * 11)
    }
  }

  @objc private func step(_ timer: CADisplayLink) {
    guard let stage, view.window != nil, !scene.isEmpty else { return }
    let dt = last > 0 ? Float(min(0.075, max(0, timer.timestamp - last))) : 0
    last = timer.timestamp
    elapsed += dt
    if !calm { idle += dt }
    advance(dt)
    var progress: Float = 0
    switch transit {
    case .browsing: break
    case .returning:
      progress = 1 - ease(elapsed / (calm ? 0.24 : 0.62))
      if progress <= 0 {
        transit = .browsing
        returned?()
        returned = nil
        view.isUserInteractionEnabled = true
      }
    case .waiting:
      let camera = source?()
      if camera?.shelfProjection != nil
        || elapsed >= (camera?.awaitsProjection == true ? 1.2 : 0.14)
      {
        transit = .playing
        elapsed = 0
      }
    case .playing:
      progress = ease(elapsed / (calm ? 0.24 : 0.62))
      if progress >= 1 {
        stop()
        dismiss(animated: false, completion: closed)
        return
      }
    }
    let turn = ease(yaw)
    let rest: Float = calm ? 0 : (1 - progress) * (1 - turn) * (1 - turn)
    let tilt = rest * (-0.125 + 0.056 * sin(idle * 0.61))
    let body = box(zoom: CGFloat(progress))
    let pose = HoloStage.Pose(
      frame: body, yaw: turn * .pi + tilt, pitch: -0.056 * rest,
      lift: ease(lift), slide: slide, press: openingGame && !calm ? 1 - ease(progress * 2) : 0,
      time: idle)
    guard stage.draw(pose, in: metal, display: screen, card: card) else { return }
    if transit != .browsing || controls.alpha < 1 { setAppearance(CGFloat(progress)) }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    let w = body.width * (1.45 - 0.72 * CGFloat(abs(sin(pose.yaw))))
    shadow.frame = CGRect(
      x: body.midX - w / 2, y: body.maxY - body.width * 0.039, width: w, height: body.width * 0.17)
    CATransaction.commit()
    if transit == .browsing && !dragging && pending == nil && slide == 0 && !turnAfterInsert
      && (rear ? yaw == 1 : yaw == 0) && (ejected ? lift == 1 : lift == 0)
    {
      // The steady reverse side needs no animation. Leave the screen live on the front.
      if calm || rear {
        timer.isPaused = true
      } else if timer.preferredFramesPerSecond != 24 {
        timer.preferredFramesPerSecond = 24
      }
    }
  }

  // MARK: Controls

  @objc private func activate() {
    guard canTouch else { return }
    if games.isEmpty {
      pick()
    } else if ejected {
      insert()
    } else if rear {
      eject()
    } else {
      play()
    }
  }

  private var canTouch: Bool {
    transit == .browsing && pending == nil && slide == 0 && presentedViewController == nil
      && !turnAfterInsert
  }

  @objc private func turn() {
    guard canTouch, !games.isEmpty else { return }
    if ejected { return insert() }
    rear.toggle()
    tick.selectionChanged()
    updateActions()
    wake()
  }

  private func eject() {
    ejected = true
    knock.impactOccurred(intensity: 0.65)
    updateActions()
    wake()
  }

  private func insert() {
    ejected = false
    turnAfterInsert = true
    updateActions()
    wake()
  }

  @objc private func previous() { change(-1) }
  @objc private func nextCartridge() { change(1) }

  private func change(_ direction: Int) {
    guard ejected, games.count > 1, pending == nil else { return }
    pending = direction
    wake()
  }

  @objc private func touch(_ g: UITapGestureRecognizer) {
    guard canTouch else { return }
    let focus = box(zoom: 0)
    var zone = focus.insetBy(dx: -16, dy: -16)
    zone.origin.y = scene.minY
    zone.size.height = scene.height
    let p = g.location(in: view)
    guard zone.contains(p) else { return }
    if rear && !ejected && p.y > focus.minY + focus.height * 0.38 { turn() } else { activate() }
  }

  @objc private func drag(_ g: UIPanGestureRecognizer) {
    guard !games.isEmpty, transit == .browsing else { return }
    let d = g.translation(in: view)
    let v = g.velocity(in: view)
    switch g.state {
    case .began:
      guard canTouch else { return }
      dragging = true
      inputDirection =
        rear && abs(d.y) > abs(d.x) ? .lift : ejected && games.count > 1 ? .browse : .turn
      dragOrigin = inputDirection == .lift ? lift : yaw
      wake()
    case .changed:
      guard dragging, !calm else { return }
      let frame = box(zoom: 0)
      switch inputDirection {
      case .turn:
        let t = Float(abs(d.x) / max(120, frame.width * 0.9))
        yaw = min(1, max(0, dragOrigin + (rear ? -t : t)))
      case .lift:
        lift = min(1, max(0, dragOrigin - Float(d.y / max(90, frame.height * 0.28))))
      case .browse:
        slide = min(1.6, max(-1.6, Float(d.x / max(88, frame.width * 0.56))))
      case nil: break
      }
    case .ended, .cancelled, .failed:
      guard dragging else { return }
      dragging = false
      let mode = inputDirection
      inputDirection = nil
      if g.state == .ended {
        switch mode {
        case .turn:
          if abs(d.x) + abs(v.x) * 0.12 > 66 { turn() }
        case .lift:
          if !ejected && d.y + v.y * 0.1 < -25 {
            eject()
          } else if ejected && d.y + v.y * 0.1 > 25 {
            insert()
          }
        case .browse:
          if abs(d.x + v.x * 0.1) > 46 { change(d.x + v.x * 0.1 > 0 ? -1 : 1) }
        case nil: break
        }
      }
      wake()
    default: break
    }
  }

  @objc private func hold(_ g: UILongPressGestureRecognizer) {
    if g.state == .began { menu() }
  }
  @objc private func menu() {
    guard canTouch, item != nil else { return }
    options(selected)
  }

  #if CONSOLE_MODULE
    func launchFromImport(_ game: Cartridge) {
      guard let index = games.firstIndex(where: { $0.slot == game.slot }) else { return }
      selected = index
      games[selected] = game
      renew()
      if rear {
        insertAndPlay = true
        insert()
      } else {
        play()
      }
    }
  #endif

  private func play() {
    guard transit == .browsing, let item else { return }
    transit = .waiting
    elapsed = 0
    guard choose?(item) == true else {
      transit = .browsing
      return
    }
    knock.impactOccurred()
    view.isUserInteractionEnabled = false
    wake()
  }

  @objc private func close() {
    guard canTouch, let current, let index = games.firstIndex(where: { $0.slot == current }) else {
      return
    }
    if selected != index {
      selected = index
      renew()
    }
    if rear {
      insertAndPlay = true
      insert()
    } else {
      play()
    }
  }
  private func options(_ i: Int) {
    #if CONSOLE_MODULE
      if games.indices.contains(i), games[i].recognized, !games[i].study, !games[i].rescuePreview {
        let item = games[i]
        let menu = UIAlertController(title: item.title, message: nil, preferredStyle: .actionSheet)
        menu.addAction(
          UIAlertAction(title: "Enhancements", style: .default) { [weak self] _ in
            self?.manage(item)
          })
        menu.addAction(
          UIAlertAction(title: "Saves", style: .default) { [weak self] _ in self?.saves(i) })
        menu.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        menu.popoverPresentationController?.sourceView = more
        present(menu, animated: true)
        return
      }
    #endif
    saves(i)
  }
  private func saves(_ i: Int) {
    guard games.indices.contains(i), !games[i].study, !games[i].rescuePreview else { return }
    presentSaveBackups(for: games[i], closeActive: closeActive)
  }
  func closedForSaveManagement() {
    current = nil
    updateActions()
  }

  @objc private func pick() {
    guard canTouch else { return }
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
      selected = games.firstIndex { $0.slot == game.slot } ?? 0
      rear = false
      ejected = false
      yaw = 0
      lift = 0
      slide = 0
      renew()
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

/// A title that can supply a transition describes only its projected camera.
/// Map coordinates and the choice of valid gameplay states stay in that module.
@MainActor public protocol ShelfCamera: AnyObject {
  var shelfProjection: simd_float4x4? { get }
  var awaitsProjection: Bool { get }
}

extension Cartridge {
  var libraryProjection: URL? { Library.projections[digest] }
}

extension Shelf {
  /// Keep the library usable if Metal cannot initialize on this device.
  static func openLibrary(
    on owner: UIViewController, games: [Cartridge], current: @escaping () -> String?,
    stop: @escaping () throws -> Void, start: @escaping (Cartridge) throws -> Void,
    resume: @escaping () -> Void, camera: @escaping () -> ShelfCamera?,
    report: @escaping (Error) -> Void
  ) {
    let nav = UINavigationController()
    nav.setNavigationBarHidden(true, animated: false)
    nav.isModalInPresentation = true
    func standard() -> Shelf {
      let shelf = Shelf()
      #if CONSOLE_MODULE
        shelf.console = owner as? ConsoleController
      #endif
      shelf.games = games
      shelf.current = current()
      shelf.closeActive = stop
      shelf.choose = { item in
        do {
          try start(item)
          resume()
        } catch { report(error) }
      }
      shelf.closed = resume
      return shelf
    }
    let page = HoloShelf()
    #if CONSOLE_MODULE
      page.console = owner as? ConsoleController
    #endif
    page.games = games
    page.current = current()
    page.returning = current() == nil && !games.isEmpty
    #if CONSOLE_MODULE
      page.returned = { [weak page] in page?.console?.finishReturn() }
    #endif
    page.closeActive = stop
    page.source = camera
    page.closed = resume
    page.choose = { [weak page] item in
      do {
        try start(item)
        resume()
        return true
      } catch {
        if current() == nil { page?.closedForSaveManagement() }
        let alert = UIAlertController(
          title: "Couldn’t open game", message: error.localizedDescription, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        page?.present(alert, animated: true)
        return false
      }
    }
    page.unavailable = { [weak nav, weak page] in
      page?.returned?()
      nav?.setViewControllers([standard()], animated: false)
    }
    nav.modalPresentationStyle = .overFullScreen
    nav.setViewControllers([page], animated: false)
    owner.present(nav, animated: false)
  }
}

@MainActor public func isOpeningFromLibrary(_ modal: UIViewController?) -> Bool {
  let nav = modal as? UINavigationController
  return (nav?.topViewController as? HoloShelf)?.openingGame == true
}
