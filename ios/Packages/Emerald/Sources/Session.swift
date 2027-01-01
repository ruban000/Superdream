import Foundation
import simd
#if EMERALD_PACKAGE
import CartridgeUI
import enum PlatformKit.QuickResume
#endif

typealias V2 = SIMD2<Float>
#if EMERALD_PACKAGE
var content: URL { EmeraldPackage.root }
#elseif targetEnvironment(macCatalyst)
let content = MacOptions.content
#else
let content = Bundle.main.bundleURL.appendingPathComponent("Private")
#endif
// Controller tapes, checkpoints and the user's cartridge are never artwork.
let fixtureRoot: URL = {
  #if DEBUG
    let args = ProcessInfo.processInfo.arguments
    if args.contains("-UITest"), let index = args.firstIndex(of: "-Fixtures"), index + 1 < args.count {
      return URL(fileURLWithPath: args[index + 1], isDirectory: true)
    }
  #endif
  #if EMERALD_PACKAGE
    return URL.applicationSupportDirectory.appendingPathComponent("Fixtures")
  #else
    return content
  #endif
}()
let directions: [(SIMD2<Int32>, Int32)] = [
  (.init(0, 1), 128), (.init(0, -1), 64), (.init(-1, 0), 32), (.init(1, 0), 16),
]

struct Pad {
  var keys: Int32 = 0, taps: Int32 = 0
  var stick = V2.zero
  var digital: Int32 {
    guard simd_length(stick) > 0.42 else { return 0 }
    return abs(stick.x) > abs(stick.y) ? (stick.x > 0 ? 16 : 32) : (stick.y > 0 ? 128 : 64)
  }
}

enum Presentation {
  case original
  case town(V2, [Int32: Pose])
}
protocol GameProfile: AnyObject {
  var presentation: Presentation { get }
  var areaName: String? { get }
  func sample()
  func tick(_ pad: Pad, original: Bool)
}
extension GameProfile {
  var areaName: String? { nil }
}
struct Enhancement {
  enum Pack { case littleroot }
  let pack: Pack
  let manifest: String
  let label: String
  let makeProfile: () -> GameProfile
}
extension Cartridge {
  #if !EMERALD_PACKAGE
    var slot: String { rescuePreview ? "route101" : study ? "study" : digest }
  #endif
  var enhancement: Enhancement? {
    guard let entry = Profiles.registry[digest],
      FileManager.default.fileExists(atPath: content.appendingPathComponent(entry.manifest).path)
    else { return nil }
    return entry
  }
}
enum Profiles {
  #if !EMERALD_PACKAGE
  static func previewTitle(_ game: Cartridge) -> String {
    game.rescuePreview ? "Route 101" : game.study ? "Littleroot" : game.title
  }
  static func previewSubtitle(_ game: Cartridge) -> String {
    game.rescuePreview ? "Route 101 · Practice" : "3D preview · Separate save"
  }
  static func previews() -> [Cartridge] {
    let fm = FileManager.default
    var games = [Cartridge]()
    let rom = fixtureRoot.appendingPathComponent("emerald.gba")
    if let data = try? Data(contentsOf: rom, options: .mappedIfSafe),
      Library.identify(data) == Profiles.emerald
    {
      if fm.fileExists(atPath: fixtureRoot.appendingPathComponent("spawn.state").path) {
        games.append(
          Cartridge(url: rom, digest: Profiles.emerald, title: "Littleroot Town", study: true))
      }
      games.append(Cartridge(url: rom, digest: Profiles.emerald, title: "Emerald"))
      if fm.fileExists(atPath: fixtureRoot.appendingPathComponent("rescue.state").path),
        fm.fileExists(atPath: content.appendingPathComponent("rescue/scene.json").path)
      {
        games.append(
          Cartridge(
            url: rom, digest: Profiles.emerald, title: "First battle", study: true,
            rescuePreview: true))
      }
    }
    return games
  }
  #endif
  static let emerald = "f3ae088181bf583e55daf962a92bb46f4f1d07b7"
  static let registry: [String: Enhancement] = [
    emerald: Enhancement(
      pack: .littleroot, manifest: "scene.json",
      label: "Enhanced", makeProfile: { EmeraldProfile() })
  ]
}
final class Session {
  #if DEBUG
    private var journey: Journey?
    private var trace: JourneyTrace?
  #endif
  var pad = Pad()
  var original = false {
    didSet { dialogue.reset(); opening.reset(); clock.reset(); panels.reset(); pair.reset() }
  }
  let panels = EmeraldPanels()
  let pair = PairedBattle()
  var pairScreen = CGRect.zero
  var pairStage = CGRect.zero
  var pairFailed = Set<URL>()
  private(set) var pairLooks = [Int32: SpeciesAppearance]()
  var pairCamera: PairedBattle.Camera? {
    guard !original, pair.rendersBattle, !pairStage.isEmpty else { return nil }
    return pair.camera(in: pairStage, viewport: pairScreen)
  }
  let opening = OpeningSession { content }
  let clock = BedroomClock()
  let dialogue = DialogueSession()
  private(set) var profile: GameProfile?
  private(set) var cartridge: Cartridge
  private(set) var rate = 59.7275
  // Presentation belongs to the game. A cold pipeline may delay its
  // display, but must never change that choice to the cartridge picture.
  var drawable: (() -> Bool)?
  var pending: Bool {
    let blocked = !original && drawable?() == false && field
    #if DEBUG
      trace?.observeReadiness(blocked: blocked)
    #endif
    return blocked
  }
  var presentation: Presentation {
    if original { return .original }
    if pair.active {
      guard pair.rendersBattle else { return .original }
      let poses = Dictionary(uniqueKeysWithValues: pair.instances.map { instance in
        let slot = Int32(12000 + instance.id)
        var pose = instance.pose
        pose.scale *= pairLooks[slot]?.pack.pairScale ?? 1
        return (slot, pose)
      })
      return .town(V2(10, 15), poses)
    }
    return profile?.presentation ?? .original
  }
  var field: Bool {
    if original { return false }
    // Rendering a battle creates a pose dictionary. Visibility checks
    // should not build one on every display tick and every HUD query.
    if pair.active { return pair.rendersBattle }
    guard case .town = profile?.presentation else { return false }
    return true
  }

  // One decision for the renderer and the replay. A decoded menu may
  // cover a scene. It never grants access to the cartridge framebuffer.
  var usesClassicVideo: Bool { original || profile == nil }

  // Recognized title art stays on the handheld through character creation.
  // Live play, including all in-game keyboards, keeps its own presentation.
  var playingOpening: Bool {
    !original && opening.originalArt && !field && !pair.active && !panels.visible
  }

  var hasMenuPage: Bool {
    dialogue.bag.page != nil || dialogue.market.page != nil
      || (dialogue.book.catalog != nil && dialogue.book.state != nil)
      || dialogue.storage.page != nil || dialogue.trainerCard.page != nil
      || dialogue.party.page != nil || dialogue.tactics.page != nil || dialogue.summary.page != nil
  }

  private var hasEnhancedPage: Bool {
    !usesClassicVideo
      && (pair.active || panels.visible || opening.visible || clock.state != nil || hasMenuPage)
  }

  // Leave these frames unclaimed in the replay so the audit catches
  // missing handlers even if the player never sees an original pixel.
  var awaitingPresentation: Bool { !usesClassicVideo && !hasEnhancedPage && !field }
  private var size = 0
  private var resume: URL!
  enum Failure: Error { case boot, checkpoint }
  init(_ item: Cartridge, enhancement: Enhancement?) throws {
    cartridge = item
    let fm = FileManager.default
    let dir = Library.directory
    let slot = item.slot
    let save = dir.appendingPathComponent(slot + ".sav")
    resume = dir.appendingPathComponent(slot + "-v1.state")
    #if EMERALD_PACKAGE
      let restore = try !item.rescuePreview && QuickResume.candidate(resume, battery: save)
    #else
      let restore = fm.fileExists(atPath: resume.path)
    #endif
    size = Int(gameBoot(item.url.path, save.path))
    guard size > 0 else { throw Failure.boot }
    do {
      if item.rescuePreview {
        try load(fixtureRoot.appendingPathComponent("rescue.state"))
      } else if restore {
        do { try load(resume) }
        catch Failure.checkpoint {
          guard Int(gameBoot(item.url.path, save.path)) == size else { throw Failure.boot }
        }
      } else if item.study {
        var start = "spawn"
        #if DEBUG
          let args = ProcessInfo.processInfo.arguments
          if args.contains("-UITest") {
            for name in [
              "pairAction", "pairTarget", "pairSecond",
              "meet", "rescue", "choice", "battle277", "battle280", "battle283",
              "dialogue", "dialogueRoute", "dialogueLab",
            ]
            where args.contains("-" + name) {
              start = name
            }
          }
        #endif
        #if DEBUG
          journey = try Journey.requested()
          if let journey {
            if let checkpoint = journey.start { try load(checkpoint) }
            if journey.enabled { trace = JourneyTrace(stateSize: size) }
          } else {
            try load(fixtureRoot.appendingPathComponent(start + ".state"))
          }
        #else
          try load(fixtureRoot.appendingPathComponent(start + ".state"))
        #endif
      }
    } catch {
      gameClose()
      throw error
    }
    rate = gameRate()
    profile = enhancement?.makeProfile()
    #if DEBUG
      if journey?.enabled != true { gameStep(0) }
    #else
      gameStep(0)
    #endif
    profile?.sample()
    if profile is EmeraldProfile { opening.sample(); clock.sample() }
  }
  private func load(_ url: URL) throws {
    let data = try Data(contentsOf: url)
    guard data.withUnsafeBytes({ gameRestore($0.baseAddress, data.count) }) else {
      throw Failure.checkpoint
    }
  }
  func suspend() throws {
    pad = Pad()
    dialogue.reset()
    clock.reset()
    panels.reset()
    pair.reset()
    if cartridge.rescuePreview { return }
    var data = Data(count: size)
    guard data.withUnsafeMutableBytes({ gameSave($0.baseAddress) }) else {
      throw Failure.checkpoint
    }
    #if EMERALD_PACKAGE
      let battery = Library.directory.appendingPathComponent(cartridge.slot + ".sav")
      try QuickResume.write(data, to: resume, battery: battery)
    #else
      try data.write(to: resume, options: .atomic)
    #endif
  }
  private func advance(_ profile: GameProfile) {
    if !original && pair.active {
      profile.tick(pair.input(pad), original: false)
    } else if !original, let key = clock.input(pad) {
      gameStep(key)
      profile.sample()
    } else {
      let keys = panels.visible && !original ? panels.input(pad) : opening.input(dialogue.input(pad))
      profile.tick(keys, original: original)
    }
  }
  private func samplePair(_ profile: GameProfile) -> Bool {
    guard !original, !pairStage.isEmpty, let field = profile as? EmeraldProfile,
      field.encounter.available, !field.encounter.inBattle,
      pair.sample(available: Duel.installed.contains) else {
      if pair.active { pair.reset() }
      return false
    }
    if !pair.rendersBattle {
      // Keep the same team cards under the selection and its actions.
      // Keep the paired choices until the full roster is available.
      dialogue.party.sample()
      if dialogue.party.page == nil { return true }
      pair.reset()
      return false
    }
    for fighter in pair.fighters where !fighter.live.absent {
      let mon = fighter.live.mon
      let slot = Int32(12000 + fighter.id)
      if Duel.builtIn.contains(fighter.species),
        !SpeciesAppearance.isShiny(personality: mon.personality, trainerID: mon.trainerID) {
        pairLooks.removeValue(forKey: slot)
        continue
      }
      guard let look = Duel.catalog?.lookup(fighter.live),
        !pairFailed.contains(look.directory) else {
        pair.reset()
        return false
      }
      pairLooks[slot] = look
    }
    return true
  }
  private func sampleOverlays(_ profile: GameProfile) {
    if samplePair(profile) {
      dialogue.reset()
      if panels.visible { panels.reset() }
      return
    }
    if profile is EmeraldProfile && !original { opening.sample(); clock.sample(); panels.sample() }
    if profile is EmeraldProfile && !original && !panels.visible &&
      (field || partyMenuVisible() || bagMenuVisible() || partyBattleCommands() || partySummaryVisible()
        || marketMenuVisible() || trainerCardVisible() || indexBookVisible() || storageVisible()) {
      dialogue.sample(fishing: (profile as? EmeraldProfile)?.fishing?.page)
    } else {
      dialogue.reset()
    }
  }
  func tick() {
    defer { pad.taps = 0 }
    if let profile {
      #if DEBUG
        if let journey, journey.enabled {
          // Fast replay may process sixty core frames per display tick.
          // Count only live, decoded pages, regardless of display refresh.
          journey.tick(
            profile, trace: trace?.record, waiting: { self.pending }, showingStage: { self.field },
            hasOverlay: {
              sampleOverlays(profile)
              return hasEnhancedPage
            })
          // Journey already sampled each emulated frame, including the
          // last one. A second pass here advances animated panels twice.
          return
        }
      #endif
      advance(profile)
      sampleOverlays(profile)
    } else {
      let x = pad.stick.x
      let y = pad.stick.y
      var keys = pad.keys | pad.taps
      if abs(x) > 0.38 { keys |= x > 0 ? 16 : 32 }
      if abs(y) > 0.38 { keys |= y > 0 ? 128 : 64 }
      gameStep(keys)
    }
  }
}
