# RAM Watch

RAM Watch is a macOS menu bar utility for inspecting memory pressure and temperatures. The menu bar shows estimated available memory and, on supported hardware, the hottest CPU sensor reading.

- **Memory** includes unused RAM, estimated file cache, active and inactive pages, swap activity, and compression statistics.
- **App totals** group processes by their app bundle, including embedded browser helpers. Each app shows its memory footprint, compressed memory, and CPU use averaged over the sampling interval. 100% CPU means one fully used core. The submenu lists its processes and recent compression peak.
- **Compression trends** show the largest increases over up to five minutes. Samples are taken about once a minute and held in memory for up to 30 minutes.
- **Saved history** is opt-in. Select **Save local metrics history** in the menu to keep up to seven days of local JSONL samples. The menu can open the log folder.
- **Thermals** show macOS thermal state and available temperature and fan readings. The labeled CPU, GPU, and memory SMC sensor map targets the M1 Pro and M1 Max. Available sensors vary by model and macOS version.

macOS reports disk swap as a system-wide total. The per-process compression counters from macOS top describe compressed memory as accounted to those processes. They cannot be used to reconcile the disk swap total. Estimated available RAM includes unused pages and a file-cache estimate.

## Download

[Download RAM Watch for Apple silicon Macs](https://github.com/odhjoseph/ram-watch/releases/latest). Unzip the download and open **RAM Watch.app**. The release page includes the minimum macOS version, first-launch instructions, and a checksum.

![RAM Watch preview with example memory, compression, and temperature readings](docs/ram-watch-preview.png)

*Rendered preview using synthetic readings.*

## Build and run

Use a Mac with Xcode or the Xcode Command Line Tools installed. The app was tested on Apple silicon with an M1 Pro.

```sh
./build.sh
open ".build/RAM Watch.app"
```

For a terminal snapshot of current readings, run:

```sh
".build/RAM Watch.app/Contents/MacOS/RAMWatch" --snapshot
".build/RAM Watch.app/Contents/MacOS/RAMWatch" --compression-snapshot
".build/RAM Watch.app/Contents/MacOS/RAMWatch" --cpu-snapshot
```

The app samples data locally and has no network or telemetry code. In-menu trends reset on quit. If enabled, saved samples are in `~/Library/Logs/RAM Watch` and include timestamps, system RAM and swap, the CPU temperature when available, and names and readings for apps ranked by footprint or CPU. The log excludes executable paths, process IDs, and command lines. Hardware temperature readings use macOS interfaces whose availability can change with OS updates.

For the elapsed time of a command or test run, invoke it with `/usr/bin/time -p`. The `real` line is wall-clock time in seconds. RAM Watch averages sampled process CPU use, so short-lived processes may finish between samples.
