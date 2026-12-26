import Darwin
import Foundation

struct Failure: LocalizedError {
  let message: String
  init(_ message: String) { self.message = message }
  var errorDescription: String? { message }
}

struct IOFailure: LocalizedError {
  let code: Int32
  let path: String
  var transient: Bool {
    [
      EIO, ETIMEDOUT, ENOTCONN, ECONNRESET, ECONNREFUSED, EPIPE, ENETDOWN, ENETUNREACH,
      EHOSTUNREACH, EHOSTDOWN, ENETRESET, ESHUTDOWN, ENXIO, ECONNABORTED, EAGAIN, EBUSY,
    ].contains(code)
  }
  var errorDescription: String? { "\(path) — \(String(cString:strerror(code))) (\(code))" }
}

struct Entry: Codable, Equatable, Identifiable {
  enum Kind: String, Codable { case file, directory, other }
  let name: String
  let kind: Kind
  let ns: Int64
  let size: Int
  var id: Data { Data(name.utf8) }
  var eligible: Bool {
    let lower = name.lowercased()
    return kind == .file && lower.hasSuffix(".png")
  }
  static func == (a: Self, b: Self) -> Bool {
    a.ns == b.ns && a.size == b.size && a.kind == b.kind && a.name.utf8.elementsEqual(b.name.utf8)
  }
  static func sorted(_ entries: [Self]) -> [Self] {
    entries.filter(\.eligible).sorted {
      if $0.ns != $1.ns { return $0.ns < $1.ns }
      if !$0.name.utf8.elementsEqual($1.name.utf8) {
        return $0.name.utf8.lexicographicallyPrecedes($1.name.utf8)
      }
      return $0.size < $1.size
    }
  }
}

func checked(_ path: String, smb: Bool = false) throws -> String {
  guard !path.contains("\0"), !path.hasPrefix("/"),
    !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
    !smb || (!path.contains("\\") && !path.contains(":"))
  else { throw Failure("Unsafe relative path \(path)") }
  return path
}
func join(_ base: String, _ name: String) -> String { base.isEmpty ? name : base + "/" + name }

protocol Storage: AnyObject, Sendable {
  var distributed: Bool { get }
  var retryTransient: Bool { get }
  func list(_ path: String) throws -> [Entry]
  func info(_ path: String) throws -> Entry?
  func mkdir(_ path: String) throws
  func move(_ from: String, _ to: String, replace: Bool) throws
  func remove(_ path: String, directory: Bool) throws
  func read(_ path: String, size: Int) throws -> Data
  func write(_ path: String, data: Data) throws
}
extension Storage {
  var retryTransient: Bool { false }
  func ensure(_ path: String) throws {
    // Only for shared oxygen/ and owned done/. Exclusive batch creation never
    // takes this path. Some servers report a generic error on existing folders.
    do { try mkdir(path) } catch {
      guard try info(path)?.kind == .directory else { throw error }
    }
  }
}

// Document providers are always copy-only. POSIX mode is reserved for verified local roots.
final class Disk: Storage, @unchecked Sendable {
  let root: URL
  let distributed: Bool
  private let scope: URL?
  init(_ root: URL, distributed: Bool = false, scope: URL? = nil) {
    self.root = root
    self.distributed = distributed
    self.scope = scope
  }
  deinit { scope?.stopAccessingSecurityScopedResource() }
  func url(_ path: String) throws -> URL {
    let path = try checked(path)
    var u = root
    for part in path.split(separator: "/").dropLast() {
      u.appendPathComponent(String(part))
      var st = stat()
      guard lstat(u.path, &st) == 0, st.st_mode & S_IFMT == S_IFDIR else {
        throw Failure("Unavailable or unsafe directory \(part)")
      }
    }
    return path.isEmpty ? root : root.appendingPathComponent(path)
  }
  func info(_ path: String) throws -> Entry? {
    let u = try url(path)
    var st = stat()
    if lstat(u.path, &st) != 0 {
      if errno == ENOENT { return nil }
      throw IOFailure(code: errno, path: path)
    }
    let mode = st.st_mode & S_IFMT
    return Entry(
      name: u.lastPathComponent,
      kind: mode == S_IFREG ? .file : mode == S_IFDIR ? .directory : .other,
      ns: Int64(st.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(st.st_mtimespec.tv_nsec),
      size: Int(st.st_size))
  }
  func list(_ path: String) throws -> [Entry] {
    guard try info(path)?.kind == .directory else {
      throw Failure("Folder unavailable. Reconnect or choose it again.")
    }
    return try FileManager.default.contentsOfDirectory(atPath: url(path).path).compactMap {
      try info(join(path, $0))
    }
  }
  func mkdir(_ path: String) throws {
    if Darwin.mkdir(try url(path).path, 0o755) != 0 { throw IOFailure(code: errno, path: path) }
  }
  func move(_ from: String, _ to: String, replace: Bool) throws {
    guard distributed else { throw Failure("This provider does not guarantee atomic moves") }
    if renamex_np(try url(from).path, try url(to).path, replace ? 0 : UInt32(RENAME_EXCL)) != 0 {
      throw IOFailure(code: errno, path: from)
    }
  }
  func remove(_ path: String, directory: Bool) throws {
    guard distributed else { throw Failure("Copy-only location") }
    let p = try url(path).path
    if (directory ? rmdir(p) : unlink(p)) != 0 { throw IOFailure(code: errno, path: path) }
  }
  func read(_ path: String, size: Int) throws -> Data {
    let u = try url(path)
    func load(_ file: URL) throws -> Data {
      let fd = open(file.path, O_RDONLY | O_NOFOLLOW)
      guard fd >= 0 else { throw IOFailure(code: errno, path: path) }
      let h = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
      defer { try? h.close() }
      guard let d = try h.read(upToCount: size + 1), d.count == size else {
        throw Failure("Changed during read — \(path)")
      }
      return d
    }
    if distributed { return try load(u) }
    var result: Result<Data, Error>?
    var error: NSError?
    NSFileCoordinator().coordinate(readingItemAt: u, options: [], error: &error) { scoped in
      result = Result { try load(scoped) }
    }
    if let error { throw error }
    guard let result else { throw Failure("Could not download \(path)") }
    return try result.get()
  }
  func write(_ path: String, data: Data) throws {
    let u = try url(path)
    func store(_ file: URL) throws {
      let fd = open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o644)
      guard fd >= 0 else { throw IOFailure(code: errno, path: path) }
      let h = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
      try h.write(contentsOf: data)
      try h.synchronize()
      try h.close()
    }
    if distributed { return try store(u) }
    var result: Result<Void, Error>?
    var error: NSError?
    NSFileCoordinator().coordinate(writingItemAt: u, options: [], error: &error) { scoped in
      result = Result { try store(scoped) }
    }
    if let error { throw error }
    guard let result else { throw Failure("Could not write \(path)") }
    try result.get()
  }
}
