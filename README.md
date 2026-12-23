# RAM Watch

RAM Watch is a macOS menu bar utility for inspecting memory pressure and temperatures. The menu bar shows estimated available memory and, on supported hardware, the hottest CPU sensor reading.

- **Memory** includes unused RAM, estimated file cache, active and inactive pages, swap activity, and compression statistics.
- **App totals** group processes by their app bundle, including embedded browser helpers. Each app shows its memory footprint and compressed-memory reading. The submenu lists its processes and recent compression peak.
- **Compression trends** show the largest increases over up to five minutes. Samples are taken about once a minute and held in memory for up to 30 minutes.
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
```

The app samples data locally and has no network or telemetry code. Sample history resets when the app quits. Hardware temperature readings use macOS interfaces whose availability can change with OS updates.
