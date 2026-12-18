#!/usr/bin/env bash
# Build a single-file desktop binary for THIS OS (Linux or macOS).
# PyInstaller does not cross-compile: run on each target OS, or use CI
# matrix (windows-latest / ubuntu-latest / macos-latest) with this script.
set -euo pipefail
cd "$(dirname "$0")/.."
python3 -m pip install --upgrade pyinstaller
python3 -m PyInstaller --onefile --windowed --name Queens main.py
echo "Binary: dist/Queens"
