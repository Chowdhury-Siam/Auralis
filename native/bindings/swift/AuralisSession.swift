import AuralisCore
import Foundation

public struct AuralisError: Error {
  public let code: String
}

/// Use on a background queue. Operations and close serialize on one session.
public final class AuralisSession: @unchecked Sendable {
  private let lock = NSLock()
  private var handle: UInt64

  public init(storage: String?, account: String?) throws {
    guard auralis_core_abi() == 1 else { throw AuralisError(code: "unsupported_abi") }
    let config: [String: Any] = [
      "storage": storage.map { $0 as Any } ?? NSNull(), "account": account.map { $0 as Any } ?? NSNull()
    ]
    let result = try Self.send(config, auralis_app_open)
    guard let id = result["handle"] as? UInt64, id != 0 else {
      throw AuralisError(code: "invalid_response")
    }
    handle = id
  }

  deinit { close() }

  public func close() {
    lock.lock()
    defer { lock.unlock() }
    if handle != 0 { _ = auralis_app_close(handle) }
    handle = 0
  }

  public func command(generation: UInt64, _ command: [String: Any]) throws -> [String: Any] {
    try withHandle { app in
      try Self.send(["generation": generation, "command": command]) {
        auralis_app_command(app, $0, $1, $2)
      }
    }
  }

  public func query(_ query: [String: Any]) throws -> [String: Any] {
    try withHandle { app in
      try Self.send(query) { auralis_app_query(app, $0, $1, $2) }
    }
  }

  public func mpvGL(
    _ resolver: (@convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?) -> UnsafeMutableRawPointer?)?,
    width: Int32, height: Int32
  ) -> Bool {
    (try? withHandle { auralis_app_mpv_gl($0, resolver, width, height) != 0 }) ?? false
  }

  public func subscribe() throws -> UInt64 {
    try withHandle { app in
      let id = auralis_app_subscribe(app)
      guard id != 0 else { throw AuralisError(code: "subscription_unavailable") }
      return id
    }
  }

  public func poll(_ subscription: UInt64, limit: Int = 64) throws -> [String: Any] {
    guard (1...64).contains(limit) else { throw AuralisError(code: "limit") }
    return try withHandle { app in
      try Self.read { auralis_app_poll(app, subscription, limit, $0) }
    }
  }

  public func unsubscribe(_ subscription: UInt64) throws -> Bool {
    try withHandle { auralis_app_unsubscribe($0, subscription) == 1 }
  }

  public static func mediaIndex(root: String, request: [String: Any]) throws -> [String: Any] {
    let payload = try JSONSerialization.data(withJSONObject: request)
    return try root.withCString { path in
      try payload.withUnsafeBytes { raw in
        var count = 0
        guard let pointer = auralis_offline_index(path, raw.bindMemory(to: UInt8.self).baseAddress, raw.count, &count)
        else { throw AuralisError(code: "media_index_unavailable") }
        defer { auralis_bytes_destroy(pointer, count) }
        let data = Data(bytes: pointer, count: count)
        guard let result = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { throw AuralisError(code: "invalid_media_index_response") }
        return result
      }
    }
  }

  private func withHandle<T>(_ body: (UInt64) throws -> T) throws -> T {
    lock.lock()
    defer { lock.unlock() }
    guard handle != 0 else { throw AuralisError(code: "closed") }
    return try body(handle)
  }

  private static func send(
    _ request: [String: Any],
    _ call: (UnsafePointer<UInt8>?, Int, UnsafeMutablePointer<Int>) -> UnsafeMutablePointer<UInt8>?
  ) throws -> [String: Any] {
    let payload = try JSONSerialization.data(withJSONObject: request)
    return try payload.withUnsafeBytes { buffer in
      try read { call(buffer.bindMemory(to: UInt8.self).baseAddress, buffer.count, $0) }
    }
  }

  private static func read(
    _ call: (UnsafeMutablePointer<Int>) -> UnsafeMutablePointer<UInt8>?
  ) throws -> [String: Any] {
    var count = 0
    guard let pointer = call(&count) else { throw AuralisError(code: "native_io") }
    defer { auralis_bytes_destroy(pointer, count) }
    let data = Data(bytes: pointer, count: count)
    guard let envelope = try JSONSerialization.jsonObject(with: data) as? [String: Any],
      let ok = envelope["ok"] as? Bool
    else { throw AuralisError(code: "invalid_response") }
    if !ok { throw AuralisError(code: envelope["error"] as? String ?? "unknown") }
    guard let result = envelope["value"] as? [String: Any] else {
      throw AuralisError(code: "invalid_response")
    }
    return result
  }
}
