import Foundation

/// Simulator executable driving the production session and emulator core.
/// Arguments: storage, cartridge, then the steps to play in order.
@main enum SessionProbe {
  @MainActor static func main() {
    do { try run() } catch {
      FileHandle.standardError.write(Data("Session failed: \(error)\n".utf8))
      exit(1)
    }
  }

  @MainActor static func run() throws {
    let args = Array(CommandLine.arguments.dropFirst())
    let root = URL(fileURLWithPath: args[0], isDirectory: true)
    let library = Library(directory: root, adapters: [])
    let item = try library.add(URL(fileURLWithPath: args[1]))
    let session = try library.open(item, classic: true)
    for warning in session.warnings { print("warning", warning) }
    for step in args.dropFirst(2) {
      switch step {
      case "press":
        for key: Int32 in [1, 1, 1, 1, 0, 0, 0, 0] { session.step(key) }
      case "change":
        for key: Int32 in [2, 2, 2, 2, 0, 0, 0, 0] { session.step(key) }
      case "save": try session.save()
      case "close": try session.close()
      case "crash": _exit(0)
      default: for _ in 0..<(Int(step) ?? 0) { session.step(0) }
      }
    }
  }
}
