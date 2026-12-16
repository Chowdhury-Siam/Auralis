import Cocoa
import CryptoKit
#if canImport(FlutterMacOS)
import FlutterMacOS
#endif
import Security

#if canImport(FlutterMacOS)
class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    let vault = FlutterMethodChannel(
      name: "app.auralis/macos-vault", binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    vault.setMethodCallHandler(KeychainVault.handle)

    super.awakeFromNib()
  }
}

#endif

enum KeychainVault {
  private static let accounts: Set<String> = [
    "credentials", "deepl", "room-bot", "tmdb", "worker-updates", "online-sync", "telegram-proxy", "native-online-sync",
  ]

  #if canImport(FlutterMacOS)
  static func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard let arguments = call.arguments as? [String: Any],
      let account = arguments["account"] as? String,
      call.method == "retireTelegramVault" || accounts.contains(account)
    else {
      result(FlutterError(code: "argument", message: "Invalid credential vault.", details: nil))
      return
    }
    let query = queryFor(account)
    do {
      switch call.method {
      case "readTelegramVault":
        guard ["credentials", "telegram-proxy"].contains(account),
          let directory = arguments["directory"] as? String, directory.hasPrefix("/")
        else { throw VaultError.invalidData }
        let output = try readTelegramVault(
          in: URL(fileURLWithPath: directory, isDirectory: true), proxy: account == "telegram-proxy"
        )
        result(FlutterStandardTypedData(bytes: output))
      case "retireTelegramVault":
        guard let directory = arguments["directory"] as? String, directory.hasPrefix("/"),
          let scope = arguments["scope"] as? String
        else { throw VaultError.invalidData }
        try retireTelegramVault(in: URL(fileURLWithPath: directory, isDirectory: true), account: account, scope: scope)
        result(true)
      case "reset":
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
        result(nil)
      case "encrypt", "decrypt":
        guard let input = arguments["bytes"] as? FlutterStandardTypedData else {
          result(FlutterError(code: "argument", message: "Missing credential data.", details: nil))
          return
        }
        let output = try transform(input.data, account: account, encrypt: call.method == "encrypt")
        result(FlutterStandardTypedData(bytes: output))
      default:
        result(FlutterMethodNotImplemented)
      }
    } catch {
      result(FlutterError(
        code: "keychain", message: "macOS could not open the credential vault.", details: nil
      ))
    }
  }

  #endif

  static func transform(_ data: Data, account: String, encrypt: Bool) throws -> Data {
    guard accounts.contains(account) else { throw VaultError.invalidData }
    let key = try keyFor(queryFor(account), create: encrypt)
    if encrypt {
      guard let sealed = try AES.GCM.seal(data, using: key).combined else {
        throw VaultError.invalidData
      }
      return sealed
    }
    return try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: key)
  }

  // An independent macOS host can pass the decoded bytes to its authorization broker.
  static func readTelegramVault(in directory: URL, proxy: Bool = false) throws -> Data {
    let account = proxy ? "telegram-proxy" : "credentials"
    let file = try FileHandle(forReadingFrom: directory.appendingPathComponent("\(account).aesgcm"))
    defer { try? file.close() }
    let limit = 64 * 1024
    guard let bytes = try file.read(upToCount: limit + 1), (28...limit).contains(bytes.count) else {
      throw VaultError.invalidData
    }
    return try transform(bytes, account: account, encrypt: false)
  }

  static func storeTelegramVault(in directory: URL, plaintext: Data) throws {
    guard directory.isFileURL, directory.path.hasPrefix("/"),
      (1...(64 * 1024 - 28)).contains(plaintext.count),
      let settings = try JSONSerialization.jsonObject(with: plaintext) as? [String: Any],
      let key = settings["databaseKey"] as? String, !key.isEmpty
    else { throw VaultError.invalidData }
    let path = directory.appendingPathComponent("credentials.aesgcm")
    // A missing file is a new vault. All other read errors must preserve it.
    do {
      var previous = try readTelegramVault(in: directory)
      defer { previous.resetBytes(in: 0..<previous.count) }
      guard let saved = try JSONSerialization.jsonObject(with: previous) as? [String: Any],
        saved["databaseKey"] as? String == key
      else { throw VaultError.invalidData }
    } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
      // A new installation has no protected settings yet.
    }
    let protected = try transform(plaintext, account: "credentials", encrypt: true)
    try protected.write(to: path, options: .atomic)
  }

  static func retireTelegramVault(in directory: URL, account: String, scope: String) throws {
    guard scope.count == 44, Data(base64Encoded: scope)?.count == 32 else {
      throw VaultError.invalidData
    }
    var original = try readTelegramVault(in: directory)
    defer { original.resetBytes(in: 0..<original.count) }
    guard var saved = try JSONSerialization.jsonObject(with: original) as? [String: Any],
      let key = saved["databaseKey"] as? String, !key.isEmpty
    else { throw VaultError.invalidData }
    let oldScope = saved["libraryIndexScope"] as? String ?? key
    let digest = SHA256.hash(data: Data(oldScope.utf8)).map { String(format: "%02x", $0) }.joined()
    guard digest == account else { throw VaultError.invalidData }
    saved.removeValue(forKey: "apiId")
    saved.removeValue(forKey: "apiHash")
    saved["libraryIndexScope"] = scope
    var updated = try JSONSerialization.data(withJSONObject: saved)
    defer { updated.resetBytes(in: 0..<updated.count) }
    let protected = try transform(updated, account: "credentials", encrypt: true)
    try protected.write(to: directory.appendingPathComponent("credentials.aesgcm"), options: .atomic)
  }

  private static func queryFor(_ account: String) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "com.auralis.siam.vault",
      kSecAttrAccount as String: account,
    ]
  }

  private static func keyFor(_ query: [String: Any], create: Bool) throws -> SymmetricKey {
    var search = query
    search[kSecReturnData as String] = true
    search[kSecMatchLimit as String] = kSecMatchLimitOne
    var value: CFTypeRef?
    let status = SecItemCopyMatching(search as CFDictionary, &value)
    if status == errSecItemNotFound && create {
      let key = SymmetricKey(size: .bits256)
      var item = query
      item[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
      let write = SecItemAdd(item as CFDictionary, nil)
      if write == errSecDuplicateItem { return try keyFor(query, create: false) }
      try check(write)
      return key
    }
    try check(status)
    guard let data = value as? Data, data.count == 32 else { throw VaultError.invalidData }
    return SymmetricKey(data: data)
  }

  private static func check(_ status: OSStatus) throws {
    if status != errSecSuccess { throw VaultError.keychain(status) }
  }

  private enum VaultError: Error {
    case invalidData
    case keychain(OSStatus)
  }
}
