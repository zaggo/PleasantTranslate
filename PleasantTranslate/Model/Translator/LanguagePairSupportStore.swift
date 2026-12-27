//
//  LanguagePairSupportStore.swift
//  PleasantTranslate
//
//  Copyright © 2026 Pleasant Software, Freiburg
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

import Combine
import Foundation

enum LanguagePairSupportStatus: String, Codable {
    case supported
    case unsupported
}

struct LanguagePairSupportEntry: Codable, Equatable {
    let status: LanguagePairSupportStatus
    let reason: String?
}

/// Thread-safe, UserDefaults-backed cache of language-pair support results keyed by translator, model, source, and target.
final class LanguagePairSupportStore: ObservableObject, @unchecked Sendable {
    static let shared = LanguagePairSupportStore()

    private static let userDefaultsKey = "languagePairSupportCache"

    private let userDefaults: UserDefaults
    private let lock = NSLock()
    private var entries: [String: LanguagePairSupportEntry]

    init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
        self.entries = Self.loadEntries(from: userDefaults)
    }

    func entry(translator: String, model: String, source: String, target: String) -> LanguagePairSupportEntry? {
        let key = makeKey(translator: translator, model: model, source: source, target: target)
        lock.lock()
        defer { lock.unlock() }
        return entries[key]
    }

    func status(translator: String, model: String, source: String, target: String) -> LanguagePairSupportStatus? {
        entry(translator: translator, model: model, source: source, target: target)?.status
    }

    func setStatus(_ status: LanguagePairSupportStatus, reason: String?, translator: String, model: String, source: String, target: String) {
        let key = makeKey(translator: translator, model: model, source: source, target: target)
        let newEntry = LanguagePairSupportEntry(status: status, reason: reason)
        lock.lock()
        entries[key] = newEntry
        saveLocked()
        lock.unlock()
        notifyChange()
    }

    func clear(translator: String, model: String, source: String, target: String) {
        let key = makeKey(translator: translator, model: model, source: source, target: target)
        lock.lock()
        let removed = entries.removeValue(forKey: key)
        if removed != nil {
            saveLocked()
        }
        lock.unlock()
        if removed != nil {
            notifyChange()
        }
    }

    func clearAll() {
        lock.lock()
        let hadEntries = !entries.isEmpty
        if hadEntries {
            entries.removeAll()
            saveLocked()
        }
        lock.unlock()
        if hadEntries {
            notifyChange()
        }
    }

    private func makeKey(translator: String, model: String, source: String, target: String) -> String {
        "\(translator)\u{001F}\(model)\u{001F}\(source)\u{001F}\(target)"
    }

    private static func loadEntries(from userDefaults: UserDefaults) -> [String: LanguagePairSupportEntry] {
        guard let data = userDefaults.data(forKey: userDefaultsKey) else {
            return [:]
        }
        return (try? JSONDecoder().decode([String: LanguagePairSupportEntry].self, from: data)) ?? [:]
    }

    private func saveLocked() {
        guard let data = try? JSONEncoder().encode(entries) else {
            return
        }
        userDefaults.set(data, forKey: Self.userDefaultsKey)
    }

    private func notifyChange() {
        Task { @MainActor [weak self] in
            self?.objectWillChange.send()
        }
    }
}
