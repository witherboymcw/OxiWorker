import Darwin
import Foundation

func require(_ ok: @autoclosure () throws -> Bool, _ msg: String) throws {
  if try !ok() { throw Failure("Assertion failed — " + msg) }
}

final class Interrupted: Storage, @unchecked Sendable {
  enum Fault { case read, write, claim, commit, remove, terminate }
  let disk: Disk, fault: Fault
  var distributed: Bool { true }
  init(_ disk: Disk, _ fault: Fault) {
    self.disk = disk
    self.fault = fault
  }
  func list(_ p: String) throws -> [Entry] { try disk.list(p) }
  func info(_ p: String) throws -> Entry? { try disk.info(p) }
  func mkdir(_ p: String) throws { try disk.mkdir(p) }
  func move(_ a: String, _ b: String, replace: Bool) throws {
    try disk.move(a, b, replace: replace)
    if fault == .terminate { exit(73) }
    if replace ? fault == .commit : fault == .claim { throw IOFailure(code: ECONNRESET, path: a) }
  }
  func remove(_ p: String, directory: Bool) throws {
    if !directory && fault == .remove { throw IOFailure(code: ENOTCONN, path: p) }
    try disk.remove(p, directory: directory)
  }
  func read(_ p: String, size: Int) throws -> Data {
    if fault == .read { throw IOFailure(code: EIO, path: p) }
    return try disk.read(p, size: size)
  }
  func write(_ p: String, data: Data) throws {
    if fault == .write {
      try disk.write(p, data: data.prefix(12))
      throw IOFailure(code: ECONNRESET, path: p)
    }
    try disk.write(p, data: data)
  }
}

final class TransientStorage: Storage, @unchecked Sendable {
  let disk: Disk
  let distributed = true
  let retryTransient = true
  private let lock = NSLock()
  var remainingFailures: Int
  var failOnWrite: Bool
  var readCount = 0
  init(_ disk: Disk, failures: Int, failOnWrite: Bool = false) {
    self.disk = disk
    self.remainingFailures = failures
    self.failOnWrite = failOnWrite
  }
  private func maybeFail(_ path: String) throws {
    let shouldFail = lock.withLock {
      if remainingFailures > 0 {
        remainingFailures -= 1
        return true
      }
      return false
    }
    if shouldFail { throw IOFailure(code: ECONNRESET, path: path) }
  }
  func list(_ p: String) throws -> [Entry] {
    if !failOnWrite { try maybeFail(p) }
    return try disk.list(p)
  }
  func info(_ p: String) throws -> Entry? { try disk.info(p) }
  func mkdir(_ p: String) throws { try disk.mkdir(p) }
  func move(_ a: String, _ b: String, replace: Bool) throws {
    try disk.move(a, b, replace: replace)
  }
  func remove(_ p: String, directory: Bool) throws { try disk.remove(p, directory: directory) }
  func read(_ p: String, size: Int) throws -> Data {
    lock.withLock { readCount += 1 }
    return try disk.read(p, size: size)
  }
  func write(_ p: String, data: Data) throws {
    if failOnWrite { try maybeFail(p) }
    try disk.write(p, data: data)
  }
}

@main struct Tests {
  static func main() async {
    do {
      try await tests()
      print("PASS", CommandLine.arguments.dropFirst().first ?? "core")
    } catch {
      print("FAIL", error.localizedDescription)
      exit(1)
    }
  }
  static func tests() async throws {
    let fm = FileManager.default
    let tmp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: tmp) }
    func fresh() throws -> URL {
      let url = tmp.appendingPathComponent(UUID().uuidString)
      try fm.createDirectory(at: url, withIntermediateDirectories: true)
      return url
    }
    let fixture = URL(fileURLWithPath: ".build/fixtures")
    let png = try Data(contentsOf: fixture.appendingPathComponent("frame_6_8.png"))
    var o = Options()
    o.idle = 0
    o.batch = 3
    o.verify = true
    let args = CommandLine.arguments
    if args.count > 1 {
      if args[1] == "smb" || args[1] == "mixed" {
        let s = Network(
          Server(
            name: "probe", host: "127.0.0.1", port: 15445, share: "frames", guest: true, sign: false
          ), Credentials())
        if args[1] == "mixed" {
          o.idle = 2
          let c = Control()
          s.report = { print($0) }
          try await Worker(s, o, c, fresh(), log: { print($0) }).run()
          print("completed", c.snapshot.completed, "skipped", c.snapshot.skipped)
          return
        }
        try require(try s.shares().contains("FRAMES"), "enumeration")
        for i in 0..<5 { try s.write("frame_空 \(i).png", data: png) }
        try s.mkdir("oxygen")
        try s.write("oxygen/frame_空 0.png", data: Data("replace".utf8))
        let c = Control()
        try await Worker(s, o, c, fresh(), log: { print($0) }).run()
        try require(c.snapshot.completed == 5, "SMB completed")
        try require(try s.list("oxygen").count == 5, "SMB contents")
        try require(try s.list("").count == 1, "SMB cleanup")
        return
      }
      let d = Disk(URL(fileURLWithPath: args[2]), distributed: true)
      let state = URL(fileURLWithPath: args[3])
      if args[1] == "kill" {
        try await Worker(Interrupted(d, .terminate), o, Control(), state).run()
        return
      }
      if args[1] == "volume" { o.batch = 50 }
      if args[1] == "race" {
        o.idle = 30
        o.batch = 5
        o.verify = false
      }
      let c = Control()
      try await Worker(d, o, c, state).run()
      print("completed", c.snapshot.completed, "skipped", c.snapshot.skipped)
      return
    }
    func optim(_ data: Data, _ settings: Options) throws -> Data {
      try Engine.optimize([Packet(index: 0, name: "test", data: data)], settings, limit: 64 << 20)[
        0
      ].data
    }
    for f in Entry.sorted(try Disk(fixture).list("")) {
      let data = try Data(contentsOf: fixture.appendingPathComponent(f.name))
      let ref = try Data(contentsOf: fixture.appendingPathComponent("reference/" + f.name))
      let result = try optim(data, o)
      try require(result == ref, "CLI parity " + f.name)
      try require(!result.contains(Data("Comment".utf8)), "metadata")
      let again = try optim(result, o)
      try require(try optim(again, o) == again, "unchanged")
    }
    print("PASS native CLI comparison, metadata, grayscale, RGB, alpha, 1/8/16-bit, unchanged")
    for level in 0...6 {
      var custom = o
      custom.level = level
      custom.strip = 1
      custom.alpha = level == 3
      custom.zopfli = level == 4
      let ref = try Data(contentsOf: fixture.appendingPathComponent("l\(level)/frame_6_8.png"))
      try require(try optim(png, custom) == ref, "preset \(level)")
    }
    print("PASS CLI levels 0 through 6, strip safe, alpha optimization, Zopfli")
    var fast = o
    fast.level = 0
    fast.strip = 0
    try require(try optim(png, fast).contains(Data("Comment".utf8)), "keep metadata")
    func peak() -> Int {
      var usage = rusage()
      getrusage(RUSAGE_SELF, &usage)
      return usage.ru_maxrss
    }
    for _ in 0..<30 { _ = try optim(png, fast) }
    let before = peak()
    for _ in 0..<500 { _ = try optim(png, fast) }
    try require(peak() - before < 64 << 20, "bounded native allocations")
    print("PASS 500 calls, peak RSS increase", peak() - before)
    let seeds = Set((0..<1000).map { _ in Worker.seed() })
    try require(
      seeds.count == 1000 && seeds.allSatisfy(Worker.validBatch)
        && seeds.contains { $0.hasPrefix("poxi_-") }, "seed")
    let name = "FrAmE_é 你好.PnG"
    let sorted = Entry.sorted(
      ["frame_2.png", "frame_1.png", "x.png", name, "frame_3.png"].map {
        Entry(name: $0, kind: .file, ns: $0 == "frame_3.png" ? 0 : 1, size: 1)
      })
    try require(sorted.map(\.name) == ["frame_3.png", name, "frame_1.png", "frame_2.png", "x.png"], "order")
    for fault in [Interrupted.Fault.read, .write, .claim, .commit, .remove] {
      let d = Disk(try fresh(), distributed: true)
      let state = try fresh()
      try d.write(name, data: png)
      try d.mkdir("oxygen")
      try d.write("oxygen/" + name, data: Data("old".utf8))
      do {
        try await Worker(Interrupted(d, fault), o, Control(), state).run()
        try require(fault == .claim || fault == .commit, "failure injection")
      } catch {
        guard fault != .claim && fault != .commit else { throw error }
        try require(try d.list("").contains { Worker.validBatch($0.name) }, "preserve batch")
      }
      let c = Control()
      try await Worker(d, o, c, state).run()
      try require(c.snapshot.completed == 1, "recovered")
      try require(try d.list("").count == 1, "cleanup")
      try require(try d.list("oxygen").first?.name == name, "name")
    }
    print(
      "PASS claim/commit reply loss, download, partial upload, delete failure, recovery and replacement"
    )
    let d = Disk(try fresh(), distributed: true)
    try d.write("frame_bad.png", data: Data(png.dropLast(3)))
    for i in 1...5 { try d.write("frame_\(i).png", data: png) }
    try d.mkdir("frame_dir.png")
    try fm.createSymbolicLink(
      at: d.url("frame_link.png"), withDestinationURL: d.url("frame_bad.png"))
    let c = Control()
    do {
      try await Worker(d, o, c, fresh()).run()
      throw Failure("bad PNG accepted")
    } catch { try require(error.localizedDescription.contains("frame_bad.png"), "corrupt") }
    let owned = try d.list("").first { Worker.validBatch($0.name) }!
    try require(try Entry.sorted(d.list(owned.name)).count == 3, "batch size")
    try require(try d.list("oxygen").isEmpty, "all-or-nothing validation")
    try require(try Entry.sorted(d.list("")).count == 3, "filter")
    let standalone = Disk(try fresh())
    try standalone.write(name, data: png)
    try await Worker(standalone, o, Control(), fresh()).run()
    try require(try standalone.read(name, size: png.count) == png, "standalone original")
    print("PASS corrupt input barrier, batch bounds, links, standalone")
    let isolated = Disk(try fresh(), distributed: true)
    try isolated.mkdir("poxi_-123")
    try isolated.mkdir("poxi_-123/done")
    try isolated.write("poxi_-123/" + name, data: png)
    try isolated.write("poxi_-123/done/" + name, data: optim(png, o))
    try await Worker(isolated, o, Control(), fresh()).run()
    try require(try isolated.info("poxi_-123/" + name) != nil, "never reclaim other batches")
    try await Worker(isolated, o, Control(), fresh()).run(adopting: "poxi_-123")
    try require(try isolated.info("oxygen/" + name) != nil, "explicit adoption")
    for request in [Control.Request.pause, .stop, .finish] {
      let d = Disk(try fresh(), distributed: true)
      let controls = Control()
      let state = try fresh()
      for i in 0..<5 { try d.write("frame_\(i).png", data: png) }
      var settings = o
      settings.verbose = true
      settings.batch = 2
      let runner = try Worker(
        d, settings, controls, state,
        log: { message in
          if message.hasPrefix("Accepted") { controls.request = request }
        })
      do {
        try await runner.run()
        throw Failure("checkpoint ignored")
      } catch is Halt {}
      let expected = request == .finish ? 2 : 0
      try require(controls.snapshot.completed == expected, "stop semantics")
      let resumed = Control()
      try await Worker(d, settings, resumed, state).run()
      try require(resumed.snapshot.completed == 5, "resume")
    }
    print("PASS private ownership, adoption, pause, safe stop and finish batch")
    var gate = PNGStability(startup: 100)
    func sample(_ name: String, _ sec: Int64, _ size: Int = 1) -> Entry {
      Entry(name: name, kind: .file, ns: sec * 1_000_000_000, size: size)
    }
    let old = sample("old.png", 90)
    let recent = sample("new.PNG", 99)
    let late = sample("late.png", 80)
    let changed = sample("new.PNG", 99, 2)
    let touched = sample("late.png", 104)
    try require(gate.ready([old, recent], minAge: 0, wall: 100, now: 0) == [old], "startup")
    try require(gate.ready([recent, late], minAge: 5, wall: 103, now: 3).isEmpty, "late")
    try require(gate.ready([changed, touched], minAge: 5, wall: 104, now: 4).isEmpty, "reset")
    try require(gate.ready([changed, touched], minAge: 5, wall: 108, now: 8).isEmpty, "too early")
    try require(gate.ready([changed, touched], minAge: 5, wall: 109, now: 9) == [changed, touched], "stable")
    print("PASS startup eligibility, backdated arrival, size and mtime resets")
    let watch = Disk(try fresh(), distributed: true)
    let wc = Control()
    var watchOptions = o
    watchOptions.idle = 2
    try watch.mkdir("oxygen")
    try watch.write("oxygen/frame_done.png", data: png)
    try watch.write("oxygen/notes.txt", data: Data("not a PNG".utf8))
    try watch.write("frame_a.png", data: png)
    let watchWorker = try Worker(watch, watchOptions, wc, fresh())
    async let watching: Void = watchWorker.run()
    try await Task.sleep(nanoseconds: 400_000_000)
    try require(try watch.info("frame_a.png") != nil, "fresh PNG held")
    try require(
      wc.snapshot.processed == 1 && wc.snapshot.total == 2,
      "oxygen PNG counts as processed, other files do not")
    try watch.write("frame_b.png", data: png)
    try await Task.sleep(nanoseconds: 2_000_000_000)
    try require(wc.snapshot.completed == 0, "stability precedes idle timeout")
    try require(
      wc.snapshot.processed == 1 && wc.snapshot.total == 3, "new frame raises the total")
    for _ in 0..<120 where wc.snapshot.completed < 2 {
      try require(wc.snapshot.total >= 3, "total never dips while a batch runs")
      try await Task.sleep(nanoseconds: 100_000_000)
    }
    try await watching
    try require(wc.snapshot.completed == 2, "final")
    try require(
      wc.snapshot.processed == 3 && wc.snapshot.total == 3,
      "final progress is oxygen PNGs over total PNGs")
    try require(try watch.list("oxygen").filter(\.eligible).count == 3, "retain all outputs")
    try require(try watch.list("").map(\.name) == ["oxygen"], "no returned sources")

    // Persistent retries (> 4 failures), device cache spill/restore, and batch tracking
    let retryDisk = Disk(try fresh(), distributed: true)
    try retryDisk.write("retry.png", data: png)
    let retryStore = TransientStorage(retryDisk, failures: 6, failOnWrite: false)
    var retryOptions = o
    retryOptions.maxRetryDelay = 1
    let retryState = try fresh()
    final class BatchRecorder: @unchecked Sendable {
      private let lock = NSLock()
      private var items = [String?]()
      func record(_ b: String?) { lock.withLock { items.append(b) } }
      var values: [String?] { lock.withLock { items } }
    }
    let recorder = BatchRecorder()
    let retryControl = Control()
    try await Worker(
      retryStore, retryOptions, retryControl, retryState,
      onBatchChange: { recorder.record($0) }
    ).run()
    let seenBatches = recorder.values
    try require(retryControl.snapshot.completed == 1, "persistent retry completed")
    try require(
      seenBatches.count == 2 && (seenBatches.first ?? nil).map(Worker.validBatch) == true
        && seenBatches.last == .some(nil), "batch tracking")

    let spillDisk = Disk(try fresh(), distributed: true)
    try spillDisk.write("spill.png", data: png)
    let spillState = try fresh()
    let failingUpload = Interrupted(spillDisk, .write)
    do {
      try await Worker(failingUpload, o, Control(), spillState).run()
      throw Failure("expected upload failure")
    } catch {}
    let cacheDir = spillState.appendingPathComponent("cache", isDirectory: true)
    let cachedFiles = try fm.contentsOfDirectory(atPath: cacheDir.path)
    try require(cachedFiles.contains { $0.hasSuffix(".out") }, "spilled compressed output to device storage")
    let resumeStore = TransientStorage(spillDisk, failures: 0, failOnWrite: false)
    var noVerify = o
    noVerify.verify = false
    let resumeControl = Control()
    try await Worker(resumeStore, noVerify, resumeControl, spillState).run()
    try require(resumeControl.snapshot.completed == 1, "resumed from device cache")
    try require(!fm.fileExists(atPath: cacheDir.path), "cleared device cache after completion")
    print("PASS persistent retries (>4), device cache spill/restore, and poxi_* batch tracking")
  }
}
