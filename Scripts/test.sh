#!/usr/bin/env bash
#
# Runs the unit tests, or only the given ones, and prints just the failures and a summary.
#
# Usage: ./Scripts/test.sh [<Target>[/<Class>[/<test>]] ...]
#
# App-hosted tests can remove the app's vaults, settings and WebDAV logins on the simulator they run on.
# Set SCAN_DESTINATION, which fastlane reads as well, to use another simulator.

cd "$(dirname "$0")/.."

destination="${SCAN_DESTINATION:-platform=iOS Simulator,name=iPhone 18 Pro}"

# Only AllTests contains every target, but the other two schemes don't build the app.
case "$(printf '%s\n' "${@%%/*}" | sort -u)" in
  CryptomatorFileProviderTests) scheme="CryptomatorFileProvider" ;;
  CryptomatorCommonCoreTests) scheme="CryptomatorCommonCore" ;;
  *) scheme="AllTests" ;;
esac

log="$(mktemp "${TMPDIR:-/tmp}/cryptomator-test.XXXXXX")"

xcodebuild test -project Cryptomator.xcodeproj -scheme "$scheme" -destination "$destination" -test-timeouts-enabled YES -collect-test-diagnostics never "${@/#/-only-testing:}" > "$log" 2>&1
status=$?

# Each bundle's totals follow the line that ends its suite.
awk '
  /: error: |Fatal error|Restarting after|exceeded execution time|\*\* TEST/ { print }
  /^Test Suite .*\.xctest.* (passed|failed) at / { bundle_ended = 1 }
  bundle_ended && /Executed [0-9]+ tests?/ { print; bundle_ended = 0 }
' "$log"

# xcodebuild also succeeds when a mistyped name matches no test.
if [[ $status -eq 0 ]]; then
  for test in "$@"; do
    IFS=/ read -r target class method <<< "$test"
    if ! grep -qF "Test Case '-[$target.${class:+$class }${method:+$method]}" "$log"; then
      echo "error: No test ran for $test"
      status=1
    fi
  done
fi

echo "Log: $log"
exit $status
