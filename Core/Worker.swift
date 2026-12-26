import Foundation

struct Journal: Codable {
  var batch: Batch?
  var completed = 0, input = 0, output = 0, skipped = 0
  var finished = false

}

// Index by exact filename bytes, matching the journal and SMB directory entries.
struct PNGStability {
  let startup: TimeInterval
  private var firstScan = true
  private var seen: [Data: (entry: Entry, since: TimeInterval)] = [:]

  init(startup: TimeInterval = Date().timeIntervalSince1970) { self.startup = startup }

  mutating func ready(
    _ frames: [Entry], minAge: Int, wall: TimeInterval = Date().timeIntervalSince1970,
    now: TimeInterval = ProcessInfo.processInfo.systemUptime
  ) -> [Entry] {
    var current: [Data: (entry: Entry, since: TimeInterval)] = [:]
    var result = [Entry]()
    for frame in frames where frame.size > 0 {
      let key = frame.id
      let modified = Double(frame.ns) / 1e9
      let since: TimeInterval
      if firstScan && modified < startup - 5 {
        since = now - 5
      } else if let old = seen[key], old.entry == frame {
        since = old.since
      } else {
        since = now
      }
      current[key] = (frame, since)
      if now - since >= 5 && wall - modified >= Double(max(5, minAge)) {
        result.append(frame)
      }
    }
    firstScan = false
    seen = current
    return result
  }
}

// One runner per job, serialized by the queue. Only the parent task edits state.
final class Worker {
  let storage: Storage, options: Options, control: Control, folder: URL
  let log: @Sendable (String) -> Void
  let onBatchChange: @Sendable (String?) -> Void
  private var journal: Journal
  private var copied = Set<Data>()
  /// PNGs found in oxygen/ at the last refresh, plus this worker's commits since.
  private var oxygenCount = 0
  private var oxygenChecked = Date.distantPast
  /// Eligible PNGs still unclaimed in the source folder as of the last scan.
  private var remainingFrames = 0
  private var stateURL: URL { folder.appendingPathComponent("state.json") }
  private var batch: Batch {
    get { journal.batch! }
    set { journal.batch = newValue }
  }
  init(
    _ storage: Storage, _ options: Options, _ control: Control, _ folder: URL,
    log: @escaping @Sendable (String) -> Void = { _ in },
    onBatchChange: @escaping @Sendable (String?) -> Void = { _ in }
  ) throws {
    self.storage = storage
    self.options = options
    self.control = control
    self.folder = folder
    self.log = log
    self.onBatchChange = onBatchChange
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let file = folder.appendingPathComponent("state.json")
    journal =
      FileManager.default.fileExists(atPath: file.path)
      ? try JSONDecoder().decode(Journal.self, from: Data(contentsOf: file)) : Journal()
    if !storage.distributed {
      // Rebuild the standalone index from completed batch summaries on resume.
      for url in try FileManager.default.contentsOfDirectory(
        at: folder, includingPropertiesForKeys: nil)
      where url.lastPathComponent.hasPrefix("results-") {
        let results = try JSONDecoder().decode([Record].self, from: Data(contentsOf: url))
        copied.formUnion(results.map { $0.entry.id })
      }
      copied.formUnion(journal.batch?.files.filter(\.released).map { $0.entry.id } ?? [])
    }
    control.update {
      $0.completed = journal.completed
      $0.input = journal.input
      $0.output = journal.output
      $0.skipped = journal.skipped
      // A real oxygen/ listing follows as soon as the worker starts.
      $0.processed = journal.completed
      $0.total = journal.completed + (journal.batch?.files.filter { !$0.released }.count ?? 0)
    }
  }
  private func persist() throws {
    try JSONEncoder().encode(journal).write(to: stateURL, options: .atomic)
  }
  /// Counts PNGs in oxygen/ so progress reflects the folder rather than only
  /// this worker's commits. Listing a large folder over SMB is expensive, so
  /// refreshes are throttled.
  private func refreshOxygen() throws {
    let listed = try storage.list("oxygen").filter { $0.eligible && $0.size > 0 }.count
    oxygenCount = max(oxygenCount, listed)
    oxygenChecked = Date()
  }
  private func refreshOxygenIfDue() throws {
    guard Date().timeIntervalSince(oxygenChecked) >= 5 else { return }
    try refreshOxygen()
  }
  /// Publishes folder-based progress: PNGs in oxygen/ against oxygen/ plus files
  /// claimed by this worker and PNGs still waiting in the source folder.
  private func publish(_ change: (inout Metrics) -> Void = { _ in }) {
    let claimed = journal.batch?.files.filter { !$0.released && !$0.committed }.count ?? 0
    control.update { metrics in
      change(&metrics)
      metrics.processed = oxygenCount
      metrics.total = oxygenCount + claimed + remainingFrames
    }
  }
  static func seed() -> String { "poxi_\(Int64.random(in:Int64.min...Int64.max))" }
  static func validBatch(_ s: String) -> Bool {
    guard s.hasPrefix("poxi_"), let n = Int64(s.dropFirst(5)) else { return false }
    return s == "poxi_\(n)"
  }
  private func create() throws {
    var name = ""
    if storage.distributed {
      while true {
        name = Self.seed()
        do {
          try storage.mkdir(name)
          break
        } catch let e as IOFailure where e.code == EEXIST { continue }
      }
    }
    journal.batch = Batch(name: name)
    try persist()
    if !name.isEmpty { onBatchChange(name) }
    control.update {
      $0.batch = name
      $0.compressed = 0
      $0.batchCount = 0
    }
    log("Created \(name.isEmpty ? "copy batch":name)")
  }
  private func claim(_ frames: [Entry]) throws {
    try create()
    for f in frames {
      try control.checkpoint()
      if batch.files.count >= options.batch { break }
      // A writer can resume while earlier candidates are being claimed.
      if let latest = try storage.info(f.name), latest != f { continue }
      control.update {
        $0.status = "Claiming"
        $0.names = f.name
      }
      if storage.distributed {
        batch.claiming = f
        try persist()
        let dest = join(batch.name, f.name)
        do { try storage.move(f.name, dest, replace: false) } catch {
          if let failure = error as? IOFailure, failure.code == EEXIST {
            batch.claiming = nil
            try persist()
            throw failure
          }
          let moved = try storage.info(dest)
          if moved == nil {
            if let e = error as? IOFailure, [ENOENT, ETXTBSY].contains(e.code),
              try storage.info(batch.name)?.kind == .directory, try storage.info(f.name) == nil
            {
              batch.claiming = nil
              journal.skipped += 1
              try persist()
              remainingFrames = max(0, remainingFrames - 1)
              publish { $0.skipped += 1 }
              if options.verbose { log("Claim lost — \(f.name)") }
              continue
            }
            throw error
          }
          guard moved == f else { throw Failure("Ambiguous claim — \(dest)") }
          log("Confirmed claim after lost reply — \(dest)")
        }
        batch.claiming = nil
      }
      batch.files.append(Record(entry: f))
      if storage.distributed { remainingFrames = max(0, remainingFrames - 1) }
      try persist()
      publish()
      if options.verbose { log("Accepted \(f.name) in \(batch.name)") }
    }
    try persist()
  }
  private func matches(_ path: String, _ record: Record) throws -> Bool {
    guard let hash = record.hash, let size = record.size, let f = try storage.info(path),
      f.kind == .file, f.size == size
    else { return false }
    return try digest(storage.read(path, size: size)) == hash
  }
  // Explicit adoption is available only for an operator-confirmed inactive batch.
  private func adopt(_ name: String) throws {
    guard Self.validBatch(name), storage.distributed, try storage.info(name)?.kind == .directory
    else { throw Failure("Invalid recovery folder") }
    let files = Entry.sorted(try storage.list(name))
    guard !files.isEmpty else { throw Failure("No originals to recover") }
    journal.batch = Batch(name: name, files: files.map { Record(entry: $0) })
    try persist()
    onBatchChange(name)
    log("Adopted \(name) by request")
  }
  private func process(recovery: Bool) async throws {
    let root = batch.name
    let stage = batch.staging
    control.update {
      $0.batch = root
      $0.status = recovery ? "Reconciling" : "Preparing"
    }
    if recovery {
      log("Reconciling \(root)")
      if !root.isEmpty { onBatchChange(root) }
      if let f = batch.claiming {
        if let claimed = try storage.info(join(root, f.name)) {
          guard claimed == f else { throw Failure("Changed during claim — \(f.name)") }
          batch.files.append(Record(entry: f))
        }
        batch.claiming = nil
        try persist()
      }
    }
    if !batch.files.isEmpty && !batch.files.allSatisfy(\.released) {
      if storage.distributed {
        if recovery { try storage.ensure(stage) } else { try storage.mkdir(stage) }
      }
      let existing = recovery || !storage.distributed ? try storage.list(stage) : []
      let staged = Dictionary(grouping: existing, by: \.id)
      var todo = [Int]()
      var compareExisting = Set<Int>()
      for i in batch.files.indices {
        try control.checkpoint()
        let r = batch.files[i]
        let f = r.entry
        if r.released { continue }
        control.update { $0.names = f.name }
        let output = join(stage, f.name)
        let target = join("oxygen", f.name)
        if recovery && r.hash != nil {
          if staged[f.id] != nil, try matches(output, r) {
            if !storage.distributed { batch.files[i].committed = true }
            continue
          }
          if staged[f.id] == nil, try matches(target, r) {
            batch.files[i].committed = true
            try persist()
            continue
          }
        }
        guard !r.committed else { throw Failure("Committed output changed — \(target)") }
        if let item = staged[f.id]?.first {
          guard storage.distributed, recovery, item.kind == .file,
            try storage.info(join(root, f.name)) == f
          else {
            throw Failure("Output already exists — \(output). Move it aside before retrying.")
          }
          // Only discard a partial staging file with a matching original.
          // For unknown batches, never remove a pre-existing output without checking it.
          if let originalHash = r.originalHash {
            guard try digest(storage.read(join(root, f.name), size: f.size)) == originalHash else {
              throw Failure("Original changed — \(f.name)")
            }
            try storage.remove(output, directory: false)
          } else {
            compareExisting.insert(i)
          }
        }
        todo.append(i)
      }
      control.update {
        $0.status = "Compressing"
        $0.batchCount = batch.files.count
        $0.compressed = batch.files.count - todo.count
      }
      let pipeline = Pipeline(
        storage: storage, options: options, control: control, cache: DeviceCache(folder: folder))
      try await pipeline.run(
        batch, indices: todo, compareExisting: compareExisting,
        saveInputHash: { i, input in
          self.batch.files[i].originalHash = input
          try self.persist()
        },
        save: { i, input, out in
          if compareExisting.contains(i) {
            let path = join(stage, self.batch.files[i].entry.name)
            guard try self.storage.info(path)?.size == out.count,
              try self.storage.read(path, size: out.count) == out
            else {
              throw Failure("Unverified staging file — move \(path) aside before recovery")
            }
          }
          self.batch.files[i].originalHash = input
          self.batch.files[i].size = out.count
          self.batch.files[i].hash = digest(out)
          try self.persist()
        },
        uploaded: { i in
          self.control.update { $0.sent += self.batch.files[i].size ?? 0 }
        })
      try control.checkpoint()
      // No commits before every output has passed the whole-batch barrier.
      let ready = Dictionary(grouping: try storage.list(stage), by: \.id)
      let originals = Dictionary(grouping: try storage.list(root), by: \.id)
      for r in batch.files where !r.released {
        let f = r.entry
        control.update { $0.names = f.name }
        if !r.committed {
          guard let out = ready[f.id]?.first, out.kind == .file, out.size == r.size, r.hash != nil
          else { throw Failure("Missing or short output — \(f.name)") }
        }
        if let original = originals[f.id]?.first {
          guard original == f else { throw Failure("Original changed — \(f.name)") }
        } else if !r.committed {
          throw Failure("Missing original — \(f.name)")
        }
      }
      for i in batch.files.indices where !batch.files[i].released {
        try control.checkpoint()
        let r = batch.files[i]
        let f = r.entry
        let target = join("oxygen", f.name)
        let src = join(root, f.name)
        let out = join(stage, f.name)
        control.update {
          $0.status = "Committing"
          $0.names = f.name
        }
        if !r.committed && storage.distributed {
          do { try storage.move(out, target, replace: true) } catch {
            guard try storage.info(out) == nil, try matches(target, r) else { throw error }
            log("Confirmed commit after lost reply — \(target)")
          }
        }
        guard let published = try storage.info(target), published.kind == .file,
          published.size == r.size
        else { throw Failure("Commit not confirmed — \(target)") }
        if !r.committed { oxygenCount += 1 }
        batch.files[i].committed = true
        try persist()
        if storage.distributed {
          if let original = try storage.info(src) {
            guard original == f else { throw Failure("Original changed — \(src)") }
            if recovery || options.verify {
              guard try digest(storage.read(src, size: f.size)) == r.originalHash,
                try matches(target, r)
              else { throw Failure("Contents changed — \(src)") }
            }
            try storage.remove(src, directory: false)
          }
        } else {
          copied.insert(f.id)
        }
        batch.files[i].released = true
        journal.completed += 1
        journal.input += f.size
        journal.output += r.size!
        try persist()
        if !storage.distributed { remainingFrames = max(0, remainingFrames - 1) }
        publish {
          $0.completed = journal.completed
          $0.input = journal.input
          $0.output = journal.output
        }
      }
    }
    if storage.distributed {
      for path in [stage, root] {
        if try storage.info(path) != nil {
          guard try storage.list(path).isEmpty else {
            throw Failure("Unexpected contents — \(path)")
          }
          try storage.remove(path, directory: true)
        }
      }
    }
    DeviceCache(folder: folder).clear()
    if !batch.files.isEmpty {
      let history = folder.appendingPathComponent("results-\(journal.completed).json")
      try JSONEncoder().encode(batch.files).write(to: history, options: .atomic)
    }
    log("Finished \(root.isEmpty ? "copy batch":root) — \(batch.files.count) files")
    journal.batch = nil
    try persist()
    if !root.isEmpty { onBatchChange(nil) }
    control.update {
      $0.names = ""
      $0.batch = ""
    }
  }
  func run(adopting: String? = nil) async throws {
    var attempts = 0
    while true {
      let completedBefore = journal.completed
      let batchBefore = journal.batch?.name
      do {
        try await execute(adopting: adopting)
        return
      } catch is Halt { throw Halt() } catch {
        if journal.completed != completedBefore || journal.batch?.name != batchBefore {
          attempts = 0
        }
        let canRetry = storage.retryTransient && (options.persistentRetries || attempts < 4)
        if let e = error as? IOFailure, e.transient, canRetry {
          let maxDelay = max(1, options.maxRetryDelay)
          let delay = min(maxDelay, 1 << min(attempts, 6))
          attempts += 1
          log(
            "Network interrupted — \(e.localizedDescription). Retrying in \(delay)s (attempt \(attempts))"
          )
          for remaining in stride(from: delay, through: 1, by: -1) {
            control.update { $0.status = "Reconnecting (\(remaining)s)" }
            try control.checkpoint()
            try await Task.sleep(nanoseconds: 1_000_000_000)
          }
          try control.checkpoint()
          continue
        }
        let m = control.snapshot
        control.update {
          $0.failed += 1
          $0.status = "Failed"
        }
        throw Failure("\(m.batch) \(m.names) — \(error.localizedDescription)")
      }
    }
  }
  private func execute(adopting: String?) async throws {
    try control.checkpoint()
    var stability = PNGStability()
    try storage.ensure("oxygen")
    try refreshOxygen()
    if let name = adopting, journal.batch == nil, !journal.finished, journal.completed == 0 {
      try adopt(name)
    }
    if journal.batch != nil { try await process(recovery: true) }
    var idle = 0
    while !journal.finished {
      try control.checkpoint(boundary: true)
      var frames = Entry.sorted(try storage.list(""))
      if !storage.distributed {
        frames.removeAll { copied.contains($0.id) }
      }
      frames.removeAll { $0.size == 0 }
      try refreshOxygenIfDue()
      remainingFrames = frames.count
      publish()
      let candidates = stability.ready(frames, minAge: options.minAge)
      if !frames.isEmpty { idle = 0 }
      if !candidates.isEmpty {
        try claim(candidates)
        try await process(recovery: false)
        continue
      }
      if frames.isEmpty && idle >= options.idle && !options.continuous {
        journal.finished = true
        try persist()
        break
      }
      control.update {
        $0.status = frames.isEmpty
          ? "Watching (\(idle)/\(options.idle)s)" : "Waiting for stable PNGs"
        $0.names = frames.first?.name ?? ""
      }
      try await Task.sleep(nanoseconds: 1_000_000_000)
      if frames.isEmpty { idle = min(options.idle, idle + 1) }
    }
    try refreshOxygen()
    remainingFrames = 0
    publish {
      $0.status = "Done"
      $0.names = ""
    }
  }
}
