# Project: OxiWorker

Create a fully functional native iOS/iPadOS application called
OxiWorker using SwiftUI and Xcode.

The application will act as a standalone and distributed PNG
optimisation worker using the actual oxipng Rust engine.

It must operate alongside existing macOS and Linux workers that
use my POSIX poxi() script, processing images stored on a shared
SMB filesystem without requiring any modifications to the storage
host or existing workers.

You are responsible for implementing the entire project, obtaining
necessary build dependencies, compiling libraries, integrating them,
building the application, testing and resolving compilation errors.

Do not stop after generating a project skeleton, implementation plan
or UI mockup. Continue until the application is functional and builds
successfully, or a genuine external dependency prevents further work.

## 1. Platform requirements

- Native SwiftUI application.
- Support both iPhone and iPad.
- Minimum deployment target iOS 16 where technically feasible.
- Primary target: iPad mini 6, A15 Bionic, 4 GB RAM.
- Secondary target: iPhone 8, A11 Bionic, 2 GB RAM.
- Support Apple Silicon iOS Simulator.
- Support portrait and landscape orientations.
- Support iPad multitasking.
- Use Swift concurrency where appropriate.
- Keep expensive operations off the main thread.
- No jailbreak or private APIs.
- No emulation or WebAssembly.
- No external compression servers.
- No external command-line executables at runtime.
- No internet connection required for normal operation.
- All PNG optimisation must execute locally on the device's CPU.

## 2. Native oxipng integration

Use the official upstream repository:

https://github.com/oxipng/oxipng

- Obtain the latest stable release and pin its version.
- Install Rust through rustup if necessary.
- Install the following Rust compilation targets:
  - aarch64-apple-ios
  - aarch64-apple-ios-sim
- Create a Rust wrapper crate around the oxipng library.
- Disable unnecessary CLI-specific dependencies.
- Enable native parallel processing support.
- Compile the wrapper as an optimised native static library.
- Expose a safe C-compatible interface for Swift.
- Package both architectures into an XCFramework.
- Bundle and statically link the framework into the application.
- Enable release optimisations and evaluate LTO.
- Handle Rust errors and panics safely across the FFI boundary.
- Implement explicit and safe memory ownership across Swift and Rust.
- Provide reproducible build scripts for rebuilding the XCFramework.
- Include all required third-party licence notices.

Do not rewrite the PNG compression algorithm in Swift.

Do not use UIImage, Core Graphics or another image encoder to
reconstruct PNG files before optimisation.

Pass the original PNG data directly to oxipng.

## 3. Compression settings

The default compression behaviour must be equivalent to:

oxipng -o max --strip all --dir done <input files>

Implement configurable settings for:

- Optimisation level 0 through 6 and max, according to upstream support.
- Metadata stripping: none, safe, all.
- Alpha optimisation, disabled by default.
- Zopfli compression, disabled by default.
- Optional additional output verification.

Default settings:

- Optimisation level: max.
- Metadata stripping: all.
- Alpha optimisation: disabled.
- Zopfli: disabled.
- Avoid unnecessarily increasing file size.

Verify the exact CLI-to-library option mapping against the pinned
upstream source.

Do not assume that library defaults match CLI defaults.

Every successfully processed input must have a corresponding output,
including images that cannot be made smaller.

Match the upstream CLI's behaviour for unchanged images.

## 4. Automatic CPU thread management

Allow oxipng to manage CPU parallelism automatically.

- Compile oxipng with its native parallel feature enabled.
- Allow Rayon to determine its thread pool size automatically.
- Do not manually specify a CPU thread count.
- Do not override RAYON_NUM_THREADS.
- Do not create separate thread pools for individual images.
- Preserve intra-image parallelism.
- Preserve inter-image parallelism using a shared Rayon thread pool.
- Inspect the upstream CLI implementation and reproduce its batch
  parallelism in the Rust wrapper where necessary.
- Do not launch an independent oxipng instance per CPU core.
- Do not implement a thread count setting in the UI.
- Avoid CPU oversubscription from unnecessary Swift concurrency.

The batch size must remain independent of CPU thread count.

Allow the Rust engine to use the available CPU resources naturally,
as the standard oxipng CLI would.

## 5. Storage and SMB support

Implement two independent ways of accessing storage.

### 5.1. Native Files integration

- Use UIDocumentPickerViewController for selecting directories.
- Support local device storage.
- Support external USB storage.
- Support iCloud Drive.
- Support SMB shares connected through Apple's Files app.
- Use security-scoped URLs and bookmarks where supported.
- Handle expired permissions gracefully.
- Handle disconnected storage providers gracefully.
- Remember previously selected directories where possible.

### 5.2. Built-in SMB client

Implement an independent SMB client using a maintained,
iOS-compatible SMB2/SMB3 library.

Evaluate available libraries, including their licences, compatibility,
performance and filesystem operation capabilities before selecting one.

The built-in SMB client is the primary method for distributed
processing over a network.

Allow the user to configure:

- Connection name.
- Server hostname or IP address.
- Port, default 445.
- Share name.
- Username.
- Password.
- Domain, optional.
- Guest authentication where supported.
- Starting directory.

Implement:

- Saved server connections.
- Connection testing.
- Share enumeration where supported.
- Interactive directory browsing.
- Directory creation.
- File and directory information retrieval.
- File reading and writing.
- File deletion.
- Server-side file renaming.
- Atomic replacement where supported.
- Automatic reconnection with exponential backoff.
- Keychain storage for credentials.
- SMB signing and encryption where supported.
- Appropriate local network privacy declarations.
- Connection reuse.

Present SMB shares as browsable locations inside the application.

A system-wide filesystem mount is unnecessary.

Do not require the user to connect to the SMB server through Apple's
Files app before using the built-in SMB client.

Never log passwords or store credentials in plain text.

## 6. Distributed processing and POSIX poxi compatibility

This is a critical requirement.

The application MUST be fully interoperable with my existing POSIX
poxi() workers without requiring any modification to those workers,
the NAS, the SMB server or the existing directory structure.

The storage host is a passive filesystem.

It must not require:

- Additional software.
- Background services.
- Databases.
- Server-side scripts.
- REST APIs.
- SSH access.
- A central scheduling server.
- A coordination service.
- Additional configuration beyond an existing writable SMB share.

Multiple independent workers must be able to process images from
the same source directory simultaneously.

Workers may include macOS, Debian, iOS, iPadOS and other future
platforms implementing the same filesystem protocol.

### 6.1. Directory structure

Given a user-selected source directory:

Source/
    frame_000001.png
    frame_000002.png
    frame_000003.png
    ...
    oxygen/
    poxi_-4829374829374829/
        frame_000004.png
        frame_000005.png
        done/
            frame_000004.png

- The source directory contains unclaimed PNG frames.
- oxygen/ contains successfully processed PNG frames.
- poxi_<seed>/ contains frames claimed by individual workers.
- poxi_<seed>/done/ contains temporarily staged optimised outputs.
- Preserve original filenames exactly.
- Create oxygen/ automatically if it does not exist.
- Do not introduce additional directories, hidden files, lock files,
  databases, completion markers or worker metadata on the share.
- Store application-specific state locally on the iOS device.
- Do not modify unrelated files or directories.

### 6.2. Frame discovery

Scan only the immediate contents of the selected source directory.

An eligible frame must:

- Be a regular file.
- Have a filename beginning with "frame_" (case-insensitive).
- Have a filename ending with ".png" (case-insensitive).
- Not be a symbolic link or directory.

Collect the following information:

- Original filename.
- Modification timestamp at the highest available precision.
- File size.

Sort frames in ascending order by the tuple:

(modification timestamp, original filename, file size)

Match Python's tuple ordering as closely as possible.

Never recursively scan oxygen/ or poxi_<seed>/ directories for work.

Use SMB directory enumeration metadata where available to minimise
network round trips.

Handle files disappearing during enumeration gracefully.

### 6.3. Batch creation

For each new batch:

1. Generate a cryptographically random signed 64-bit integer covering
   the entire Int64 range, including negative values.
2. Format it as a decimal string.
3. Create a directory named poxi_<seed> inside the source directory.
4. Use exclusive directory creation.
5. If the directory already exists, generate another seed and retry.

Examples:

poxi_8937428937428937
poxi_-7284629384729384
poxi_0

Default batch size: 50 images.

Allow the user to configure the batch size independently on each
device, including batches as small as one image.

### 6.4. Atomic frame claiming

For each eligible frame in sorted order, perform a server-side
rename within the same SMB share.

Example:

Source/frame_000001.png

becomes:

Source/poxi_<seed>/frame_000001.png

The successful rename itself establishes exclusive ownership.

- Never implement claiming using copy followed by delete.
- Never download a frame before successfully claiming it.
- Never use a separate lock file.
- Never rely on a preceding existence check for mutual exclusion.
- If another worker has already claimed the frame and the source
  no longer exists, skip it and continue.
- Continue until the batch reaches its configured size or all
  eligible candidates have been attempted.
- Distinguish missing-source errors from permission errors,
  connection failures and other SMB errors.
- Reconcile ambiguous rename results before proceeding.
- Remove a newly created batch directory if no frames were claimed
  and it is confirmed empty.

Use actual SMB server-side rename operations.

Verify the underlying SMB library supports the required semantics.

Do not assume that an arbitrary Files provider guarantees atomic
rename behaviour.

Disable distributed claiming for storage providers where the
required guarantees cannot be established.

### 6.5. Protection of frames still being written

The source directory may be receiving new PNG frames continuously
from FFmpeg, Upscayl or another image-producing application.

Replicate the following POSIX poxi() behaviour:

1. Scan and sort all eligible frames.
2. If two or more frames exist, exclude the newest frame from
   the current claiming pass.
3. Claim and process up to the configured batch size from the
   remaining frames.
4. Reset the idle timer after a processing pass.
5. Rescan after the batch finishes.
6. If zero or one frame remains, poll once per second.
7. If a remaining frame appears or its filename, modification
   timestamp or file size changes, reset the idle timer.
8. After 30 seconds of inactivity, claim and process the final
   remaining frame, if present.
9. Finish the job after processing that final frame, or after
   30 seconds of inactivity with no frames remaining.

The idle timeout should default to 30 seconds and be configurable.

Provide an optional continuous monitoring mode which continues
watching after the idle timeout instead of exiting.

Optionally provide a configurable minimum file age for additional
protection against incomplete files, disabled by default.

Never discard an original if oxipng encounters an incomplete or
invalid PNG.

### 6.6. Batch compression

After successfully claiming a batch:

1. Create the done/ directory inside the batch directory.
2. Download claimed PNG files as needed.
3. Optimise them locally using the native Rust oxipng library.
4. Upload completed outputs into the batch's done/ directory.

The default compression behaviour must match:

oxipng -o max --strip all --dir done <claimed filenames>

Each input must have a corresponding successfully written output.

The batch size must be independent of the number of images held
in memory or compressed concurrently.

A batch of 50 must not require loading 50 decoded images into RAM.

Do not modify the claimed originals during compression.

### 6.7. Batch completion

Before committing any outputs, verify that every claimed input has
a corresponding successfully written and valid output in done/.

Once the entire batch has passed verification, process each file
in the following order:

1. Perform a server-side rename from:

   Source/poxi_<seed>/done/frame_000001.png

   to:

   Source/oxygen/frame_000001.png

2. Use atomic replacement semantics equivalent to Python's
   pathlib.Path.replace() where supported.

3. Confirm successful commitment of the output.

4. Delete the corresponding claimed original:

   Source/poxi_<seed>/frame_000001.png

5. Repeat for all images in the batch.

6. Remove the empty done/ directory.
7. Remove the empty poxi_<seed>/ directory.
8. Rescan the source directory.

Never download and re-upload a file merely to move it between
directories on the same SMB share.

Never delete the only valid copy of an image.

If the destination already exists, preserve the reference script's
replacement behaviour only when safe atomic replacement is available.

Do not implement replacement by deleting the destination first.

### 6.8. Failure handling and recovery

If compression, upload, validation or commitment fails:

- Preserve all uncommitted original images.
- Leave the batch directory available for recovery.
- Report the exact failing filename and batch directory.
- Never recursively delete a failed batch.
- Never automatically reclaim another worker's batch.
- Never assume that an old poxi_<seed> directory is abandoned.
- Never delete unrelated files.

Persist this application's own batch ownership and processing state
locally using durable storage.

On application restart or network reconnection:

- Detect previously owned unfinished batches.
- Reconcile local records with actual remote files.
- Offer to resume interrupted work.
- Reuse verified completed outputs where safe.
- Reprocess missing or incomplete outputs.
- Safely handle interruptions between output commitment and
  original deletion.
- Require explicit user action before recovering an unknown batch.

The existing POSIX workers do not implement heartbeat files,
leases or central coordination.

Do not introduce any mechanism that requires them to do so.

## 7. Processing pipeline and network performance

Optimise for processing over both 100 Mbit/s and Gigabit networks,
including Wi-Fi connections with significant SMB latency.

Implement a bounded asynchronous pipeline:

SMB download → Local optimisation → SMB upload

Support overlapping these three stages.

For example, while one image is being compressed, another image
may be downloaded and a previously completed image uploaded.

Provide the following defaults:

- Claim batch size: 50.
- Download concurrency: 2.
- Upload concurrency: 2.
- Prefetch queue depth: 2.
- CPU thread count: automatically managed by Rayon.
- Buffered memory limit: automatically determined.

Allow advanced network and buffering settings to be configured.

Requirements:

- Avoid unnecessary network round trips.
- Reuse SMB connections.
- Avoid downloading the same original multiple times.
- Avoid unnecessary directory enumeration.
- Avoid repeatedly reading optimised files back over SMB.
- Verify uploads using reliable completion information.
- Avoid unbounded memory growth.
- Release unnecessary buffers immediately after processing.
- Apply backpressure when downloads outpace compression or uploads.
- Use local temporary storage when necessary.
- Minimise unnecessary writes to internal flash storage.
- Keep UI updates independent of network and compression operations.

Do not claim the next batch until the current batch has finished
committing.

## 8. Memory, thermal and power management

The application must be capable of processing thousands of PNG
frames in a single session without continuously increasing its
memory footprint.

Typical workloads include:

- 1920 × 1080 PNG frames.
- 2560 × 1440 PNG frames.
- 3840 × 2160 PNG frames.
- Occasionally larger PNG frames.

Implement:

- Bounded input and output buffering.
- Automatic memory management according to device resources.
- Memory warning handling.
- Immediate disposal of unnecessary decoded image buffers.
- Monitoring of ProcessInfo.thermalState.
- Optional thermal protection.
- Optional pausing under critical thermal pressure.
- Optional processing only while connected to external power.
- Optional prevention of automatic display locking during processing.
- Persistent queue state.
- Graceful cancellation and suspension.

Do not artificially restrict CPU performance under normal conditions.

Thermal protection should operate through job admission, buffering or
pausing where appropriate, without manually overriding Rayon's
automatic thread count.

Provide an option to automatically resume processing after thermal
conditions improve.

## 9. Background execution

Use supported Apple background processing APIs.

- Implement BGContinuedProcessingTask on iOS/iPadOS 26 and above
  where available.
- Use appropriate supported background execution mechanisms on
  earlier operating systems.
- Handle background execution expiration correctly.
- Persist unfinished work before suspension where possible.
- Resume safely when the application returns to the foreground.
- Handle network connections being terminated during suspension.
- Provide an option to keep the screen awake during active processing.
- Restore the previous idle timer behaviour when processing finishes.

Do not use silent audio, fake location tracking or other unsupported
background execution workarounds.

Do not promise unlimited background execution where iOS does not
support it.

## 10. User interface

Use a clean, modern, native Apple design following the Human
Interface Guidelines.

- Support light and dark mode.
- Support Dynamic Type.
- Use SF Symbols.
- Use native SwiftUI controls.
- Use NavigationSplitView where appropriate on iPad.
- Use a compact navigation layout on iPhone.
- Avoid excessive animations and unnecessary visual decoration.
- Prioritise processing information and usability.

Implement the following sections.

### 10.1. Dashboard

Display:

- Current worker status.
- Selected server.
- Selected source directory.
- Start, pause, resume and stop controls.
- Current batch directory.
- Current filename or active filenames.
- Overall progress.
- Current batch progress.
- Images completed.
- Images pending.
- Images failed.
- Images skipped because another worker claimed them.
- Images processed per minute.
- Average processing time per image.
- Estimated remaining time.
- Elapsed time.
- Original total size.
- Optimised total size.
- Storage saved in bytes and percentage.
- Current download throughput.
- Current upload throughput.
- Memory usage.
- Thermal state.
- Battery percentage and charging state.

Avoid refreshing the UI excessively during high-throughput processing.

### 10.2. File browser

- Local directories.
- Saved SMB connections.
- Directory navigation.
- Breadcrumb navigation where appropriate.
- Refresh directory contents.
- Select a source directory.
- Show the number of eligible PNG frames.
- Remember recent locations.

Do not automatically generate thumbnails for thousands of PNG
frames as this wastes network bandwidth and CPU resources.

### 10.3. Queue

- Pending jobs.
- Active jobs.
- Completed jobs.
- Failed jobs.
- Retry failed jobs.
- Recover interrupted batches.
- Per-file compression statistics.
- Multiple source directories queued for sequential processing.

### 10.4. Settings

- Default batch size.
- Compression level.
- Metadata stripping.
- Alpha optimisation.
- Zopfli.
- Output verification.
- Idle timeout.
- Continuous monitoring.
- Minimum file age.
- Network concurrency.
- Prefetch queue depth.
- Memory and buffering settings.
- Thermal protection.
- Charging requirements.
- Prevent automatic screen locking.
- Worker name and persistent local identifier.

Do not include a manual CPU thread count setting.

### 10.5. Logs

- Timestamped events.
- Network errors.
- Compression errors.
- File claiming events.
- Batch creation and completion events.
- Recovery events.
- Exportable diagnostic logs.
- Configurable log verbosity.
- A bounded log history.

Never include passwords or authentication secrets in logs.

## 11. Progress reporting

Match the existing POSIX poxi() progress calculation.

- Completed count = images successfully committed by this worker.
- Total count = completed count + currently visible eligible frames
  at the beginning of each scan.
- Decrease the current total when another worker wins a claim race.
- Include the newest withheld frame in the total.
- Allow the total to increase when new frames arrive.
- Report compression progress within the current batch separately
  from committed progress.

Example statuses:

Compressing 50 images in poxi_-4829374829374829...
Files compressed: 127/1842

Waiting for new files... (17/30s)
Files compressed: 1841/1842

Done.
Files compressed: 1842/1842

Progress represents this worker's view of the queue.

Do not claim that images completed by another worker were processed
by this device.

Use native Rust progress callbacks or another efficient integration
mechanism instead of parsing terminal output.

## 12. Pause, stop and cancellation behaviour

Implement separate pause and stop controls.

Pause:

- Stop accepting additional compression work.
- Allow in-flight operations to reach a safe stopping point.
- Preserve the currently claimed batch.
- Allow subsequent resumption.

Stop:

- Stop claiming additional batches.
- Provide an option to finish the current batch before stopping.
- Provide an option to stop at the next safe checkpoint.
- Preserve unfinished work for recovery.
- Never discard original images.

An unexpected termination must leave recoverable filesystem state.

## 13. Architecture and code quality

Use a maintainable, modular architecture.

Separate responsibilities into appropriate components, such as:

- SwiftUI views.
- Application state and view models.
- Storage provider abstraction.
- Local filesystem provider.
- SMB filesystem provider.
- Rust oxipng bridge.
- Batch claiming engine.
- Processing pipeline.
- Queue manager.
- Recovery manager.
- Resource monitor.
- Statistics collector.
- Credential manager.
- Logging system.

Use Swift actors or equivalent synchronisation where appropriate.

Keep filesystem protocol logic independent of the user interface.

Make the distributed processing engine testable without launching
the full application.

Use structured error handling and meaningful error messages.

Avoid unnecessary dependencies.

Do not hardcode server addresses, credentials or source paths.

## 14. Testing and verification

Implement automated tests for:

- PNG optimisation correctness.
- Equivalence with the official oxipng CLI using the same version.
- Metadata stripping.
- Unchanged PNG handling.
- Alpha channel preservation under default settings.
- Colour type and bit-depth handling.
- Corrupt PNG handling.
- Memory management.
- Filename filtering.
- Timestamp sorting.
- Random batch directory generation.
- Batch size enforcement.
- Concurrent file claiming.
- Multiple workers competing for the same file.
- Interrupted downloads.
- Interrupted uploads.
- Network disconnection during rename.
- Application termination during processing.
- Recovery of interrupted jobs.
- Prevention of duplicate processing and data loss.
- New frames arriving during processing.
- Newest-frame protection.
- 30-second idle timeout.
- Existing output replacement.
- Empty source directories.
- Filenames and paths containing spaces and Unicode characters.

Test interoperability against the supplied original POSIX poxi()
implementation.

Run multiple simultaneous workers against the same disposable test
directory where the environment permits.

Verify:

- No frame is successfully claimed by multiple workers.
- No original frame is lost.
- Every successfully processed frame ends up in oxygen/.
- Original filenames are preserved.
- Successfully completed batch directories are removed.
- Existing POSIX workers require zero modifications.
- The storage host requires zero modifications.
- Interrupted workers leave recoverable batches.

Use disposable test images and temporary directories.

Never use my actual media collection for destructive testing.

Build the application using xcodebuild for both the iOS Simulator
and generic physical iOS devices with signing disabled where needed.

Fix compilation errors and run all available tests.

Clearly distinguish verified functionality from functionality that
still requires a physical device or live SMB server to test.

## 15. Deliverables

Provide:

- Complete Xcode project.
- All Swift and SwiftUI source code.
- Rust wrapper source code.
- Bundled oxipng XCFramework.
- SMB client integration.
- Reproducible dependency installation scripts.
- Reproducible XCFramework build scripts.
- Automated tests.
- README with build and installation instructions.
- Distributed worker protocol specification.
- Third-party licences.
- Summary of tested functionality.
- List of remaining limitations, if any.

The Xcode project should be ready to open, select a signing team,
build and install onto a physical device.

Do not leave essential functionality as TODOs, placeholder buttons,
mock implementations or hardcoded demonstration data.

## 16. Reference implementation and priorities

I will supply my existing POSIX poxi() implementation below.

Read and understand it before implementing the distributed
processing engine.

Treat its filesystem protocol as the authoritative reference for
interoperability.

The Swift and Rust implementation does not need to reproduce
Python-specific implementation details such as pseudo-terminals,
terminal escape sequences or subprocess output parsing.

It must reproduce the externally observable filesystem behaviour.

If requirements conflict, prioritise them in this order:

1. Preservation of original image data.
2. Compatibility with existing POSIX poxi() workers.
3. Native oxipng compression correctness.
4. Reliable SMB operation.
5. Stability and memory management.
6. Processing performance.
7. User interface and convenience features.

Work autonomously and make reasonable technical decisions.

Investigate and resolve build problems instead of merely describing
how I could resolve them myself.

Do not require confirmation for routine implementation decisions.

Continue until the requested application is implemented, built and
tested to the extent supported by the available environment.

## 17. Existing POSIX reference implementation

[PASTE THE COMPLETE poxi() FUNCTION HERE]