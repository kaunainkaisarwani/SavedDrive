#!/bin/bash
# Runs the storage-model tests (no Telegram or Finder needed).
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
swiftc -swift-version 5 -O Sources/Extension/DriveModel.swift Sources/Shared/AppVersion.swift Tests/main.swift -o build/model-tests
./build/model-tests
