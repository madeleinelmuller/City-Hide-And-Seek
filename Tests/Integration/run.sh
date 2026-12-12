#!/bin/bash
# Exercise the real session controller without linking any iOS-only frameworks.
set -euo pipefail
cd "$(dirname "$0")/../.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
swiftc -swift-version 5 -warnings-as-errors -parse-as-library \
  HideAndSeek/Core/*.swift HideAndSeek/Platform/Session.swift \
  Tests/Integration/SessionScenario.swift -o "$work/SessionScenario"
"$work/SessionScenario"
