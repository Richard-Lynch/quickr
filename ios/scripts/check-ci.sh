#!/usr/bin/env bash
# What ios.yml runs on a ready PR: gen, then build and run the Unit plan with signing off,
# on an iPhone simulator that must be at the deployment floor, or in CI on the installed runtime
# IOS_CI_RUNTIME names (https://github.com/Richard-Lynch/quickr/issues/475).
# Usage: check-ci.sh [iPhone model override]
source "$(dirname "$0")/common.sh"
require_xcode
here="$(dirname "$0")"
"$here/check-xcode-version.sh"
if [[ -z "${CI:-}" && -z "${1:-}" ]]; then
  udid="$("$here/sim-clone.sh" --no-boot @minimum)"
else
  udid="$(python3 "$here/runtime.py" ci "${1:-}")"
fi
"$here/gen.sh"
IOS_TEST_PARALLEL_WIDTH="${IOS_TEST_PARALLEL_WIDTH:-4}" "$here/test.sh" Unit "$udid" CODE_SIGNING_ALLOWED=NO
"$here/resolved-check.sh"
echo "ios: ios-check-ci passed"
