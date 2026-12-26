import Foundation

struct Server: Identifiable, Codable {
  var id = UUID()
  var name = "", host = "", port = 445, share = "", path = ""
  var guest = false, sign = true, encrypt = false
}
struct Credentials: Codable {
  var user = "", password = "", domain = ""
}

// A context is leased exclusively for a whole operation, including close.
// The bounded pipeline limits the number of simultaneous leases.
final class Network: Storage, @unchecked Sendable {
  let distributed = true
  let retryTransient = true
  private let config: Server, auth: Credentials
  private let lock = NSLock()
  private var idle = [OpaquePointer]()
  var report: @Sendable (String) -> Void = { _ in }
  init(_ config: Server, _ auth: Credentials) {
    self.config = config
    self.auth = auth
  }
  deinit { idle.forEach { smb2_destroy_context($0) } }
  private func connect() throws -> OpaquePointer {
    guard !config.host.isEmpty, (1...65535).contains(config.port), !config.share.isEmpty,
      !config.share.contains("/"), !config.share.contains("\\"),
      let ctx = smb2_init_context()
    else { throw Failure("Check server, port and share") }
    smb2_set_timeout(ctx, 30)
    smb2_set_security_mode(ctx, 1)
    smb2_set_sign(ctx, config.sign && !config.guest ? 1 : 0)
    smb2_set_seal(ctx, config.encrypt ? 1 : 0)
    smb2_set_password(ctx, config.guest ? "" : auth.password)
    smb2_set_domain(ctx, config.guest ? "" : auth.domain)
    let host =
      config.host.contains(":") && !config.host.hasPrefix("[") ? "[\(config.host)]" : config.host
    let result = smb2_connect_share(
      ctx, host + ":\(config.port)", config.share, config.guest ? "Guest" : auth.user)
    if result != 0 {
      smb2_destroy_context(ctx)
      throw IOFailure(code: result == -1 ? EIO : -result, path: "Connecting to \(config.name)")
    }
    return ctx
  }
  private func session<T>(retry: Bool = true, _ op: (OpaquePointer) throws -> T) throws -> T {
    var attempt = 0
    while true {
      var leased = lock.withLock { idle.popLast() }
      do {
        if leased == nil { leased = try connect() }
        let ctx = leased!
        let value = try op(ctx)
        lock.withLock { idle.append(ctx) }
        return value
      } catch {
        if let ctx = leased { smb2_destroy_context(ctx) }
        guard retry || leased == nil, let failure = error as? IOFailure, failure.transient,
          attempt < 2
        else { throw error }
        report("Reconnecting — \(failure.localizedDescription)")
        Thread.sleep(forTimeInterval: Double(1 << attempt))
        attempt += 1
      }
    }
  }
  private func path(_ s: String) throws -> String {
    try checked(join(config.path, s), smb: true).trimmingCharacters(
      in: CharacterSet(charactersIn: "/"))
  }
  private func check(_ result: Int32, _ p: String) throws {
    if result < 0 { throw IOFailure(code: -result, path: p) }
  }
  private func last(_ ctx: OpaquePointer, _ p: String) -> IOFailure {
    let n = smb2_get_nterror(ctx)
    return IOFailure(code: n == 0 ? EIO : nterror_to_errno(UInt32(bitPattern: n)), path: p)
  }
  private func entry(_ name: String, _ s: smb2_stat_64) -> Entry {
    let kind: Entry.Kind =
      s.smb2_attributes & 0x400 != 0
      ? .other
      : s.smb2_type == SMB2_TYPE_FILE
        ? .file : s.smb2_type == SMB2_TYPE_DIRECTORY ? .directory : .other
    return Entry(
      name: name, kind: kind,
      ns: Int64(bitPattern: s.smb2_mtime &* 1_000_000_000 &+ s.smb2_mtime_nsec),
      size: Int(clamping: s.smb2_size))
  }
  func shares() throws -> [String] {
    var c = config
    c.share = "IPC$"
    return try Network(c, auth).session { ctx in
      guard let reply = smb2_share_enum_sync(ctx, SMB2_SHARE_INFO_1) else {
        throw last(ctx, "Listing shares")
      }
      defer { smb2_free_data(ctx, reply) }
      return (0..<Int(reply.pointee.entries_read)).compactMap { i in
        let share = reply.pointee.share_info.info_1[i]
        return share.type & 3 == 0 ? String(cString: share.netname) : nil
      }
    }
  }
  func list(_ p: String) throws -> [Entry] {
    try session { ctx in
      guard let d = smb2_opendir(ctx, try path(p)) else {
        throw last(ctx, p.isEmpty ? "Opening share" : p)
      }
      defer { smb2_closedir(ctx, d) }
      var entries = [Entry]()
      while let next = smb2_readdir(ctx, d)?.pointee {
        guard let name = String(validatingUTF8: next.name), name != ".", name != "..",
          !name.contains("/"), !name.contains("\\")
        else { continue }
        entries.append(entry(name, next.st))
      }
      return entries
    }
  }
  func info(_ p: String) throws -> Entry? {
    try session { ctx in
      var s = smb2_stat_64()
      let r = smb2_stat(ctx, try path(p), &s)
      if r == -ENOENT { return nil }
      try check(r, p)
      return entry(String(p.split(separator: "/").last ?? ""), s)
    }
  }
  func mkdir(_ p: String) throws {
    try session(retry: false) { try check(smb2_mkdir($0, try path(p)), p) }
  }
  func remove(_ p: String, directory: Bool) throws {
    let file = try path(p)
    try session(retry: false) {
      try check(directory ? smb2_rmdir($0, file) : smb2_unlink($0, file), p)
    }
  }
  func move(_ from: String, _ to: String, replace: Bool) throws {
    // Never blindly replay a rename after a lost reply.
    try session(retry: false) {
      try check(oxi_move($0, try path(from), try path(to), replace ? 1 : 0), from + " → " + to)
    }
  }
  func read(_ p: String, size: Int) throws -> Data {
    try session { ctx in
      guard let file = smb2_open(ctx, try path(p), O_RDONLY) else { throw last(ctx, p) }
      var data = Data(count: size)
      do {
        try data.withUnsafeMutableBytes { (buf: UnsafeMutableRawBufferPointer) in
          var n = 0
          while n < size {
            let count = min(Int(smb2_get_max_read_size(ctx)), size - n, 1 << 20)
            let r = smb2_pread(
              ctx, file, buf.baseAddress!.advanced(by: n).assumingMemoryBound(to: UInt8.self),
              UInt32(count), UInt64(n))
            try check(r, p)
            guard r > 0 else { throw Failure("Short read — \(p)") }
            n += Int(r)
          }
        }
      } catch {
        _ = smb2_close(ctx, file)
        throw error
      }
      try check(smb2_close(ctx, file), p)
      return data
    }
  }
  func write(_ p: String, data: Data) throws {
    try session(retry: false) { ctx in
      guard let file = smb2_open(ctx, try path(p), O_WRONLY | O_CREAT | O_EXCL) else {
        throw last(ctx, p)
      }
      do {
        try data.withUnsafeBytes { (buf: UnsafeRawBufferPointer) in
          var n = 0
          while n < data.count {
            let count = min(Int(smb2_get_max_write_size(ctx)), data.count - n, 1 << 20)
            let r = smb2_pwrite(
              ctx, file, buf.baseAddress!.advanced(by: n).assumingMemoryBound(to: UInt8.self),
              UInt32(count), UInt64(n))
            try check(r, p)
            guard r > 0 else { throw Failure("Short write — \(p)") }
            n += Int(r)
          }
        }
        try check(smb2_fsync(ctx, file), p)
      } catch {
        _ = smb2_close(ctx, file)
        throw error
      }
      try check(smb2_close(ctx, file), p)
    }
  }
}
