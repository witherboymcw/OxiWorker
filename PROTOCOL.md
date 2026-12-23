# Interoperability and recovery

The reference is the supplied [persistentoxipng.zsh](persistentoxipng.zsh). Use the built-in SMB transport for this protocol. A participating share must implement same-share server-side rename, exclusive directory creation, read, write, flush, close and delete. The storage host remains passive.

## Admission

Enumerate only the selected directory. Watch nonempty regular files with a case-insensitive `.png` extension. Exclude reparse points and symbolic links. Sort by ascending modification timestamp in nanoseconds, then original UTF-8 bytes, then size. UTF-8 lexical ordering matches Unicode scalar order for valid UTF-8. Names stay byte-distinct even when Swift considers two strings canonically equivalent. The server may impose its own character, case and normalization rules.

On the first scan, a PNG older than five seconds at startup can be claimed immediately if it also meets the configured minimum age. Later arrivals and changed files need five seconds of unchanged size and modification time. The worker checks metadata again before claiming. This includes the last PNG. Writers that may pause longer than five seconds should publish by renaming a complete temporary file.

Poll every second while waiting. The idle timeout (30 seconds by default) applies only when there are no remaining nonempty inputs. Continuous mode keeps watching. The scan total includes this worker's completed files and pending inputs, adjusted for lost claim races. Leave all distributed outputs in `oxygen/` so other workers never see them as new input.

## Ownership

1. Ensure `oxygen/` is a directory. Generate a signed Int64 using Swift's system random generator. Create `poxi_<decimal>/` exclusively. Retry a name collision with fresh randomness. The default target is 50 successful claims.
2. Persist the batch name and each pending rename locally before moving that frame. No coordination state is written to the share. A crash between creation and recording can leave an empty directory. Never guess its owner.
3. Rename each source directly into that batch. The SMB request opens the source for DELETE access, excludes competing delete handles, sends FileRenameInformation via SET_INFO and closes the handle. ReplaceIfExists is false. Only a successful move or a confirmed matching destination after a lost reply confers ownership. Never copy and unlink to claim.
4. If the source has vanished and the destination is absent, confirm the batch is still present. Skip confirmed missing-source races. Surface access or connection errors separately. Do not retry an ambiguous mutation without inspecting state. Remove a zero-claim batch only after confirming it is empty.

## Staging and publication

Create `done/` beneath the owned batch. Download claimed originals into bounded buffers and pass their bytes to native oxipng. The local journal records the original digest, expected output digest and length before upload. Stage using exclusive create. Require complete writes, flush, close and a matching directory entry. Extra verification requests read-back comparison. The pipeline charges queued data against the budget until upload finishes.

Before publication, verify the entire batch has valid corresponding outputs and unchanged original metadata. For each file in claim order, rename `poxi_<seed>/done/<name>` to `oxygen/<name>` with ReplaceIfExists true. A server that refuses replacement causes a recoverable failure. Never unlink the destination to emulate replacement. Confirm the final file and size and record publication locally before unlinking the claimed original. Read back digests for uncertain replies and recovery. Record each release and its statistics. Remove empty `done/` and `poxi_<seed>/` in that order, without recursive deletion. Finish this sequence before claiming another batch.

## Interruption

| Observed state | Action |
|---|---|
| Pending claim and a matching claimed file | Attach that original to the owned batch |
| Pending claim without a claimed file | Clear intent and leave remaining source discovery to the next scan |
| Original plus matching staged digest | Reuse the staged output |
| Original plus missing or partial staging | Recompute. Remove an owned partial only after checking the original digest |
| Staging gone and published bytes match the journal | Confirm the commit and release any matching original |
| Original already removed after publication | Reconcile the local count and continue cleanup |
| Changed original, conflicting file or unexpected directory content | Stop and preserve the remaining files for inspection |

Resume a known job through Queue. Explicit adoption of an unknown batch requires operator confirmation in the browser. Recompute and compare pre-existing staged files before reuse. Move conflicting unknown files aside manually. No heartbeat, timestamp, elapsed interval or network failure proves abandonment. Never adopt a batch in use.

The protocol assumes a stable share identity, trusted writers and unique source names per output. A producer must eventually stop writing each frame. Idle protection cannot prove that a stalled producer is finished. Default verification relies on correct server acknowledgments and stable files. Enable additional verification to catch content changes that preserve size and time. Do not run a Files copy-only job alongside distributed workers in the same directory.
