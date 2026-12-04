# Detection fixtures

One trace per real incident (§10 of docs/ARCHITECTURE.md), replayed through
`CallDetector` by `FixtureTests.swift`:

- `<name>.jsonl` — one `TraceEntry` per line: an encoded `AudioSnapshot`
  (so every line is also a plain snapshot) plus an optional `levels` array
  of the track level readings that arrived since the previous snapshot.
- `<name>.expected.json` — the `ReplayEvent`s (`time` + `action`) that
  `DetectionTrace.replay` must produce. Replay plays the controller in the
  simplest way: a start begins a recording at that snapshot's time, a stop or
  discard ends it.
- `index.json` — fixture name → what happened. The test runs every name listed.

The current traces are synthesized from what the prototype logged during each
incident (process IDs, bundle IDs and names as `calltap list` shows them on
macOS 27), with snapshots once a second. Expected actions were written from
the rules in §6, not from the detector's output.

To add one: save a real trace with the app's "Save detection trace" command
(`DetectionTraceBuffer`), cut it to the incident, write the expected actions
by hand, and add a line to `index.json`. Note that `powerAssertions` and
`meetingHints` are keyed by PID, which `JSONEncoder` writes as a flat
`[pid, value, pid, value, …]` array.
