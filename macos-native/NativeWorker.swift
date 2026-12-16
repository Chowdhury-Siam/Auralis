import Foundation
import Security

final class WorkerRedirects: NSObject, URLSessionTaskDelegate {
  func urlSession(_ session: URLSession, task: URLSessionTask,
                  willPerformHTTPRedirection response: HTTPURLResponse,
                  newRequest request: URLRequest,
                  completionHandler: @escaping (URLRequest?) -> Void) {
    completionHandler(nil)
  }
}

enum NativeWorker {
  private static let http = URLSession(configuration: .ephemeral, delegate: WorkerRedirects(), delegateQueue: nil)
  private static var now: Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

  static func nonce() throws -> String {
    var bytes = Data(count: 24)
    let status = bytes.withUnsafeMutableBytes { buffer in
      SecRandomCopyBytes(kSecRandomDefault, buffer.count, buffer.baseAddress!)
    }
    guard status == errSecSuccess else { throw AuralisError(code: "random_unavailable") }
    return bytes.base64EncodedString().replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_")
  }

  static func restore(_ core: AuralisSession, vault: URL) throws {
    try restore(core, vault: vault, account: "native-online-sync", op: "worker_restore")
    try restore(core, vault: roomVault(vault), account: "native-room", op: "online_room_restore")
  }

  private static func roomVault(_ vault: URL) -> URL {
    vault.deletingLastPathComponent().appendingPathComponent("native-room.aesgcm")
  }

  private static func restore(_ core: AuralisSession, vault: URL, account: String, op: String) throws {
    guard FileManager.default.fileExists(atPath: vault.path) else { return }
    let source = try FileHandle(forReadingFrom: vault)
    defer { try? source.close() }
    guard let protected = try source.read(upToCount: 32 * 1024 + 1), protected.count <= 32 * 1024,
          let generation = try core.query(["op": "state"])["generation"] as? UInt64 else {
      throw AuralisError(code: "sync_vault_unavailable")
    }
    let plaintext = try KeychainVault.transform(protected, account: account, encrypt: false)
    let saved = try JSONSerialization.jsonObject(with: plaintext, options: .fragmentsAllowed)
    if op == "online_room_restore", saved is NSNull { return }
    _ = try core.command(generation: generation, ["op": op, "saved": saved])
  }

  static func exchange(_ core: AuralisSession, vault: URL, login: [String: String]?, logout: Bool) async throws {
    guard let generation = try core.query(["op": "state"])["generation"] as? UInt64 else {
      throw AuralisError(code: "application_unavailable")
    }
    func saved() throws -> Data {
      let state = try core.query(["op": "worker_session"])
      return try JSONSerialization.data(withJSONObject: state["saved"] ?? NSNull(),
                                        options: [.fragmentsAllowed, .sortedKeys])
    }
    var previous = try saved()
    var request = try core.command(generation: generation, logout ? ["op": "worker_logout"] :
      ["op": "worker_start", "login": login as Any? ?? NSNull(), "nonce": nonce(), "now_ms": now,
       "library_root": vault.deletingLastPathComponent().appendingPathComponent("telegram").path])
    while true {
      let lease = request["lease"] as? UInt64 ?? 0
      do {
        let current = try saved()
        if current != previous {
          let protected = try KeychainVault.transform(current, account: "native-online-sync", encrypt: true)
          try protected.write(to: vault, options: .atomic)
          previous = current
        }
        if request["done"] as? Bool == true { break }
        guard lease > 0 else { throw AuralisError(code: "invalid_worker_request") }
        let (status, body) = try await send(request)
        request = try core.command(generation: generation, ["op": "worker_reply", "reply": [
          "lease": lease, "status": status, "body": body, "now_ms": now, "nonce": nonce()]])
      } catch {
        _ = try? core.command(generation: generation, ["op": "worker_abort", "lease": lease])
        throw error
      }
    }
    guard request["http_error"] == nil else { throw AuralisError(code: "worker_request_rejected") }
    if !logout, let account = (try? core.query(["op": "telegram_session"]))?["saved_account"] as? String,
       let data = try? core.query(["op": "queue_manifests", "expected_account": account, "changes_only": true]),
       let owner = data["owner"] as? String, let cursor = data["cursor"] as? Int64 {
      _ = try? core.command(generation: generation, ["op": "apply_portable_settings", "expected_account": account,
        "expected_worker": owner, "cursor": cursor, "records": portableManifestRecords(data)])
    }
  }

  static func portableManifestRecords(_ state: [String: Any]) -> [[Any]] {
    let rows = state["manifests"] as? [[String: Any]] ?? []
    return rows.compactMap { row in
      guard let key = row["key"] as? String, let compressed = row["compressed"] as? String,
            let bytes = try? NativeAccountBackup.decodePortable(compressed, limit: 6000),
            let record = try? JSONSerialization.jsonObject(with: bytes) else { return nil }
      return [key, record]
    }
  }

  static func room(_ core: AuralisSession, vault: URL, _ action: [String: Any]) async throws -> [String: Any] {
    guard let generation = try core.query(["op": "state"])["generation"] as? UInt64 else {
      throw AuralisError(code: "application_unavailable")
    }
    func clock() -> Int64 { Int64(ProcessInfo.processInfo.systemUptime * 1000) }
    func view() throws -> [String: Any] { try core.query(["op": "online_room", "now_ms": clock()]) }
    func saved() throws -> Data {
      let state = try core.query(["op": "online_room_recovery"])
      return try JSONSerialization.data(withJSONObject: state["saved"] ?? NSNull(),
                                        options: [.fragmentsAllowed, .sortedKeys])
    }
    let previous = try saved()
    func persist() throws {
      let current = try saved()
      if current != previous {
        let protected = try KeychainVault.transform(current, account: "native-room", encrypt: true)
        try protected.write(to: roomVault(vault), options: .atomic)
      }
    }
    let poll = action["action"] as? String == "poll"
    let command: [String: Any] = poll ? ["action": "poll", "clock_ms": clock()] : action
    let request = try core.command(generation: generation, ["op": "online_room_start", "request": command, "now_ms": now])
    if request["deferred"] as? Bool == true {
      try persist()
      return try view()
    }
    guard let lease = request["lease"] as? UInt64 else { throw AuralisError(code: "invalid_room_request") }
    let sent = clock()
    do {
      let (status, body) = try await send(request)
      let received = clock()
      let reply = try core.command(generation: generation, ["op": "online_room_reply",
        "lease": lease, "status": status, "body": body, "sent_ms": sent, "received_ms": received])
      try persist()
      guard reply["http_error"] == nil else { throw AuralisError(code: "room_request_rejected") }
      return try view()
    } catch {
      _ = try? core.command(generation: generation, ["op": "online_room_abort", "lease": lease, "clock_ms": clock()])
      try Task.checkCancellation()
      if poll { return try view() }
      throw error
    }
  }

  static func poster(_ address: String) async throws -> Data {
    guard let url = URL(string: address), url.scheme == "https", url.host == "image.tmdb.org",
          url.path.hasPrefix("/t/p/w342/") else { throw AuralisError(code: "invalid_poster") }
    let (stream, rawResponse) = try await http.bytes(for: URLRequest(url: url, timeoutInterval: 20))
    guard let response = rawResponse as? HTTPURLResponse, response.statusCode == 200 else {
      throw AuralisError(code: "poster_unavailable")
    }
    var data = Data()
    for try await byte in stream {
      guard data.count < 512 * 1024 else { throw AuralisError(code: "artwork_too_large") }
      data.append(byte)
    }
    return data
  }

  static func send(_ plan: [String: Any]) async throws -> (Int, [String: Any]) {
    guard let address = plan["url"] as? String, let url = URL(string: address), url.scheme == "https",
          let method = plan["method"] as? String else { throw AuralisError(code: "invalid_worker_request") }
    var request = URLRequest(url: url, timeoutInterval: 20)
    request.httpMethod = method
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    if let token = plan["token"] as? String {
      request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    }
    if let body = plan["body"] as? [String: Any] {
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      request.httpBody = try JSONSerialization.data(withJSONObject: body)
    }
    let (stream, rawResponse) = try await http.bytes(for: request)
    guard let response = rawResponse as? HTTPURLResponse else { throw AuralisError(code: "worker_request_failed") }
    guard (200..<300).contains(response.statusCode) else { return (response.statusCode, [:]) }
    var data = Data()
    for try await byte in stream {
      guard data.count < 4 * 1024 * 1024 else { throw AuralisError(code: "worker_response_too_large") }
      data.append(byte)
    }
    guard let body = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      throw AuralisError(code: "worker_invalid_response")
    }
    return (response.statusCode, body)
  }
}
