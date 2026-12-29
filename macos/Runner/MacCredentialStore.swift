import FlutterMacOS
import Foundation
import LocalAuthentication
import Security

/// The same file-based Keychain service used by previous ad-hoc releases.
/// Only the vault holds new values. Dart chooses which old accounts to migrate.
struct MacCredentialStore {
  enum Operation: Equatable {
    case find, add, update(Data), delete
  }

  typealias Query = [CFString: Any]
  typealias Response = (OSStatus, CFTypeRef?)

  private static let vault = "mirushin.vault.v2"
  let bundleID: String?
  let execute: (Operation, Query) -> Response

  static func register(messenger: FlutterBinaryMessenger) {
    let queue = DispatchQueue(label: "mirushin.mac_credentials", qos: .userInitiated)
    let store = MacCredentialStore(
      bundleID: Bundle.main.bundleIdentifier, execute: LoginKeychain().execute
    )
    FlutterMethodChannel(name: "mirushin/mac_credentials", binaryMessenger: messenger)
      .setMethodCallHandler { call, result in
        queue.async {
          let response = store.handle(call.method, arguments: call.arguments)
          DispatchQueue.main.async { result(response) }
        }
      }
  }

  func handle(_ method: String, arguments: Any? = nil) -> Any? {
    guard let bundleID, !bundleID.isEmpty else { return failure(errSecParam) }
    var query: Query = [
      kSecClass: kSecClassGenericPassword,
      kSecAttrService: bundleID + ".credentials",
      kSecUseDataProtectionKeychain: false,
    ]
    let args = arguments as? [String: Any]
    switch method {
    case "inspect":
      // Never request password data or skip inaccessible entries during discovery.
      let context = LAContext()
      context.interactionNotAllowed = true
      query[kSecUseAuthenticationContext] = context
      query[kSecMatchLimit] = kSecMatchLimitAll
      query[kSecReturnAttributes] = true
      let (status, value) = execute(.find, query)
      var accounts = Set<String>()
      if status == errSecSuccess {
        guard let rows = value as? [Query] else { return failure(errSecDecode) }
        for row in rows {
          guard let account = row[kSecAttrAccount] as? String else { return failure(errSecDecode) }
          accounts.insert(account)
        }
      } else if status != errSecItemNotFound {
        return failure(status)
      }
      let vault = accounts.remove(Self.vault) != nil
      return ["vault": vault, "legacy": accounts.sorted(), "build": Self.build] as [String: Any]

    case "readVault":
      query[kSecAttrAccount] = Self.vault
      return read(query)

    case "writeVault":
      guard let value = args?["value"] as? String,
            let create = args?["create"] as? NSNumber,
            CFGetTypeID(create) == CFBooleanGetTypeID() else { return failure(errSecParam) }
      query[kSecAttrAccount] = Self.vault
      let data = Data(value.utf8)
      // A duplicate on create or a missing item on update is a conflict.
      // Never turn either into an overwrite or replace an item's ACL.
      let status: OSStatus
      if create.boolValue {
        query[kSecValueData] = data
        status = execute(.add, query).0
      } else {
        status = execute(.update(data), query).0
      }
      guard status == errSecSuccess else { return failure(status) }
      return true

    case "readLegacy", "deleteLegacy":
      guard let key = args?["key"] as? String, !key.isEmpty,
            !key.utf8.contains(0), key != Self.vault else { return failure(errSecParam) }
      query[kSecAttrAccount] = key
      if method == "readLegacy" { return read(query) }
      let (status, _) = execute(.delete, query)
      guard status == errSecSuccess || status == errSecItemNotFound else { return failure(status) }
      return true

    default:
      return FlutterMethodNotImplemented
    }
  }

  private func read(_ base: Query) -> Any? {
    var query = base
    query[kSecMatchLimit] = kSecMatchLimitOne
    query[kSecReturnData] = true
    let (status, value) = execute(.find, query)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess else { return failure(status) }
    guard let data = value as? Data, let text = String(data: data, encoding: .utf8)
    else { return failure(errSecDecode) }
    return text
  }

  private func failure(_ status: OSStatus) -> FlutterError {
    FlutterError(code: "mac_keychain", message: nil, details: Int(status))
  }

  // Re-signing a build can change the ad-hoc signature without changing its version.
  private static let build: String = {
    var code: SecCode?
    var file: SecStaticCode?
    var info: CFDictionary?
    if SecCodeCopySelf([], &code) == errSecSuccess, let code,
       SecCodeCopyStaticCode(code, [], &file) == errSecSuccess, let file,
       SecCodeCopySigningInformation(file, [], &info) == errSecSuccess,
       let hash = (info as? Query)?[kSecCodeInfoUnique] as? Data, !hash.isEmpty {
      return hash.map { String(format: "%02x", $0) }.joined()
    }
    return Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
  }()

  private final class LoginKeychain {
    private var reference: SecKeychain?

    func execute(_ operation: Operation, _ base: Query) -> Response {
      // Keep the user's default file Keychain (normally login) fixed throughout
      // migration. Unscoped lookups would search other keychains, including System.
      if reference == nil {
        let status = SecKeychainCopyDomainDefault(.user, &reference)
        if status == errSecItemNotFound { return (errSecNoDefaultKeychain, nil) }
        guard status == errSecSuccess else { return (status, nil) }
      }
      guard let reference else { return (errSecNoDefaultKeychain, nil) }
      var query = base
      if operation != .add { query[kSecMatchSearchList] = [reference] }
      switch operation {
      case .find:
        var value: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &value)
        return (status, value)
      case .add:
        query[kSecUseKeychain] = reference
        return (SecItemAdd(query as CFDictionary, nil), nil)
      case .update(let data):
        let changes = [kSecValueData: data] as CFDictionary
        return (SecItemUpdate(query as CFDictionary, changes), nil)
      case .delete:
        return (SecItemDelete(query as CFDictionary), nil)
      }
    }
  }
}
