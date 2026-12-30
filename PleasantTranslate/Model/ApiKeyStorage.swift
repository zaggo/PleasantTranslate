//
//  ApiKeyStorage.swift
//  PleasantTranslate
//
//  Created by Eberhard Rensch on 08.01.23.
//
//  Copyright © 2023 Pleasant Software, Freiburg
//
//  This file is part of PleasantTranslate.
//
//  PleasantTranslate is free software: you can redistribute it and/or modify
//  it under the terms of the GNU General Public License as published by
//  the Free Software Foundation, either version 3 of the License, or
//  any later version.
//
//  PleasantTranslate is distributed in the hope that it will be useful,
//  but WITHOUT ANY WARRANTY; without even the implied warranty of
//  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
//  GNU General Public License for more details.
//
//  You should have received a copy of the GNU General Public License
//  along with PleasantTranslate. If not, see <http://www.gnu.org/licenses/>.
//

import Foundation
import OSLog
import Security

typealias ApiKeyId = String
struct ApiKey: Codable, Identifiable {
    // MARK: - Initialization
    init(serviceIdentifier: TranslatorIdentifier, name: String) {
        self.id = UUID().uuidString
        self.serviceIdentifier = serviceIdentifier
        self.name = name
    }
    
    // MARK: - API
    var displayableApiKey: String? {
        guard let apiKey = apiKey else { return nil }
        guard apiKey.count > 8 else { return "•••" }
        return apiKey.prefix(4) + "•••" + apiKey.suffix(4)
    }
    
    var apiKey: String? {
        ApiKeyStorage.shared.secret(for: id)
    }
    
    func storeApiKey(_ apiKey: String) -> Bool {
        ApiKeyStorage.shared.storeSecret(apiKey, for: id)
    }

    // MARK: - iVars
    let id: ApiKeyId
    let serviceIdentifier: TranslatorIdentifier
    var name: String
}

protocol KeychainSecretStore {
    func readSecret(for account: String) -> String?
    func writeSecret(_ secret: String, for account: String) -> Bool
    @discardableResult
    func deleteSecret(for account: String) -> Bool
}

struct SecurityKeychainStore: KeychainSecretStore {
    private static let logger = Logger(subsystem: "com.pleasantsoftware.PleasantTranslate", category: "Keychain")

    let service: String?

    init(service: String? = Bundle.main.bundleIdentifier) {
        self.service = service
    }

    func readSecret(for account: String) -> String? {
        guard let service else { return nil }

        let dpResult = copySecret(service: service, account: account, useDataProtection: true)
        switch dpResult {
        case .found(let secret):
            return secret
        case .notFound, .missingEntitlement:
            break
        case .error(let status):
            Self.logger.error("Data Protection keychain read failed for account \(account, privacy: .public): OSStatus \(status)")
        }

        // Fall back to legacy file-based keychain and migrate if readable.
        let legacyResult = copySecret(service: service, account: account, useDataProtection: false)
        switch legacyResult {
        case .found(let secret):
            if case .missingEntitlement = dpResult {
                return secret
            }
            if writeSecret(secret, for: account, useDataProtection: true) == errSecSuccess {
                _ = deleteItem(service: service, account: account, useDataProtection: false)
                Self.logger.info("Migrated API key \(account, privacy: .public) to Data Protection keychain")
            }
            return secret
        case .notFound:
            return nil
        case .missingEntitlement:
            return nil
        case .error(let status):
            Self.logger.error("Legacy keychain read failed for account \(account, privacy: .public): OSStatus \(status)")
            return nil
        }
    }

    func writeSecret(_ secret: String, for account: String) -> Bool {
        guard let service else { return false }

        let status = writeSecret(secret, for: account, useDataProtection: true, service: service)
        if status == errSecSuccess {
            return true
        }
        if status == errSecMissingEntitlement {
            Self.logger.warning("Data Protection keychain unavailable (errSecMissingEntitlement); falling back to legacy keychain")
            let legacyStatus = writeSecret(secret, for: account, useDataProtection: false, service: service)
            if legacyStatus != errSecSuccess {
                Self.logger.error("Legacy keychain write failed for account \(account, privacy: .public): OSStatus \(legacyStatus)")
            }
            return legacyStatus == errSecSuccess
        }

        Self.logger.error("Keychain write failed for account \(account, privacy: .public): OSStatus \(status)")
        return false
    }

    @discardableResult
    func deleteSecret(for account: String) -> Bool {
        guard let service else { return false }
        let dpStatus = deleteItem(service: service, account: account, useDataProtection: true)
        let legacyStatus = deleteItem(service: service, account: account, useDataProtection: false)
        let dpOk = dpStatus == errSecSuccess || dpStatus == errSecItemNotFound || dpStatus == errSecMissingEntitlement
        let legacyOk = legacyStatus == errSecSuccess || legacyStatus == errSecItemNotFound
        return dpOk && legacyOk
    }

    // MARK: - Private Helpers

    private enum CopyResult {
        case found(String)
        case notFound
        case missingEntitlement
        case error(OSStatus)
    }

    private func baseQuery(service: String, account: String, useDataProtection: Bool) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        if useDataProtection {
            query[kSecUseDataProtectionKeychain as String] = true
        }
        return query
    }

    private func copySecret(service: String, account: String, useDataProtection: Bool) -> CopyResult {
        var query = baseQuery(service: service, account: account, useDataProtection: useDataProtection)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data, let secret = String(data: data, encoding: .utf8) else {
                return .error(errSecDecode)
            }
            return .found(secret)
        case errSecItemNotFound:
            return .notFound
        case errSecMissingEntitlement:
            return .missingEntitlement
        default:
            return .error(status)
        }
    }

    private func writeSecret(_ secret: String, for account: String, useDataProtection: Bool, service: String? = nil) -> OSStatus {
        guard let resolvedService = service ?? self.service else { return errSecParam }
        guard let data = secret.data(using: .utf8) else { return errSecParam }

        let query = baseQuery(service: resolvedService, account: account, useDataProtection: useDataProtection)
        let updateAttributes: [String: Any] = [kSecValueData as String: data]
        let updateStatus = SecItemUpdate(query as CFDictionary, updateAttributes as CFDictionary)
        if updateStatus == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecValueData as String] = data
            if useDataProtection {
                addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            }
            return SecItemAdd(addQuery as CFDictionary, nil)
        }
        return updateStatus
    }

    private func deleteItem(service: String, account: String, useDataProtection: Bool) -> OSStatus {
        let query = baseQuery(service: service, account: account, useDataProtection: useDataProtection)
        return SecItemDelete(query as CFDictionary)
    }
}

final class ApiKeyStorage {
    // MARK: - Initialization
    static let shared = ApiKeyStorage()

    init(secretStore: KeychainSecretStore = SecurityKeychainStore(), userDefaults: UserDefaults = .standard) {
        self.secretStore = secretStore
        self.userDefaults = userDefaults
    }
    
    // MARK: - API
    func apiKeys(for serviceIdentifier: TranslatorIdentifier) -> [ApiKey] {
        lock.lock()
        defer { lock.unlock() }
        return allApiKeys.filter({ $0.serviceIdentifier == serviceIdentifier})
    }
    
    func createApiKey(for serviceIdentifier: TranslatorIdentifier, name: String) -> ApiKey {
        lock.lock()
        defer { lock.unlock() }
        let apiKey = ApiKey(serviceIdentifier: serviceIdentifier, name: name)
        var allKeys = allApiKeys
        allKeys.append(apiKey)
        allApiKeys = allKeys
        return apiKey
    }
    
    @discardableResult
    func deleteApiKey(_ apiKey: ApiKey) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard secretStore.deleteSecret(for: apiKey.id) else { return false }
        var allKeys = allApiKeys
        allKeys.removeAll(where: { $0.id == apiKey.id })
        allApiKeys = allKeys
        var selectedKeys = selectedApiKeys
        selectedKeys.removeAll(where: { $0.serviceIdentifier == apiKey.serviceIdentifier })
        selectedApiKeys = selectedKeys
        return true
    }
    
    func selectedApiKey(for serviceIdentifier: TranslatorIdentifier) -> ApiKey? {
        lock.lock()
        defer { lock.unlock() }
        return selectedApiKeys.first(where: { $0.serviceIdentifier == serviceIdentifier})
    }

    func setSelectedApiKey(_ apiKey: ApiKey) {
        lock.lock()
        defer { lock.unlock() }
        var selectedKeys = selectedApiKeys
        selectedKeys.removeAll(where: { $0.serviceIdentifier == apiKey.serviceIdentifier })
        selectedKeys.append(apiKey)
        selectedApiKeys = selectedKeys
    }
    
    func deleteSelectedApiKey(for serviceIdentifier: TranslatorIdentifier) {
        lock.lock()
        defer { lock.unlock() }
        var selectedKeys = selectedApiKeys
        selectedKeys.removeAll(where: { $0.serviceIdentifier == serviceIdentifier })
        selectedApiKeys = selectedKeys
    }

    func secret(for id: ApiKeyId) -> String? {
        secretStore.readSecret(for: id)
    }

    func storeSecret(_ secret: String, for id: ApiKeyId) -> Bool {
        secretStore.writeSecret(secret, for: id)
    }
    
    // MARK: - UserDefaults
    private var allApiKeys: [ApiKey] {
        get {
            guard let data = userDefaults.object(forKey: Self.apiKeysStorageKey) as? Data else { return [] }
            return (try? JSONDecoder().decode([ApiKey].self, from: data)) ?? []
        }
        set {
            let data = try? JSONEncoder().encode(newValue)
            userDefaults.set(data, forKey: Self.apiKeysStorageKey)
        }
    }

    private var selectedApiKeys: [ApiKey] {
        get {
            guard let data = userDefaults.object(forKey: Self.selectedApiKeyKey) as? Data else { return [] }
            return (try? JSONDecoder().decode([ApiKey].self, from: data)) ?? []
        }
        set {
            let data = try? JSONEncoder().encode(newValue)
            userDefaults.set(data, forKey: Self.selectedApiKeyKey)
        }
    }

    // MARK: - Constants
    private static let apiKeysStorageKey = "APIKeyStorage"
    private static let selectedApiKeyKey = "SelectedAPIKey"

    private let secretStore: KeychainSecretStore
    private let userDefaults: UserDefaults
    private let lock = NSLock()
}
