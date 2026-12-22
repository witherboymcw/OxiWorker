# Verification report

Measured on an Apple Silicon Mac with Xcode 27.3, Rust 1.100.1 and oxipng CLI 10.2.1. All write tests used disposable fixtures and temporary folders.

| Check | Result |
|---|---|
| XCFramework | Built two release arm64 static libraries with iOS 16 deployment, one each for iOS and Simulator |
| Xcode project | Unsigned generic physical iOS and Apple Silicon Simulator Release builds passed. Debug builds compiled for both destinations. Verified the app embeds SMBTransport and includes the license resource |
| CLI equivalence | Byte-for-byte comparisons passed for max, presets 0–6, strip all and safe, optional alpha and Zopfli. Fixtures include grayscale, RGB, gray-alpha and RGBA at 1, 8 and 16 bits. Checked metadata retention, unchanged PNGs and rejection of truncated input |
| FFI memory | 500 repeated calls after warm-up passed the 64 MiB peak-RSS growth guard. This regression check cannot rule out all leaks |
| Ownership and recovery | Passed filtering, ordering, signed batch names, limits, original retention on corrupt input, interrupted read and partial write, lost claim and commit replies, failure before deletion, process exit immediately after rename, relaunch, explicit adoption, pause, resume and both stop behaviors |
| Reference race | The unmodified zsh function and three independent Swift processes competed for 160 frames. One run committed 101, 20, 24 and 15 respectively. All 160 filenames and bytes matched the CLI reference. No extra files or batch directories remained |
| Watch behavior | Tested a new arrival while withholding the most recent image, final-frame completion, and an empty folder using the full 30-second idle period |
| Loopback SMB2 | Impacket 0.13.1 on 127.0.0.1. Enumerated shares, connected as guest, staged and committed five Unicode and space-containing names over three batches, replaced an existing output, verified contents and checked directory cleanup |
| Mixed SMB and POSIX | One Swift worker accessed the test share via SMB2 while the original zsh function worked directly on its backing directory. They committed 4 and 41 images respectively. All 45 outputs had the expected names and bytes. Only oxygen remained. |
| iPad mini 6, iPadOS 27.3 | Xcode signed and installed the app. Verified launch and inspected the landscape dashboard. The first sandbox run passed 16 images. A second passed 19, including the three synthetic full-resolution fixtures. Byte-for-byte CLI parity, read-back, commit counts and cleanup all passed. Peak process RSS was 233,455,616 bytes and the timed worker run took 5.66 seconds. This is a small, highly compressible workload using local storage. |
| iOS 27.3 Simulator | The iPad mini 6 and iPhone 16 Pro each passed the 16-image Debug test with exact CLI bytes, read-back, commits and cleanup. Inspected portrait screenshots of the split dashboard and compact tabs. The disposable simulator devices were deleted. |
| Volume | 1,000 small fixtures plus synthetic 1080p, 1440p and 4K RGBA images completed with a batch size of 50. Peak resident set was 288,079,872 bytes on the Mac. This does not predict memory or throughput on an iPhone or iPad |

Run `Scripts/tests.sh` and `python3 Tests/volume.py` after setup. The macOS tests compile the same Swift core with a host build of the same Rust crate. Faults are injected around actual temporary filesystem operations. The multi-process race used a local POSIX directory. The mixed test used a single SMB worker over TCP alongside the local POSIX worker. Neither required changes to the reference script or a real NAS.

## Still to verify

- Check a physical iPhone 8 running iOS 16. The deployment target was verified at build time.
- Exercise iOS Files provider permissions, iCloud downloads, USB removal, actual NAS signing and SMB3 encryption, simultaneous clients on the target NAS, Wi-Fi interruptions, power and thermal events, multitasking, and background expiration on target hardware. Test with a disposable share before processing irreplaceable media.
