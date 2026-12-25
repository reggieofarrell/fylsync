// SPDX-License-Identifier: GPL-3.0-only
#if FYLSYNC_TEST_KEYCHAIN
import Foundation
import Security

// Opt-in only. Fake data, a random service and the same real Keychain calls as the app.
func testKeychain(_ first: GoogleCredential, _ other: DriveAccount) throws {
    let service = GoogleCredential.service
    precondition(service.hasPrefix("FylSync-Isolated-Test-"))
    let query: [String:Any] = [kSecClass as String:kSecClassGenericPassword, kSecAttrService as String:service]
    defer { SecItemDelete(query as CFDictionary) }
    let id = first.account!.id
    let second = GoogleCredential(client: first.client, refresh: "second fixture", account: other)
    var old = query
    old[kSecAttrAccount as String] = "desktop"
    old[kSecValueData as String] = try JSONEncoder().encode(first)
    guard SecItemAdd(old as CFDictionary, nil) == errSecSuccess else { throw FylSyncError("Couldn’t create test fixture.") }
    func require(_ condition: @autoclosure () throws -> Bool) throws {
        guard try condition() else { throw FylSyncError("Keychain isolation check failed") }
    }
    try require(try GoogleCredential.inventory().0 == [first.account!.login])
    try second.save()
    try require(try GoogleCredential.load(id).refresh == first.refresh)
    try require(try GoogleCredential.load(other.id).refresh == second.refresh)
    try first.save()
    try require((try? GoogleCredential.previous()) == nil)
    try require(try GoogleCredential.inventory().0.count == 2)
    try GoogleCredential(client: first.client, refresh: "new fixture", account:first.account).save()
    try require(try GoogleCredential.load(id).refresh == "new fixture")
    try GoogleCredential.remove(id)
    try require((try? GoogleCredential.load(id)) == nil)
    try require(try GoogleCredential.inventory().0 == [other.login])
    try require(try GoogleCredential.load(other.id).refresh == second.refresh)
    try GoogleCredential.remove(other.id)
    try require(try GoogleCredential.inventory().0.isEmpty)
    print("PASS – disposable Keychain migration, separate credentials, replacement, removal and cleanup")
}
#endif
