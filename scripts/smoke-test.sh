#!/usr/bin/env bash
set -euo pipefail

# Post-release smoke test for mkdn Homebrew distribution.
# Runs the FR-10 verification checklist and reports pass/fail for each step.

PASS_COUNT=0
FAIL_COUNT=0
TOTAL=9
INSTALLED_APP="/Applications/mkdn.app"
APP_PROCESS_PATTERN="^${INSTALLED_APP}/Contents/MacOS/mkdn($| )"
EXPECTED_VERSION="${EXPECTED_VERSION:-$(git describe --tags --abbrev=0)}"
EXPECTED_VERSION="${EXPECTED_VERSION#v}"

pass() {
    echo "PASS: $1"
    PASS_COUNT=$((PASS_COUNT + 1))
}

fail() {
    echo "FAIL: $1"
    FAIL_COUNT=$((FAIL_COUNT + 1))
}

echo "--- Step 1/9: brew tap jud/mkdn ---"
if brew tap jud/mkdn 2>&1; then
    pass "brew tap jud/mkdn"
else
    fail "brew tap jud/mkdn"
fi

echo ""
echo "--- Step 2/9: refresh Homebrew metadata ---"
if brew update --force --quiet 2>&1; then
    pass "refresh Homebrew metadata"
else
    fail "refresh Homebrew metadata"
fi

echo ""
echo "--- Step 3/9: brew install --cask mkdn ---"
if brew install --cask mkdn 2>&1; then
    pass "brew install --cask mkdn"
else
    fail "brew install --cask mkdn"
fi

echo ""
echo "--- Step 4/9: mkdn --version ---"
if VERSION_OUTPUT=$(mkdn --version 2>&1); then
    echo "  Output: ${VERSION_OUTPUT}"
    if [ "${VERSION_OUTPUT}" = "${EXPECTED_VERSION}" ]; then
        pass "mkdn --version is ${EXPECTED_VERSION}"
    else
        fail "mkdn --version is ${VERSION_OUTPUT}; expected ${EXPECTED_VERSION}"
    fi
else
    fail "mkdn --version -- command failed"
fi

echo ""
echo "--- Step 5/9: which mkdn ---"
if MKDN_PATH=$(which mkdn 2>&1); then
    echo "  Found at: ${MKDN_PATH}"
    pass "which mkdn"
else
    fail "which mkdn -- not found on PATH"
fi

echo ""
echo "--- Step 6/9: mkdn --help ---"
if HELP_OUTPUT=$(mkdn --help 2>&1); then
    echo "  Output: $(echo "${HELP_OUTPUT}" | head -1)"
    pass "mkdn --help"
else
    fail "mkdn --help -- command failed or produced no output"
fi

echo ""
echo "--- Step 7/9: open installed mkdn app ---"
if open -na "${INSTALLED_APP}" 2>&1; then
    APP_LAUNCHED=false
    for _ in {1..20}; do
        if pgrep -f "${APP_PROCESS_PATTERN}" > /dev/null 2>&1; then
            APP_LAUNCHED=true
            break
        fi
        sleep 0.5
    done
    if [ "${APP_LAUNCHED}" = true ]; then
        pass "open installed mkdn app (process running)"
        pkill -f "${APP_PROCESS_PATTERN}" 2>/dev/null || true
    else
        fail "open installed mkdn app -- process not found after launch"
    fi
else
    fail "open installed mkdn app -- failed to launch"
fi

echo ""
echo "--- Step 8/9: brew uninstall --cask mkdn ---"
if brew uninstall --cask mkdn 2>&1; then
    pass "brew uninstall --cask mkdn"
else
    fail "brew uninstall --cask mkdn"
fi

echo ""
echo "--- Step 9/9: verify mkdn removed from PATH ---"
if which mkdn > /dev/null 2>&1; then
    fail "mkdn still found on PATH after uninstall"
else
    pass "mkdn removed from PATH"
fi

echo ""
echo "==============================="
echo "Smoke Test Summary"
echo "==============================="
echo "Passed: ${PASS_COUNT}/${TOTAL}"
echo "Failed: ${FAIL_COUNT}/${TOTAL}"
echo "==============================="

if [ "${FAIL_COUNT}" -gt 0 ]; then
    echo "RESULT: FAIL"
    exit 1
else
    echo "RESULT: PASS"
    exit 0
fi
