#if DEBUG
  import Foundation

  enum DeviceCheck {
    static func run() async {
      let large = CommandLine.arguments.contains("--large-check")
      let report = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent(large ? "LargeCheck.txt" : "DeviceCheck.txt")
      try? "RUNNING".write(to: report, atomically: true, encoding: .utf8)
      let result = await Task.detached { () -> String in
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: tmp) }
        do {
          var queue = Library()
          let source = Location(label: "Queue test")
          let stopped = Job(location: source, state: .stopped, count: 120)
          let active = Job(location: source, state: .active)
          queue.jobs = [stopped, active, Job(location: source)]
          queue.clearTasks(stopped.id)
          guard queue.queued.count == 2 else { throw Failure("Single clear failed") }
          let first = queue.queued[1]
          let added = Job(location: Location(label: "Added during processing"))
          queue.jobs.append(added)
          queue.movePendingJobs(from: IndexSet(integer: 1), to: 0)
          guard queue.queued.map(\.id) == [active.id, added.id, first.id],
            queue.queued.first?.state == .active else {
            throw Failure("Reordering pending folders disturbed the active job")
          }
          queue.clearTasks()
          queue = try JSONDecoder().decode(Library.self, from: JSONEncoder().encode(queue))
          guard queue.queued.map(\.id) == [active.id] else { throw Failure("Active job cleared") }
          queue.restoreTask(stopped.id)
          guard queue.queued.first?.id == stopped.id, queue.queued.first?.count == 120,
            queue.clearedTasks.count == 2 else { throw Failure("Queue restore failed") }
          queue.lastBatch = RememberedBatch(
            location: source, batch: "poxi_-99", jobID: stopped.id)
          queue = try JSONDecoder().decode(Library.self, from: JSONEncoder().encode(queue))
          guard queue.lastBatch?.batch == "poxi_-99", queue.lastBatch?.jobID == stopped.id else {
            throw Failure("RememberedBatch round-trip failed")
          }
          let src = tmp.appendingPathComponent("test")
          try fm.createDirectory(at: src, withIntermediateDirectories: true)
          let store = Disk(src, distributed: true)
          let reference = Data(
            base64Encoded:
              "iVBORw0KGgoAAAANSUhEUgAAACAAAAAUCAYAAADskT9PAAAAJklEQVR42u3ONwEAAAwDoC7/misjDyjgqmcvqcMEBAQEBAQEBAQeccYLx7ehHl4AAAAASUVORK5CYII="
          )!
          let cache = DeviceCache(folder: tmp.appendingPathComponent("cache-test"))
          let sampleID = Data("sample.png".utf8)
          try cache.saveOutput(sampleID, data: reference)
          guard cache.loadOutput(sampleID, expectedSize: reference.count, expectedHash: digest(reference)) == reference else {
            throw Failure("DeviceCache round-trip failed")
          }
          cache.clear()
          // Add a valid ancillary chunk to an upstream CLI fixture.
          var input = reference
          input.insert(
            contentsOf: Data(
              base64Encoded:
                "AAADCHRFWHRDb21tZW50AGFiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY0Zveuo="
            )!, at: 33)
          for i in 0..<16 { try store.write("空 \(i).PnG", data: input) }
          var expected = [String: Data]()
          if large {
            let url = fm.temporaryDirectory.appendingPathComponent("LargeCheck.json")
            let samples = try JSONDecoder().decode(
              [String: [Data]].self, from: Data(contentsOf: url))
            for width in [1920, 2560, 3840] {
              let name = "frame_\(width).png"
              guard let pair = samples[name], pair.count == 2 else {
                throw Failure("Missing sample")
              }
              try store.write(name, data: pair[0])
              expected[name] = pair[1]
            }
            try fm.removeItem(at: url)
          }
          let start = Date()
          let count = 16 + expected.count
          var options = Options()
          options.idle = 1
          options.batch = 5
          options.verify = true
          let control = Control()
          try await Worker(store, options, control, tmp.appendingPathComponent("local")).run()
          guard control.snapshot.completed == count, try store.list("").count == 1,
            try store.list("oxygen").count == count
          else { throw Failure("Unexpected counts") }
          guard control.snapshot.processed == count, control.snapshot.total == count else {
            throw Failure(
              "Progress counts \(control.snapshot.processed)/\(control.snapshot.total) for \(count) PNGs")
          }
          for f in try store.list("oxygen") {
            guard
              try store.read("oxygen/" + f.name, size: f.size) == (expected[f.name] ?? reference)
            else {
              throw Failure("CLI mismatch")
            }
          }
          let rescan = Control()
          try await Worker(store, options, rescan, tmp.appendingPathComponent("rescan")).run()
          guard rescan.snapshot.completed == 0, rescan.snapshot.processed == count,
            rescan.snapshot.total == count else {
            throw Failure("A fresh scan lost existing oxygen outputs")
          }
          var usage = rusage()
          getrusage(RUSAGE_SELF, &usage)
          return
            "PASS queue clear/restore, active job retained, \(count) arbitrary PNG names, stable admission, oxygen retained, native optimizations, exact CLI bytes, upload verification, commit and cleanup. Peak RSS \(usage.ru_maxrss) bytes in \(Date().timeIntervalSince(start)) s"
        } catch { return "FAIL " + error.localizedDescription }
      }.value
      try? result.write(to: report, atomically: true, encoding: .utf8)
    }
  }
#endif
