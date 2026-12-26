import SwiftUI
import Foundation
import Security

enum Vault {
  static func query(_ id: UUID) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: Bundle.main.bundleIdentifier! + ".smb",
      kSecAttrAccount as String: id.uuidString,
    ]
  }
  static func save(_ credentials: Credentials, _ id: UUID) throws {
    let key = query(id)
    let fields =
      [
        kSecValueData as String: try JSONEncoder().encode(credentials),
        kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
      ] as [String: Any]
    var result = SecItemUpdate(key as CFDictionary, fields as CFDictionary)
    if result == errSecItemNotFound {
      result = SecItemAdd(key.merging(fields) { $1 } as CFDictionary, nil)
    }
    guard result == errSecSuccess else {
      throw Failure("Could not save Keychain entry (\(result))")
    }
  }
  static func read(_ id: UUID) throws -> Credentials {
    var key = query(id)
    key[kSecReturnData as String] = true
    var item: CFTypeRef?
    guard SecItemCopyMatching(key as CFDictionary, &item) == errSecSuccess, let data = item as? Data
    else { throw Failure("Credentials unavailable. Unlock this device or update the connection.") }
    return try JSONDecoder().decode(Credentials.self, from: data)
  }
  static func remove(_ id: UUID) { SecItemDelete(query(id) as CFDictionary) }
}

struct Location: Identifiable, Codable {
  var id = UUID()
  var label: String
  var server: Server?
  var bookmark: Data?
  var path = ""
  var source: String { server.map { join($0.share, path) } ?? join(label, path) }
  var title: String { server?.name ?? "Files" }
  static func picked(_ url: URL) throws -> Self {
    let ok = url.startAccessingSecurityScopedResource()
    defer { if ok { url.stopAccessingSecurityScopedResource() } }
    return Location(
      label: url.lastPathComponent,
      bookmark: try url.bookmarkData(
        options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil))
  }
  func open() throws -> Storage {
    if var server {
      server.path = try checked(path, smb: true)
      return Network(server, server.guest ? Credentials() : try Vault.read(server.id))
    }
    guard let bookmark else { throw Failure("Choose the folder again in Files.") }
    var stale = false
    let root = try URL(
      resolvingBookmarkData: bookmark, options: .withoutUI, relativeTo: nil,
      bookmarkDataIsStale: &stale)
    guard !stale else { throw Failure("Folder access expired. Choose this folder again in Files.") }
    let access = root.startAccessingSecurityScopedResource()
    let disk = Disk(root, scope: access ? root : nil)
    if path.isEmpty { return disk }
    let sub = try disk.url(path)
    guard try disk.info(path)?.kind == .directory else { throw Failure("Folder unavailable") }
    return Disk(sub, scope: root.startAccessingSecurityScopedResource() ? root : nil)
  }
}
struct Job: Identifiable, Codable {
  enum State: String, Codable { case pending, active, paused, stopped, failed, completed }
  var id = UUID()
  var location: Location
  var state = State.pending
  var cleared: Bool?  // Older queue files omit this key.
  var adoption: String?
  var issue: String?
  var seconds = 0
  var count = 0
  var folder: URL { Library.root.appendingPathComponent(id.uuidString) }
}
struct RememberedBatch: Codable {
  var location: Location
  var batch: String
  var jobID: UUID?
  var updated = Date()
}

struct Library: Codable {
  static let root = FileManager.default.urls(
    for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("OxiWorker")
  static let file = root.appendingPathComponent("queue.json")
  var options = Options()
  var servers = [Server]()
  var recent = [Location]()
  var jobs = [Job]()
  var lastBatch: RememberedBatch?
  var queued: [Job] { jobs.filter { $0.cleared != true } }
  var clearedTasks: [Job] { jobs.filter { $0.cleared == true } }

  // Hide entries without discarding recovery journals, history or source files.
  mutating func clearTasks(_ id: UUID? = nil) {
    for i in jobs.indices where jobs[i].state != .active && (id == nil || jobs[i].id == id) {
      jobs[i].cleared = true
    }
  }

  mutating func restoreTask(_ id: UUID) {
    if let i = jobs.firstIndex(where: { $0.id == id }) { jobs[i].cleared = nil }
  }

  var events = [String]()
  mutating func movePendingJobs(from source: IndexSet, to destination: Int) {
    var pendingIndices = [Int]()
    for i in jobs.indices where jobs[i].cleared != true && jobs[i].state == .pending {
      pendingIndices.append(i)
    }
    var pendingJobs = pendingIndices.map { jobs[$0] }
    pendingJobs.move(fromOffsets: source, toOffset: destination)
    for (offset, idx) in pendingIndices.enumerated() {
      jobs[idx] = pendingJobs[offset]
    }
  }

  func save() throws {
    try FileManager.default.createDirectory(at: Self.root, withIntermediateDirectories: true)
    try JSONEncoder().encode(self).write(to: Self.file, options: .atomic)
  }
}
