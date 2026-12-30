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
  private func card(_ imageIDs: [String], cacheKey: String? = nil,
                    fallbackKey: String? = nil) -> WidgetContent {
    let items = imageIDs.map {
      WidgetItem(title: $0, subtitle: "", detail: "", link: "mirushin://widget/library",
                 image: $0, progress: -1, time: 0)
    }
    return WidgetContent(title: "Example", empty: "", link: "mirushin://widget/library",
                         theme: "dark", items: items, days: [], metrics: [],
                         cacheKey: cacheKey, fallbackKey: fallbackKey)
  }

  private func snapshot(_ cards: [String: WidgetContent],
                        images: [String: Data] = [:]) throws -> WidgetSnapshot {
    let json = String(decoding: try JSONEncoder().encode(cards), as: UTF8.self)
    return try WidgetSnapshot(json: json, images: images)
  }

  func testFallbackPreservesOnlyMatchingKindAndItsArtworkAcrossWrites() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let target = folder.appendingPathComponent("widgets.plist")
    let watch = card(["art"], cacheKey: "current")
    let original = try snapshot(["watch": watch, "read": card(["other"])],
                                images: ["art": Data([1]), "other": Data([2])])
    XCTAssertEqual(try original.replace(at: target), ["watch", "read"])
    let pending = try snapshot(["watch": card(["partial"], fallbackKey: "current")],
                               images: ["partial": Data([3])])
    XCTAssertEqual(try pending.replace(at: target), ["read"])
    XCTAssertTrue(try pending.replace(at: target).isEmpty)
    XCTAssertTrue(try snapshot(["watch": watch]).replace(at: target).isEmpty)
    let stored = try XCTUnwrap(WidgetSnapshot.read(from: target))
    XCTAssertEqual(stored.widgets, ["watch": watch])
    XCTAssertEqual(stored.images, ["art": Data([1])])

    let updated = try snapshot(["watch": watch], images: ["art": Data([4])])
    XCTAssertEqual(try updated.replace(at: target), ["watch"])
    XCTAssertEqual(WidgetSnapshot.read(from: target), updated)
  }

  func testScopeChangePrivacyAndCompletedEmptyResultsDiscardCachedCard() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let target = folder.appendingPathComponent("widgets.plist")
    for (scope, replacement) in [
      ("current", card([], fallbackKey: "different")),
      ("current", card([])),
      ("current", card([], cacheKey: "current")),
      ("", card([], fallbackKey: "")),
    ] {
      let original = try snapshot(["watch": card(["art"], cacheKey: scope)], images: ["art": Data([1])])
      _ = try original.replace(at: target)
      let incoming = try snapshot(["watch": replacement])
      XCTAssertEqual(try incoming.replace(at: target), ["watch"])
      XCTAssertEqual(WidgetSnapshot.read(from: target), incoming)
    }
  }

  func testArtworkBudgetPrioritizesHeroesAcrossRetainedAndIncomingCards() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let target = folder.appendingPathComponent("widgets.plist")
    let ids = (0..<24).map(String.init)
    let watch = card(ids, cacheKey: "current")
    let images = Dictionary(uniqueKeysWithValues: ids.map { ($0, Data([1])) })
    _ = try snapshot(["watch": watch], images: images).replace(at: target)
    let incoming = try snapshot(["watch": card([], fallbackKey: "current"), "read": card(["hero"])],
                                images: ["hero": Data([2])])
    XCTAssertEqual(try incoming.replace(at: target), ["watch", "read"])
    let limited = try XCTUnwrap(WidgetSnapshot.read(from: target))
    XCTAssertEqual(limited.images.count, 24)
    XCTAssertEqual(limited.images["hero"], Data([2]))
    XCTAssertNil(limited.images["23"])
    let full = try snapshot(["watch": watch], images: ["0": Data(count: 8 * 1024 * 1024)])
    _ = try full.replace(at: target)
    XCTAssertEqual(WidgetSnapshot.read(from: target), full)
  }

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
