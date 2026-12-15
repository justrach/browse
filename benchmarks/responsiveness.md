# Browse performance lab

Use this short local benchmark to separate work a page does from overhead
that Browse adds. It runs the same HTML in Browse, a plain macOS WKWebView,
and Chrome. Each result measures one workload in milliseconds. There is no
combined score or conversion to Speedometer.

## Run

Use a quiet desktop with the display awake and the Mac plugged in. From the
repository root, build the release configuration and run one pass.

```sh
./build.sh release
python3 -B benchmarks/responsiveness.py --run > build/responsiveness.json
```

To compare a change, save the earlier app with `ditto build/browse.app
/path/to/before.app` before editing and rebuild with the same flags. Reverse
the launch order every other round to reduce order effects.

```sh
python3 -B benchmarks/responsiveness.py --run --baseline /path/to/before.app --rounds 3 > build/comparison.json
```

The runner needs Python 3 and the macOS Swift compiler. Use
`--chrome-app /path/to/Chrome.app` to specify another Chrome build, or
`--engines browse webkit` to skip Chrome. With `--background` the page skips
animation and focus measurements and runs batches without waiting for frames. Use it
to troubleshoot code while the desktop is unavailable. Keep foreground
and background results separate.

The fixture and results travel over loopback. Browse uses a temporary
ad hoc signed copy with its own bundle ID, profile and WebKit data, one
ordinary tab, production scheduling, and all three default blocker lists
ready. The reference uses a nonpersistent WKWebView with default preferences.
Chrome gets an empty user data directory. Only these test processes are
stopped. The fixture needs no third-party resources.

## Read the results

Each timed batch runs twice to warm up, then nine more times. The JSON
contains every measurement, each trial's median and the median of trial
medians. Compare like workloads and check the spread, especially for short
batches on browsers that round their clocks to milliseconds.

| Key | Work per sample |
| --- | --- |
| sort | Sort 4,096 JavaScript records 36 times with different keys. |
| list | Build a 500-row list in an iframe and force layout after four filters. |
| grid | Dispatch 1,152 button clicks to edit values across 512 input rows. |
| reorder | Move and renumber 192 rows in the same grid. |
| document | Dispatch 3,456 edits to 24 controls above 3,000 articles. |
| webgpu | Submit 12 compute dispatches of 262,144 lanes each. Wait for each dispatch to finish. |
| queued | Submit the same 12 dispatches and wait once at the end. |
| focus | Move DOM focus through 128 inputs on a 512-field sheet with scrolling suppressed. Check each focus event and the final active field. |
| idle, motion | Record 48 animation callback intervals after six warmups, first at rest and then while scrolling and transforming chart bars. |

The workload fits an 800 × 480 CSS pixel area. Browser chrome and outer
viewport sizes can differ. The runner rejects focus loss during foreground
work, visibility changes, resizing, mixed device scales and invalid samples.
If a run fails, the JSON retains the completed trials and the error.

Use the frame median and 95th percentile together. A display running at
120 Hz can schedule callbacks twice as often as one targeting 60 Hz. The
intervals describe callback pacing and cannot prove how many frames
reached the screen. Clicks are synthetic and the CPU measurements include
synchronous layout reads where specified. They exclude input hardware and
the time until pixels appear.

The native hardware check reports Metal family support. WebKit decides
how to use the GPU. Both WebGPU workloads include JavaScript submission and
queue synchronization, exclude shader compilation, and report unavailable
APIs or adapters separately. Each verifies two output lanes against JavaScript
outside the timed batch. The difference tests how much the wait pattern
matters for independent jobs. It includes scheduling and power-state effects.
It cannot isolate pure GPU time or predict how fast arbitrary sites render.

## Optional engine comparison

The short lab above never starts Speedometer. For a separate full run,
`engine_compare.py` serves the unmodified Speedometer 3.1 release on loopback
from a SHA-256 pinned archive. It downloads the archive on demand, or accepts
the same zip via `--archive`. Chrome needs Node.js 22 or newer to read the
finished result in its temporary profile.

```sh
python3 -B benchmarks/engine_compare.py --run > build/engines.json
python3 -B benchmarks/engine_report.py build/engines.json > build/engines.html
```

Use `--baseline /path/to/before.app` for a second Browse build. For a
development engine, pass `--webkit-build /path/to/Release` only with a trusted
local WebKit build. The runner applies the framework paths to an extra test
copy and checks WebContent's loaded WebKit, WebCore and JavaScriptCore before
accepting that score. It leaves the installed browser alone.

Each trial uses 20 suites and 10 iterations. The runner stops on loss of
window focus or invalid results and preserves completed trials. The summary
page itself may lose DOM focus when a test frame is removed. Compare repeated
runs with `--rounds` on an idle desktop before drawing conclusions.
