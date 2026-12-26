#if os(iOS)
import BackgroundTasks
#else
import IOKit.ps

var externalPower: Bool {
  guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else { return false }
  return IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? == kIOPSACPowerValue
}
#endif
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
  private var resumeAfterResource: UUID?
#if os(iOS)
  private var assertion = UIBackgroundTaskIdentifier.invalid
  private let continuation = ContinuedProcessing()
  private var inBackground = false
#else
  private var activity: NSObjectProtocol?
#endif
  var job: Job? {
    library.queued.first { $0.id == (current ?? selected) }
      ?? library.queued.first { $0.state == .pending }
  }
  var running: Bool { current != nil }
  var resourceBlock: String? {
#if os(iOS)
    let b = UIDevice.current.batteryState
    if library.options.power && b != .charging && b != .full { return "Waiting for external power" }
#else
    if library.options.power && !externalPower { return "Waiting for external power" }
#endif
    return nil
  }
  init() {
#if os(iOS)
    UIDevice.current.isBatteryMonitoringEnabled = true
#endif
    if FileManager.default.fileExists(atPath: Library.file.path) {
      do {
        library = try JSONDecoder().decode(Library.self, from: Data(contentsOf: Library.file))
        library.options.minAge = max(5, library.options.minAge)
        for i in library.jobs.indices where library.jobs[i].state == .active {
          library.jobs[i].state = .paused
          library.jobs[i].issue = "Interrupted. Resume to check the batch."
          selected = library.jobs[i].id
        }
        if library.lastBatch == nil {
          for job in library.jobs.reversed() where job.state != .completed {
            if let batch = Self.activeBatch(job) {
              library.lastBatch = RememberedBatch(
                location: job.location, batch: batch, jobID: job.id)
              break
            }
          }
        }
        if selected == nil, let lastID = library.lastBatch?.jobID,
          library.queued.contains(where: { $0.id == lastID && $0.state != .completed })
        {
          selected = lastID
        }
      } catch {
        readOnly = true
        problem =
          "Cannot load queue. Local records have been preserved. \(error.localizedDescription)"
      }
    }
#if os(iOS)
    continuation.onEnd = { [weak self] end in self?.continuationEnded(end) }
#endif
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

  func movePendingJobs(from source: IndexSet, to destination: Int) {
    guard !readOnly else { return }
    library.movePendingJobs(from: source, to: destination)
    if !running, resumeAfterResource == nil, job?.state == .pending {
      selected = library.queued.first { $0.state == .pending }?.id
    }
    save()
  }

  func enqueue(_ place: Location, adoption: String? = nil) {
    if adoption == nil, let last = library.lastBatch,
      last.location.server?.id == place.server?.id, last.location.path == place.path,
      let jobID = last.jobID,
      let idx = library.jobs.firstIndex(where: {
        $0.id == jobID && $0.state != .completed && Self.activeBatch($0) == last.batch
      })
    {
      library.jobs[idx].cleared = nil
      selected = jobID
      if !running {
        metrics = Metrics()
        elapsed = 0
      }
      event("Continuing \(last.batch) in \(place.source)")
      save()
      section = 0
      return
    }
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
    enqueueFolders([place], adoption: adoption)
  }

  func hasUnfinishedJob(_ place: Location) -> Bool {
    library.jobs.contains {
      $0.cleared != true && $0.state != .completed &&
        $0.location.server?.id == place.server?.id &&
        $0.location.bookmark == place.bookmark && $0.location.path == place.path
    }
  }

  func enqueueFolders(_ places: [Location], adoption: String? = nil) {
    guard !readOnly, !places.isEmpty else { return }
    for place in places {
      let added = Job(location: place, adoption: adoption)
      library.jobs.append(added)
      library.recent.removeAll { $0.server?.id == place.server?.id && $0.source == place.source }
      library.recent.insert(place, at: 0)
      library.recent = Array(library.recent.prefix(12))
      event("Queued \(place.source)")
    }
    if !running {
      selected = library.queued.first { $0.state == .pending }?.id
      metrics = Metrics()
      elapsed = 0
    }
    save()
    section = 0
  }

  func rememberBatch(_ job: Job, _ batch: String?) {
    if let batch, !batch.isEmpty {
      library.lastBatch = RememberedBatch(
        location: job.location, batch: batch, jobID: job.id, updated: Date())
      dirty = true
    } else if library.lastBatch?.jobID == job.id {
      library.lastBatch = nil
      dirty = true
    }
  }

  func continueLastBatch() {
    guard !running, let last = library.lastBatch else { return }
    if let jobID = last.jobID,
      let idx = library.jobs.firstIndex(where: { $0.id == jobID && $0.state != .completed })
    {
      library.jobs[idx].cleared = nil
      selected = jobID
      section = 0
      save()
      start(jobID)
    } else {
      enqueue(last.location, adoption: last.batch)
      start()
    }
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
#if os(iOS)
    idleBefore = UIApplication.shared.isIdleTimerDisabled
    if options.awake { UIApplication.shared.isIdleTimerDisabled = true }
#else
    activity = ProcessInfo.processInfo.beginActivity(
      options: options.awake ? [.userInitiated, .idleDisplaySleepDisabled] : .userInitiatedAllowingIdleSystemSleep,
      reason: "Processing PNG files")
#endif
    event("Starting \(job.location.source)")
    save()
#if os(iOS)
    submitContinuation()
#endif
    let report: @Sendable (String) -> Void = { [weak self] message in
      Task { @MainActor in self?.event(message) }
    }
    let onBatchChange: @Sendable (String?) -> Void = { [weak self] batch in
      Task { @MainActor in self?.rememberBatch(job, batch) }
    }
    Task {
      let result = await Task.detached(priority: .userInitiated) { () -> Result<Void, Error> in
        do {
          let store = try job.location.open()
          (store as? Network)?.report = report
          let runner = try Worker(
            store, options, token, job.folder, log: report, onBatchChange: onBatchChange)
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
      if library.lastBatch?.jobID == id { library.lastBatch = nil }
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
#if os(iOS)
    UIApplication.shared.isIdleTimerDisabled = idleBefore
    endBackground(success)
#else
    if let activity { ProcessInfo.processInfo.endActivity(activity) }
    activity = nil
#endif
    save()
    if success && request == .run { start() }
  }
  func stop(_ request: Control.Request) {
    resumeAfterResource = nil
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
      return
    }
    if let reason = resourceBlock, control.request == .run {
      stop(.pause)
      pausedReason = reason
      resumeAfterResource = current
    }
    let m = control.snapshot
    let now = Date()
    let dt = max(0.1, now.timeIntervalSince(previous))
    down = max(0, Int(Double(m.received - metrics.received) / dt))
    up = max(0, Int(Double(m.sent - metrics.sent) / dt))
    metrics = m
    previous = now
    elapsed = base + Int(now.timeIntervalSince(started))
#if os(iOS)
    reportContinuation()
#endif
  }
  func pressure() {
    control.pressure()
    event("Memory pressure — reducing buffered work")
  }

#if os(iOS)
  // MARK: - Scene Transitions

  /// The scene left the foreground. Control Centre, Notification Centre (before iOS 27),
  /// the app switcher and system alerts only make the scene inactive, which never reaches
  /// this path and never interrupts processing.
  func background() {
    inBackground = true
    save()
    guard running, !continuation.isActive, assertion == .invalid else { return }
    assertion = UIApplication.shared.beginBackgroundTask(withName: "Finish PNG checkpoint") {
      [weak self] in
      Task { @MainActor in self?.assertionExpired() }
    }
    if assertion == .invalid { assertionExpired() }
  }
  func foreground() {
    inBackground = false
    endAssertion()
    if running && !continuation.isActive { submitContinuation() }
    tick()
  }
  /// The system is about to suspend the app. The pipeline keeps its state and resumes where
  /// it is when the app is back in the foreground, so nothing is paused or dropped here.
  private func assertionExpired() {
    endAssertion()
    guard running, inBackground else { return }
    event("Background time ended; work continues when the app is in the foreground")
  }
  private func continuationEnded(_ end: ContinuedProcessing.End) {
    guard running else { return }
    switch end {
    case .cancelled:
      event("Background task cancelled")
      stop(.pause)
    case .expired:
      if inBackground {
        event("System ended the background task; work continues when the app is in the foreground")
      } else {
        submitContinuation()
      }
    }
  }
  private func submitContinuation() {
    guard running else { return }
    if let failure = continuation.begin(
      title: "Optimizing PNGs",
      subtitle: continuationSubtitle,
      completedUnits: continuationUnitsCompleted,
      totalUnits: continuationUnitsTotal)
    {
      event("System did not grant continued processing — \(failure)")
    }
  }
  private func reportContinuation() {
    guard continuation.isActive else { return }
    continuation.update(
      completedUnits: continuationUnitsCompleted,
      totalUnits: continuationUnitsTotal,
      title: "Optimizing PNGs",
      subtitle: continuationSubtitle)
  }
  private var continuationSubtitle: String {
    "\(metrics.processed) processed · \(metrics.status)"
  }
  /// Progress is counted in thousandths so it advances while a batch is being compressed.
  private var continuationUnitsTotal: Int64 {
    Int64(max(metrics.total, metrics.processed + 1, 1)) * 1000
  }
  private var continuationUnitsCompleted: Int64 {
    let processed = Int64(max(0, metrics.processed)) * 1000
    let batch =
      metrics.batchCount > 0
      ? Int64(min(metrics.batchCount, max(0, metrics.compressed))) * 1000 / Int64(metrics.batchCount)
      : 0
    return min(processed + batch, continuationUnitsTotal)
  }
  private func endAssertion() {
    if assertion != .invalid {
      UIApplication.shared.endBackgroundTask(assertion)
      assertion = .invalid
    }
  }
  private func endBackground(_ success: Bool) {
    continuation.finish(success: success)
    endAssertion()
  }
#endif
}
