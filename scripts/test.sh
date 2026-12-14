#!/usr/bin/env bash
# Logic checks that need no Mac apps (the queue handoff, with a randomised
# stress run and 4,000 simulated listening sessions). Runs before every build; scripts/build-app.sh stops if one fails.
# The full end-to-end checks run inside the app: open "Cantica.app" --args --selftest
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="$(mktemp -d "${TMPDIR:-/tmp}/logic.XXXXXX")/logic-checks"
swiftc -O Sources/Cantica/QueueHandoff.swift Sources/Cantica/PlayArbiter.swift Sources/Cantica/CallDuck.swift Tests/LogicChecks/Simulation.swift Tests/LogicChecks/main.swift -o "$OUT"
"$OUT"
