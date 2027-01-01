import AVFAudio
import QuartzCore
#if EMERALD_PACKAGE
  import CartridgeUI
#endif

/// The render callback only drains PCM. It never touches a running core.
@MainActor final class CartridgeAudio {
  #if EMERALD_PACKAGE
    private var recovery: GameAudioRecovery?
  #endif
  let clock = AudioSync()
  private let feet = FootAudio()
  private let engine = AVAudioEngine()
  init() {
    let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
    let source = AVAudioSourceNode(format: format) { [gate = clock.preroll, mixer = feet.mixer] _, _, count, raw in
      let buffers = UnsafeMutableAudioBufferListPointer(raw)
      guard buffers.count == 2,
        let left = buffers[0].mData, let right = buffers[1].mData
      else { return kAudio_ParamError }
      let l = left.assumingMemoryBound(to: Float.self)
      let r = right.assumingMemoryBound(to: Float.self)
      let prefix = gate.silence(requested: Int(count), at: CACurrentMediaTime())
      if prefix > 0 {
        l.update(repeating: 0, count: prefix)
        r.update(repeating: 0, count: prefix)
      }
      if prefix < Int(count) {
        gameAudio(l + prefix, r + prefix, count - UInt32(prefix))
        mixer.mix(l + prefix, r + prefix, Int(count) - prefix)
      }
      return noErr
    }
    engine.attach(source)
    engine.connect(source, to: engine.mainMixerNode, format: format)
  }
  func sample(_ game: Session) {
    if engine.isRunning { feet.sample(game) }
  }
  func start() {
    guard !engine.isRunning, !ProcessInfo.processInfo.arguments.contains("-UITest") else { return }
    do {
      #if EMERALD_PACKAGE
        recovery = GameAudioRecovery(engine)
        try GameAudioSession.activate()
      #endif
      try engine.start()
    } catch { NSLog("Audio unavailable %@", String(describing: error)) }
  }
  func pause() {
    #if EMERALD_PACKAGE
      recovery?.cancel()
      recovery = nil
    #endif
    engine.stop()
    feet.reset()
    clock.reset()
    gameClearAudio()
  }
}
