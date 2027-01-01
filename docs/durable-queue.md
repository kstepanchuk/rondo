# Durable file queue (macOS preview)

The menu-bar **Queue…** window is available for durable file operations. A drop of
several files onto one eligible conversion creates separate entries with the same
batch ID. Available actions include retrying a failed/cancelled entry, retrying all
stopped entries (completed entries are not replayed), revealing successful results,
and cancelling waiting/running entries. A cancellation during a native operation
discards its output after it returns; the app's existing Cancel running jobs menu
also terminates external processes. Publication that has already started completes
its exclusive rename; it is not rolled back.

## What is restart-safe

Regular-file operations defined by the single-file catalog builder that produce
one regular result, and UTF-8 normalization (already-UTF-8 input is skipped).
Interactive operations, in-place/file-system actions, directory or multi-output
operations, live/media editing, presets, shortcuts and true multi-file operations
such as merging remain on their existing execution path. The queue will not invoke
a hidden UI dialog to reconstruct a previously unrecorded set of parameters.
The queue stores the operation ID, effective settings signature, selected
destination and the input file's device/inode/size/mtime/ctime. Changes to the
source or conversion settings require review; reselect a changed input to create a
new job. Permanent invalid input, missing tools and permission errors are not
blindly retried. Explicit transient POSIX errors get 2 s / 8 s backoff, at most
three attempts. A manual retry uses current settings but verifies the original
source version.

The journal is written atomically in Application Support/Rondo/Queue, with a
process lock and file sync. Each result is written into a private staging
directory on the destination volume. A manifest records the staged file identity
before an exclusive (no-overwrite) rename. After a process interruption, a
manifest with a successfully renamed inode is verified and completed without
running the converter again. Interrupted conversions without manifests restart
from a fresh stage. An old hidden stage may remain after a forced process exit;
it is not reused or recursively removed while an orphan child could still write
there. Recovery handles ordinary process crashes/restarts, not a guarantee of
durability after sudden storage failure or on network filesystems. Publication
requires a filesystem supporting macOS exclusive rename; otherwise the job fails
with its staged result retained. Journal corruption/permissions stop the queue
rather than silently resetting its state.

## Watch rules

A new rule or change of folder/action records a baseline once. Existing files are
not processed automatically. New files (including arrivals while Rondo is closed)
and later versions at the same path are observed until their regular-file
identity is unchanged for at least 2 seconds. This is a settling heuristic,
not a file-writer lock: identity is checked again before and after the operation.
Watcher output goes into a stable Done directory (historical «Готово» is reused).
The watcher scans only direct files; hidden staging paths, all rules' output
directories and recorded produced versions are excluded. Supported data/subtitle
actions are available in addition to the prior watch formats. An unsupported or
non-restart-safe rule/input version is explicitly skipped; a failure is reported
in queue history and not retriggered by filesystem changes to other paths. Removing
a watch rule stops new submissions; already submitted entries remain visible in
the queue and may be cancelled.

This change covers the macOS app only. The Windows preview keeps its existing UI
and conversion behavior; it does not yet have a persistent job/watch queue.

## Verification

Run the development build with the actual Blood helper next to it:

```bash
swift build -c debug
scripts/build-blood-core.sh "$(swift build -c debug --show-bin-path)/rondo-blood-core"
scripts/test-durable-queue.sh "$(swift build -c debug --show-bin-path)/Rondo"
```

The test script uses fresh temporary directories and a separate queue journal;
it does not modify existing watch rules, files or history. It exercises
deterministic failures, retry/cancel, source changes, interrupted running
records, manifest publication before/after rename, deliberate process termination
at both publish boundaries, actual Runner conversion, and separate watch
process launches with partial writes and offline changes.
