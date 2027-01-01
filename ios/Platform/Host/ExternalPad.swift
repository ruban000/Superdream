import GameController
import UIKit

/// Physical controllers and keyboards, as the key bits of the emulator core.
/// Input stops with the game, so the library never receives a held button.
@MainActor final class ExternalPad: NSObject {
  /// Latch a press even if its release arrives before the next frame.
  var pressed: ((Int32) -> Void)?
  private(set) var keys: Int32 = 0
  private var awake = false

  static func keys(_ pad: GCExtendedGamepad) -> Int32 {
    func held(_ buttons: GCControllerButtonInput?...) -> Bool {
      buttons.contains { $0?.isPressed == true }
    }
    let stick = pad.leftThumbstick
    var keys: Int32 = 0
    if held(pad.buttonA) { keys |= 1 }
    if held(pad.buttonB) { keys |= 2 }
    // Some controllers have no Options button.
    if held(pad.buttonOptions, pad.buttonY) { keys |= 4 }
    if held(pad.buttonMenu) { keys |= 8 }
    if held(pad.dpad.right) || stick.xAxis.value > 0.5 { keys |= 16 }
    if held(pad.dpad.left) || stick.xAxis.value < -0.5 { keys |= 32 }
    if held(pad.dpad.up) || stick.yAxis.value > 0.5 { keys |= 64 }
    if held(pad.dpad.down) || stick.yAxis.value < -0.5 { keys |= 128 }
    if held(pad.rightShoulder, pad.rightTrigger) { keys |= 256 }
    if held(pad.leftShoulder, pad.leftTrigger) { keys |= 512 }
    return keys
  }

  /// The same keys as mGBA on a computer.
  static let keyboard: [(GCKeyCode, Int32)] = [
    (.keyX, 1), (.keyZ, 2), (.deleteOrBackspace, 4), (.returnOrEnter, 8),
    (.rightArrow, 16), (.leftArrow, 32), (.upArrow, 64), (.downArrow, 128),
    (.keyS, 256), (.keyA, 512),
  ]

  /// A real D-pad can't press both ways at once, and games don't expect it.
  /// Touch, a controller and a keyboard together can.
  static func settle(_ keys: Int32) -> Int32 {
    var keys = keys
    for axis: Int32 in [48, 192] where keys & axis == axis { keys &= ~axis }
    return keys
  }

  func start() {
    let center = NotificationCenter.default
    for name: Notification.Name in [
      .GCControllerDidConnect, .GCControllerDidDisconnect, .GCKeyboardDidConnect,
      .GCKeyboardDidDisconnect,
    ] {
      center.addObserver(self, selector: #selector(attach), name: name, object: nil)
    }
    attach()
  }

  func stop() {
    NotificationCenter.default.removeObserver(self)
    for controller in GCController.controllers() {
      controller.extendedGamepad?.valueChangedHandler = nil
    }
    GCKeyboard.coalesced?.keyboardInput?.keyChangedHandler = nil
    keys = 0
    stayAwake(false)
  }

  @objc private func attach() {
    let pads = GCController.controllers().compactMap(\.extendedGamepad)
    for pad in pads {
      // Keep the system's gestures without losing these two buttons to them.
      pad.buttonMenu.preferredSystemGestureState = .alwaysReceive
      pad.buttonOptions?.preferredSystemGestureState = .alwaysReceive
      pad.valueChangedHandler = { [weak self] _, _ in
        MainActor.assumeIsolated { self?.sample() }
      }
    }
    GCKeyboard.coalesced?.keyboardInput?.keyChangedHandler = { [weak self] _, _, _, _ in
      MainActor.assumeIsolated { self?.sample() }
    }
    // A controller never touches the screen, which would otherwise dim and lock.
    stayAwake(!pads.isEmpty)
    sample()
  }

  /// Leave the setting alone when something else already keeps the screen on.
  private func stayAwake(_ wanted: Bool) {
    let app = UIApplication.shared
    guard wanted ? !app.isIdleTimerDisabled : awake else { return }
    app.isIdleTimerDisabled = wanted
    awake = wanted
  }

  private func sample() {
    var next: Int32 = 0
    for case let pad? in GCController.controllers().map(\.extendedGamepad) {
      next |= Self.keys(pad)
    }
    if let input = GCKeyboard.coalesced?.keyboardInput {
      for (code, bit) in Self.keyboard where input.button(forKeyCode: code)?.isPressed == true {
        next |= bit
      }
    }
    pressed?(next & ~keys)
    keys = next
  }
}
