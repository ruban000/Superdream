import CryptoKit
import Foundation

/// Host executable exercising the downloader compiled into superdream. The
/// catalog is signed with a throwaway key and every request stays in process.
private final class Server: URLProtocol, @unchecked Sendable {
  nonisolated(unsafe) static var files = [String: Data]()
  /// What happens to each successive request for a file. Serve it once these run out.
  nonisolated(unsafe) static var faults = [String: [String]]()
  private static let lock = NSLock()

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func stopLoading() {}

  override func startLoading() {
    guard let url = request.url, let client else { return }
    let name = url.lastPathComponent
    let (file, fault) = Self.lock.withLock { () -> (Data?, String?) in
      print("GET", name)
      let fault = Self.faults[name]?.first
      if fault != nil { Self.faults[name]?.removeFirst() }
      return (Self.files[name], fault)
    }
    let status = file == nil ? 404 : fault == "busy" ? 503 : 200
    var body = file ?? Data()
    if fault == "corrupt" { body[body.count / 2] ^= 1 }
    client.urlProtocol(
      self,
      didReceive: HTTPURLResponse(
        url: url, statusCode: status, httpVersion: "HTTP/1.1",
        headerFields: ["Content-Length": String(body.count)])!,
      cacheStoragePolicy: .notAllowed)
    if fault == "drop" {
      client.urlProtocol(self, didLoad: body.prefix(body.count / 2))
      client.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
    } else {
      client.urlProtocol(self, didLoad: body)
      client.urlProtocolDidFinishLoading(self)
    }
  }
}

@main enum PackDownloadProbe {
  static func main() async {
    setvbuf(stdout, nil, _IOLBF, 0)
    do { try await run() } catch {
      FileHandle.standardError.write(Data("Download failed: \(error)\n".utf8))
      exit(1)
    }
  }

  // support, temporary, revision, folder of served files, faults as JSON, mode
  static func run() async throws {
    let args = Array(CommandLine.arguments.dropFirst())
    let store = ContentStore(storage: URL(fileURLWithPath: args[0], isDirectory: true))
    let temporary = URL(fileURLWithPath: args[1], isDirectory: true)
    let revision = args[2]
    let served = URL(fileURLWithPath: args[3], isDirectory: true)
    for name in try FileManager.default.contentsOfDirectory(atPath: served.path) {
      Server.files[name] = try Data(contentsOf: served.appendingPathComponent(name))
    }
    let key = Curve25519.Signing.PrivateKey()
    Server.files["packs.json.sig"] = try key.signature(for: Server.files["packs.json"]!)
    Server.faults = try JSONDecoder().decode([String: [String]].self, from: Data(args[4].utf8))

    guard
      let pack = try await PackCatalog.lookup(
        for: revision, key: key.publicKey.rawRepresentation, protocolClass: Server.self)
    else { throw ContentStore.Failure.missing }
    let wait: Duration = args[5] == "cancel" ? .seconds(600) : .milliseconds(1)
    let job = Task {
      try await pack.install(
        in: store, for: revision, directory: temporary, protocolClass: Server.self,
        retryDelays: PackDownload.retryDelays.map { _ in wait }
      ) { root in
        guard InstalledContent.digest(root.lastPathComponent) else {
          throw ContentStore.Failure.invalid
        }
      }
    }
    if args[5] == "cancel" {
      try await Task.sleep(for: .seconds(1))
      job.cancel()
    }
    print("installed", try await job.value.lastPathComponent)
  }
}
