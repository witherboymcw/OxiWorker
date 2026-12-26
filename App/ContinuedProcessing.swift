#if os(iOS)
import BackgroundTasks
import UIKit

/// Keeps the running job alive after the app leaves the foreground by submitting a
/// continuous background task (iOS 26+).
///
/// OxiWorker only uses CPU and network, which a continuous background task may use without
/// extra entitlements. The system expires tasks that look stalled, so the caller reports
/// progress from the running job; ending the task never pauses the job, it only tells the
/// caller that the system may now suspend the app.
@MainActor
final class ContinuedProcessing {
  enum End: Equatable {
    /// The person cancelled the task from the system progress control.
    case cancelled
    /// The system ended the task, for example under resource pressure.
    case expired
  }

  /// The running `BGContinuedProcessingTask`, stored as `BGTask` so this class works on
  /// every supported iOS version.
  private var task: BGTask?
  private(set) var identifier: String?
  private var unitsCompleted: Int64 = 0
  private var unitsTotal: Int64 = 1

  /// The last submission error, cleared by the next submission.
  private(set) var failure: String?

  /// Called when the system ends the submitted task.
  var onEnd: ((End) -> Void)?

  /// True while a submission is pending or running.
  var isActive: Bool { identifier != nil }

  /// Submits a request for the running job. Call while the app is in the foreground.
  /// - Returns: a message when the system rejected the submission, otherwise nil.
  @discardableResult
  func begin(
    title: String,
    subtitle: String,
    completedUnits: Int64,
    totalUnits: Int64
  ) -> String? {
    guard #available(iOS 26.0, *) else { return "Continued processing requires iOS 26." }
    failure = nil
    guard identifier == nil else { return nil }

    let base = Bundle.main.bundleIdentifier ?? "org.oxiworker.mobile"
    let id = base + ".worker." + String(UUID().uuidString.prefix(8)).lowercased()
    let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: .main) {
      [weak self] task in
      guard let continued = task as? BGContinuedProcessingTask else {
        task.setTaskCompleted(success: false)
        return
      }
      Task { @MainActor in self?.adopt(continued) }
    }
    guard registered else {
      failure = "The system rejected the background task identifier."
      return failure
    }
    identifier = id
    unitsCompleted = max(0, completedUnits)
    unitsTotal = max(totalUnits, 1)

    let request = BGContinuedProcessingTaskRequest(identifier: id, title: title, subtitle: subtitle)
    request.strategy = .fail
    if #available(iOS 27.0, *) {
      // The completion variant must not run on the main thread.
      let submission = Task.detached(priority: .utility) {
        try await BGTaskScheduler.shared.submitTaskRequest(request)
      }
      Task { [weak self] in
        do {
          try await submission.value
        } catch {
          self?.rejected(id, error)
        }
      }
    } else {
      do {
        try BGTaskScheduler.shared.submit(request)
      } catch {
        rejected(id, error)
      }
    }
    return failure
  }

  /// Reports job progress so the system does not treat the task as stalled.
  func update(completedUnits: Int64, totalUnits: Int64, title: String, subtitle: String) {
    let total = max(totalUnits, 1)
    unitsTotal = total
    unitsCompleted = min(max(0, completedUnits), total)
    guard #available(iOS 26.0, *), let task = task as? BGContinuedProcessingTask else { return }
    task.progress.totalUnitCount = total
    task.progress.completedUnitCount = unitsCompleted
    task.updateTitle(title, subtitle: subtitle)
  }

  /// Ends the system task because the job stopped.
  func finish(success: Bool) {
    if let task {
      task.setTaskCompleted(success: success)
    } else if let identifier {
      BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
    }
    task = nil
    identifier = nil
  }

  @available(iOS 26.0, *)
  private func adopt(_ continued: BGContinuedProcessingTask) {
    task = continued
    continued.progress.totalUnitCount = unitsTotal
    continued.progress.completedUnitCount = min(unitsCompleted, unitsTotal)
    continued.expirationHandler = { [weak self, weak continued] in
      let cancelled = continued?.progress.isCancelled ?? false
      Task { @MainActor in self?.ended(cancelled ? .cancelled : .expired) }
    }
  }

  private func ended(_ end: End) {
    guard identifier != nil else { return }
    let active = task
    task = nil
    identifier = nil
    active?.setTaskCompleted(success: end == .cancelled)
    onEnd?(end)
  }

  private func rejected(_ id: String, _ error: Error) {
    guard identifier == id else { return }
    identifier = nil
    task = nil
    failure = error.localizedDescription
  }
}
#endif
