poxi() {
  if [ "$#" -lt 1 ]; then
    echo "Usage: poxi <directory_path>"
    return 1
  fi

  local target_dir="$1"
  if [ ! -d "$target_dir" ]; then
    echo "Error: '$target_dir' is not a valid directory."
    return 1
  fi

  python3 -u - "$target_dir" <<'PY'
import errno
import os
from pathlib import Path
import re
import secrets
import shutil
import stat
import subprocess
import sys
import time

src = Path(sys.argv[1]).absolute()
dst = src / "oxygen"
dst.mkdir(exist_ok=True)
oxipng = shutil.which("oxipng")
if not oxipng:
    sys.exit("oxipng was not found in PATH.")


def scan_frames():
    frames = []
    with os.scandir(src) as entries:
        for entry in entries:
            name = entry.name.lower()
            if not (name.startswith("frame_") and name.endswith(".png")):
                continue
            try:
                info = entry.stat(follow_symlinks=False)
            except FileNotFoundError:
                continue  # Another machine already claimed this image.
            if stat.S_ISREG(info.st_mode):
                frames.append((info.st_mtime_ns, entry.name, info.st_size))
    return sorted(frames)


def new_batch():
    while True:
        seed = secrets.randbits(64) - (1 << 63)
        folder = src / f"poxi_{seed}"
        try:
            folder.mkdir()
            return folder
        except FileExistsError:
            continue


last_status = None


def display(status, count, total, final=False):
    global last_status
    counter = f"Files compressed: {count}/{total}"
    if not sys.stdout.isatty():
        if final:
            print(f"{status}\n{counter}")
        return

    # Reserve two rows once. Only move up when the batch or watch status changes.
    width = max(1, shutil.get_terminal_size().columns - 1)
    status = status[:width]
    update = ""
    if last_status is None:
        update = status + "\n"
    elif status != last_status:
        update = f"\r\033[A\033[2K{status}\033[B"
    last_status = status
    print(f"{update}\r\033[2K{counter[:width]}", end="\n" if final else "", flush=True)


def processed_counts(stream):
    tail = b""
    while True:
        try:
            chunk = stream.read(4096)
        except OSError as exc:
            if exc.errno == errno.EIO:  # Linux PTY end of stream
                return
            raise
        if not chunk:
            return
        # Reports can be split across reads or arrive together without newlines.
        data = tail + chunk
        end = 0
        for match in re.finditer(rb"Files processed:\s*(\d+)/", data):
            yield int(match[1])
            end = match.end()
        tail = data[end:][-64:]


def run_oxipng(folder, batch, completed, total):
    images = "1 image" if len(batch) == 1 else f"{len(batch)} images"
    status = f"Compressing {images} in {folder.name}..."
    display(status, completed, total)
    # oxipng reports intermediate counts only when attached to a terminal.
    master, slave = os.openpty()
    with os.fdopen(master, "rb", buffering=0) as stream:
        with os.fdopen(slave, "wb") as terminal:
            process = subprocess.Popen(
                [oxipng, "-o", "max", "--strip", "all", "--dir", "done", *batch],
                cwd=folder, stdout=terminal, stderr=subprocess.STDOUT,
            )
        with process:
            current = 0
            try:
                for progress in processed_counts(stream):
                    if current < progress <= len(batch):
                        current = progress
                        display(status, completed + current, total)
            except BaseException:
                process.terminate()
                raise
        if process.returncode:
            sys.exit(f"oxipng exited with status {process.returncode}.")


def compress(frames, completed, total):
    folder = new_batch()
    output = folder / "done"
    batch = []
    try:
        for _, name, _ in frames:
            try:
                # Rename on the same filesystem so only one machine can claim the image.
                (src / name).rename(folder / name)
            except FileNotFoundError:
                total -= 1  # Another worker claimed this image after the scan.
                continue
            batch.append(name)
            if len(batch) == 50:
                break

        if batch:
            output.mkdir()
            run_oxipng(folder, batch, completed, total)
            # oxipng can exit with code 0 even if some images failed.
            for name in batch:
                if not (output / name).is_file():
                    sys.exit(f"Failed to compress image: {name}")
            for name in batch:
                (output / name).replace(dst / name)
                (folder / name).unlink()
            output.rmdir()
        folder.rmdir()
        return len(batch)
    except BaseException:
        if last_status is not None:
            print()
        print(f"Check for remaining images in {folder}", file=sys.stderr)
        raise


completed = 0
idle = 0
previous = []
while True:
    frames = scan_frames()
    # Include the newest frame even while waiting for it to finish writing.
    total = completed + len(frames)
    if len(frames) >= 2:
        completed += compress(frames[:-1], completed, total)
        idle = 0
        previous = []
        continue

    if frames and frames != previous:
        idle = 0
    previous = frames
    if idle >= 30:
        if frames:
            completed += compress(frames, completed, total)
        display("Done.", completed, completed, final=True)
        break
    display(f"Waiting for new files... ({idle}/30s)", completed, total)
    time.sleep(1)
    idle += 1
PY
}
