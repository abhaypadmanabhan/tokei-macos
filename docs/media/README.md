# Walkthrough media

The recorder produces `Tokei-walkthrough.gif` for the looping README preview and
`Tokei-walkthrough.mp4` for the Product Lead to attach to the next GitHub release.
Both show fictional demo accounts, never personal usage.

Build the current SHA's Debug app on the M4 using the normal factory build gate.
Copy that build into your worktree. On the Mac whose Herdr core already has Screen
Recording permission, run:

```sh
scripts/record-walkthrough /absolute/path/to/Debug/Tokei.app /absolute/path/to/new-output \
  --window-helper /absolute/path/to/walkthrough-window
```

On factory hosts, run the recorder through `factory-admit --class heavy --` to
admit its ffmpeg work. The recorder uses `hc exec` for each window capture; it never
requests a macOS grant. It refuses installed apps and binaries without Debug demo
symbols. If capture fails, stop and report the exact command; do not retry with a
desktop capture. Only the app process the recorder started is terminated.

The 30-second sequence is setup (0–7s), menu bar content (7–14s), dashboard Quota
(14–22s), and menu bar Quota with the route recommendation (22–30s). The popover
uses the app's existing Debug window containing the production menu bar view.
It does not simulate a real status-item click. Recordings are fitted to one canvas;
short static captures are held to the chapter duration rather than sped up.

Inspect every chapter for privacy and legibility before copying the GIF here.
Keep the MP4 and raw clips with PR proof. The GIF must be below 5,000,000 bytes.
The script verifies that limit and the MP4's 30-second duration. To repeat only
encoding, run `scripts/record-walkthrough /new-output --encode-only /previous-output/captures`.
Encoding does not launch the app or require a Debug build. Verify the root README
on the PR branch using a logged-out browser.

When only the capture Mac has Screen Recording authorization, use `--capture-only`
there, then transfer `captures/` to the admitted encoding host and use `--encode-only`.
The capture-only mode starts no compiler or video encoder.
Compile the small window-ID helper on the M4 alongside the Debug build with
`swiftc scripts/walkthrough-window.swift -o "$FACTORY_ARTIFACTS/walkthrough-window"`.
Copy that executable to the capture Mac too. It matches the spawned process ID and
window title, so another Tokei instance cannot become the recording target.

Recorder safety checks: `python3 -m unittest discover -s scripts/tests`.
