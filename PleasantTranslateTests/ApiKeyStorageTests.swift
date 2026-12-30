//
//  ApiKeyStorageTests.swift
//  PleasantTranslateTests
//

import XCTest
@testable import PleasantTranslate

private final class InMemorySecretStore: KeychainSecretStore {
    var secrets: [String: String] = [:]
    var shouldFailWrite = false
    var shouldFailDelete = false

    func readSecret(for account: String) -> String? {
        secrets[account]
    }

    func writeSecret(_ secret: String, for account: String) -> Bool {
        guard !shouldFailWrite else { return false }
        secrets[account] = secret
        return true
    }

    @discardableResult
    func deleteSecret(for account: String) -> Bool {
        guard !shouldFailDelete else { return false }
        secrets.removeValue(forKey: account)
        return true
    }
}

final class ApiKeyStorageTests: XCTestCase {
    private var suiteName: String!
    private var userDefaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "com.pleasantsoftware.PleasantTranslateTests.\(UUID().uuidString)"
        userDefaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        userDefaults.removePersistentDomain(forName: suiteName)
        userDefaults = nil
        suiteName = nil
        super.tearDown()
    }

    func testCreateStoreReadSelectAndDeleteApiKey() {
        let store = InMemorySecretStore()
        let storage = ApiKeyStorage(secretStore: store, userDefaults: userDefaults)

        let key = storage.createApiKey(for: "openai", name: "Work")
        XCTAssertTrue(storage.storeSecret("sk-test-12345678", for: key.id))
        XCTAssertEqual(storage.secret(for: key.id), "sk-test-12345678")
        XCTAssertEqual(storage.apiKeys(for: "openai").map(\.id), [key.id])

        storage.setSelectedApiKey(key)
        XCTAssertEqual(storage.selectedApiKey(for: "openai")?.id, key.id)

        XCTAssertTrue(storage.deleteApiKey(key))
        XCTAssertNil(storage.secret(for: key.id))
        XCTAssertTrue(storage.apiKeys(for: "openai").isEmpty)
        XCTAssertNil(storage.selectedApiKey(for: "openai"))
    }

    func testStoreFailureReturnsFalse() {
        let store = InMemorySecretStore()
        store.shouldFailWrite = true
        let storage = ApiKeyStorage(secretStore: store, userDefaults: userDefaults)

        let key = storage.createApiKey(for: "gemini", name: "Failing")
        XCTAssertFalse(storage.storeSecret("secret", for: key.id))
        XCTAssertNil(storage.secret(for: key.id))
    }

    func testDeleteFailurePreservesMetadata() {
        let store = InMemorySecretStore()
        let storage = ApiKeyStorage(secretStore: store, userDefaults: userDefaults)

        let key = storage.createApiKey(for: "gemini", name: "KeepMe")
        XCTAssertTrue(storage.storeSecret("secret", for: key.id))

        store.shouldFailDelete = true
        XCTAssertFalse(storage.deleteApiKey(key))
        XCTAssertEqual(storage.apiKeys(for: "gemini").map(\.id), [key.id])
    }

    func testSecurityKeychainStoreRoundTripUpdateAndDelete() {
        let service = "com.pleasantsoftware.PleasantTranslate.tests.\(UUID().uuidString)"
        let store = SecurityKeychainStore(service: service)
        let account = UUID().uuidString

        addTeardownBlock {
            _ = store.deleteSecret(for: account)
        }

        XCTAssertNil(store.readSecret(for: account))
        XCTAssertTrue(store.writeSecret("initial-secret-value", for: account))
        XCTAssertEqual(store.readSecret(for: account), "initial-secret-value")

        XCTAssertTrue(store.writeSecret("updated-secret-value", for: account))
        XCTAssertEqual(store.readSecret(for: account), "updated-secret-value")

        XCTAssertTrue(store.deleteSecret(for: account))
        XCTAssertNil(store.readSecret(for: account))
    }
}
