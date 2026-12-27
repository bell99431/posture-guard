# Contributing

Contributions are welcome.

1. Fork the repository and create a feature branch.
2. For Python changes: install dependencies with `./build.sh` (or `.venv/bin/pip install -r requirements.txt`) and run
   `.venv/bin/python -m unittest discover -s tests -v`.
3. For Swift changes: rebuild with `swiftc -O -target arm64-apple-macos13.0 PostureGuard.swift -o PostureGuard.app/Contents/MacOS/PostureGuard` and verify manually on macOS 13+.
4. Keep the privacy guarantee intact: no image persistence, no telemetry, no external network calls beyond the one-time model download.
5. Open a pull request with a clear description of the change and how it was verified.

Please report bugs with your macOS version, `config.json`, and (if relevant) `/tmp/pg-metrics.log` produced with `debug_metrics.txt`.
