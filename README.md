# OxiWorker

A native PNG worker for Apple Silicon Macs running macOS 13 or later and iPhones and iPads running iOS 16 or later. The checked-in Xcode project contains the arm64 Mac, iOS device and Apple Silicon Simulator builds of oxipng, plus the C sources for the SMB transport. Processing runs locally. A network is needed only for remote storage.

## Install on Mac

Open `OxiWorker.xcodeproj`, select the OxiWorker scheme and **My Mac**, then run. For a local build, choose **Sign to Run Locally**. Open Locations → Browse Files to choose a folder, or add an SMB server. Keep the window open while working so status and power checks continue. You can minimize it. Enable Keep screen awake to prevent idle sleep during jobs.

## Install on iPhone or iPad

1. Open `OxiWorker.xcodeproj` in Xcode 26 or later on Apple Silicon. The project was built with Xcode 27.3. No package resolution or Rust toolchain is needed for an ordinary build.
2. In the OxiWorker target, select your development team under Signing & Capabilities. If the bundle ID is unavailable, change it to a unique ID. Background identifiers use the product bundle identifier.
3. Choose your paired, unlocked iPhone or iPad with Developer Mode enabled. Run the OxiWorker scheme. If iOS asks for trust, open Settings → General → VPN & Device Management on the device and trust your own developer profile. Allow local network access when connecting to an SMB server.

### First job

Choose a folder containing PNGs to process. All PNG names are accepted directly in that folder. Existing files older than five seconds can start immediately. New and changed files must stay stable for five seconds. A longer minimum age can delay processing. Distributed results stay in `oxygen/`.

- **Distributed** — Open Locations → Add SMB server. Enter a host without a URL scheme, a share and optionally a slash-separated path. Supply credentials or select Guest. Test the connection or enumerate shares through IPC$ if permitted. Save, browse to the folder with the source frames, and tap Queue this folder.
- **Standalone** — Open Locations → Browse Files for local storage, USB, iCloud Drive or a Files-connected share. Bookmarks can expire. Choose the folder again if access is revoked. This mode keeps source PNGs, writes to `oxygen/` and refuses to overwrite existing files. Move conflicting files aside before retrying. Use the built-in SMB client for shared work.
- Start on Dashboard. Queue runs jobs sequentially. A continuous job keeps watching until stopped. Settings take effect when a job starts or resumes. Open a job in Queue to see per-file sizes. Logs can be exported and may include filenames and folder names.
- Pause or stop at a checkpoint to preserve the current batch. Finish this batch stops before another scan. On restart, use Queue → Resume or Retry. Keep the app installed until all claimed batches have been committed. The ownership journal lives in Application Support.
- A batch visible in the SMB browser may belong to a running POSIX worker. Only adopt it after independently verifying that its owner has stopped. See [the protocol](PROTOCOL.md) before doing this. Use disposable data to check server behavior first.

### Clear the queue

Swipe left on a task and choose Clear, or tap Clear All to clear inactive tasks. Active jobs stay in the queue. To bring back a job and its saved progress, open Queue → Cleared Tasks → Restore to Queue. Clearing a task never deletes images or recovery files.

## Build and test

These commands run from the project root. The first three compile unsigned Release apps using the checked-in dependencies. Products go to `.build/Xcode/Build/Products/`. The remaining commands are for rebuilding dependencies or testing.

```sh
Scripts/build.sh macosx
Scripts/build.sh iphoneos
Scripts/build.sh iphonesimulator

# For contributors with Xcode, Python 3 and Homebrew
Scripts/setup.sh --smb-tests
export PATH="$HOME/.cargo/bin:$PATH"
Scripts/vendor.sh
Scripts/framework.sh
python3 Scripts/notices.py
xcodegen generate
Scripts/tests.sh
python3 Tests/volume.py
```

Setup uses rustup without modifying shell startup files, installs the three Apple Rust targets, and obtains the pinned CLI if necessary. The SMB test option installs Impacket 0.13.1 in a project-local virtual environment. Only the test harness starts a server. It binds to loopback on port 15445 and serves a new temporary folder. The app never runs external executables. `Scripts/Icon.swift` generates the app icon at build preparation time and is independent of PNG processing.

With a compatible simulator runtime installed, `Scripts/simulator.sh` creates temporary iPad mini and iPhone simulators, launches a Debug self-test and takes screenshots. For a paired device, set the two environment variables below. The script uses automatic signing and can register the device with your team. It installs a Debug build, launches the app with a test argument and copies the result from the app's Documents directory. This test uses only a disposable subdirectory in the sandbox and a small report in Documents. Append `--large` to include synthetic 1080p, 1440p and 4K frames and their CLI reference outputs.

```sh
xcrun devicectl list devices
TEAM="your-team-id" DEVICE="your-device-udid" Scripts/ipad.sh --large
```

## Native integration

The crate pins [oxipng v10.2.1](https://github.com/oxipng/oxipng/tree/v10.2.1) with default features disabled and `parallel` and `zopfli` enabled. Cargo.lock fixes transitive dependencies. Rust 1.100.1 builds a static library with release optimization, one code generation unit, thin LTO for cross-crate inlining and unwind support for panic containment. Full LTO costs more rebuild time. The wrapper retains unwind support even though the CLI release profile uses abort. Swift holds immutable input buffers through the synchronous call. Rust returns owned boxed slices or UTF-8 errors, Swift copies the output and releases each slot exactly once. An allocation failure or forced process termination can still end the process.

The mapping follows [main.rs](https://github.com/oxipng/oxipng/blob/v10.2.1/src/main.rs), [cli.rs](https://github.com/oxipng/oxipng/blob/v10.2.1/src/cli.rs) and [options.rs](https://github.com/oxipng/oxipng/blob/v10.2.1/src/options.rs).

| Control | Native mapping |
|---|---|
| Max by default | Options::max_compression(), preset 6 in this version |
| 0 through 6 | Options::from_preset(level) |
| Strip none, safe, all | StripChunks::None, Safe, All. All is the default here |
| Alpha | optimize_alpha, off by default |
| Zopfli | Deflater::Zopfli, 15 iterations and no early cutoff, off by default |
| Unchanged | force is false. optimize_from_memory returns the input bytes when no smaller result is available |
| Additional verification | Read staged data back and check SHA-256. Recheck original and published bytes before deletion |

The default CLI uses a parallel file iterator unless sequential mode is selected. The wrapper uses a parallel iterator over a bounded set of ready inputs. Intra-image work and these inputs share Rayon's automatic global pool. The worker never sets thread counts. Input bytes go directly to oxipng. Outputs also pass an independent streaming PNG decode. Safety differences include a decoded-size limit and rejection of missing IEND or trailing bytes. Neither failure releases an original.

## Transport and dependencies

The app embeds SMBTransport, a separate dynamic framework built from [libsmb2](https://github.com/sahlberg/libsmb2/tree/e6b47fe4bea553aa4297810f67989d9158555b88) under LGPL 2.1 or later. The source, license and regeneration script are included. To rebuild or replace the library, edit the SMB target sources and rebuild and sign the app. Keep the library notices, corresponding sources and relinking rights when distributing. [ThirdParty.txt](ThirdParty.txt) includes Rust and C dependency notices and is bundled in Settings.

| Candidate | Evaluation |
|---|---|
| [SMBClient](https://github.com/kishikawakatsumi/SMBClient) | Swift, iOS support, MIT license. Convenient for browsing. The needed combination of encryption and per-move replacement control was less direct. |
| [AMSMB2](https://github.com/amosavian/AMSMB2) | Swift wrapper over LGPL libsmb2 with iOS support. Convenient async operations. Direct access to the underlying requests avoids an extra wrapper for changing rename behavior. |
| libsmb2 | Native SMB2/3 with signing, sealing, directory metadata, negotiated transfer sizes and compound server-side SET_INFO. Independent leased contexts allow overlapping transfers. Chosen for operation control. No comparative throughput benchmark was performed. |

The vendoring script preserves 100 ns file times, requests reparse-point handling for stat and open, and changes rename sharing and replacement behavior. One context is leased per simultaneous operation and reused. The app uses the Keychain for username, password and domain. Saved connection details exclude credentials. Guest access, share enumeration, signing, encryption and atomic replacement depend on server support.

## Limits and evidence

See [TESTING.md](TESTING.md) for actual results. The input budget and a separate per-wave decoded-size estimate bound admission. They do not cap all temporary allocations inside compression. A memory warning reduces new work and permits private temporary mappings. Oversize inputs are retained for recovery. No total-RAM or background-duration guarantee is possible. The app requests [continued processing](https://developer.apple.com/documentation/backgroundtasks/bgcontinuedprocessingtask) on iOS 26 and later. When unavailable it uses the system's finite background assertion. Expiration requests a checkpoint and foreground resumption. Relaunch after termination requires explicit recovery.
