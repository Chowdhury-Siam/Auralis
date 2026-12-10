import Cocoa
import CryptoKit
import FlutterMacOS
import Security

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

private enum KeychainVault {
  private static let accounts: Set<String> = [
    "credentials", "deepl", "room-bot", "tmdb", "worker-updates", "online-sync",
  ]

  static func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard let arguments = call.arguments as? [String: Any],
      let account = arguments["account"] as? String, accounts.contains(account)
    else {
      result(FlutterError(code: "argument", message: "Invalid credential vault.", details: nil))
      return
    }
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "com.auralis.siam.vault",
      kSecAttrAccount as String: account,
    ]
    do {
      switch call.method {
      case "reset":
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
        result(nil)
      case "encrypt", "decrypt":
        guard let input = arguments["bytes"] as? FlutterStandardTypedData else {
          result(FlutterError(code: "argument", message: "Missing credential data.", details: nil))
          return
        }
        let encrypt = call.method == "encrypt"
        let key = try keyFor(query, create: encrypt)
        let output: Data
        if encrypt {
          guard let sealed = try AES.GCM.seal(input.data, using: key).combined else {
            throw VaultError.invalidData
          }
          output = sealed
        } else {
          output = try AES.GCM.open(AES.GCM.SealedBox(combined: input.data), using: key)
        }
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
