import Foundation
import Testing
@testable import BoxSyncCore

/// Upgrading from the builds before the File Provider drive must carry the pinned host key over, never pin anew.
struct KeychainMigrationTests {
    final class FakeItems: KeychainItems, @unchecked Sendable {
        struct Denied: Error {}
        var items: [String: Data]
        var unreadable = false, cannotAdd = false, cannotDelete = false
        private(set) var log: [String] = []
        init(_ items: [String: String] = [:]) { self.items = items.mapValues { Data($0.utf8) } }

        func accounts() throws -> [String] { items.keys.sorted() }
        func read(_ account: String) throws -> Data? {
            if unreadable { throw Denied() }
            return items[account]
        }
        func add(_ data: Data, account: String) throws {
            if cannotAdd { throw Denied() }
            log.append("add \(account)"); items[account] = data
        }
        func delete(_ account: String) throws {
            if cannotDelete { throw Denied() }
            log.append("delete \(account)"); items[account] = nil
        }
        func value(_ account: String) -> String? { items[account].map { String(decoding: $0, as: UTF8.self) } }
    }

    let pin = "hostkey:box.example:23", pw = "u1@box.example"

    @Test func pinAndPasswordMoveAndTheOldItemsGoOnlyAfterTheCopy() throws {
        let old = FakeItems([pin: "ssh-ed25519 AAAA-old", pw: "secret"]), new = FakeItems()
        try Keychain.migrate(from: old, to: new)
        #expect(new.value(pin) == "ssh-ed25519 AAAA-old")
        #expect(new.value(pw) == "secret")
        #expect(old.items.isEmpty)
    }

    @Test func failedCopyKeepsTheOldPinAndThrows() {
        let old = FakeItems([pin: "ssh-ed25519 AAAA-old"]), new = FakeItems()
        new.cannotAdd = true
        #expect(throws: (any Error).self) { try Keychain.migrate(from: old, to: new) }
        #expect(old.value(pin) == "ssh-ed25519 AAAA-old")
        #expect(old.log.isEmpty)
    }

    @Test func unreadableOldItemThrows() {
        let old = FakeItems([pin: "ssh-ed25519 AAAA-old"]), new = FakeItems()
        old.unreadable = true
        #expect(throws: (any Error).self) { try Keychain.migrate(from: old, to: new) }
        #expect(new.items.isEmpty)
    }

    @Test func pinMadeSinceTheUpgradeIsReplacedByTheOldOne() throws {
        let old = FakeItems([pin: "ssh-ed25519 AAAA-old"]), new = FakeItems([pin: "ssh-ed25519 AAAA-mitm"])
        try Keychain.migrate(from: old, to: new)
        #expect(new.value(pin) == "ssh-ed25519 AAAA-old")
        #expect(old.items.isEmpty)
    }

    @Test func failedReplaceKeepsTheOldPinAndThrows() {
        let old = FakeItems([pin: "ssh-ed25519 AAAA-old"]), new = FakeItems([pin: "ssh-ed25519 AAAA-mitm"])
        new.cannotAdd = true
        #expect(throws: (any Error).self) { try Keychain.migrate(from: old, to: new) }
        #expect(old.value(pin) == "ssh-ed25519 AAAA-old")
    }

    @Test func passwordTypedSinceTheUpgradeWins() throws {
        let old = FakeItems([pw: "old"]), new = FakeItems([pw: "new"])
        try Keychain.migrate(from: old, to: new)
        #expect(new.value(pw) == "new")
        #expect(old.items.isEmpty)
    }

    @Test func leftoverOldItemDoesNotFailTheMigration() throws {
        let old = FakeItems([pin: "k"]), new = FakeItems()
        old.cannotDelete = true
        try Keychain.migrate(from: old, to: new)
        #expect(new.value(pin) == "k")
        try Keychain.migrate(from: old, to: new)   // the next start: same key already there, no conflict
    }

    /// Refused before settings, password or host key are read, so no SSH connection is opened.
    @Test func noConnectionBeforeTheMigrationRan() async {
        let session = BoxSession.shared(migrated: { false })
        await #expect { try await session.run { _ in 0 } } throws: { ($0 as? NotConfigured)?.detail == BoxSession.migrationPending }
    }
}
