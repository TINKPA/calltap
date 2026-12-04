# Detection fixtures

One JSONL file per real incident (§10 of docs/ARCHITECTURE.md): one encoded
`AudioSnapshot` per line, plus a sibling `<name>.expected.json` with the
actions `CallDetector` must produce. Record new ones with the app's
"Save detection trace" debug menu or `calltap detect --replay` input format.
