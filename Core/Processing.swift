import CryptoKit
import Foundation
import Oxi

struct Options: Codable {
  var level = 7, strip = 2, alpha = false, zopfli = false, verify = false
  var batch = 50, idle = 30, minAge = 0, continuous = false
  var downloads = 2, uploads = 2, prefetch = 2, memoryMB = 0
  var thermal = true, critical = true, autoResume = true, power = false, awake = false
  var verbose = false, worker = "OxiWorker", identifier = UUID()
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
  var final = false
  var originalRoot: String { name }
  var staging: String { name.isEmpty ? "oxygen" : name + "/done" }
}

enum Phase {
  case loaded(Packet)
  case compressed([Packet])
  case uploaded(Int)
}

// The parent task alone changes the journal. Reads, one Rayon wave and writes
// run concurrently. Slots stay charged until the corresponding upload closes.
struct Pipeline {
  let storage: Storage, options: Options, control: Control
  func run(
    _ batch: Batch, indices: [Int], compareExisting: Set<Int>,
    save: (Int, Data, Data) throws -> Void, uploaded: (Int) throws -> Void
  ) async throws {
    let inputs = batch.files.map(\.entry)
    let root = batch.originalRoot
    let stage = batch.staging
    var waiting = ArraySlice(indices)
    var ready = [Packet]()
    var outputs = [Packet]()
    var downloading = 0
    var uploading = 0
    var computing = false
    var reserved = 0
    var active = [Int: String]()
    var hashes = [Int: Data]()
    let limit = options.budget
    try await withThrowingTaskGroup(of: Phase.self) { group in
      while !waiting.isEmpty || !active.isEmpty {
        try control.checkpoint()
        let low = control.low
        let cap = low ? min(limit, 32 << 20) : limit
        while uploading < (low ? 1 : options.uploads), !outputs.isEmpty {
          let p = outputs.removeFirst()
          let path = join(stage, p.name)
          uploading += 1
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
          for p in packets {
            try save(p.index, hashes.removeValue(forKey: p.index)!, p.data)
            outputs.append(try p.spillIfNeeded(control.low))
          }
          control.update { $0.compressed += packets.count }
        case .uploaded(let i):
          uploading -= 1
          reserved -= inputs[i].size
          active[i] = nil
          try uploaded(i)
        }
      }
    }
  }
}
