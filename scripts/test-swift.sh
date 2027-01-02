#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
run_swift_suite() {
    local suite="$1"
    shift
    echo "Running $suite"
    swiftc "$@" "Tests/$suite.swift" -o "$out/$suite"
    "$out/$suite"
}

run_swift_suite ClassicModeTests Sources/ClassicMode.swift
run_swift_suite PetNavigationTests Sources/PetNavigation.swift
run_swift_suite PetCommandModelTests Sources/PetCommandModel.swift
run_swift_suite VoiceUtteranceTests Sources/PetCommandModel.swift Sources/VoiceUtterance.swift
run_swift_suite PetCompanionPolicyTests Sources/PetCommandModel.swift Sources/PetNavigation.swift Sources/PetCompanionPolicy.swift
run_swift_suite PetFetchPolicyTests Sources/PetNavigation.swift Sources/PetFetchPolicy.swift
run_swift_suite PetIntegrationTests Sources/PetCommandModel.swift Sources/PetNavigation.swift Sources/PetCompanionPolicy.swift
