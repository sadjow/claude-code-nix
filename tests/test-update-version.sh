#!/usr/bin/env bash
# Run with: bash tests/test-update-version.sh [path/to/update-version.sh]
# Every network and Nix command is replaced by a local stand-in; no network is used.
set -euo pipefail

ROOT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
SCRIPT=${1:-"$ROOT_DIR/scripts/update-version.sh"}
if [[ ! -f "$SCRIPT" ]]; then
    printf 'Missing script under test: %s\n' "$SCRIPT" >&2
    exit 1
fi
SCRIPT=$(cd -- "$(dirname -- "$SCRIPT")" && pwd)/$(basename -- "$SCRIPT")
TEST_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/update-version-tests.XXXXXX")
trap 'rm -rf -- "$TEST_ROOT"' EXIT

readonly CDN_LATEST='https://downloads.claude.ai/claude-code-releases/latest'
readonly ORIGIN_LATEST='https://storage.googleapis.com/claude-code-dist-86c565f3-f756-42ad-8dfa-d59b1c096819/claude-code-releases/latest'
readonly NPM_LATEST='https://registry.npmjs.org/@anthropic-ai/claude-code/latest'

fail() {
    printf 'FAIL: %s\n' "$*" >&2
    if [[ -f "${RUN_LOG:-}" ]]; then
        printf '\nScript output:\n' >&2
        cat "$RUN_LOG" >&2
    fi
    exit 1
}

assert_equal() {
    [[ "$1" == "$2" ]] || fail "$3 (expected '$1', got '$2')"
}

assert_output_contains() {
    grep -qF -- "$1" "$RUN_LOG" || fail "output does not contain '$1'"
}

assert_output_lacks() {
    ! grep -qF -- "$1" "$RUN_LOG" || fail "output unexpectedly contains '$1'"
}

response_file() {
    printf '%s/%s' "$RESPONSES" "$(printf '%s' "$1" | tr -c 'A-Za-z0-9.' '_')"
}

serve() {
    printf '%s\n' "$2" > "$(response_file "$1")"
}

# Every host fails for the given number of requests, then answers again.
fail_next_requests() {
    local remaining
    for ((remaining = $1; remaining > 0; remaining--)); do
        echo request
    done > "$RESPONSES/outage"
}

make_fixture() {
    FIXTURE=$(mktemp -d "$TEST_ROOT/case.XXXXXX")
    WORK="$FIXTURE/work tree"
    BIN="$FIXTURE/bin"
    RESPONSES="$FIXTURE/responses"
    RUN_LOG="$FIXTURE/script.log"
    NIX_CALLS="$FIXTURE/nix-calls.log"
    mkdir -p "$WORK" "$BIN" "$RESPONSES"
    : > "$WORK/flake.nix"
    printf 'let\n  version = "%s";\nin { }\n' "$1" > "$WORK/package.nix"
    cp "$WORK/package.nix" "$FIXTURE/package.nix.before"

    # A URL without a served response fails the way `curl -f` fails on an HTTP error.
    cat > "$BIN/curl" <<'SHIM'
#!/usr/bin/env bash
set -euo pipefail
if [[ -s "$RESPONSES/outage" ]]; then
    sed -i.bak 1d "$RESPONSES/outage"
    exit 22
fi
response="$RESPONSES/$(printf '%s' "${!#}" | tr -c 'A-Za-z0-9.' '_')"
[[ -f "$response" ]] || exit 22
cat "$response"
SHIM
    # Checking for an update must not build or download anything.
    for tool in nix nix-prefetch-url; do
        cat > "$BIN/$tool" <<'SHIM'
#!/usr/bin/env bash
printf '%s %s\n' "$(basename "$0")" "$*" >> "$NIX_CALLS"
exit 99
SHIM
    done
    printf '#!/usr/bin/env bash\n' > "$BIN/sleep"
    chmod +x "$BIN"/*

    # The npm registry keeps answering, so only the script's choice of source
    # decides which version it reports.
    serve "$NPM_LATEST" "{\"name\":\"@anthropic-ai/claude-code\",\"version\":\"$1\"}"
}

# Leaves the script a PATH with the stand-ins and the tools it needs besides
# curl, so curl is absent even on a machine that has it installed.
remove_curl() {
    local tools="$FIXTURE/tools" tool
    mkdir -p "$tools"
    for tool in bash sed head cut; do
        ln -s "$(command -v "$tool")" "$tools/$tool"
    done
    rm "$BIN/curl"
    SCRIPT_PATH="$BIN:$tools"
}

run_check() {
    local status=0
    (cd -- "$WORK" && PATH="${SCRIPT_PATH:-$BIN:$PATH}" RESPONSES="$RESPONSES" NIX_CALLS="$NIX_CALLS" \
        "$BASH" "$SCRIPT" --check "$@") > "$RUN_LOG" 2>&1 || status=$?
    [[ ! -e "$NIX_CALLS" ]] || fail "--check ran Nix: $(cat "$NIX_CALLS")"
    cmp -s "$WORK/package.nix" "$FIXTURE/package.nix.before" || fail '--check changed package.nix'
    return "$status"
}

# Packages 2.1.340 for real, with stand-ins for the downloads and the builds.
# FAILING_PLATFORM names the platform whose binary cannot be downloaded.
make_update_fixture() {
    make_fixture 2.1.337
    cp "$ROOT_DIR/package.nix" "$WORK/package.nix"
    cp "$WORK/package.nix" "$FIXTURE/package.nix.before"
    printf '#!/usr/bin/env bash\n' > "$BIN/nix"
    cat > "$BIN/nix-prefetch-url" <<'SHIM'
#!/usr/bin/env bash
[[ -z "${FAILING_PLATFORM:-}" || "$1" != */"$FAILING_PLATFORM"/* ]] || exit 1
printf '%052d\n' 0
SHIM
}

run_update() {
    (cd -- "$WORK" && PATH="$BIN:$PATH" RESPONSES="$RESPONSES" "$BASH" "$SCRIPT" --version 2.1.340) > "$RUN_LOG" 2>&1
}

assert_packaged_hash() {
    grep -qE "\"$1\" = $2;" "$WORK/package.nix" || fail "$1 is not packaged with $2"
}

readonly NEW_HASH='"0{52}"'
readonly CDN_MANIFEST='https://downloads.claude.ai/claude-code-releases/2.1.340/manifest.json'

test_packages_a_release_without_an_intel_mac_binary() {
    make_update_fixture
    serve "$CDN_MANIFEST" '{"platforms":{"darwin-arm64":{},"linux-arm64":{},"linux-x64":{}}}'
    FAILING_PLATFORM=darwin-x64 run_update || fail 'a release without an Intel Mac binary was not packaged'
    assert_packaged_hash darwin-x64 null
    assert_packaged_hash darwin-arm64 "$NEW_HASH"
    assert_packaged_hash linux-x64 "$NEW_HASH"
    assert_output_contains 'no darwin-x64 binary'

    # The next release has the binary again.
    sed -i.bak 's/version = "2.1.340"/version = "2.1.339"/' "$WORK/package.nix"
    run_update || fail 'the next release was not packaged'
    assert_packaged_hash darwin-x64 "$NEW_HASH"
}

test_stops_when_an_intel_mac_binary_cannot_be_downloaded() {
    local manifest
    for manifest in '{"platforms":{"darwin-x64":{},"linux-x64":{}}}' '<html><body>Service unavailable</body></html>' ''; do
        make_update_fixture
        [[ -z "$manifest" ]] || serve "$CDN_MANIFEST" "$manifest"
        if FAILING_PLATFORM=darwin-x64 run_update; then
            fail 'a temporary failure dropped Intel Macs from a release'
        fi
        cmp -s "$WORK/package.nix" "$FIXTURE/package.nix.before" || fail 'a failed update changed package.nix'
    done
}

test_stops_when_any_other_platform_is_missing() {
    local platform
    for platform in darwin-arm64 linux-x64 linux-arm64; do
        make_update_fixture
        serve "$CDN_MANIFEST" '{"platforms":{"darwin-x64":{}}}'
        if FAILING_PLATFORM=$platform run_update; then
            fail "a release without $platform was packaged"
        fi
        cmp -s "$WORK/package.nix" "$FIXTURE/package.nix.before" || fail 'a failed update changed package.nix'
    done
}

test_reports_release_channel_version_ahead_of_npm() {
    make_fixture 2.1.337
    serve "$CDN_LATEST" 2.1.340
    if run_check; then
        fail 'no update was reported although the release channel serves a newer version'
    fi
    assert_output_contains 'Update available: 2.1.337 → 2.1.340'
}

test_up_to_date_with_release_channel() {
    make_fixture 2.1.337
    serve "$CDN_LATEST" 2.1.337
    run_check || fail 'an update was reported although the release channel serves the packaged version'
    assert_output_contains 'Already up to date!'
}

# The official installer installs whatever the pointer names, so a release that
# Anthropic withdraws by moving the pointer back is withdrawn here too.
test_follows_the_release_channel_back_to_an_older_version() {
    make_fixture 2.1.341
    serve "$CDN_LATEST" 2.1.340
    if run_check; then
        fail 'no update was reported although the release channel serves a different version'
    fi
    assert_output_contains 'Update available: 2.1.341 → 2.1.340'
}

test_falls_back_to_origin_when_cdn_is_unavailable() {
    make_fixture 2.1.337
    serve "$ORIGIN_LATEST" 2.1.340
    if run_check; then
        fail 'no update was reported although the origin serves a newer version'
    fi
    assert_output_contains 'Update available: 2.1.337 → 2.1.340'
}

test_skips_error_page_served_by_cdn() {
    make_fixture 2.1.337
    serve "$CDN_LATEST" '<html><body>Service unavailable in your region</body></html>'
    serve "$ORIGIN_LATEST" 2.1.340
    if run_check; then
        fail 'no update was reported although the origin serves a newer version'
    fi
    assert_output_contains 'Update available: 2.1.337 → 2.1.340'
}

test_retries_after_every_host_fails_once() {
    make_fixture 2.1.337
    serve "$CDN_LATEST" 2.1.340
    serve "$ORIGIN_LATEST" 2.1.340
    fail_next_requests 2
    if run_check; then
        fail 'no update was reported although a retry reads a newer version'
    fi
    assert_output_contains 'Attempt 1/3 failed'
    assert_output_contains 'Update available: 2.1.337 → 2.1.340'
}

test_fails_without_a_valid_version() {
    local content
    for content in '<html><body>Service unavailable</body></html>' '2.1.340; rm -rf /' 'v2.1.340' ''; do
        make_fixture 2.1.337
        serve "$CDN_LATEST" "$content"
        serve "$ORIGIN_LATEST" "$content"
        if run_check; then
            fail "'$content' was accepted as the packaged version"
        fi
        assert_output_contains 'Failed to read the latest version'
        assert_output_lacks 'Update available'
    done
}

test_checks_an_explicit_version_without_curl() {
    make_fixture 2.1.337
    remove_curl
    if run_check --version 2.1.340; then
        fail 'no update was reported although the requested version differs from the packaged one'
    fi
    assert_output_contains 'Update available: 2.1.337 → 2.1.340'
}

test_names_curl_when_the_release_channel_cannot_be_read_without_it() {
    make_fixture 2.1.337
    remove_curl
    if run_check; then
        fail 'the check succeeded although nothing could read the release channel'
    fi
    assert_output_contains 'curl is required'
    assert_output_lacks 'Update available'
}

run_test() {
    local label=$1
    shift
    printf 'TEST: %s\n' "$label"
    ("$@")
    printf 'PASS: %s\n' "$label"
}

run_test 'reports the release channel version when npm still serves the packaged one' test_reports_release_channel_version_ahead_of_npm
run_test 'reports no update when the release channel serves the packaged version' test_up_to_date_with_release_channel
run_test 'follows the release channel back to an older version' test_follows_the_release_channel_back_to_an_older_version
run_test 'reads the origin when the CDN is unavailable' test_falls_back_to_origin_when_cdn_is_unavailable
run_test 'skips an error page from the CDN and reads the origin' test_skips_error_page_served_by_cdn
run_test 'retries after every host fails once and reports only the version' test_retries_after_every_host_fails_once
run_test 'fails when no host serves a valid version' test_fails_without_a_valid_version
run_test 'checks an explicit version on a machine without curl' test_checks_an_explicit_version_without_curl
run_test 'names curl when the release channel cannot be read without it' test_names_curl_when_the_release_channel_cannot_be_read_without_it
run_test 'packages a release without an Intel Mac binary' test_packages_a_release_without_an_intel_mac_binary
run_test 'stops when an Intel Mac binary cannot be downloaded' test_stops_when_an_intel_mac_binary_cannot_be_downloaded
run_test 'stops when any other platform is missing' test_stops_when_any_other_platform_is_missing
printf '\nAll version update regression tests passed.\n'
