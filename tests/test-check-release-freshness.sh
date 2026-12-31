#!/usr/bin/env bash
# Run with: bash tests/test-check-release-freshness.sh [path/to/check-release-freshness.sh]
# The GitHub CLI is replaced by a local stand-in; no network is used.
set -euo pipefail

ROOT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
SCRIPT=${1:-"$ROOT_DIR/scripts/check-release-freshness.sh"}
if [[ ! -f "$SCRIPT" ]]; then
    printf 'Missing script under test: %s\n' "$SCRIPT" >&2
    exit 1
fi
SCRIPT=$(cd -- "$(dirname -- "$SCRIPT")" && pwd)/$(basename -- "$SCRIPT")
TEST_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/check-release-freshness-tests.XXXXXX")
trap 'rm -rf -- "$TEST_ROOT"' EXIT

readonly REPOSITORY='example/claude-code-nix'
readonly TAGS="repos/$REPOSITORY/tags?per_page=100"
readonly UPSTREAM_RELEASES='repos/anthropics/claude-code/releases?per_page=100'

fail() {
    printf 'FAIL: %s\n' "$*" >&2
    if [[ -f "${RUN_LOG:-}" ]]; then
        printf '\nScript output:\n' >&2
        cat "$RUN_LOG" >&2
    fi
    exit 1
}

assert_reported() {
    grep -qxF -- "$1" "$OUTPUTS" || fail "the step outputs do not contain '$1'"
}

response_file() {
    printf '%s/%s' "$RESPONSES" "$(printf '%s' "$1" | tr -c 'A-Za-z0-9.' '_')"
}

make_fixture() {
    FIXTURE=$(mktemp -d "$TEST_ROOT/case.XXXXXX")
    BIN="$FIXTURE/bin"
    RESPONSES="$FIXTURE/responses"
    RUN_LOG="$FIXTURE/script.log"
    OUTPUTS="$FIXTURE/outputs"
    mkdir -p "$BIN" "$RESPONSES"
    : > "$OUTPUTS"

    # An endpoint without a served response fails the way `gh api` fails on an
    # HTTP error, and only `--paginate` returns the pages after the first.
    cat > "$BIN/gh" <<'SHIM'
#!/usr/bin/env bash
set -euo pipefail
[[ $1 == api ]] || exit 64
response="$RESPONSES/$(printf '%s' "${!#}" | tr -c 'A-Za-z0-9.' '_')"
[[ -f "$response" ]] || { echo 'gh: Not Found (HTTP 404)' >&2; exit 1; }
if [[ " $* " == *' --paginate '* ]]; then
    cat "$response"
else
    jq -n input "$response"
fi
SHIM
    chmod +x "$BIN/gh"
}

# Each call serves one more page, the way `gh api --paginate` prints one JSON
# array after another.
serve_tag_page() {
    jq -n '$ARGS.positional | map({name: .})' --args "$@" >> "$(response_file "$TAGS")"
}

publish_upstream_release() {
    local tag=$1 hours_ago=$2 kind=${3:-release}
    jq -cn --arg tag "$tag" --argjson hours_ago "$hours_ago" --arg kind "$kind" '{
        tag_name: $tag,
        draft: false,
        prerelease: ($kind == "prerelease"),
        published_at: (now - $hours_ago * 3600 | floor | todateiso8601),
        html_url: "https://github.com/anthropics/claude-code/releases/tag/\($tag)"
    }' >> "$FIXTURE/upstream-page"
    serve_upstream_pages
}

# Releases published after this call are served on the next page.
end_upstream_page() {
    jq -s . "$FIXTURE/upstream-page" >> "$FIXTURE/upstream-full-pages"
    : > "$FIXTURE/upstream-page"
}

serve_upstream_pages() {
    {
        [[ ! -f "$FIXTURE/upstream-full-pages" ]] || cat "$FIXTURE/upstream-full-pages"
        jq -s . "$FIXTURE/upstream-page"
    } > "$(response_file "$UPSTREAM_RELEASES")"
}

run_check() {
    (PATH="$BIN:$PATH" RESPONSES="$RESPONSES" GITHUB_REPOSITORY="$REPOSITORY" GITHUB_OUTPUT="$OUTPUTS" \
        "$BASH" "$SCRIPT") > "$RUN_LOG" 2>&1
}

# The stall this check exists for: upstream published two releases while the
# release tags stayed where they were.
test_reports_a_stall_when_an_upstream_release_outlasts_the_grace_period() {
    make_fixture
    serve_tag_page v2.1.336 v2.1.337 latest v2
    publish_upstream_release v2.1.340 26
    publish_upstream_release v2.1.339 50
    publish_upstream_release v2.1.337 120
    run_check || fail 'the check failed although GitHub answered'
    assert_reported 'status=stale'
    assert_reported 'released_version=2.1.337'
    assert_reported 'awaited_version=2.1.340'
    assert_reported 'awaited_release_url=https://github.com/anthropics/claude-code/releases/tag/v2.1.340'
    assert_reported 'grace_hours=3'
}

test_allows_the_grace_period_for_a_new_upstream_release() {
    make_fixture
    serve_tag_page v2.1.337
    publish_upstream_release v2.1.340 2
    publish_upstream_release v2.1.337 120
    run_check || fail 'the check failed although GitHub answered'
    assert_reported 'status=fresh'
    assert_reported 'awaited_version=2.1.337'
}

test_reports_fresh_tags_when_the_newest_upstream_release_is_tagged() {
    make_fixture
    serve_tag_page v2.1.337 v2.1.340
    publish_upstream_release v2.1.340 26
    run_check || fail 'the check failed although GitHub answered'
    assert_reported 'status=fresh'
    assert_reported 'released_version=2.1.340'
}

# The release channel can serve a version that has no GitHub release.
test_reports_fresh_tags_when_they_are_ahead_of_upstream_releases() {
    make_fixture
    serve_tag_page v2.1.342
    publish_upstream_release v2.1.341 26
    run_check || fail 'the check failed although GitHub answered'
    assert_reported 'status=fresh'
}

test_finds_an_overdue_upstream_release_on_a_later_page() {
    make_fixture
    serve_tag_page v2.1.337
    publish_upstream_release v2.0.80 1
    end_upstream_page
    publish_upstream_release v2.1.340 26
    run_check || fail 'the check failed although GitHub answered'
    assert_reported 'status=stale'
    assert_reported 'awaited_version=2.1.340'
}

test_orders_versions_by_number_across_pages_of_tags() {
    make_fixture
    serve_tag_page v2.1.99 v2.1.9
    serve_tag_page v2.1.100 v2.1.10
    publish_upstream_release v2.1.99 50
    publish_upstream_release v2.1.100 26
    run_check || fail 'the check failed although GitHub answered'
    assert_reported 'status=fresh'
    assert_reported 'released_version=2.1.100'
    assert_reported 'awaited_version=2.1.100'
}

test_ignores_upstream_releases_this_repository_does_not_package() {
    make_fixture
    serve_tag_page v2.1.337
    publish_upstream_release v2.2.0 26 prerelease
    publish_upstream_release v2.2.0-beta.1 26
    publish_upstream_release sdk-v9.9.9 26
    publish_upstream_release v2.1.337 120
    run_check || fail 'the check failed although GitHub answered'
    assert_reported 'status=fresh'
    assert_reported 'awaited_version=2.1.337'
}

# A failed run tells the maintainer the alarm is broken; a guessed status
# would hide a stall or raise a false alarm.
test_fails_without_a_status_when_github_cannot_be_read() {
    make_fixture
    serve_tag_page v2.1.337
    if run_check; then
        fail 'the check succeeded although the upstream releases could not be read'
    fi
    [[ ! -s "$OUTPUTS" ]] || fail "a status was reported: $(cat "$OUTPUTS")"

    make_fixture
    publish_upstream_release v2.1.340 26
    if run_check; then
        fail 'the check succeeded although the release tags could not be read'
    fi
    [[ ! -s "$OUTPUTS" ]] || fail "a status was reported: $(cat "$OUTPUTS")"
}

test_fails_without_a_status_when_a_side_has_no_version_to_compare() {
    make_fixture
    serve_tag_page latest v2
    publish_upstream_release v2.1.340 26
    if run_check; then
        fail 'the check succeeded although the repository has no release tag'
    fi
    grep -qF 'has no release tag' "$RUN_LOG" || fail 'the missing release tag is not named'
    [[ ! -s "$OUTPUTS" ]] || fail "a status was reported: $(cat "$OUTPUTS")"

    make_fixture
    serve_tag_page v2.1.337
    publish_upstream_release v2.1.340 2
    if run_check; then
        fail 'the check succeeded although no upstream release is older than the grace period'
    fi
    grep -qF 'has no release older than' "$RUN_LOG" || fail 'the missing upstream release is not named'
    [[ ! -s "$OUTPUTS" ]] || fail "a status was reported: $(cat "$OUTPUTS")"
}

run_test() {
    local label=$1
    shift
    printf 'TEST: %s\n' "$label"
    ("$@")
    printf 'PASS: %s\n' "$label"
}

run_test 'reports a stall when an upstream release outlasts the grace period' test_reports_a_stall_when_an_upstream_release_outlasts_the_grace_period
run_test 'allows the grace period for a new upstream release' test_allows_the_grace_period_for_a_new_upstream_release
run_test 'reports fresh tags when the newest upstream release is tagged' test_reports_fresh_tags_when_the_newest_upstream_release_is_tagged
run_test 'reports fresh tags when they are ahead of upstream releases' test_reports_fresh_tags_when_they_are_ahead_of_upstream_releases
run_test 'finds an overdue upstream release on a later page' test_finds_an_overdue_upstream_release_on_a_later_page
run_test 'orders versions by number across pages of tags' test_orders_versions_by_number_across_pages_of_tags
run_test 'ignores upstream releases this repository does not package' test_ignores_upstream_releases_this_repository_does_not_package
run_test 'fails without a status when GitHub cannot be read' test_fails_without_a_status_when_github_cannot_be_read
run_test 'fails without a status when a side has no version to compare' test_fails_without_a_status_when_a_side_has_no_version_to_compare
printf '\nAll release freshness tests passed.\n'
