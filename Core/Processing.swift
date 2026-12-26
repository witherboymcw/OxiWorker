import CryptoKit
import Foundation
import Oxi

struct Options: Codable {
  var level = 7, strip = 2, alpha = false, zopfli = false, verify = false
  var batch = 50, idle = 30, minAge = 5, continuous = false
  var downloads = 2, uploads = 2, prefetch = 2, memoryMB = 0
  var thermal = true, critical = true, autoResume = true, power = false, awake = false
  var persistentRetries = true, maxRetryDelay = 60
  var verbose = false, worker = "OxiWorker", identifier = UUID()
  init() {}
  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    let d = Options()
    level = try c.decodeIfPresent(Int.self, forKey: .level) ?? d.level
    strip = try c.decodeIfPresent(Int.self, forKey: .strip) ?? d.strip
    alpha = try c.decodeIfPresent(Bool.self, forKey: .alpha) ?? d.alpha
    zopfli = try c.decodeIfPresent(Bool.self, forKey: .zopfli) ?? d.zopfli
    verify = try c.decodeIfPresent(Bool.self, forKey: .verify) ?? d.verify
    batch = try c.decodeIfPresent(Int.self, forKey: .batch) ?? d.batch
    idle = try c.decodeIfPresent(Int.self, forKey: .idle) ?? d.idle
    minAge = try c.decodeIfPresent(Int.self, forKey: .minAge) ?? d.minAge
    continuous = try c.decodeIfPresent(Bool.self, forKey: .continuous) ?? d.continuous
    downloads = try c.decodeIfPresent(Int.self, forKey: .downloads) ?? d.downloads
    uploads = try c.decodeIfPresent(Int.self, forKey: .uploads) ?? d.uploads
    prefetch = try c.decodeIfPresent(Int.self, forKey: .prefetch) ?? d.prefetch
    memoryMB = try c.decodeIfPresent(Int.self, forKey: .memoryMB) ?? d.memoryMB
    thermal = try c.decodeIfPresent(Bool.self, forKey: .thermal) ?? d.thermal
    critical = try c.decodeIfPresent(Bool.self, forKey: .critical) ?? d.critical
    autoResume = try c.decodeIfPresent(Bool.self, forKey: .autoResume) ?? d.autoResume
    power = try c.decodeIfPresent(Bool.self, forKey: .power) ?? d.power
    awake = try c.decodeIfPresent(Bool.self, forKey: .awake) ?? d.awake
    persistentRetries =
      try c.decodeIfPresent(Bool.self, forKey: .persistentRetries) ?? d.persistentRetries
    maxRetryDelay = try c.decodeIfPresent(Int.self, forKey: .maxRetryDelay) ?? d.maxRetryDelay
    verbose = try c.decodeIfPresent(Bool.self, forKey: .verbose) ?? d.verbose
    worker = try c.decodeIfPresent(String.self, forKey: .worker) ?? d.worker
    identifier = try c.decodeIfPresent(UUID.self, forKey: .identifier) ?? d.identifier
  }
  var budget: Int {
    let auto = Int(ProcessInfo.processInfo.physicalMemory / 32)
    return memoryMB > 0 ? memoryMB << 20 : min(256 << 20, max(48 << 20, auto))
  }
}

func digest(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }

struct Packet {
  let index: Int
  let name: String
  let data: Data
  // A private, immediately unlinked mapping lets iOS evict large prefetched
  // buffers under pressure. Normal processing incurs no temporary file I/O.
  func spillIfNeeded(_ pressure: Bool) throws -> Packet {
    guard pressure && data.count >= 4 << 20 else { return self }
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    try data.write(to: url, options: .withoutOverwriting)
    return Packet(index: index, name: name, data: try Data(contentsOf: url, options: .alwaysMapped))
  }
  var raw: Int {
    guard data.count >= 26 else { return Int.max }
    func word(_ start: Int) -> Int { data[start..<(start + 4)].reduce(0) { $0 * 256 + Int($1) } }
    let w = word(16)
    let h = word(20)
    guard w <= 100000, h <= 100000 else { return Int.max }
    let channels = [0: 1, 2: 3, 3: 1, 4: 2, 6: 4][Int(data[25])] ?? 4
    return h * (1 + (w * channels * Int(data[24]) + 7) / 8)
  }
}

enum Engine {
  static func optimize(_ packets: [Packet], _ options: Options, limit: Int) throws -> [Packet] {
    let data = packets.map { $0.data as NSData }
    var items = data.map {
      OxiItem(
        input: $0.bytes.assumingMemoryBound(to: UInt8.self), length: $0.length, output: nil,
        size: 0, error: nil)
    }
    defer { for i in items.indices { oxi_release(&items[i]) } }
    let settings = OxiOptions(
      level: UInt8(options.level), strip: UInt8(options.strip), alpha: options.alpha ? 1 : 0,
      zopfli: options.zopfli ? 1 : 0, verify: options.verify ? 1 : 0, raw_limit: limit)
    let count = items.count
    let rc = withExtendedLifetime(data) { oxi_batch(&items, count, settings) }
    guard rc == 0 else {
      throw Failure("Native engine failed — \(packets.map(\.name).joined(separator:", "))")
    }
    return try items.enumerated().map { i, item in
      let p = packets[i]
      if let e = item.error { throw Failure("\(p.name) — \(String(cString:e))") }
      guard let out = item.output, item.size > 0, item.size <= p.data.count else {
        throw Failure("Invalid output for \(p.name)")
      }
      return Packet(index: p.index, name: p.name, data: Data(bytes: out, count: item.size))
    }
  }
}

struct Metrics {
  var status = "Ready", batch = "", names = ""
  var total = 0, completed = 0, skipped = 0, failed = 0, compressed = 0, batchCount = 0
  var input = 0, output = 0, received = 0, sent = 0
}
struct Halt: Error {}
final class Control: @unchecked Sendable {
  enum Request { case run, pause, stop, finish }
  private let lock = NSLock()
  private var action = Request.run, lowUntil = Date.distantPast
  private var metrics = Metrics()
  var request: Request {
    get { lock.withLock { action } }
    set { lock.withLock { action = newValue } }
  }
  func pressure() { lock.withLock { lowUntil = Date().addingTimeInterval(60) } }
  var low: Bool { lock.withLock { lowUntil > Date() } }
  func update(_ fn: (inout Metrics) -> Void) { lock.withLock { fn(&metrics) } }
  var snapshot: Metrics { lock.withLock { metrics } }
  func checkpoint(boundary: Bool = false) throws {
    let a = request
    if a == .pause || a == .stop || (boundary && a == .finish) || Task.isCancelled { throw Halt() }
  }
}

struct Record: Codable {
  let entry: Entry
  var size: Int?
  var hash: Data?
  var originalHash: Data?
  var committed = false
  var released = false
}
struct Batch: Codable {
  var name: String
  var files = [Record]()
  var claiming: Entry?
  var originalRoot: String { name }
  var staging: String { name.isEmpty ? "oxygen" : name + "/done" }
}

enum Phase {
  case loaded(Packet)
  case compressed([Packet])
  case uploaded(Int)
}

// Persistent per-job device cache for downloaded inputs and compressed outputs
// when a transfer fails, disconnects, or is paused/stopped.
struct DeviceCache {
  let root: URL
  init(folder: URL) { self.root = folder.appendingPathComponent("cache", isDirectory: true) }
  private func key(_ entryID: Data) -> String {
    digest(entryID).map { String(format: "%02x", $0) }.joined()
  }
  func inputURL(_ entryID: Data) -> URL { root.appendingPathComponent(key(entryID) + ".in") }
  func outputURL(_ entryID: Data) -> URL { root.appendingPathComponent(key(entryID) + ".out") }
  func saveInput(_ entryID: Data, data: Data) throws {
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try data.write(to: inputURL(entryID), options: .atomic)
  }
  func saveOutput(_ entryID: Data, data: Data) throws {
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try data.write(to: outputURL(entryID), options: .atomic)
  }
  func loadInput(_ entryID: Data, expectedSize: Int, expectedHash: Data?) -> Data? {
    let url = inputURL(entryID)
    guard let data = try? Data(contentsOf: url), data.count == expectedSize else { return nil }
    if let expectedHash, digest(data) != expectedHash { return nil }
    return data
  }
  func loadOutput(_ entryID: Data, expectedSize: Int, expectedHash: Data) -> Data? {
    let url = outputURL(entryID)
    guard let data = try? Data(contentsOf: url), data.count == expectedSize,
      digest(data) == expectedHash
    else { return nil }
    return data
  }
  func remove(_ entryID: Data) {
    try? FileManager.default.removeItem(at: inputURL(entryID))
    try? FileManager.default.removeItem(at: outputURL(entryID))
  }
  func clear() { try? FileManager.default.removeItem(at: root) }
}

// The parent task alone changes the journal. Reads, one Rayon wave and writes
// run concurrently. Slots stay charged until the corresponding upload closes.
struct Pipeline {
  let storage: Storage, options: Options, control: Control
  var cache: DeviceCache? = nil
  func run(
    _ batch: Batch, indices: [Int], compareExisting: Set<Int>,
    saveInputHash: (Int, Data) throws -> Void = { _, _ in },
    save: (Int, Data, Data) throws -> Void, uploaded: (Int) throws -> Void
  ) async throws {
    let inputs = batch.files.map(\.entry)
    let root = batch.originalRoot
    let stage = batch.staging
    var remainingIndices = [Int]()
    var ready = [Packet]()
    var outputs = [Packet]()
    var downloading = 0
    var uploading = 0
    var computing = false
    var reserved = 0
    var active = [Int: String]()
    var hashes = [Int: Data]()
    var compressingWave = [Packet]()
    var uploadingPackets = [Int: Packet]()
    for i in indices {
      let r = batch.files[i]
      if let cache, let size = r.size, let hash = r.hash, !compareExisting.contains(i),
        let outData = cache.loadOutput(r.entry.id, expectedSize: size, expectedHash: hash)
      {
        outputs.append(Packet(index: i, name: r.entry.name, data: outData))
        active[i] = r.entry.name
        reserved += r.entry.size
        control.update { $0.compressed += 1 }
      } else if let cache,
        let inData = cache.loadInput(
          r.entry.id, expectedSize: r.entry.size, expectedHash: r.originalHash)
      {
        ready.append(Packet(index: i, name: r.entry.name, data: inData))
        hashes[i] = digest(inData)
        active[i] = r.entry.name
        reserved += r.entry.size
      } else {
        remainingIndices.append(i)
      }
    }
    var waiting = ArraySlice(remainingIndices)
    let limit = options.budget
    do {
      try await withThrowingTaskGroup(of: Phase.self) { group in
        while !waiting.isEmpty || !active.isEmpty {
          try control.checkpoint()
          let low = control.low
          let cap = low ? min(limit, 32 << 20) : limit
          while uploading < (low ? 1 : options.uploads), !outputs.isEmpty {
            let p = outputs.removeFirst()
            let path = join(stage, p.name)
            uploading += 1
            uploadingPackets[p.index] = p
            group.addTask {
              do {
                if !compareExisting.contains(p.index) { try storage.write(path, data: p.data) }
                if options.verify {
                  let back = try storage.read(path, size: p.data.count)
                  guard digest(back) == digest(p.data) else { throw Failure("Upload mismatch") }
                }
              } catch let e as IOFailure { throw e } catch {
                throw Failure("\(path) — \(error.localizedDescription)")
              }
              return .uploaded(p.index)
            }
          }
          if !computing && !ready.isEmpty && outputs.count < options.uploads {
            var wave = [Packet]()
            var sum = 0
            let rawBudget = min(limit, Int(ProcessInfo.processInfo.physicalMemory / 24))
            while let p = ready.first {
              guard p.raw <= rawBudget else {
                throw Failure("\(p.name) — invalid dimensions or exceeds decoded memory budget")
              }
              if !wave.isEmpty
                && (low || sum + p.raw > rawBudget || wave.count >= options.prefetch + 1)
              {
                break
              }
              sum += p.raw
              wave.append(ready.removeFirst())
            }
            computing = true
            compressingWave = wave
            group.addTask { [wave] in
              .compressed(try Engine.optimize(wave, options, limit: rawBudget))
            }
          }
          while let i = waiting.first, downloading < (low ? 1 : options.downloads),
            ready.count + downloading < (low ? 1 : options.prefetch + 1)
          {
            let f = inputs[i]
            guard f.size > 0, f.size <= limit else {
              throw Failure("\(f.name) — empty or larger than buffer limit")
            }
            if !active.isEmpty && (low || reserved + f.size > cap) { break }
            waiting.removeFirst()
            downloading += 1
            reserved += f.size
            active[i] = f.name
            group.addTask {
              let path = join(root, f.name)
              do {
                return .loaded(
                  Packet(index: i, name: f.name, data: try storage.read(path, size: f.size)))
              } catch let e as IOFailure { throw e } catch {
                throw Failure("\(path) — \(error.localizedDescription)")
              }
            }
          }
          control.update {
            $0.names = active.sorted { $0.key < $1.key }.map(\.value).joined(separator: ", ")
          }
          guard let event = try await group.next() else { throw Failure("No pipeline work admitted") }
          switch event {
          case .loaded(let p):
            downloading -= 1
            ready.append(try p.spillIfNeeded(control.low))
            hashes[p.index] = digest(p.data)
            control.update { $0.received += p.data.count }
          case .compressed(let packets):
            computing = false
            compressingWave.removeAll()
            for p in packets {
              try save(p.index, hashes.removeValue(forKey: p.index)!, p.data)
              outputs.append(try p.spillIfNeeded(control.low))
            }
            control.update { $0.compressed += packets.count }
          case .uploaded(let i):
            uploading -= 1
            uploadingPackets.removeValue(forKey: i)
            cache?.remove(inputs[i].id)
            reserved -= inputs[i].size
            active[i] = nil
            try uploaded(i)
          }
        }
      }
    } catch {
      if let cache {
        for p in outputs { try? cache.saveOutput(inputs[p.index].id, data: p.data) }
        for (_, p) in uploadingPackets { try? cache.saveOutput(inputs[p.index].id, data: p.data) }
        for p in ready + compressingWave {
          if let h = hashes[p.index] {
            try? saveInputHash(p.index, h)
            try? cache.saveInput(inputs[p.index].id, data: p.data)
          }
        }
      }
      throw error
    }
  }
}
