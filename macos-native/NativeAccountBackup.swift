import CommonCrypto
import Compression
import CryptoKit
import Foundation
import Security

struct NativeAccountBackup {
  let core: AuralisSession
  let limit: Int
  private let iterations: UInt32
  private let aad: Data

  init(_ core: AuralisSession) throws {
    self.core = core
    let parameters = try core.query(["op": "account_backup_parameters"])
    guard let limit = parameters["max_bytes"] as? Int,
          let iterations = parameters["iterations"] as? UInt32,
          let aad = parameters["aad"] as? String else { throw AuralisError(code: "account_backup_unavailable") }
    self.limit = limit
    self.iterations = iterations
    self.aad = Data(aad.utf8)
  }

  private static func derive(_ password: String, salt: Data, iterations: UInt32) throws -> SymmetricKey {
    var passwordBytes = Data(password.utf8)
    defer { passwordBytes.resetBytes(in: 0..<passwordBytes.count) }
    var derived = Data(count: 32)
    defer { derived.resetBytes(in: 0..<derived.count) }
    let status = passwordBytes.withUnsafeBytes { secret in
      salt.withUnsafeBytes { salt in
        derived.withUnsafeMutableBytes { output in
          CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), secret.baseAddress?.assumingMemoryBound(to: Int8.self),
            secret.count, salt.baseAddress?.assumingMemoryBound(to: UInt8.self), salt.count,
            CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), iterations,
            output.baseAddress?.assumingMemoryBound(to: UInt8.self), output.count)
        }
      }
    }
    guard status == kCCSuccess else { throw AuralisError(code: "account_backup_key_failed") }
    return SymmetricKey(data: derived)
  }

  static func syncedDeepL(_ core: AuralisSession, passphrase: String) throws -> String {
    let record = try core.query(["op": "worker_deep_l"])
    func decode(_ encoded: Any?) -> Data? {
      guard let encoded = encoded as? String else { return nil }
      let standard = encoded.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
      return Data(base64Encoded: standard + String(repeating: "=", count: (4 - standard.utf8.count % 4) % 4))
    }
    guard (1...1024).contains(passphrase.utf16.count), let salt = record["salt"] as? String,
          let iterations = record["iterations"] as? UInt32, let aad = record["aad"] as? String,
          let box = decode(record["sealed"]), let proof = decode(record["proof"]),
          let id = decode(record["id"]) else { throw AuralisError(code: "invalid_synced_deepl_key") }
    let key = try derive(passphrase, salt: Data(salt.utf8), iterations: iterations)
    func matches(_ value: String, _ expected: Data) -> Bool {
      HMAC<SHA256>.isValidAuthenticationCode(expected, authenticating: Data("auralis/deepl/id/\(value)".utf8), using: key)
    }
    guard matches("verification", proof) else { throw AuralisError(code: "sync_passphrase_mismatch") }
    var plaintext = try AES.GCM.open(AES.GCM.SealedBox(combined: box), using: key, authenticating: Data(aad.utf8))
    defer { plaintext.resetBytes(in: 0..<plaintext.count) }
    guard let payload = try JSONSerialization.jsonObject(with: plaintext) as? [String: String], payload.count == 2,
          let secret = payload["secret"], payload["label"] != nil, matches(secret, id) else {
      throw AuralisError(code: "invalid_synced_deepl_key")
    }
    return secret
  }

  static func publishCredential(_ core: AuralisSession, provider: String, secret: String, passphrase: String) throws {
    let deepL = provider == "deep_l"
    guard (deepL || provider == "tmdb"), (1...1024).contains(passphrase.utf16.count),
          (deepL ? 8...256 : 1...4096).contains(secret.utf8.count),
          secret.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) ||
            (48...57).contains($0) || (deepL ? [45, 95, 58] : [45, 95, 46]).contains(Int($0)) }),
          let generation = try core.query(["op": "state"])["generation"] as? UInt64 else {
      throw AuralisError(code: "invalid_provider_credential")
    }
    let plan = try core.query(["op": "worker_credential_parameters"])
    guard let salt = plan["salt"] as? String, let rounds = plan["iterations"] as? UInt32,
          let owner = plan["owner"] as? String,
          let tmdbAAD = plan["tmdb_aad"] as? String else { throw AuralisError(code: "sync_key_unavailable") }
    let key = try derive(passphrase, salt: Data(salt.utf8), iterations: rounds)
    func identify(_ value: String) -> Data {
      Data(HMAC<SHA256>.authenticationCode(for: Data("auralis/deepl/id/\(value)".utf8), using: key))
    }
    func urlBase64(_ data: Data) -> String {
      data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
    }
    let verification = urlBase64(identify("verification")).replacingOccurrences(of: "=", with: "")
    if let known = plan["proof"] as? String {
      let standard = known.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/") + "="
      guard let proof = Data(base64Encoded: standard),
            HMAC<SHA256>.isValidAuthenticationCode(proof, authenticating: Data("auralis/deepl/id/verification".utf8), using: key)
      else { throw AuralisError(code: "sync_passphrase_mismatch") }
    }
    let id = urlBase64(identify(secret)).replacingOccurrences(of: "=", with: "")
    let aad = deepL ? "auralis/deepl/record/\(id)" : tmdbAAD
    let payload: Any
    if deepL {
      payload = ["secret": secret, "label": "Auralis Native"]
    } else {
      payload = [Int64(Date().timeIntervalSince1970 * 1000), secret] as [Any]
    }
    var bytes = try JSONSerialization.data(withJSONObject: payload)
    defer { bytes.resetBytes(in: 0..<bytes.count) }
    guard let combined = try AES.GCM.seal(bytes, using: key, authenticating: Data(aad.utf8)).combined
    else { throw AuralisError(code: "provider_encryption_failed") }
    var request = ["provider": provider, "sealed": deepL ? urlBase64(combined) : combined.base64EncodedString()]
    if deepL { request["id"] = id }
    _ = try core.command(generation: generation, ["op": "worker_stage_credential",
      "expected_worker": owner, "verification": verification, "request": request])
  }

  static func decodePortable(_ encoded: String, limit: Int) throws -> Data {
    // Flutter's gzip writer emits a single standard frame without optional headers.
    guard let gzip = Data(base64Encoded: encoded), gzip.count > 18,
          gzip.prefix(4).elementsEqual([0x1f, 0x8b, 8, 0]) else {
      throw AuralisError(code: "invalid_portable_content")
    }
    let expected = gzip.suffix(4).enumerated().reduce(0) { length, byte in
      length | (Int(byte.element) << (byte.offset * 8))
    }
    guard (1...limit).contains(expected) else { throw AuralisError(code: "invalid_portable_content") }
    var output = Data(count: expected + 1)
    let count = output.withUnsafeMutableBytes { (destination: UnsafeMutableRawBufferPointer) in
      gzip.withUnsafeBytes { (source: UnsafeRawBufferPointer) in
        compression_decode_buffer(destination.bindMemory(to: UInt8.self).baseAddress!, destination.count,
          source.bindMemory(to: UInt8.self).baseAddress!.advanced(by: 10), source.count - 18, nil, COMPRESSION_ZLIB)
      }
    }
    guard count == expected else { throw AuralisError(code: "invalid_portable_content") }
    output.removeLast()
    return output
  }

  static func syncedTmdb(_ core: AuralisSession, passphrase: String) throws -> String? {
    let record = try core.query(["op": "worker_tmdb"])
    guard (1...1024).contains(passphrase.utf16.count), let salt = record["salt"] as? String,
          let iterations = record["iterations"] as? UInt32, let aad = record["aad"] as? String,
          let compressed = record["compressed"] as? String else { throw AuralisError(code: "invalid_synced_tmdb_token") }
    let box = try decodePortable(compressed, limit: 6000)
    let key = try derive(passphrase, salt: Data(salt.utf8), iterations: iterations)
    var plaintext = try AES.GCM.open(AES.GCM.SealedBox(combined: box), using: key, authenticating: Data(aad.utf8))
    defer { plaintext.resetBytes(in: 0..<plaintext.count) }
    guard let data = try JSONSerialization.jsonObject(with: plaintext) as? [Any], data.count == 2,
          data[0] is Int64, data[1] is String || data[1] is NSNull else { throw AuralisError(code: "invalid_synced_tmdb_token") }
    return data[1] as? String
  }

  func seal(_ payload: String, password: String) throws -> String {
    guard (10...1024).contains(password.utf16.count) else { throw AuralisError(code: "invalid_backup_password") }
    var salt = Data(count: 16)
    let status = salt.withUnsafeMutableBytes { bytes in
      SecRandomCopyBytes(kSecRandomDefault, bytes.count, bytes.baseAddress!)
    }
    guard status == errSecSuccess else { throw AuralisError(code: "random_unavailable") }
    var plaintext = Data(payload.utf8)
    defer { plaintext.resetBytes(in: 0..<plaintext.count) }
    let encrypted = try AES.GCM.seal(plaintext, using: Self.derive(password, salt: salt, iterations: iterations), authenticating: aad)
    guard let combined = encrypted.combined,
          let text = try core.query(["op": "wrap_account_backup", "salt": salt.base64EncodedString(),
            "sealed": combined.base64EncodedString()])["text"] as? String else {
      throw AuralisError(code: "account_backup_unavailable")
    }
    return text
  }

  func open(_ url: URL, password: String) throws -> String {
    guard password.utf16.count <= 1024 else { throw AuralisError(code: "invalid_backup_password") }
    let file = try FileHandle(forReadingFrom: url)
    defer { try? file.close() }
    guard let bytes = try file.read(upToCount: limit + 1), bytes.count <= limit,
          let text = String(data: bytes, encoding: .utf8) else { throw AuralisError(code: "invalid_account_backup") }
    let envelope = try core.query(["op": "unwrap_account_backup", "text": text])
    guard let salt = (envelope["salt"] as? String).flatMap({ Data(base64Encoded: $0) }),
          let box = (envelope["box"] as? String).flatMap({ Data(base64Encoded: $0) }) else {
      throw AuralisError(code: "invalid_account_backup")
    }
    var plaintext = try AES.GCM.open(AES.GCM.SealedBox(combined: box), using: Self.derive(password, salt: salt, iterations: iterations),
                                     authenticating: aad)
    defer { plaintext.resetBytes(in: 0..<plaintext.count) }
    guard let payload = String(data: plaintext, encoding: .utf8) else { throw AuralisError(code: "invalid_account_backup") }
    return payload
  }
}
