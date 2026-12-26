import Combine
import SwiftUI

@main struct OxiWorkerApp: App {
  @StateObject private var model = Model()
  @Environment(\.scenePhase) var phase
  var body: some Scene {
    #if os(macOS)
    Window("OxiWorker", id: "worker") { content }
    #else
    WindowGroup { content }
    #endif
  }

  private var content: some View {
      Root().environmentObject(model)
#if os(iOS)
        .onChange(of: phase) { value in
          if value == .background { model.background() }
          if value == .active { model.foreground() }
        }
        .onReceive(
          NotificationCenter.default.publisher(
            for: UIApplication.didReceiveMemoryWarningNotification)
        ) { _ in model.pressure() }
#else
        .frame(minWidth: 760, minHeight: 520)
#endif
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
          model.tick()
        }
        .alert(
          "OxiWorker",
          isPresented: Binding(
            get: { model.problem != nil }, set: { if !$0 { model.problem = nil } })
        ) {
          Button("OK", role: .cancel) {}
        } message: {
          Text(model.problem ?? "")
        }
        #if DEBUG
          .task { if CommandLine.arguments.contains("--verify-worker") { await DeviceCheck.run() } }
        #endif
  }
}
struct Root: View {
  @EnvironmentObject var model: Model
  #if os(iOS)
  @Environment(\.horizontalSizeClass) var size
  private var useSidebar: Bool { size == .regular }
  #else
  private let useSidebar = true
  #endif
  let sections = [
    ("Dashboard", "gauge.with.dots.needle.50percent"), ("Locations", "folder"),
    ("Queue", "list.bullet.rectangle"), ("Settings", "gearshape"), ("Logs", "text.alignleft"),
  ]
  @ViewBuilder func page(_ n: Int) -> some View {
    Group {
      switch n {
      case 1: Locations()
      case 2: QueueView()
      case 3: SettingsView()
      case 4: Logs()
      default: Dashboard()
      }
    }.navigationTitle(sections[n].0)
  }
  var body: some View {
    if #available(iOS 18.0, macOS 15.0, *) {
      TabView(selection: $model.section) {
        ForEach(0..<sections.count, id: \.self) { n in
          Tab(sections[n].0, systemImage: sections[n].1, value: n) {
            NavigationStack { page(n) }
          }
        }
      }
      .tabViewStyle(.sidebarAdaptable)
    } else if useSidebar {
      NavigationSplitView {
        List(
          selection: Binding<Int?>(
            get: { model.section }, set: { if let n = $0 { model.section = n } })
        ) {
          ForEach(0..<sections.count, id: \.self) { n in
            Label(sections[n].0, systemImage: sections[n].1).tag(n)
          }
        }.navigationTitle("OxiWorker")
      } detail: {
        NavigationStack { page(model.section) }.id(model.section)
      }
      .navigationSplitViewStyle(.balanced)
    } else {
      TabView(selection: $model.section) {
        ForEach(0..<sections.count, id: \.self) { n in
          NavigationStack { page(n) }.tabItem { Label(sections[n].0, systemImage: sections[n].1) }
            .tag(n)
        }
      }
    }
  }
}

func bytes(_ n: Int) -> String {
  ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .file)
}
func duration(_ n: Int) -> String { String(format: "%d:%02d:%02d", n / 3600, n / 60 % 60, n % 60) }
struct ChooseSourceButton: View {
  @EnvironmentObject var model: Model
  var body: some View {
    Button { model.section = 1 } label: {
      HStack(spacing: 8) {
        Image(systemName: "folder.badge.plus").accessibilityHidden(true)
        Text("Choose source")
      }
      .frame(maxWidth: .infinity, alignment: .center)
    }
    .buttonStyle(.borderedProminent)
    .frame(maxWidth: .infinity, alignment: .center)
    .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
  }
}

struct AddFoldersButton: View {
  @EnvironmentObject private var model: Model

  var body: some View {
    Button { model.section = 1 } label: {
      Label("Add folders to queue", systemImage: "folder.badge.plus")
    }
  }
}

struct Dashboard: View {
  @EnvironmentObject var model: Model
  @State private var stopping = false
  var m: Metrics { model.metrics }
  var thermal: String {
    switch ProcessInfo.processInfo.thermalState {
    case .nominal: return "Nominal"
    case .fair: return "Fair"
    case .serious: return "Serious"
    case .critical: return "Critical"
    @unknown default: return "Unknown"
    }
  }
  var battery: String {
#if os(iOS)
    let device = UIDevice.current
    guard device.batteryLevel >= 0 else { return "Unavailable" }
    let state = device.batteryState
    return "\(Int(device.batteryLevel*100))% · "
      + (state == .charging ? "Charging" : state == .full ? "Full" : "On battery")
#else
    return externalPower ? "External power" : "On battery"
#endif
  }
  var body: some View {
    List {
      Section {
        HStack {
          Image(systemName: model.running ? "waveform.path.ecg" : "square.stack.3d.up.fill")
            .font(.title).foregroundStyle(.teal).frame(width: 44)
          VStack(alignment: .leading, spacing: 4) {
            Text(model.library.options.worker).foregroundStyle(.secondary).font(.subheadline)
            Text(
              model.pausedReason ?? (model.pendingAction.isEmpty ? m.status : model.pendingAction)
            ).font(.title2.bold())
          }
        }.padding(.vertical, 6)
        if let job = model.job {
          LabeledContent("Location", value: job.location.title)
          LabeledContent("Source", value: job.location.source)
          if let issue = job.issue { Text(issue).foregroundStyle(.red).textSelection(.enabled) }
        } else {
          Text("Choose a folder of PNGs to start a job.").foregroundStyle(.secondary)
        }
        controls
        if model.running {
          let pending = model.library.queued.filter { $0.state == .pending }
          if let next = pending.first {
            LabeledContent("Up next (\(pending.count) pending)", value: next.location.source)
          }
          AddFoldersButton()
        }
      }
      Section("Progress") {
        ProgressView(value: Double(m.processed), total: Double(max(m.total, m.processed, 1))) {
          Text("Processed")
        } currentValueLabel: {
          Text("\(m.processed) / \(m.total)").monospacedDigit()
        }
        if !m.batch.isEmpty {
          Text(m.batch).font(.caption.monospaced()).textSelection(.enabled)
        } else if let job = model.job, let active = Model.activeBatch(job) {
          Text(active).font(.caption.monospaced()).textSelection(.enabled)
        }
        ProgressView(value: Double(m.compressed), total: Double(max(m.batchCount, m.compressed, 1)))
        {
          Text("Batch compressed")
        } currentValueLabel: {
          Text("\(m.compressed) / \(m.batchCount)").monospacedDigit()
        }.tint(.teal)
        if !m.names.isEmpty { Text(m.names).lineLimit(4).font(.caption) }
        LabeledContent("Pending", value: "\(max(0,m.total-m.processed))")
        LabeledContent("Committed by this device", value: "\(m.completed)")
        LabeledContent("Claimed elsewhere", value: "\(m.skipped)")
        LabeledContent("Failed", value: "\(m.failed)")
      }
      Section("Performance") {
        let seconds = Double(model.elapsed) / Double(max(1, m.completed))
        LabeledContent("Elapsed", value: duration(model.elapsed))
        LabeledContent(
          "Images per minute",
          value: String(format: "%.1f", 60 * Double(m.completed) / Double(max(1, model.elapsed))))
        LabeledContent(
          "Average per image", value: m.completed > 0 ? String(format: "%.2f s", seconds) : "—")
        LabeledContent(
          "Estimated remaining",
          value: m.completed > 0
            ? duration(Int(seconds * Double(max(0, m.total - m.processed)))) : "—")
        LabeledContent("Download", value: bytes(model.down) + "/s")
        LabeledContent("Upload", value: bytes(model.up) + "/s")
      }
      Section("Storage") {
        LabeledContent("Original", value: bytes(m.input))
        LabeledContent("Optimized", value: bytes(m.output))
        LabeledContent(
          "Saved",
          value: "\((m.input-m.output).formatted()) bytes · "
            + String(format: "%.1f%%", 100 * Double(m.input - m.output) / Double(max(1, m.input))))
      }
      Section("Device") {
        LabeledContent("Memory", value: bytes(model.memory))
        LabeledContent("Thermal state", value: thermal)
        LabeledContent("Battery", value: battery)
      }
    }
#if os(iOS)
    .listStyle(.insetGrouped)
#else
    .listStyle(.inset)
#endif
  }
  @ViewBuilder var controls: some View {
    if model.running {
      HStack {
        Button {
          model.stop(.pause)
        } label: {
          Label("Pause", systemImage: "pause.fill").frame(maxWidth: .infinity)
        }.buttonStyle(.borderedProminent)
        Button(role: .destructive) {
          stopping = true
        } label: {
          Label("Stop", systemImage: "stop.fill").frame(maxWidth: .infinity)
        }.buttonStyle(.bordered)
      }.disabled(!model.pendingAction.isEmpty && model.pendingAction != "Finishing batch")
        .confirmationDialog("Stop processing", isPresented: $stopping) {
          Button("Finish this batch") { model.stop(.finish) }
          Button("Stop at next checkpoint", role: .destructive) { model.stop(.stop) }
        }
    } else if let job = model.job, job.state != .completed {
      Button {
        model.start(job.id)
      } label: {
        Label(
          job.state == .pending ? "Start" : job.state == .failed ? "Retry" : "Resume",
          systemImage: "play.fill"
        ).frame(maxWidth: .infinity)
      }.buttonStyle(.borderedProminent)
    } else if let last = model.library.lastBatch {
      VStack(spacing: 8) {
        Button {
          model.continueLastBatch()
        } label: {
          Label("Continue \(last.batch)", systemImage: "arrow.counterclockwise.circle.fill")
            .frame(maxWidth: .infinity)
        }.buttonStyle(.borderedProminent)
        Text(last.location.source).font(.caption).foregroundStyle(.secondary)
        ChooseSourceButton()
      }
    } else {
      ChooseSourceButton()
    }
  }
}
