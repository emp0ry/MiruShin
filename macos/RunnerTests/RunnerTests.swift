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

final class DesktopWidgetSnapshotTests: XCTestCase {
  func testHostAndSandboxReadTheSameSnapshotWithoutMixingPreviewData() throws {
    let fm = FileManager.default
    let home = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? fm.removeItem(at: home) }
    let target = WidgetSnapshot.fileURL(home: home, bundleID: "org.example.app", isExtension: false)
    XCTAssertEqual(target, WidgetSnapshot.fileURL(
      home: home, bundleID: "org.example.app.widgets", isExtension: true))
    XCTAssertNotEqual(target, WidgetSnapshot.fileURL(
      home: home, bundleID: "org.example.preview", isExtension: false))
    let item = WidgetItem(title: "Example", subtitle: "", detail: "",
                          link: "mirushin://widget/library", image: "art", progress: 0.5, time: 1)
    let content = WidgetContent(title: "Watching", empty: "", link: item.link, theme: "dark",
                                items: [item], days: [], metrics: [])
    let all = WidgetKind.allCases.map(\.rawValue)
    XCTAssertEqual(all.count, 20)
    let json = String(decoding: try JSONEncoder().encode(
      Dictionary(uniqueKeysWithValues: all.map { ($0, content) })), as: UTF8.self)
    let snapshot = try WidgetSnapshot(json: json, images: ["art": Data([1]), "unused": Data([2])])
    XCTAssertEqual(try snapshot.replace(at: target), Set(all))
    XCTAssertEqual(WidgetSnapshot.read(from: target), snapshot)
    XCTAssertEqual(snapshot.images, ["art": Data([1])])
    XCTAssertTrue(try snapshot.replace(at: target).isEmpty)
    let attributes = try fm.attributesOfItem(atPath: target.path)
    XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    let update = try WidgetSnapshot(json: json, images: ["art": Data([3])])
    XCTAssertEqual(try update.replace(at: target), Set(all))
    let empty = try WidgetSnapshot(json: "{}", images: [:])
    XCTAssertEqual(try empty.replace(at: target), Set(all))
    XCTAssertNil(WidgetSnapshot.read(from: target))
    try fm.createDirectory(at: target, withIntermediateDirectories: false)
    XCTAssertThrowsError(try empty.replace(at: target))
    XCTAssertTrue(fm.fileExists(atPath: target.path))
  }
}
