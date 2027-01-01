import CryptoKit
import Foundation

/// A manual check can offer an install, but may never start one. Treat an
/// inactive base and an unreadable installation as existing user choices.
enum PackRequest: Equatable, Sendable {
  case manual, check, firstInstall

  static let automaticByDefault = true
  static func onOpen(imported: Bool, hasInstallation: Bool, running: Bool,
                     downloadOnImport: Bool = automaticByDefault, checkOnOpen: Bool) -> Self? {
    if imported && downloadOnImport && !hasInstallation && !running { return .firstInstall }
    return checkOnOpen ? .check : nil
  }
}

/// Fetch the same small index for every cartridge. Revision matching is local.
/// Only signed, versioned releases in this repository can introduce new pins.
enum PackCatalog {
  static let releases = "https://github.com/achimala/superdream/releases/"
  private static let publisher = Data(base64Encoded: "wfqyA51vOWW5LnkB0OGNvDVgFoyLHmTCBrcvsbt3gk0=")!

  private struct Index: Decodable {
    let version: Int
    let packs: [String: Release]
  }

  fileprivate struct Release: Decodable {
    let generation, sha256: String
    let bytes: Int64
    let parts: [PackDownload.Part]
    let rights: ContentStore.Rights
    let graphicsVersion: Int?
    let minimumApp: String?
    let format: Int?
  }

  enum Failure: LocalizedError {
    case unavailable, untrusted, incompatible
    var errorDescription: String? {
      switch self {
      case .unavailable: return "Public downloads aren’t available yet. Import a pack from Files or play in Classic."
      case .untrusted: return "Couldn’t verify the pack list. No graphics were changed."
      case .incompatible: return "This pack list needs a newer version of the app."
      }
    }
  }

  static func lookup(for revision: String, key: Data = publisher,
                     protocolClass: URLProtocol.Type? = nil, automatic: Bool = false) async throws -> PackDownload? {
    guard InstalledContent.digest(revision, length: 40) else { throw ContentStore.Failure.revision }
    let endpoint = releases + "download/graphics/packs.json"
    let index = Transport(limit: 256 * 1024, exact: false, github: true, automatic: automatic)
    try await index.download(URL(string: endpoint)!, protocolClass: protocolClass)
    let signature = Transport(limit: 64, github: true, automatic: automatic)
    try await signature.download(URL(string: endpoint + ".sig")!, protocolClass: protocolClass)
    try Task.checkCancellation()
    let publicKey = try Curve25519.Signing.PublicKey(rawRepresentation: key)
    guard publicKey.isValidSignature(signature.payload, for: index.payload),
      let catalog = try? JSONDecoder().decode(Index.self, from: index.payload)
    else { throw Failure.untrusted }
    guard catalog.version == 1 || catalog.version == 2 else { throw Failure.incompatible }
    guard let release = catalog.packs[revision] else { return nil }
    return try PackDownload(release, version: catalog.version)
  }
}

/// Once per day while the app runs. Only the signed offer leaves GitHub.
/// The current session continues to use its original immutable directory.
enum GraphicsUpdates {
  static let preference = "updateGraphicsOnWiFi"
  static var enabled: Bool { UserDefaults.standard.object(forKey: preference) as? Bool ?? true }
  static func message(_ revision: String) -> String { "graphicsAttention." + revision }

  static func prepare(
    _ revision: String, store: ContentStore,
    validate: @Sendable (URL) throws -> Void
  ) async {
    let prefs = UserDefaults.standard
    let key = "graphicsCheck." + revision
    let now = Date().timeIntervalSince1970
    guard enabled, let current = try? store.status(for: revision), !current.isDisabled,
      now - prefs.double(forKey: key) >= 86400
    else { return }
    prefs.set(now, forKey: key)
    let conflict = "graphicsConflict." + revision
    var candidate: String?
    do {
      guard let pack = try await PackCatalog.lookup(for: revision, automatic: true),
        let generation = pack.generation
      else { return }
      let last = "graphicsSeen." + revision
      if generation == current.base {
        prefs.set(max(prefs.integer(forKey: last), pack.graphicsVersion), forKey: last)
        prefs.removeObject(forKey: message(revision))
        return
      }
      candidate = current.generation + "." + generation
      guard prefs.string(forKey: conflict) != candidate, enabled,
        pack.graphicsVersion > max(current.graphicsVersion, prefs.integer(forKey: last))
      else { return }
      _ = try await pack.install(
        in: store, for: revision, directory: FileManager.default.temporaryDirectory,
        protocolClass: nil, automatic: true, deferUpdate: true, validate: validate)
      prefs.removeObject(forKey: message(revision))
    } catch ContentStore.Failure.conflict {
      prefs.set(candidate, forKey: conflict)
      prefs.set(ContentStore.Failure.conflict.localizedDescription, forKey: message(revision))
    } catch PackCatalog.Failure.incompatible {
      prefs.set("Update superdream to use the latest graphics.", forKey: message(revision))
    } catch {
      // Offline and interrupted transfers are retried on a later launch.
    }
  }
}

/// A build can still pin a single archive instead of using release discovery.
public struct PackDownload: Sendable {
  fileprivate struct Part: Decodable, Sendable {
    let url, sha256: String
    let bytes: Int64
    let decodedBytes: Int64?

    /// Version 2 parts are authenticated before any decompression. Each frame is
    /// at most 4 MiB, and its exact output length comes from the signed catalog.
    func expand(_ file: URL, write: (Data) throws -> Void) throws {
      guard let decodedBytes else { throw ContentStore.Failure.invalid }
      let input = try FileHandle(forReadingFrom: file)
      defer { try? input.close() }
      var remaining = Int(decodedBytes)
      while remaining > 0 {
        try Task.checkCancellation()
        let expected = min(4 << 20, remaining)
        guard let header = try input.read(upToCount: 5), header.count == 5 else {
          throw ContentStore.Failure.damaged
        }
        let mode = Int(header[0])
        let length = Int(
          header.withUnsafeBytes {
            UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 1, as: UInt32.self))
          })
        guard (1...expected).contains(length), mode == 0 || mode == 1 || mode == 20,
          let frame = try input.read(upToCount: length), frame.count == length
        else {
          throw ContentStore.Failure.damaged
        }
        let block: Data
        do { block = try CompactAsset.frame(frame, mode: mode, expected: expected) } catch {
          throw ContentStore.Failure.damaged
        }
        try write(block)
        remaining -= expected
      }
      guard try input.offset() == UInt64(bytes) else { throw ContentStore.Failure.damaged }
    }

    func endpoint(github: Bool) throws -> URL {
      guard InstalledContent.digest(sha256), url.utf8.count <= 2048,
        let endpoint = URL(string: url, encodingInvalidCharacters: false), Transport.allowed(endpoint),
        endpoint.query == nil, !endpoint.pathComponents.contains(where: { $0 == "." || $0 == ".." }),
        url.range(of: #"\Ahttps://[a-zA-Z0-9.-]+(?:/[a-zA-Z0-9_.~-]+)+\z"#,
                  options: .regularExpression) != nil else { throw ContentStore.Failure.invalid }
      if github {
        let prefix = PackCatalog.releases + "download/"
        guard url.hasPrefix(prefix), url.dropFirst(prefix.count).split(separator: "/").count == 2,
          (1...2_147_483_647).contains(bytes) else { throw PackCatalog.Failure.untrusted }
      }
      return endpoint
    }
  }

  /// Locking the phone, changing networks or a busy server ends one request.
  /// Wait and fetch only that part again. Every attempt keeps the same network
  /// policy and checks. Data that fails verification is never requested twice.
  static let retryDelays: [Duration] = [.seconds(1), .seconds(2), .seconds(4), .seconds(8)]

  private static func canRetry(_ error: Error) -> Bool {
    switch (error as? URLError)?.code {
    case .networkConnectionLost, .notConnectedToInternet, .timedOut, .cannotConnectToHost,
      .cannotFindHost, .dnsLookupFailed, .badServerResponse: true
    default: false
    }
  }

  let graphicsVersion: Int
  private let parts: [Part]
  private let rights: ContentStore.Rights?
  let generation: String?
  let sha256: String
  let bytes: Int64
  var transferBytes: Int64 { parts.reduce(0) { $0 + $1.bytes } }
  // One verified part at a time plus room for filesystem allocation and the index.
  var spaceBytes: Int64 {
    bytes + (parts.first?.decodedBytes == nil ? bytes : (parts.map(\.bytes).max() ?? 0))
      + (64 << 20)
  }
  var url: String { parts.count == 1 ? parts[0].url : "" }

  public init(url: String, sha256: String, bytes: Int64) {
    graphicsVersion = 0
    self.parts = [Part(url: url, sha256: sha256, bytes: bytes, decodedBytes: nil)]
    self.generation = nil
    self.rights = nil
    self.sha256 = sha256
    self.bytes = bytes
  }

  fileprivate init(_ release: PackCatalog.Release, version: Int) throws {
    graphicsVersion = release.graphicsVersion ?? 0
    guard (release.format ?? 1) == 1, (0...Int(Int32.max)).contains(graphicsVersion) else {
      throw PackCatalog.Failure.incompatible
    }
    if let minimum = release.minimumApp {
      let app =
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
      guard
        minimum.range(of: #"\A[0-9]{1,6}\.[0-9]{1,6}\.[0-9]{1,6}\z"#, options: .regularExpression)
          != nil,
        app.compare(minimum, options: .numeric) != .orderedAscending
      else { throw PackCatalog.Failure.incompatible }
    }
    rights = release.rights
    parts = release.parts
    generation = release.generation
    sha256 = release.sha256
    bytes = release.bytes
    guard InstalledContent.digest(release.generation), InstalledContent.digest(sha256),
      (1...32).contains(parts.count), Set(parts.map(\.url)).count == parts.count,
      (1...8_589_934_592).contains(bytes) else { throw PackCatalog.Failure.untrusted }
    var total: Int64 = 0
    for part in parts {
      _ = try part.endpoint(github: true)
      guard (part.decodedBytes != nil) == (version == 2) else {
        throw PackCatalog.Failure.untrusted
      }
      let expanded = part.decodedBytes ?? part.bytes
      guard (1...2_147_483_647).contains(expanded),
        part.bytes <= expanded + 5 * ((expanded + 4_194_303) / 4_194_304)
      else { throw PackCatalog.Failure.untrusted }
      total += expanded
    }
    guard total == bytes else { throw PackCatalog.Failure.untrusted }
  }

  func install(in store: ContentStore, for revision: String, automatic: Bool = false,
               progress: @escaping @Sendable (Int64) -> Void = { _ in },
               validate: (URL) throws -> Void) async throws -> URL {
    try await install(in: store, for: revision, directory: FileManager.default.temporaryDirectory,
                      protocolClass: nil, automatic: automatic, progress: progress, validate: validate)
  }

  // Tests substitute an in-process URLProtocol and isolated temporary directory.
  func install(in store: ContentStore, for revision: String, directory: URL,
               protocolClass: URLProtocol.Type?, automatic: Bool = false,
    deferUpdate: Bool = false, retryDelays: [Duration] = PackDownload.retryDelays,
               progress: @escaping @Sendable (Int64) -> Void = { _ in },
               validate: (URL) throws -> Void) async throws -> URL {
    try Task.checkCancellation()
    guard InstalledContent.digest(revision, length: 40), InstalledContent.digest(sha256),
      (1...8_589_934_592).contains(bytes) else { throw ContentStore.Failure.invalid }
    let current = try store.status(for: revision)
    let isUpdate =
      current != nil && generation != nil && current?.base != generation && graphicsVersion > 0
    if deferUpdate {
      guard automatic, isUpdate, let current, !current.isDisabled,
        graphicsVersion > current.graphicsVersion
      else { throw ContentStore.Failure.alreadyInstalled }
    }
    if automatic {
      guard generation != nil, current == nil || deferUpdate else {
        throw ContentStore.Failure.alreadyInstalled
      }
      let capacity = try directory.resourceValues(forKeys: [.volumeAvailableCapacityKey])
      guard let available = capacity.volumeAvailableCapacity, Int64(available) >= spaceBytes
      else { throw CocoaError(.fileWriteOutOfSpace) }
    }
    if let generation, let status = current,
      status.hasOverlay && status.base != generation && !isUpdate
    {
      throw ContentStore.Failure.conflict
    }
    let target: ContentStore
    if let current, isUpdate {
      target = store.updating(.init(from: current, deferred: deferUpdate, version: graphicsVersion))
    } else {
      target = store.installing(version: graphicsVersion)
    }

    let temporary = directory.appendingPathComponent(
      "superdream-" + UUID().uuidString, isDirectory: true)
    let fm = FileManager.default
    try fm.createDirectory(at: temporary, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: temporary) }
    let archive = temporary.appendingPathComponent("base.prismpack")
    let incoming: ContentStore.IncomingBase?
    var output: FileHandle?
    if parts.first?.decodedBytes != nil {
      guard let generation, let rights else { throw ContentStore.Failure.invalid }
      incoming = ContentStore.IncomingBase(
        folder: temporary.appendingPathComponent("files", isDirectory: true),
        revision: revision, generation: generation, rights: rights, length: bytes, digest: sha256)
    } else {
      incoming = nil
      guard fm.createFile(atPath: archive.path, contents: nil) else {
        throw CocoaError(.fileWriteUnknown)
      }
      output = try FileHandle(forWritingTo: archive)
    }
    do {
      var offset: Int64 = 0
      for part in parts {
        try Task.checkCancellation()
        let github = generation != nil
        let endpoint = try part.endpoint(github: github)
        let file = temporary.appendingPathComponent("transfer")
        for attempt in 0... {
          let handle: FileHandle
          if let output {
            // Drop whatever an interrupted attempt appended.
            try output.truncate(atOffset: UInt64(offset))
            handle = output
          } else {
            guard fm.createFile(atPath: file.path, contents: nil) else {
              throw CocoaError(.fileWriteUnknown)
            }
            handle = try FileHandle(forWritingTo: file)
          }
          defer { if output == nil { try? handle.close() } }
          let transfer = Transport(
            output: handle, limit: part.bytes, github: github, automatic: automatic,
            pin: github ? part.sha256 : nil
          ) { [offset] received in
            progress(offset + received)
          }
          do {
            try await transfer.download(endpoint, protocolClass: protocolClass)
            break
          } catch {
            guard attempt < retryDelays.count, Self.canRetry(error) else { throw error }
            try await Task.sleep(for: retryDelays[attempt])
          }
        }
        if let incoming {
          try part.expand(file, write: incoming.append)
          try fm.removeItem(at: file)
        }
        offset += part.bytes
      }
      try output?.close()
    } catch {
      try? output?.close()
      try Task.checkCancellation()
      throw error
    }
    if let incoming {
      return try incoming.finish(in: target, automatic: automatic, validate: validate)
    }
    try Task.checkCancellation()
    let info = try ContentStore.inspect(archive)
    guard info.bytes == bytes, info.kind == .base,
      generation == nil || info.generation == generation else { throw ContentStore.Failure.damaged }
    // ContentStore checks the whole archive digest and validates the package before activation.
    return try target.install(
      archive, for: revision, expectedSHA256: sha256,
      download: true, expectedRights: rights, firstInstallOnly: automatic && !deferUpdate,
      validate: validate)
  }
}

/// A serial delegate streams data directly to disk. A URLSession download task can
/// already have written an oversized body when it reports its first progress event.
private final class Transport: NSObject, URLSessionDataDelegate, @unchecked Sendable {
  private let output: FileHandle?
  private let limit: Int64
  private let github, exact, automatic: Bool
  private let pin: String?
  private let progress: @Sendable (Int64) -> Void
  private(set) var payload = Data() // Only bounded index/signature requests have no output file.
  private var digest = SHA256()
  private var lastProgress = ContinuousClock.now
  private let lock = NSLock()
  private var completion: CheckedContinuation<Void, Error>?

  // Accessed only by the session's serial delegate queue.
  private var accepted = false
  private var received: Int64 = 0
  private var redirects = 0
  private var failure: Error?

  init(output: FileHandle? = nil, limit: Int64, exact: Bool = true, github: Bool,
       automatic: Bool = false, pin: String? = nil, progress: @escaping @Sendable (Int64) -> Void = { _ in }) {
    self.automatic = automatic
    self.output = output
    self.limit = limit
    self.exact = exact
    self.github = github
    self.pin = pin
    self.progress = progress
  }

  private func accepts(_ url: URL) -> Bool {
    guard Self.allowed(url) else { return false }
    return !github || ["github.com", "release-assets.githubusercontent.com", "objects.githubusercontent.com"]
      .contains(url.host?.lowercased() ?? "")
  }

  private func validLength(_ count: Int64) -> Bool {
    exact ? count == limit : (1...limit).contains(count)
  }

  static func allowed(_ url: URL) -> Bool {
    guard url.scheme == "https", url.user == nil, url.password == nil, url.fragment == nil,
      url.port == nil || url.port == 443, let host = url.host, host.utf8.count <= 253 else { return false }
    let labels = host.split(separator: ".", omittingEmptySubsequences: false)
    return labels.count >= 2 && labels.last?.first?.isLetter == true && labels.allSatisfy {
      $0.range(of: #"\A[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?\z"#, options: .regularExpression) != nil
    }
  }

  private func request(_ url: URL) -> URLRequest {
    var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
    if automatic {
      request.allowsCellularAccess = false
      request.allowsExpensiveNetworkAccess = false
      request.allowsConstrainedNetworkAccess = false
    }
    request.httpShouldHandleCookies = false
    request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
    return request
  }

  func download(_ endpoint: URL, protocolClass: URLProtocol.Type?) async throws {
    let config = URLSessionConfiguration.ephemeral
    config.urlCredentialStorage = nil
    config.httpCookieStorage = nil
    config.httpCookieAcceptPolicy = .never
    config.httpShouldSetCookies = false
    if automatic {
      config.allowsCellularAccess = false
      config.allowsExpensiveNetworkAccess = false
      config.allowsConstrainedNetworkAccess = false
    }
    config.urlCache = nil
    config.timeoutIntervalForResource = output == nil ? 20 : 7200
    if let protocolClass { config.protocolClasses = [protocolClass] }
    let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    let task = session.dataTask(with: request(endpoint))
    // Cancellation waits for the delegate's terminal callback before closing the file.
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { (result: CheckedContinuation<Void, Error>) in
        lock.withLock {
          if Task.isCancelled {
            result.resume(throwing: CancellationError())
          } else {
            completion = result
            task.resume()
          }
        }
      }
    } onCancel: {
      self.lock.withLock {
        if self.completion != nil { task.cancel() }
      }
    }
  }

  func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                  completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
    let server = challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
    completionHandler(server ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                  completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
    urlSession(session, didReceive: challenge, completionHandler: completionHandler)
  }

  func urlSession(_ session: URLSession, task: URLSessionTask,
                  willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                  completionHandler: @escaping (URLRequest?) -> Void) {
    guard let url = request.url, accepts(url), redirects < 4 else {
      failure = ContentStore.Failure.invalid
      task.cancel()
      completionHandler(nil)
      return
    }
    redirects += 1
    // A release host can redirect to a signed CDN URL. Forward no headers or body.
    completionHandler(self.request(url))
  }

  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                  didReceive response: URLResponse,
                  completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
    if output == nil, (response as? HTTPURLResponse)?.statusCode == 404 {
      failure = PackCatalog.Failure.unavailable
    }
    if let status = (response as? HTTPURLResponse)?.statusCode, (500...599).contains(status) {
      failure = URLError(.badServerResponse)
    }
    guard !accepted, failure == nil, let http = response as? HTTPURLResponse, http.statusCode == 200,
      let url = http.url, accepts(url),
      (http.value(forHTTPHeaderField: "Content-Encoding") ?? "identity").lowercased() == "identity",
      http.value(forHTTPHeaderField: "Content-Range") == nil,
      http.value(forHTTPHeaderField: "Content-Length").map({ Int64($0).map(validLength) == true }) ?? true,
      http.expectedContentLength == NSURLSessionTransferSizeUnknown || validLength(http.expectedContentLength)
    else {
      failure = failure ?? ContentStore.Failure.damaged
      dataTask.cancel()
      completionHandler(.cancel)
      return
    }
    accepted = true
    completionHandler(.allow)
  }

  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
    guard failure == nil else { return }
    guard accepted, Int64(data.count) <= limit - received else {
      failure = ContentStore.Failure.damaged
      dataTask.cancel()
      return
    }
    do {
      if let output { try output.write(contentsOf: data) }
      else { payload.append(data) }
      if pin != nil { digest.update(data: data) }
      received += Int64(data.count)
      if received == limit || lastProgress.duration(to: .now) >= .milliseconds(150) {
        progress(received)
        lastProgress = .now
      }
    } catch {
      failure = error
      dataTask.cancel()
    }
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    let result = lock.withLock {
      defer { completion = nil }
      return completion
    }
    if let error = failure ?? error { result?.resume(throwing: error) }
    else if !accepted || !validLength(received) { result?.resume(throwing: ContentStore.Failure.damaged) }
    else if let pin, digest.finalize().map({ String(format: "%02x", $0) }).joined() != pin {
      result?.resume(throwing: ContentStore.Failure.damaged)
    }
    else { result?.resume() }
  }
}
