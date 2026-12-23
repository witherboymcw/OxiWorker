import BackgroundTasks
import SwiftUI

@MainActor final class Model: ObservableObject {
  @Published var library = Library()
  @Published var problem: String?
  @Published var current: UUID?
  @Published var selected: UUID?
  @Published var metrics = Metrics()
  @Published var elapsed = 0
  @Published var down = 0
  @Published var up = 0
  @Published var memory = 0
  @Published var pausedReason: String?
  @Published var section = 0
  @Published var pendingAction = ""
  private var control = Control(), started = Date(), previous = Date(), base = 0
  private var idleBefore = false, dirty = false, readOnly = false
  private var resumeAfterResource: UUID?, resumeAfterBackground: UUID?
  private var assertion = UIBackgroundTaskIdentifier.invalid
  private var continued: BGTask?
  private var identifier: String { (Bundle.main.bundleIdentifier ?? "") + ".worker.queue" }
  var job: Job? {
    library.queued.first { $0.id == (current ?? selected) }
      ?? library.queued.first { $0.state == .pending }
  }
  var running: Bool { current != nil }
  var resourceBlock: String? {
    let s = ProcessInfo.processInfo.thermalState
    let o = library.options
    if (s == .critical && (o.critical || o.thermal)) || (s == .serious && o.thermal) {
      return "Cooling down"
    }
    let b = UIDevice.current.batteryState
    if o.power && b != .charging && b != .full { return "Waiting for external power" }
    return nil
  }
  init() {
    UIDevice.current.isBatteryMonitoringEnabled = true
    if FileManager.default.fileExists(atPath: Library.file.path) {
      do {
        library = try JSONDecoder().decode(Library.self, from: Data(contentsOf: Library.file))
        library.options.minAge = max(5, library.options.minAge)
        for i in library.jobs.indices where library.jobs[i].state == .active {
          library.jobs[i].state = .paused
          library.jobs[i].issue = "Interrupted. Resume to check the batch."
          selected = library.jobs[i].id
        }
      } catch {
        readOnly = true
        problem =
          "Cannot load queue. Local records have been preserved. \(error.localizedDescription)"
      }
    }
    if #available(iOS 26.0, *) {
      let registered = BGTaskScheduler.shared.register(
        forTaskWithIdentifier: identifier, using: .main
      ) { [weak self] task in
        Task { @MainActor in
          guard let self, self.running else {
            task.setTaskCompleted(success: false)
            return
          }
          self.continued = task
          task.expirationHandler = { [weak self] in Task { @MainActor in self?.expire() } }
          self.progress()
        }
      }
      if !registered { event("Continued processing unavailable") }
    }
    save()
  }
  func save() {
    guard !readOnly else { return }
    do {
      try library.save()
      dirty = false
    } catch {
      problem = error.localizedDescription
      control.request = .pause
    }
  }
  func event(_ text: String) {
    library.events.append(Date().ISO8601Format() + "  " + text)
    if library.events.count > 500 { library.events.removeFirst(library.events.count - 500) }
    dirty = true
  }
  func clearTasks(_ id: UUID? = nil) {
    guard !readOnly else { return }
    let previous = job?.id
    library.clearTasks(id)
    let removed = Set(library.clearedTasks.map(\.id))
    if let pending = resumeAfterResource, removed.contains(pending) { resumeAfterResource = nil }
    if let pending = resumeAfterBackground, removed.contains(pending) { resumeAfterBackground = nil }
    if !running, let previous, removed.contains(previous) {
      selected = library.queued.first { $0.state == .pending }?.id
      metrics = Metrics()
      elapsed = 0
      pausedReason = nil
      up = 0
      down = 0
    }
    save()
  }

  func restoreTask(_ id: UUID) {
    guard !readOnly else { return }
    library.restoreTask(id)
    save()
  }

  func enqueue(_ place: Location, adoption: String? = nil) {
    if let adoption,
      library.jobs.contains(where: {
        $0.state != .completed && $0.location.server?.id == place.server?.id
          && $0.location.path == place.path
          && ($0.adoption == adoption || Self.activeBatch($0) == adoption)
      })
    {
      problem = "This batch already has a job. Check Queue and Cleared Tasks before resuming."
      return
    }
    let added = Job(location: place, adoption: adoption)
    library.jobs.append(added)
    library.recent.removeAll { $0.server?.id == place.server?.id && $0.source == place.source }
    library.recent.insert(place, at: 0)
    library.recent = Array(library.recent.prefix(12))
    if !running {
      selected = library.queued.first { $0.state == .pending }?.id
      metrics = Metrics()
      elapsed = 0
    }
    event("Queued \(place.source)")
    save()
    section = 0
  }
  static func activeBatch(_ job: Job) -> String? {
    guard let data = try? Data(contentsOf: job.folder.appendingPathComponent("state.json")) else {
      return nil
    }
    return (try? JSONDecoder().decode(Journal.self, from: data))?.batch?.name
  }
  func start(_ id: UUID? = nil) {
    guard !running, !readOnly,
      let idx = library.jobs.firstIndex(where: {
        $0.cleared != true && (id == nil ? $0.state == .pending : $0.id == id && $0.state != .completed)
      })
    else { return }
    let job = library.jobs[idx]
    selected = job.id
    if let reason = resourceBlock {
      pausedReason = reason
      resumeAfterResource = job.id
      return
    }
    resumeAfterResource = nil
    resumeAfterBackground = nil
    pausedReason = nil
    current = job.id
    library.jobs[idx].state = .active
    library.jobs[idx].issue = nil
    pendingAction = ""
    control = Control()
    metrics = Metrics()
    base = job.seconds
    elapsed = base
    previous = Date()
    started = previous
    let options = library.options
    let token = control
    idleBefore = UIApplication.shared.isIdleTimerDisabled
    if options.awake { UIApplication.shared.isIdleTimerDisabled = true }
    event("Starting \(job.location.source)")
    save()
    if #available(iOS 26.0, *), UIApplication.shared.applicationState == .active {
      let request = BGContinuedProcessingTaskRequest(
        identifier: identifier, title: "Optimizing PNGs", subtitle: job.location.source)
      request.strategy = .fail
      do { try BGTaskScheduler.shared.submit(request) } catch {
        event("System did not grant continued processing — \(error.localizedDescription)")
      }
    }
    let report: @Sendable (String) -> Void = { [weak self] message in
      Task { @MainActor in self?.event(message) }
    }
    Task {
      let result = await Task.detached(priority: .userInitiated) { () -> Result<Void, Error> in
        do {
          let store = try job.location.open()
          (store as? Network)?.report = report
          let runner = try Worker(store, options, token, job.folder, log: report)
          try await runner.run(adopting: job.adoption)
          return .success(())
        } catch { return .failure(error) }
      }.value
      finished(job.id, result)
    }
  }
  private func finished(_ id: UUID, _ result: Result<Void, Error>) {
    guard let i = library.jobs.firstIndex(where: { $0.id == id }) else { return }
    metrics = control.snapshot
    elapsed = base + Int(Date().timeIntervalSince(started))
    library.jobs[i].seconds = elapsed
    library.jobs[i].count = metrics.completed
    let request = control.request
    current = nil
    pendingAction = ""
    down = 0
    up = 0
    var success = false
    switch result {
    case .success:
      library.jobs[i].state = .completed
      success = true
      event("Completed \(metrics.completed) images")
    case .failure(let error) where error is Halt:
      library.jobs[i].state = request == .pause ? .paused : .stopped
      metrics.status = request == .pause ? "Paused" : "Stopped"
      event(metrics.status)
    case .failure(let error):
      library.jobs[i].state = .failed
      library.jobs[i].issue = error.localizedDescription
      metrics.status = "Failed"
      event("Failed — \(error.localizedDescription)")
    }
    UIApplication.shared.isIdleTimerDisabled = idleBefore
    endBackground(success)
    save()
    if success && request == .run { start() }
  }
  func stop(_ request: Control.Request) {
    resumeAfterResource = nil
    resumeAfterBackground = nil
    pausedReason = nil
    control.request = request
    pendingAction =
      request == .finish ? "Finishing batch" : request == .pause ? "Pausing" : "Stopping"
  }
  func tick() {
    var info = mach_task_basic_info()
    var count = mach_msg_type_number_t(
      MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
    let result = withUnsafeMutablePointer(to: &info) { ptr in
      ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
      }
    }
    if result == KERN_SUCCESS { memory = Int(info.resident_size) }
    if dirty { save() }
    if !running {
      if let id = resumeAfterResource, resourceBlock == nil { start(id) }
      if let id = resumeAfterBackground, UIApplication.shared.applicationState == .active {
        start(id)
      }
      return
    }
    if let reason = resourceBlock, control.request == .run {
      stop(.pause)
      pausedReason = reason
      if library.options.autoResume || reason.contains("power") { resumeAfterResource = current }
    }
    let m = control.snapshot
    let now = Date()
    let dt = max(0.1, now.timeIntervalSince(previous))
    down = max(0, Int(Double(m.received - metrics.received) / dt))
    up = max(0, Int(Double(m.sent - metrics.sent) / dt))
    metrics = m
    previous = now
    elapsed = base + Int(now.timeIntervalSince(started))
    progress()
  }
  func pressure() {
    control.pressure()
    event("Memory pressure — reducing buffered work")
  }
  func background() {
    save()
    if running && continued == nil && assertion == .invalid {
      assertion = UIApplication.shared.beginBackgroundTask(withName: "Finish PNG checkpoint") {
        [weak self] in
        Task { @MainActor in self?.expire() }
      }
      if assertion == .invalid { expire() }
    }
  }
  func foreground() {
    endAssertion()
    tick()
  }
  private func progress() {
    if #available(iOS 26.0, *), let task = continued as? BGContinuedProcessingTask {
      task.progress.totalUnitCount = Int64(max(metrics.total, metrics.completed + 1))
      task.progress.completedUnitCount = Int64(metrics.completed)
      task.updateTitle(
        "Optimizing PNGs", subtitle: "\(metrics.completed) committed · \(metrics.status)")
    }
  }
  private func expire() {
    if running && control.request == .run {
      stop(.pause)
      resumeAfterBackground = current
    }
    save()
    endBackground(false)
  }
  private func endAssertion() {
    if assertion != .invalid {
      UIApplication.shared.endBackgroundTask(assertion)
      assertion = .invalid
    }
  }
  private func endBackground(_ success: Bool) {
    if #available(iOS 26.0, *) {
      if success, let t = continued as? BGContinuedProcessingTask {
        t.progress.completedUnitCount = t.progress.totalUnitCount
      }
      continued?.setTaskCompleted(success: success)
      continued = nil
      BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
    }
    endAssertion()
  }
}
