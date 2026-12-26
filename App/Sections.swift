import SwiftUI

struct QueueView: View {
  @EnvironmentObject var model: Model
  @State private var confirmClear = false
  var body: some View {
    List {
      if model.library.queued.isEmpty {
        Section {
          Text("Your queue is empty. Folders run in order.").foregroundStyle(.secondary)
          ChooseSourceButton()
        }
      }
      let pending = model.library.queued.filter { $0.state == .pending }
      if model.running || !pending.isEmpty {
        Section {
          if !model.running {
            Button {
              model.start()
              model.section = 0
            } label: {
              Label("Start queue", systemImage: "play.fill")
            }
          }
          AddFoldersButton()
        } footer: {
          Text("After each folder finishes successfully, the next pending folder starts automatically.")
        }
      }
      if !pending.isEmpty {
        Section("Pending (drag to reorder)") {
          ForEach(pending) { job in
            jobRow(job)
          }
          .onMove { source, destination in
            model.movePendingJobs(from: source, to: destination)
          }
        }
      }

      let others = model.library.queued.filter { $0.state != .pending }
      ForEach(others) { job in
        Section(job.state.rawValue.capitalized) {
          jobRow(job)
          if job.state != .completed && job.state != .active {
            Button(job.state == .failed ? "Retry" : "Resume") {
              model.start(job.id)
              model.section = 0
            }.disabled(model.running)
          }
        }
      }
      if !model.library.clearedTasks.isEmpty {
        Section {
          NavigationLink {
            List(model.library.clearedTasks.reversed()) { job in
              VStack(alignment: .leading, spacing: 6) {
                Text(job.location.source).font(.headline)
                Text("\(job.state.rawValue.capitalized) · \(job.count) committed")
                  .foregroundStyle(.secondary)
                Button("Restore to Queue") { model.restoreTask(job.id) }
                  .buttonStyle(.bordered)
              }
            }
            .navigationTitle("Cleared Tasks")
          } label: {
            Label("Cleared Tasks (\(model.library.clearedTasks.count))", systemImage: "archivebox")
          }
        }
      }
    }
    .toolbar {
      ToolbarItem(placement: .navigationBarTrailing) {
        Button("Clear All") { confirmClear = true }
          .disabled(!model.library.queued.contains { $0.state != .active })
          .confirmationDialog("Clear all inactive tasks?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear All") { model.clearTasks() }
            Button("Cancel", role: .cancel) {}
          } message: {
            Text("Active work continues. You can restore other jobs from Cleared Tasks. No files will be deleted.")
          }
      }
    }
  }

  private func jobRow(_ job: Job) -> some View {
    NavigationLink {
      Results(job: job)
    } label: {
      VStack(alignment: .leading, spacing: 5) {
        Text(job.location.source).font(.headline)
        Text(
          job.location.title
            + " · \(job.id == model.current ? model.metrics.completed:job.count) committed"
        ).foregroundStyle(.secondary)
        if let adoption = job.adoption { Text("Recovery · " + adoption) }
        if let issue = job.issue {
          Text(issue).font(.caption).foregroundStyle(.red).textSelection(.enabled)
        }
      }
    }
    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
      if job.state != .active {
        Button { model.clearTasks(job.id) } label: {
          Label("Clear", systemImage: "archivebox")
        }.tint(.orange)
      }
    }
  }
}
struct Results: View {
  let job: Job
  @State private var files = [Record]()
  @State private var folder = ""
  var body: some View {
    List {
      if !folder.isEmpty { LabeledContent("Recovery folder", value: folder) }
      if files.isEmpty { Text("No committed images yet.").foregroundStyle(.secondary) }
      ForEach(files.indices, id: \.self) { i in
        let r = files[i]
        VStack(alignment: .leading) {
          Text(r.entry.name)
          Text(
            bytes(r.entry.size) + " → " + bytes(r.size ?? 0) + " · "
              + String(
                format: "%.1f%% saved",
                100 * (1 - Double(r.size ?? 0) / Double(max(1, r.entry.size))))
          ).font(.caption).foregroundStyle(.secondary)
        }
      }
    }.navigationTitle("File results").task {
      folder = Model.activeBatch(job) ?? ""
      let dir = job.folder
      files = await Task.detached {
        let urls =
          (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil))
          ?? []
        return urls.filter { $0.lastPathComponent.hasPrefix("results-") }.flatMap { url in
          (try? JSONDecoder().decode([Record].self, from: Data(contentsOf: url))) ?? []
        }.sorted { $0.entry.name < $1.entry.name }
      }.value
    }
  }
}
struct SettingsView: View {
  @EnvironmentObject var model: Model
  var body: some View {
    let o = $model.library.options
    Form {
      Section("Worker") {
        TextField("Name", text: o.worker)
        Text(model.library.options.identifier.uuidString).font(.caption.monospaced()).textSelection(
          .enabled)
      }
      Section("Optimization") {
        Picker("Level", selection: o.level) {
          ForEach(0...6, id: \.self) { Text(String($0)).tag($0) }
          Text("Max").tag(7)
        }
        Picker("Strip metadata", selection: o.strip) {
          Text("None").tag(0)
          Text("Safe").tag(1)
          Text("All").tag(2)
        }
        Toggle("Optimize transparent pixels", isOn: o.alpha)
        Toggle("Zopfli", isOn: o.zopfli)
        Toggle("Read back and verify transfers", isOn: o.verify)
      }
      Section("Queue") {
        Stepper("Batch size · \(o.batch.wrappedValue)", value: o.batch, in: 1...500)
        Stepper("Idle timeout · \(o.idle.wrappedValue)s", value: o.idle, in: 1...600)
        Stepper("Minimum age · \(o.minAge.wrappedValue)s", value: o.minAge, in: 5...600)
        Toggle("Monitor continuously", isOn: o.continuous)
        Text("Older PNGs can start immediately. New or changed files must stay stable for 5 seconds. Idle time starts when no input remains. Outputs stay in oxygen.")
          .font(.footnote).foregroundStyle(.secondary)
      }
      Section {
        Stepper("Downloads · \(o.downloads.wrappedValue)", value: o.downloads, in: 1...8)
        Stepper("Uploads · \(o.uploads.wrappedValue)", value: o.uploads, in: 1...8)
        Stepper("Prefetch · \(o.prefetch.wrappedValue)", value: o.prefetch, in: 1...16)
        Toggle("Persistent retries on disconnect", isOn: o.persistentRetries)
        Picker("Input buffers", selection: o.memoryMB) {
          Text("Automatic").tag(0)
          ForEach([32, 64, 96, 128, 192, 256], id: \.self) { Text("\($0) MiB").tag($0) }
        }
      } header: {
        Text("Network & memory")
      } footer: {
        Text(
          "Rayon manages CPU parallelism automatically. Job settings apply on the next start or resume."
        )
      }
      Section("Power & temperature") {
        Toggle("Pause at serious thermal pressure", isOn: o.thermal)
        Toggle("Pause at critical pressure", isOn: o.critical)
        Toggle("Resume after cooling", isOn: o.autoResume)
        Toggle("Require external power", isOn: o.power)
        Toggle("Keep screen awake", isOn: o.awake)
      }
      Section("Diagnostics") {
        Toggle("Log each claim", isOn: o.verbose)
        NavigationLink("Third-party licenses") { Licenses() }
      }
    }.onDisappear { model.save() }
  }
}
struct Licenses: View {
  @State private var text = ""
  var body: some View {
    ScrollView { Text(text).font(.caption).textSelection(.enabled).padding() }.navigationTitle(
      "Licenses"
    )
    .task {
      if let url = Bundle.main.url(forResource: "ThirdParty", withExtension: "txt") {
        text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
      }
    }
  }
}
struct Logs: View {
  @EnvironmentObject var model: Model
  var body: some View {
    List {
      if model.library.events.isEmpty { Text("No events yet.").foregroundStyle(.secondary) }
      ForEach(model.library.events.indices.reversed(), id: \.self) { i in
        Text(model.library.events[i]).font(.caption.monospaced()).textSelection(.enabled)
      }
    }.toolbar {
      ShareLink(item: model.library.events.joined(separator: "\n")) {
        Label("Export", systemImage: "square.and.arrow.up")
      }
    }
  }
}
