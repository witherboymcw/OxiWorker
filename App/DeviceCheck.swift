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
          let src = tmp.appendingPathComponent("test")
          try fm.createDirectory(at: src, withIntermediateDirectories: true)
          let store = Disk(src, distributed: true)
          let reference = Data(
            base64Encoded:
              "iVBORw0KGgoAAAANSUhEUgAAACAAAAAUCAYAAADskT9PAAAAJklEQVR42u3ONwEAAAwDoC7/misjDyjgqmcvqcMEBAQEBAQEBAQeccYLx7ehHl4AAAAASUVORK5CYII="
          )!
          // Add a valid ancillary chunk to an upstream CLI fixture.
          var input = reference
          input.insert(
            contentsOf: Data(
              base64Encoded:
                "AAADCHRFWHRDb21tZW50AGFiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY2FiY0Zveuo="
            )!, at: 33)
          for i in 0..<16 { try store.write("frame_空 \(i).png", data: input) }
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
          for f in try store.list("oxygen") {
            guard
              try store.read("oxygen/" + f.name, size: f.size) == (expected[f.name] ?? reference)
            else {
              throw Failure("CLI mismatch")
            }
          }
          var usage = rusage()
          getrusage(RUSAGE_SELF, &usage)
          return
            "PASS \(count) native optimizations, exact CLI bytes, upload verification, commit and cleanup. Peak RSS \(usage.ru_maxrss) bytes in \(Date().timeIntervalSince(start)) s"
        } catch { return "FAIL " + error.localizedDescription }
      }.value
      try? result.write(to: report, atomically: true, encoding: .utf8)
    }
  }
#endif
