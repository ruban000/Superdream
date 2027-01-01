import CoreImage
import UIKit

/// Rendered case, LCD and moving parts in the same coordinate system.
public struct DeckForm: Decodable {
  public struct Key: Decodable { public let at, touch: [CGFloat], round: Bool }
  let width, height: CGFloat
  public let keys: [String: Key]
  public let patches: [String: [CGFloat]]  // x, y, width, height of every second photograph
  let screen, window: [CGFloat]?  // LCD picture and lens opening in the render.
}

private extension DeckForm {
  var isUsable: Bool {
    func box(_ r: [CGFloat]) -> Bool {
      r.count == 4 && r[0] >= 0 && r[1] >= 0 && r[2] > 0 && r[3] > 0 &&
        r[0] + r[2] <= width && r[1] + r[3] <= height
    }
    let required: Set<String> = ["pad", "a", "b", "l", "r", "flip", "start", "select", "library"]
    guard (200...2048).contains(width), (200...4096).contains(height), Set(keys.keys) == required,
      keys.values.allSatisfy({ $0.at.count == 2 && $0.touch.count == 2 &&
        (0...width).contains($0.at[0]) && (0...height).contains($0.at[1]) &&
        (1...width).contains($0.touch[0]) && (1...height).contains($0.touch[1]) }),
      patches.allSatisfy({ !$0.key.contains("/") && box($0.value) })
    else { return false }
    guard let screen, let window else { return screen == nil && window == nil }
    return box(screen) && box(window)
  }
}

/// The same photographs provide the lid and the two grips. Keys, press
/// overlays, touch targets and the Metal viewport share these transforms.
public struct DeckPlan {
  public let name: String, form: DeckForm
  public let picture, deck: CGRect
  public let window: CGRect?
  public var scale: CGFloat { 1 }

  struct Slice {
    let texture: CGRect
    let frame: CGRect
  }
  let slices: [Slice]
  private let targets: [String: CGRect]
  let inset: Bool

  @MainActor public init?(_ bounds: CGRect, safe: UIEdgeInsets, division: CGRect?) {
    let w = bounds.width
    let h = bounds.height
    guard w >= 270, h >= 270, w.isFinite, h.isFinite else { return nil }
    let fold = division.flatMap { bounds.intersects($0) ? $0 : nil }
    let book = fold.map { $0.height > $0.width } ?? false
    let sideways = fold == nil && w >= h
    let hinged = fold != nil && !book || !book && !sideways && w >= 580
    let compact = !book && !sideways && !hinged && h < w * 1.84
    let style: String
    if book {
      style = "book"
    } else if sideways {
      style = w / h > 1.94 ? "wide" : w / h > 1.59 ? "short" : "duo"
    } else {
      style = hinged ? "open" : compact ? "closed" : "tall"
    }
    guard let photo = DeckShell.forms[style] else { return nil }
    let whole = CGRect(x: 0, y: 0, width: photo.width, height: photo.height)
    let area = CGRect(origin: .zero, size: bounds.size)
    var parts: [Slice] = []
    func piece(_ region: CGRect, at placement: CGAffineTransform, within crop: CGRect) {
      let target = region.applying(placement).intersection(crop).intersection(area)
      guard !target.isNull, !target.isEmpty else { return }
      let uv = target.applying(placement.inverted()).applying(
        CGAffineTransform(scaleX: 1 / photo.width, y: 1 / photo.height))
      parts.append(Slice(texture: uv, frame: target))
    }
    func place(_ k: CGFloat, _ x: CGFloat, _ y: CGFloat) -> CGAffineTransform {
      CGAffineTransform(a: k, b: 0, c: 0, d: k, tx: x, ty: y)
    }
    func fit(_ box: CGRect) -> CGRect {
      let width = min(box.width, box.height * 1.5)
      return CGRect(
        x: box.midX - width / 2, y: box.midY - width / 3, width: width, height: width / 1.5)
    }
    let opening: CGRect
    var left = CGAffineTransform.identity
    var right = CGAffineTransform.identity
    if sideways || book {
      // Use the complete horizontal shell. Keep the LCD and each physical
      // switch registered through rotation, including devices with a cutout.
      guard let screen = photo.screen, let pad = photo.keys["pad"], let a = photo.keys["a"] else {
        return nil
      }
      let initial = min(w / photo.width, h / photo.height)
      let top = max(
        0, safe.top + 22 - (photo.keys["l"]?.at[1] ?? 0) * initial, safe.top - screen[1] * initial)
      let bottom = max(
        0, safe.bottom + 22 - (photo.height - (photo.keys["start"]?.at[1] ?? 0)) * initial,
        safe.bottom - (photo.height - screen[1] - screen[3]) * initial + 1)
      let leading = max(
        0, safe.left + 30 - pad.at[0] * initial, safe.left - screen[0] * initial + 4)
      let trailing = max(0, safe.right + 26 - (photo.width - a.at[0]) * initial)
      let total = book ? 2 * max(leading, trailing) : leading + trailing
      var scale = min((w - total) / photo.width, (h - top - bottom) / photo.height)
      if book {
        let middle = fold?.midX ?? w / 2
        scale = min(scale, (middle - safe.left) / (photo.width / 2 - screen[0]))
      }
      let center = book ? (fold?.midX ?? w / 2) : (w + leading - trailing) / 2
      let transform = place(
        scale, center - scale * photo.width / 2, (h + top - bottom - scale * photo.height) / 2)
      left = transform
      right = transform
      opening = CGRect(x: screen[0], y: screen[1], width: screen[2], height: screen[3]).applying(
        transform)
      piece(whole, at: transform, within: area)
    } else if hinged, let screen = photo.screen {
      let split = fold?.midY ?? h * 0.496
      let top = safe.top + 3
      let bottom = (fold?.minY ?? split) - 14
      opening = fit(CGRect(x: 16, y: top, width: w - 32, height: bottom - top))
      let factor = opening.width / screen[2]
      let lid = place(factor, opening.minX - screen[0] * factor, opening.minY - screen[1] * factor)
      let upper = CGRect(x: 0, y: 0, width: w, height: split)
      piece(whole, at: lid, within: upper)
      let shoulder = max(split, fold?.maxY ?? split)
      let k = min(w / photo.width, (h - shoulder - safe.bottom) / 438)
      left = place(k, (w - k * photo.width) / 2, shoulder - 467 * k)
      right = left
      piece(whole, at: left, within: CGRect(x: 0, y: split, width: w, height: h - split))
    } else if compact, let screen = photo.screen {
      // On the cover, keep the upper keys alongside the camera and use
      // every available horizontal pixel. Keep the display exactly 3:2.
      let k = min(w / photo.width, (h - safe.top - safe.bottom - 44) / 585)
      let y = max(
        0, safe.top + 22 - 44 * k, min((h - photo.height * k) / 2, h - safe.bottom - 22 - 629 * k))
      left = place(k, (w - k * photo.width) / 2, y)
      right = left
      opening = CGRect(x: screen[0], y: screen[1], width: screen[2], height: screen[3]).applying(
        left)
      piece(whole, at: left, within: area)
    } else {
      let top = max(8, safe.top)
      let high = w / 1.5
      let k = min(w / photo.width, (h - top - high - safe.bottom) / 433)
      let grip = max(top + high + 3, h - k * photo.height)
      opening = CGRect(x: 0, y: (top + grip - high) / 2, width: w, height: high)
      left = place(k, (w - k * photo.width) / 2, grip)
      right = left
      piece(whole, at: left, within: area)
    }
    guard opening.width >= 140, !parts.isEmpty else { return nil }
    var keys = [String: DeckForm.Key]()
    for (id, key) in photo.keys {
      let transform = key.at[0] < photo.width / 2 ? left : right
      let at = CGPoint(x: key.at[0], y: key.at[1]).applying(transform)
      guard area.contains(at) else { return nil }
      keys[id] = DeckForm.Key(
        at: [at.x, at.y], touch: key.touch.map { max(44, $0 * transform.a) }, round: key.round)
    }
    var plates = [String: [CGFloat]]()
    for (id, p) in photo.patches {
      let box = CGRect(x: p[0], y: p[1], width: p[2], height: p[3])
      let rect = box.applying(box.midX < photo.width / 2 ? left : right)
      plates[id] = [rect.minX, rect.minY, rect.width, rect.height]
    }
    // On the Duo cover UIKit reserves the entire right edge for a lens
    // in the upper corner. The cover has a matching socket. Only reclaim
    // space below it when the actual aperture and every switch clear it.
    let corner =
      compact && safe.top == 0 && safe.left == 0 && safe.right > 0
      ? CGRect(x: w - safe.right, y: 0, width: safe.right, height: safe.right) : nil
    let usable = CGRect(
      x: safe.left, y: safe.top, width: w - safe.left - (corner == nil ? safe.right : 0),
      height: h - safe.top - safe.bottom)
    var active = usable
    if let fold {
      if book {
        active = active.intersection(CGRect(x: fold.maxX, y: 0, width: w, height: h))
      } else {
        active = active.intersection(CGRect(x: 0, y: fold.maxY, width: w, height: h))
      }
    }
    guard usable.insetBy(dx: -0.01, dy: -0.01).contains(opening),
      fold?.intersects(opening) != true,
      let targets = Self.hitAreas(keys, in: active, beside: opening, corner: corner)
    else { return nil }
    if let corner,
      corner.intersects(opening) || targets.values.contains(where: { corner.intersects($0) })
    {
      return nil
    }
    self.targets = targets
    name = style
    form = DeckForm(width: w, height: h, keys: keys, patches: plates, screen: nil, window: nil)
    picture = opening.offsetBy(dx: bounds.minX, dy: bounds.minY)
    deck = bounds
    window = opening
    slices = parts
    inset = sideways || book || hinged
  }
  public func target(_ id: String) -> CGRect? { targets[id] }

  /// Shared with Classic. Give every switch its own touch area inside the
  /// visible pane, with a 44 pt minimum and a stable D-pad pivot.
  private static func hitAreas(
    _ keys: [String: DeckForm.Key], in active: CGRect, beside screen: CGRect, corner: CGRect?
  )
    -> [String: CGRect]?
  {
    var limits = [String: CGRect]()
    var anchors = [String: CGPoint]()
    for (id, key) in keys {
      var box = active
      let x = key.at[0]
      let y = key.at[1]
      if y <= screen.minY && (y <= screen.minY - 22 || x > screen.minX && x < screen.maxX) {
        box.size.height = min(box.maxY, screen.minY) - box.minY
      } else if y >= screen.maxY && (y >= screen.maxY + 22 || x > screen.minX && x < screen.maxX) {
        box = box.intersection(
          CGRect(x: box.minX, y: screen.maxY, width: box.width, height: box.maxY - screen.maxY))
      } else if x < screen.minX {
        box.size.width = min(box.maxX, screen.minX) - box.minX
      } else {
        box = box.intersection(
          CGRect(x: screen.maxX, y: box.minY, width: box.maxX - screen.maxX, height: box.height))
      }
      if let corner, box.intersects(corner) && y < corner.maxY {
        box.size.width = min(box.maxX, corner.minX) - box.minX
      }
      guard box.width >= 44, box.height >= 44, box.contains(CGPoint(x: x, y: y)) else { return nil }
      anchors[id] = CGPoint(
        x: max(box.minX + 22, min(x, box.maxX - 22)),
        y: max(box.minY + 22, min(y, box.maxY - 22)))
      limits[id] = box
    }
    // The two caps are diagonal on a narrow cover. Separate their touch
    // centres slightly if both 44 pt squares would claim the same corner.
    if let a = anchors["a"], let b = anchors["b"], a.y < b.y, abs(a.x - b.x) < 44, b.y - a.y < 44 {
      let middle = (a.y + b.y) / 2
      anchors["a"]?.y = middle - 22.25
      anchors["b"]?.y = middle + 22.25
    }
    var result = [String: CGRect]()
    for (id, origin) in anchors {
      let key = keys[id]!
      let area = limits[id]!
      var rx = min(key.touch[0] / 2, origin.x - area.minX, area.maxX - origin.x)
      var ry = min(key.touch[1] / 2, origin.y - area.minY, area.maxY - origin.y)
      for (other, p) in anchors where id != other {
        let dx = abs(p.x - origin.x)
        let dy = abs(p.y - origin.y)
        let peer = keys[other]!
        let axis = dx >= dy ? 0 : 1
        let distance = max(dx, dy)
        if distance < 44 { return nil }
        let extent = key.touch[axis] / (key.touch[axis] + peer.touch[axis]) * distance
        let limit = max(22, min(distance - 22, extent) - 0.01)
        if axis == 0 { rx = min(rx, limit) } else { ry = min(ry, limit) }
      }
      if id == "pad" {
        rx = min(rx, ry)
        ry = rx
      }
      let hit = CGRect(x: origin.x - rx, y: origin.y - ry, width: rx * 2, height: ry * 2)
      guard area.insetBy(dx: -0.01, dy: -0.01).contains(hit),
        hit.contains(CGPoint(x: key.at[0], y: key.at[1]))
      else { return nil }
      result[id] = hit
    }
    return result
  }

  /// The renderer and the flip leave a margin round the picture. This rectangle makes it vanish.
  public var framed: CGRect { Self.frame(picture) }
  private static func frame(_ r: CGRect) -> CGRect {
    let k = (1 / 0.96 - 1) / 2
    return r.insetBy(dx: -r.width * k, dy: -r.height * k)
  }

  /// One moment of the flight into the lid's screen.
  public struct Flight {
    public init() {}
    public var near: CGFloat = 1, far: CGFloat = 1  // how much larger the lid and the picture behind it look
    public var framed = CGRect.zero, gone: CGFloat = 0, way: CGFloat = 0
  }
  /// The eye goes straight down to the middle of the picture, which ends large enough to fill the display. The lid lies
  /// nearer than the picture, so it grows faster, opens past the edges and is behind the eye before the picture
  /// has come to rest. Both follow from one height, which is what makes it read as going in.
  public func flight(_ share: CGFloat, across width: CGFloat) -> Flight {
    let q = max(0, min(1, share)), way = q * q * (3 - 2 * q)
    let extent = min(picture.width / max(1, width), picture.height / max(1, deck.height))
    var f = Flight()
    f.way = way
    f.far = 1 / (1 + way * (extent - 1))
    f.near = 1 / max(0.1, 1 - 1.08 * way)  // It is passed a little before the picture arrives
    let g = max(0, min(1, (f.near - 3.4) / 3))
    f.gone = g * g * (3 - 2 * g)
    let size = CGSize(width: picture.width * f.far, height: picture.height * f.far)
    let x = picture.midX + (deck.midX - picture.midX) * way
    let y = picture.midY + (deck.midY - picture.midY) * way
    f.framed = Self.frame(
      CGRect(x: x - size.width / 2, y: y - size.height / 2, width: size.width, height: size.height))
    return f
  }
  /// Growth about the middle of the picture, for a layer whose own middle is `centre`.
  public func growth(_ f: Flight, about centre: CGPoint) -> CATransform3D {
    let x = picture.midX - centre.x, y = picture.midY - centre.y
    let offset = 1 - f.near - f.way
    return CATransform3DConcat(
      CATransform3DMakeScale(f.near, f.near, 1),
      CATransform3DMakeTranslation(x * offset, y * offset, 0))
  }
}

/// Permute the same channels on the case, moving keys and thumbnails.
enum ControllerSkin: String, CaseIterable {
  case violet, jade, amber
  static let key = "controllerSkin"
  static let changed = Notification.Name("ControllerSkinChanged")
  static var current: Self {
    Self(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .violet
  }

  private var channels: (Int, Int, Int) {
    switch self {
    case .violet: (0, 1, 2)
    case .jade: (1, 2, 0)
    case .amber: (2, 0, 1)
    }
  }

  func color(_ rgb: Int, alpha: CGFloat = 1) -> UIColor {
    let c = [CGFloat(rgb >> 16), CGFloat(rgb >> 8 & 255), CGFloat(rgb & 255)]
    let (r, g, b) = channels
    return UIColor(red: c[r] / 255, green: c[g] / 255, blue: c[b] / 255, alpha: alpha)
  }

  private static let context = CIContext(options: [.cacheIntermediates: false])
  private static let basis = [
    CIVector(x: 1, y: 0, z: 0, w: 0), CIVector(x: 0, y: 1, z: 0, w: 0), CIVector(x: 0, y: 0, z: 1, w: 0),
  ]

  func render(_ image: CGImage) -> CGImage {
    guard self != .violet else { return image }
    let (r, g, b) = channels
    let result = CIImage(cgImage: image).applyingFilter("CIColorMatrix", parameters: [
      "inputRVector": Self.basis[r], "inputGVector": Self.basis[g], "inputBVector": Self.basis[b],
    ])
    return Self.context.createCGImage(result, from: result.extent) ?? image
  }
}

/// The hardware itself: a photograph of a solid model in clear purple plastic. It is composited, never drawn,
/// so it costs a running game nothing. A key that goes down lays a second photograph over its own place.
public final class DeckShell: UIView {
  private static var folder: URL { Library.hardware.appendingPathComponent("deck") }
  static let forms = readForms()
  private static func readForms() -> [String: DeckForm] {
    let folder = Self.folder
    guard let data = try? Data(contentsOf: folder.appendingPathComponent("deck.json")) else { return [:] }
    guard data.count <= 64 * 1024,
      let forms = try? JSONDecoder().decode([String: DeckForm].self, from: data)
    else { return [:] }
    return forms.filter { name, form in
      let file = folder.appendingPathComponent(name + "/rest.heic")
      let known = ["open", "closed", "tall", "duo", "short", "wide", "book"]
      guard known.contains(name), form.isUsable else { return false }
      return FileManager.default.fileExists(atPath: file.path)
    }
  }
  public private(set) var name = ""
  public private(set) var photos = [String: CGImage]()
  private let blank = CALayer(), shade = CALayer(), glass = CALayer(), wash = CAGradientLayer()
  private var requested: DeckPlan?
  private var skin = ControllerSkin.current
  public var ready: (() -> Void)?
  public var failed: (() -> Void)?

  public override init(frame: CGRect) {
    super.init(frame: frame)
    isUserInteractionEnabled = false
    isOpaque = false
    layer.contentsGravity = .resize
    layer.minificationFilter = .trilinear
    prepareCase()
    NotificationCenter.default.addObserver(
      self, selector: #selector(changeSkin), name: ControllerSkin.changed, object: nil)
    layer.addSublayer(blank)
    // The lid's edge shades the picture, and leaves with the lid.
    layer.addSublayer(shade)
    // What the pane gives back of the room. The wash is the same light, met on the way through it.
    glass.masksToBounds = true
    glass.isHidden = true
    wash.colors = [0, 1, 0].map { UIColor(red: 0.86, green: 0.83, blue: 1, alpha: $0).cgColor }
    wash.startPoint = CGPoint(x: 0, y: 0.25)
    wash.endPoint = CGPoint(x: 1, y: 0.75)
    wash.opacity = 0
    glass.addSublayer(wash)
    layer.addSublayer(glass)
  }
  public required init?(coder: NSCoder) { fatalError() }

  private let housing = CAGradientLayer()
  private let aperture = CAShapeLayer()
  private let mould = [CALayer(), CALayer()]
  private let rim = CALayer()
  private let cast = (0..<4).map { _ in CAGradientLayer() }
  private let seam = CALayer()
  private var lastPulse: CFTimeInterval = 0

  private func colorCase() {
    housing.colors = [0x24163c, 0x462771, 0x241642, 0x190e2d].map { skin.color($0).cgColor }
  }

  @objc private func changeSkin() {
    guard let requested else { return }
    load(requested)
  }

  private func prepareCase() {
    colorCase()
    housing.startPoint = CGPoint(x: 0.3, y: 0)
    housing.endPoint = CGPoint(x: 0.65, y: 1)
    housing.mask = aperture
    aperture.fillRule = .evenOdd
    layer.addSublayer(housing)
    for item in mould {
      item.minificationFilter = .trilinear
      housing.addSublayer(item)
    }
    seam.borderColor = UIColor(white: 1, alpha: 0.15).cgColor
    seam.cornerCurve = .continuous
    seam.borderWidth = 1
    seam.shadowOpacity = 0.8
    seam.shadowRadius = 4
    seam.shadowOffset = CGSize(width: 0, height: 2)
    seam.backgroundColor = UIColor(red: 0.045, green: 0.032, blue: 0.08, alpha: 1).cgColor
    housing.addSublayer(seam)
    rim.borderWidth = 1
    rim.borderColor = UIColor(white: 0, alpha: 0.72).cgColor
    housing.addSublayer(rim)
    for gradient in cast {
      gradient.opacity = 0.26
      housing.addSublayer(gradient)
    }
  }

  private func placeCase(_ plan: DeckPlan) {
    housing.frame = bounds
    aperture.frame = bounds
    for (i, layer) in mould.enumerated() {
      layer.isHidden = !plan.slices.indices.contains(i)
      guard !layer.isHidden else { continue }
      layer.frame = plan.slices[i].frame
      layer.contentsRect = plan.slices[i].texture
      layer.contents = name == plan.name ? photos["rest"] : nil
    }
    let screen = plan.picture.offsetBy(dx: -plan.deck.minX, dy: -plan.deck.minY)
    let mask = UIBezierPath(rect: bounds)
    mask.append(UIBezierPath(rect: screen))
    aperture.path = mask.cgPath
    seam.frame = screen.insetBy(dx: plan.inset ? -5 : -1, dy: plan.inset ? -5 : -2)
    seam.cornerRadius = plan.inset ? 6 : 0
    rim.frame = screen.insetBy(dx: -1, dy: -1)
    let span = min(screen.height * 0.14, 48)
    let lo = CGPoint(x: 0.5, y: 0)
    let hi = CGPoint(x: 0.5, y: 1)
    let west = CGPoint(x: 0, y: 0.5)
    let east = CGPoint(x: 1, y: 0.5)
    for (g, (start, end)) in zip(cast, [(hi, lo), (lo, hi), (east, west), (west, east)]) {
      g.startPoint = start
      g.endPoint = end
    }
    cast[0].frame = CGRect(x: screen.minX, y: screen.minY - span, width: screen.width, height: span)
    cast[1].frame = CGRect(x: screen.minX, y: screen.maxY, width: screen.width, height: span)
    cast[2].frame = CGRect(
      x: screen.minX - span, y: screen.minY, width: span, height: screen.height)
    cast[3].frame = CGRect(x: screen.maxX, y: screen.minY, width: span, height: screen.height)
  }

  /// Sample only the outermost strip on each edge of the CPU video buffer.
  /// No diagnostic capture, GPU readback or full-image processing.
  public func illuminate(_ pixels: UnsafeRawPointer?, width: Int, height: Int) {
    let now = CACurrentMediaTime()
    guard let pixels, width >= 4, height >= 4, now - lastPulse > 0.095,
      !isHidden, window != nil
    else { return }
    lastPulse = now
    let bytes = pixels.assumingMemoryBound(to: UInt8.self)
    CATransaction.begin()
    CATransaction.setAnimationDuration(UIAccessibility.isReduceMotionEnabled ? 0 : 0.14)
    for i in cast.indices {
      var r = 0
      var g = 0
      var b = 0
      for j in 0..<24 {
        let x = i < 2 ? width * (2 * j + 1) / 48 : i == 2 ? 2 : width - 3
        let y = i >= 2 ? height * (2 * j + 1) / 48 : i == 0 ? 2 : height - 3
        let index = (y * width + x) * 4
        r += Int(bytes[index])
        g += Int(bytes[index + 1])
        b += Int(bytes[index + 2])
      }
      let f = CGFloat(24 * 255)
      let light = UIColor(
        red: CGFloat(r) / f, green: CGFloat(g) / f, blue: CGFloat(b) / f, alpha: 1)
      let power = CGFloat(max(r, g, b)) / f
      cast[i].colors = [power, 0.25 * power, 0].map { light.withAlphaComponent($0).cgColor }
      cast[i].locations = [0, 0.31, 1]
    }
    CATransaction.commit()
  }

  public func arrange(_ plan: DeckPlan) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    placeCase(plan)
    glass.isHidden = plan.window == nil
    shade.isHidden = plan.window == nil
    if let w = plan.window {
      glass.frame = w
      shade.frame = plan.picture.offsetBy(dx: -plan.deck.minX, dy: -plan.deck.minY)
      wash.frame = CGRect(origin: .zero, size: w.size).insetBy(dx: -w.width * 0.4, dy: 0)
    }
    CATransaction.commit()
  }
  /// The light moves over the pane as the eye comes down to it. A broad breath, never a streak.
  public func pass(_ way: CGFloat) {
    let t = max(0, min(1, way / 0.8))
    wash.opacity = Float(0.13 * sin(.pi * t))
    wash.setAffineTransform(CGAffineTransform(translationX: glass.bounds.width * (1.1 * t - 0.75), y: 0))
  }

  /// Pressed keys are photographed with their surrounding shadows. On the cover display
  /// those rectangles can extend into the screen. Never let a plate obscure game pixels.
  public func plate(_ key: String, _ plan: DeckPlan) -> (image: CGImage, frame: CGRect)? {
    guard let image = photos[key], let rect = plan.form.patches[key] else { return nil }
    let scale = plan.scale
    let frame = CGRect(x: rect[0] * scale, y: rect[1] * scale, width: rect[2] * scale, height: rect[3] * scale)
    guard let window = plan.window, window.intersects(frame) else { return (image, frame) }
    let limit: CGRect
    if frame.midX < window.minX {
      limit = CGRect(x: 0, y: 0, width: window.minX, height: plan.deck.height)
    } else if frame.midX > window.maxX {
      limit = CGRect(
        x: window.maxX, y: 0, width: plan.deck.width - window.maxX, height: plan.deck.height)
    } else {
      limit =
        frame.midY < window.midY
      ? CGRect(x: 0, y: 0, width: plan.deck.width, height: window.minY)
      : CGRect(x: 0, y: window.maxY, width: plan.deck.width, height: plan.deck.height - window.maxY)
    }
    let clipped = frame.intersection(limit)
    guard !clipped.isNull, !clipped.isEmpty else { return nil }
    let pixels = clipped.offsetBy(dx: -frame.minX, dy: -frame.minY).applying(
      CGAffineTransform(scaleX: CGFloat(image.width) / frame.width, y: CGFloat(image.height) / frame.height))
    guard let cropped = image.cropping(to: pixels) else { return nil }
    return (cropped, clipped)
  }

  /// A game without a 3D side has hardware without that key.
  public func close(_ plan: DeckPlan, flip: Bool) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    blank.isHidden = flip
    if !flip, let plate = plate("no-flip", plan) {
      blank.contents = plate.image
      blank.frame = plate.frame
    }
    CATransaction.commit()
  }

  /// Opens a form's photographs away from the main thread. They are decoded before they are handed over.
  public func load(_ plan: DeckPlan) {
    let skin = ControllerSkin.current
    guard requested?.name != plan.name || self.skin != skin else { return }
    requested = plan
    self.skin = skin
    blank.contents = nil
    glass.contents = nil
    shade.contents = nil
    let root = Self.folder
    let want = plan.name, names = ["rest"] + (plan.window == nil ? [] : ["glass", "shade"]) + plan.form.patches.keys
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      var found = [String: CGImage]()
      for n in names {
        let url = root.appendingPathComponent(want).appendingPathComponent(n + (["glass", "shade"].contains(n) ? ".png" : ".heic"))
        guard let image = UIImage(contentsOfFile: url.path),
          let cg = (image.preparingForDisplay() ?? image).cgImage else { continue }
        found[n] = url.pathExtension == "heic" ? skin.render(cg) : cg
      }
      DispatchQueue.main.async {
        guard let self, self.requested?.name == want, self.skin == skin else { return }
        guard let rest = found["rest"] else { self.failed?(); return }
        self.name = want
        self.photos = found
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        self.colorCase()
        for part in self.mould { part.contents = rest }
        self.glass.contents = found["glass"]
        self.shade.contents = found["shade"]
        CATransaction.commit()
        self.ready?()
      }
    }
  }
}

/// The cross. It tips toward the thumb, in eight directions, and a thumb may roll from one into the next.
public final class DeckCross: UIView {
  public var changed: ((SIMD2<Float>) -> Void)?
  private var finger: UITouch?
  private var way = -1, flat = true
  private let faces = (0..<8).map { _ in CALayer() }
  private let tap = UIImpactFeedbackGenerator(style: .light), roll = UISelectionFeedbackGenerator()
  private let rest = UIImpactFeedbackGenerator(style: .soft)
  static let names = ["right", "downright", "down", "downleft", "left", "upleft", "up", "upright"]

  public override init(frame: CGRect) {
    super.init(frame: frame)
    for f in faces {
      f.opacity = 0
      layer.addSublayer(f)
    }
    isAccessibilityElement = true
    accessibilityIdentifier = "Cross"
    accessibilityLabel = "Move"
    accessibilityTraits = .allowsDirectInteraction
  }
  public required init?(coder: NSCoder) { fatalError() }

  public func dress(_ shell: DeckShell, _ plan: DeckPlan) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    for (n, f) in zip(Self.names, faces) {
      let plate = shell.plate("pad-" + n, plan)
      f.contents = plate?.image
      f.frame = plate?.frame.offsetBy(dx: -frame.minX, dy: -frame.minY) ?? .zero
    }
    CATransaction.commit()
  }
  public func holds(_ p: CGPoint) -> Bool { hypot(p.x - center.x, p.y - center.y) < bounds.width / 2 }

  #if targetEnvironment(macCatalyst)
    /// The script's finger, for pictures without a hand.
    public func rehearse(_ p: CGPoint?) { if let p { aim(p) } else { release() } }
  #endif
  /// The middle keeps the direction that is held, so a thumb resting there does not flicker between two.
  private func aim(_ p: CGPoint) {
    let dx = p.x - bounds.midX, dy = p.y - bounds.midY, r = hypot(dx, dy)
    guard r > bounds.width * (way < 0 ? 0.06 : 0.035) else { return way < 0 ? () : turn(-1) }
    let a = atan2(dy, dx) / (.pi / 4)
    // Straight on is wider than across, and what is held gives way late.
    var next = way
    if way < 0 || abs(remainder(a - CGFloat(way), 8)) > 0.62 || way % 2 == 1 && abs(remainder(a - CGFloat(way), 8)) > 0.42 {
      let straight = (a / 2).rounded() * 2
      next = Int(abs(a - straight) < 0.62 ? straight : (a / 2).rounded(.down) * 2 + 1)
      next = ((next % 8) + 8) % 8
    }
    if next != way { turn(next) }
  }
  private func turn(_ next: Int) {
    let old = way
    way = next
    if next >= 0, next % 2 == 0 { flat = next % 4 == 0 }
    // Between two directions a game that knows only four stays with the one it came from.
    let a = Float(next) * .pi / 4, lean: SIMD2<Float> = next % 2 == 0 ? [1, 1] : flat ? [1.02, 0.98] : [0.98, 1.02]
    changed?(next < 0 ? .zero : SIMD2<Float>(cos(a), sin(a)) * lean)
    CATransaction.begin()
    CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
    CATransaction.setAnimationDuration(UIAccessibility.isReduceMotionEnabled ? 0 : next < 0 ? 0.09 : 0.04)
    for (i, f) in faces.enumerated() {
      f.zPosition = i == next ? 1 : 0
      f.opacity = i == next ? 1 : 0
    }
    CATransaction.commit()
    if next < 0 { rest.impactOccurred(intensity: 0.38) } else if old < 0 { tap.impactOccurred(intensity: 0.8) } else { roll.selectionChanged() }
  }
  public func release() {
    finger = nil
    if way >= 0 { turn(-1) } else { changed?(.zero) }
  }
  public override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
    guard finger == nil, let t = touches.first else { return }
    finger = t
    roll.prepare()
    aim(t.location(in: self))
  }
  public override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
    if let t = finger, touches.contains(t) { aim(t.location(in: self)) }
  }
  public override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
    if let t = finger, touches.contains(t) { release() }
  }
  public override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { touchesEnded(touches, with: event) }
}
