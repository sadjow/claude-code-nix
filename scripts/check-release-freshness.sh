#!/usr/bin/env bash
# Reports whether this repository's release tags have kept up with the Claude
# Code releases Anthropic publishes on GitHub. It only reads from GitHub.
set -euo pipefail

# GitHub releases are a source the update workflow does not read, so they also
# reveal a release channel that stopped naming new versions.
readonly UPSTREAM_REPOSITORY="anthropics/claude-code"
readonly VERSION_TAG_PATTERN='^v[0-9]+\.[0-9]+\.[0-9]+$'

# A release is normally tagged here within an hour of its publication: the
# update runs hourly and the build that gates the tags follows it. Three hours
# leaves room for delayed scheduled runs before the gap counts as a stall.
readonly GRACE_HOURS=3

fail() {
    echo "error: $1" >&2
    exit 1
}

released_version() {
    gh api --paginate "repos/$GITHUB_REPOSITORY/tags?per_page=100" \
        | jq -r --arg pattern "$VERSION_TAG_PATTERN" '.[].name | select(test($pattern)) | .[1:]' \
        | sort -V | tail -n 1
}

# Prints "<version> <published_at> <url>" for the newest upstream release that
# this repository has had the whole grace period to tag.
awaited_release() {
    gh api --paginate "repos/$UPSTREAM_REPOSITORY/releases?per_page=100" \
        | jq -r --arg pattern "$VERSION_TAG_PATTERN" --argjson grace_seconds "$((GRACE_HOURS * 3600))" '
            .[]
            | select((.draft or .prerelease) | not)
            | select(.tag_name | test($pattern))
            | select((.published_at | fromdateiso8601) <= now - $grace_seconds)
            | "\(.tag_name[1:]) \(.published_at) \(.html_url)"' \
        | sort -k 1,1V | tail -n 1
}

is_older_version() {
    [[ $1 != "$2" && $(printf '%s\n' "$1" "$2" | sort -V | head -n 1) == "$1" ]]
}

main() {
    : "${GITHUB_REPOSITORY:?Set GITHUB_REPOSITORY to the owner/name of the repository to check}"
    local released awaited awaited_version awaited_published_at awaited_release_url status=fresh

    released=$(released_version)
    [[ -n $released ]] || fail "$GITHUB_REPOSITORY has no release tag"

    awaited=$(awaited_release)
    [[ -n $awaited ]] || fail "$UPSTREAM_REPOSITORY has no release older than $GRACE_HOURS hours"
    read -r awaited_version awaited_published_at awaited_release_url <<< "$awaited"

    if is_older_version "$released" "$awaited_version"; then
        status=stale
    fi

    {
        echo "status=$status"
        echo "released_version=$released"
        echo "awaited_version=$awaited_version"
        echo "awaited_published_at=$awaited_published_at"
        echo "awaited_release_url=$awaited_release_url"
        echo "grace_hours=$GRACE_HOURS"
    } | tee -a "${GITHUB_OUTPUT:-/dev/null}"
}

main "$@"
