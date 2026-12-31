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
    : > "$WORK/package.nix"
    jq --arg version "$1" '.version = $version' "$ROOT_DIR/release.json" > "$WORK/release.json"
    cp "$WORK/release.json" "$FIXTURE/release.json.before"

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
    cat > "$BIN/nix" <<'SHIM'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$NIX_CALLS"
exit 99
SHIM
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
    for tool in bash cut jq; do
        ln -s "$(command -v "$tool")" "$tools/$tool"
    done
    rm "$BIN/curl"
    SCRIPT_PATH="$BIN:$tools"
}

assert_release_unchanged() {
    cmp -s "$WORK/release.json" "$FIXTURE/release.json.before" || fail "$1"
}

run_check() {
    local status=0
    (cd -- "$WORK" && PATH="${SCRIPT_PATH:-$BIN:$PATH}" RESPONSES="$RESPONSES" NIX_CALLS="$NIX_CALLS" \
        "$BASH" "$SCRIPT" --check "$@") > "$RUN_LOG" 2>&1 || status=$?
    [[ ! -e "$NIX_CALLS" ]] || fail "--check ran Nix: $(cat "$NIX_CALLS")"
    assert_release_unchanged '--check changed release.json'
    return "$status"
}

readonly NEW_CHECKSUM=$(printf '%064d' 0)
readonly CDN_MANIFEST='https://downloads.claude.ai/claude-code-releases/2.1.340/manifest.zst.json'
readonly ORIGIN_MANIFEST='https://storage.googleapis.com/claude-code-dist-86c565f3-f756-42ad-8dfa-d59b1c096819/claude-code-releases/2.1.340/manifest.zst.json'

# Packages 2.1.340 with a stand-in for the lock update and the build.
make_update_fixture() {
    make_fixture 2.1.337
    cat > "$BIN/nix" <<'SHIM'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$NIX_CALLS"
if [[ "$1" == build && -n "${BUILD_ERROR:-}" ]]; then
    printf '%s\n' "$BUILD_ERROR" >&2
    exit 1
fi
SHIM
}

# Prints a manifest of the given version that lists the given platforms.
manifest_of() {
    local version=$1
    shift
    printf '%s\n' "$@" | jq -Rn --arg version "$version" --arg checksum "$NEW_CHECKSUM" \
        '{version: $version, platforms: ([inputs | {(.): {binary: "claude.zst", checksum: $checksum}}] | add)}'
}

run_update() {
    (cd -- "$WORK" && PATH="$BIN:$PATH" RESPONSES="$RESPONSES" NIX_CALLS="$NIX_CALLS" \
        "$BASH" "$SCRIPT" --version 2.1.340) > "$RUN_LOG" 2>&1
}

assert_packaged_checksum() {
    assert_equal "$2" "$(jq -r --arg platform "$1" '.checksums[$platform]' "$WORK/release.json")" "$1 has the wrong checksum"
}

test_packages_the_checksums_of_the_release_manifest() {
    local host
    for host in "$CDN_MANIFEST" "$ORIGIN_MANIFEST"; do
        make_update_fixture
        serve "$host" "$(manifest_of 2.1.340 darwin-arm64 darwin-x64 linux-arm64 linux-x64 win32-x64)"
        run_update || fail 'a release with every binary was not packaged'
        assert_equal 2.1.340 "$(jq -r .version "$WORK/release.json")" 'the wrong version is packaged'
        assert_equal "$(jq -c '.checksums | keys' "$FIXTURE/release.json.before")" \
            "$(jq -c '.checksums | keys' "$WORK/release.json")" 'the packaged platforms changed'
        assert_equal "$NEW_CHECKSUM" "$(jq -r '.checksums | map(.) | unique | .[]' "$WORK/release.json")" 'a checksum was not updated'
    done
}

serve_complete_release() {
    serve "$CDN_MANIFEST" "$(manifest_of 2.1.340 darwin-arm64 darwin-x64 linux-arm64 linux-x64)"
}

# A lock updated after the build would reach main without any build.
test_builds_with_the_lock_that_is_published() {
    make_update_fixture
    serve_complete_release
    run_update || fail 'the release was not packaged'
    assert_equal $'flake update\nbuild .#claude-code' "$(cat "$NIX_CALLS")" 'the wrong Nix commands ran'
}

test_reports_why_the_build_failed() {
    make_update_fixture
    serve_complete_release
    if BUILD_ERROR="error: attribute 'libz' missing" run_update; then
        fail 'a release that does not build was packaged'
    fi
    assert_output_contains "error: attribute 'libz' missing"
}

test_packages_a_release_without_an_intel_mac_binary() {
    make_update_fixture
    serve "$CDN_MANIFEST" "$(manifest_of 2.1.340 darwin-arm64 linux-arm64 linux-x64)"
    run_update || fail 'a release without an Intel Mac binary was not packaged'
    assert_packaged_checksum darwin-x64 null
    assert_packaged_checksum darwin-arm64 "$NEW_CHECKSUM"
    assert_packaged_checksum linux-x64 "$NEW_CHECKSUM"
    assert_output_contains 'no darwin-x64 binary'

    # The next release has the binary again.
    jq '.version = "2.1.339"' "$WORK/release.json" > "$WORK/release.json.new"
    mv "$WORK/release.json.new" "$WORK/release.json"
    serve "$CDN_MANIFEST" "$(manifest_of 2.1.340 darwin-arm64 darwin-x64 linux-arm64 linux-x64)"
    run_update || fail 'the next release was not packaged'
    assert_packaged_checksum darwin-x64 "$NEW_CHECKSUM"
}

test_stops_without_a_usable_manifest() {
    local manifest
    for manifest in '' '<html><body>Service unavailable</body></html>' '{}' '{"version":"2.1.340"}' \
        "$(manifest_of 2.1.339 darwin-arm64 darwin-x64 linux-arm64 linux-x64)"; do
        make_update_fixture
        [[ -z "$manifest" ]] || serve "$CDN_MANIFEST" "$manifest"
        if run_update; then
            fail "a release was packaged from the manifest '$manifest'"
        fi
        assert_output_contains 'Failed to read the release manifest'
        assert_release_unchanged 'a failed update changed release.json'
    done
}

test_stops_when_any_other_platform_is_missing() {
    local missing
    for missing in darwin-arm64 linux-x64 linux-arm64; do
        make_update_fixture
        serve "$CDN_MANIFEST" "$(manifest_of 2.1.340 darwin-arm64 darwin-x64 linux-arm64 linux-x64 \
            | jq --arg missing "$missing" 'del(.platforms[$missing])')"
        if run_update; then
            fail "a release without $missing was packaged"
        fi
        assert_release_unchanged 'a failed update changed release.json'
    done
}

test_stops_on_a_malformed_checksum() {
    local platform
    for platform in darwin-x64 linux-x64; do
        make_update_fixture
        serve "$CDN_MANIFEST" "$(manifest_of 2.1.340 darwin-arm64 darwin-x64 linux-arm64 linux-x64 \
            | jq --arg platform "$platform" '.platforms[$platform].checksum = "unknown"')"
        if run_update; then
            fail "a malformed checksum for $platform was packaged"
        fi
        assert_release_unchanged 'a failed update changed release.json'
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
run_test 'packages the checksums of the release manifest' test_packages_the_checksums_of_the_release_manifest
run_test 'builds with the lock that is published' test_builds_with_the_lock_that_is_published
run_test 'reports why the build failed' test_reports_why_the_build_failed
run_test 'packages a release without an Intel Mac binary' test_packages_a_release_without_an_intel_mac_binary
run_test 'stops without a usable release manifest' test_stops_without_a_usable_manifest
run_test 'stops on a malformed checksum' test_stops_on_a_malformed_checksum
run_test 'stops when any other platform is missing' test_stops_when_any_other_platform_is_missing
printf '\nAll version update regression tests passed.\n'
