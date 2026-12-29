import FlutterMacOS
import LocalAuthentication
import Security
import XCTest
@testable import MiruShin

final class MacCredentialStoreTests: XCTestCase {
  private let vault = "mirushin.vault.v2"

  func testInspectRequestsOnlyMetadataAndSeparatesTheVault() throws {
    let store = MacCredentialStore(bundleID: "org.example.preview") { operation, query in
      XCTAssertEqual(operation, .find)
      XCTAssertEqual(query[kSecClass] as? String, kSecClassGenericPassword as String)
      XCTAssertEqual(query[kSecAttrService] as? String, "org.example.preview.credentials")
      XCTAssertEqual(query[kSecUseDataProtectionKeychain] as? Bool, false)
      XCTAssertNil(query[kSecAttrAccount])
      XCTAssertEqual(query[kSecMatchLimit] as? String, kSecMatchLimitAll as String)
      XCTAssertEqual(query[kSecReturnAttributes] as? Bool, true)
      XCTAssertNil(query[kSecReturnData])
      XCTAssertEqual((query[kSecUseAuthenticationContext] as? LAContext)?.interactionNotAllowed, true)
      let accounts = [self.vault, "old.b", "old.a"]
      return (errSecSuccess, accounts.map { [kSecAttrAccount: $0] } as NSArray)
    }
    let result = try XCTUnwrap(store.handle("inspect") as? [String: Any])
    XCTAssertEqual(result["vault"] as? Bool, true)
    XCTAssertEqual(result["legacy"] as? [String], ["old.a", "old.b"])
    XCTAssertFalse(try XCTUnwrap(result["build"] as? String).isEmpty)
  }

  func testReadsDistinguishDenialInvalidUTF8AndAbsence() {
    var response: MacCredentialStore.Response = (errSecUserCanceled, nil)
    let store = MacCredentialStore(bundleID: "org.example") { operation, query in
      XCTAssertEqual(operation, .find)
      XCTAssertEqual(query[kSecAttrAccount] as? String, self.vault)
      XCTAssertEqual(query[kSecMatchLimit] as? String, kSecMatchLimitOne as String)
      XCTAssertEqual(query[kSecReturnData] as? Bool, true)
      return response
    }
    let error = store.handle("readVault") as? FlutterError
    XCTAssertEqual(error?.code, "mac_keychain")
    XCTAssertEqual(error?.details as? Int, Int(errSecUserCanceled))
    XCTAssertNil(error?.message)
    response = (errSecSuccess, Data([0xff]) as NSData)
    XCTAssertEqual((store.handle("readVault") as? FlutterError)?.details as? Int, Int(errSecDecode))
    response = (errSecItemNotFound, nil)
    XCTAssertNil(store.handle("readVault"))
    response = (errSecSuccess, Data("例".utf8) as NSData)
    XCTAssertEqual(store.handle("readVault") as? String, "例")
  }

  func testWriteConflictsNeverRetryOrReplace() {
    var operations: [MacCredentialStore.Operation] = []
    let data = Data("{}".utf8)
    let store = MacCredentialStore(bundleID: "org.example") { operation, query in
      operations.append(operation)
      XCTAssertEqual(query[kSecAttrAccount] as? String, self.vault)
      if operation == .add {
        XCTAssertEqual(query[kSecValueData] as? Data, data)
        return (errSecDuplicateItem, nil)
      }
      XCTAssertNil(query[kSecValueData])
      return (errSecItemNotFound, nil)
    }
    let create = store.handle("writeVault", arguments: ["value": "{}", "create": true])
    let update = store.handle("writeVault", arguments: ["value": "{}", "create": false])
    XCTAssertEqual((create as? FlutterError)?.details as? Int, Int(errSecDuplicateItem))
    XCTAssertEqual((update as? FlutterError)?.details as? Int, Int(errSecItemNotFound))
    XCTAssertEqual(operations, [.add, .update(data)])
  }

  func testLegacyAccessRejectsVaultAndDeletionIsIdempotent() {
    var operations: [MacCredentialStore.Operation] = []
    let store = MacCredentialStore(bundleID: "org.example") { operation, query in
      operations.append(operation)
      XCTAssertEqual(query[kSecAttrService] as? String, "org.example.credentials")
      XCTAssertEqual(query[kSecAttrAccount] as? String, "old")
      return (errSecItemNotFound, nil)
    }
    for method in ["readLegacy", "deleteLegacy"] {
      for invalid in [vault, "", vault + "\0"] {
        let error = store.handle(method, arguments: ["key": invalid]) as? FlutterError
        XCTAssertEqual(error?.details as? Int, Int(errSecParam))
      }
    }
    let args = ["key": "old", "service": "other"]
    XCTAssertNil(store.handle("readLegacy", arguments: args))
    XCTAssertEqual(store.handle("deleteLegacy", arguments: args) as? Bool, true)
    XCTAssertEqual(operations, [.find, .delete])
  }
}
