#!/usr/bin/env bash
set -euo pipefail

readonly RED='\033[0;31m'
readonly GREEN='\033[0;32m'
readonly YELLOW='\033[1;33m'
readonly NC='\033[0m'

# Primary CDN is Anthropic-branded so users can verify the source; the GCS
# bucket is the direct origin and stays as a fallback if the CDN is unavailable.
readonly NATIVE_BASE_URLS=(
    "https://downloads.claude.ai/claude-code-releases"
    "https://storage.googleapis.com/claude-code-dist-86c565f3-f756-42ad-8dfa-d59b1c096819/claude-code-releases"
)

readonly NATIVE_PLATFORMS=("darwin-arm64" "darwin-x64" "linux-x64" "linux-arm64")
# Intel macOS is best effort, so a release without its binary is still packaged.
readonly OPTIONAL_PLATFORM="darwin-x64"

# The pointer the official installer reads. It is served by the same hosts as
# the binaries, so the version it names is one this package can download.
readonly RELEASE_CHANNEL="latest"
readonly VERSION_PATTERN='^[0-9]+\.[0-9]+\.[0-9]+$'
readonly CHECKSUM_PATTERN='^[0-9a-f]{64}$'

readonly MAX_RETRIES=3
readonly RETRY_BASE_DELAY=2

log_info() { echo -e "${GREEN}[INFO]${NC} $1"; }
# Warnings go to stderr because retry runs inside command substitutions that
# capture a value from stdout.
log_warn() { echo -e "${YELLOW}[WARN]${NC} $1" >&2; }
log_error() { echo -e "${RED}[ERROR]${NC} $1"; }

retry() {
    local max_attempts="$1"
    local base_delay="$2"
    shift 2

    for ((attempt = 1; attempt <= max_attempts; attempt++)); do
        local result
        result=$("$@") && [ -n "$result" ] && { echo "$result"; return 0; }

        if ((attempt < max_attempts)); then
            local delay=$((base_delay ** attempt))
            log_warn "Attempt $attempt/$max_attempts failed, retrying in ${delay}s..."
            sleep "$delay"
        fi
    done

    return 1
}

get_current_version() {
    jq -r .version release.json
}

fetch_release_channel_version() {
    local base_url version

    for base_url in "${NATIVE_BASE_URLS[@]}"; do
        version=$(curl -fsSL --max-time 10 "$base_url/$RELEASE_CHANNEL") || continue
        # A host can answer with an error page instead of a version.
        if [[ $version =~ $VERSION_PATTERN ]]; then
            echo "$version"
            return 0
        fi
    done

    return 1
}

get_latest_version_from_release_channel() {
    retry "$MAX_RETRIES" "$RETRY_BASE_DELAY" fetch_release_channel_version
}

# Prints the manifest that Anthropic publishes with each release. It lists the
# SHA-256 checksum of the compressed binary for every platform.
fetch_release_manifest() {
    local version="$1"
    local base_url manifest

    for base_url in "${NATIVE_BASE_URLS[@]}"; do
        manifest=$(curl -fsSL --max-time 30 "$base_url/$version/manifest.zst.json") || continue
        # A host can answer with an error page instead of a manifest.
        if jq -e --arg version "$version" '.version == $version and (.platforms | type == "object")' \
            <<< "$manifest" > /dev/null 2>&1; then
            echo "$manifest"
            return 0
        fi
    done

    return 1
}

update_to_version() {
    local new_version="$1"

    log_info "Updating to version $new_version..."

    local manifest
    if ! manifest=$(retry "$MAX_RETRIES" "$RETRY_BASE_DELAY" fetch_release_manifest "$new_version"); then
        log_error "Failed to read the release manifest of version $new_version"
        exit 1
    fi

    local checksums='{}'
    local platform checksum
    for platform in "${NATIVE_PLATFORMS[@]}"; do
        checksum=$(jq -r --arg platform "$platform" '.platforms[$platform].checksum // empty' <<< "$manifest")
        if [[ $checksum =~ $CHECKSUM_PATTERN ]]; then
            log_info "  $platform: $checksum"
        elif [ -z "$checksum" ] && [ "$platform" = "$OPTIONAL_PLATFORM" ]; then
            log_warn "  This release has no $platform binary; it will not install on that platform"
        else
            log_error "The release manifest has no valid checksum for $platform: '$checksum'"
            exit 1
        fi
        checksums=$(jq --arg platform "$platform" --arg checksum "$checksum" \
            '.[$platform] = (if $checksum == "" then null else $checksum end)' <<< "$checksums")
    done

    # The lock is published with the version bump, so the build must use it.
    update_flake_lock

    jq -n --arg version "$new_version" --argjson checksums "$checksums" \
        '{version: $version, checksums: $checksums}' > release.json

    log_info "Verifying build..."
    if ! nix build .#claude-code; then
        log_error "Build verification failed"
        return 1
    fi

    log_info "Build successful!"
    return 0
}

ensure_in_repository_root() {
    if [ ! -f "flake.nix" ] || [ ! -f "package.nix" ]; then
        log_error "flake.nix or package.nix not found. Please run this script from the repository root."
        exit 1
    fi
}

ensure_required_tools_installed() {
    command -v nix >/dev/null 2>&1 || { log_error "nix is required but not installed."; exit 1; }
    command -v jq >/dev/null 2>&1 || { log_error "jq is required but not installed."; exit 1; }
}

ensure_curl_is_installed() {
    command -v curl >/dev/null 2>&1 || { log_error "curl is required to read Anthropic's releases but is not installed."; exit 1; }
}

print_usage() {
    echo "Usage: $0 [OPTIONS]"
    echo ""
    echo "Options:"
    echo "  --version VERSION  Update to specific version"
    echo "  --check           Only check for updates, don't apply"
    echo "  --help            Show this help message"
    echo ""
    echo "Examples:"
    echo "  $0                    # Update to latest version"
    echo "  $0 --check            # Check if update is available"
    echo "  $0 --version 2.1.340  # Update to specific version"
}

parse_arguments() {
    local target_version=""
    local check_only=false

    while [[ $# -gt 0 ]]; do
        case $1 in
            --version)
                target_version="$2"
                shift 2
                ;;
            --check)
                check_only=true
                shift
                ;;
            --help)
                print_usage
                exit 0
                ;;
            *)
                log_error "Unknown option: $1"
                print_usage
                exit 1
                ;;
        esac
    done

    echo "$target_version|$check_only"
}

update_flake_lock() {
    if command -v nix >/dev/null 2>&1; then
        log_info "Updating flake.lock..."
        nix flake update
    fi
}

show_changes() {
    echo ""
    log_info "Changes made:"
    git diff --stat release.json flake.lock 2>/dev/null || true
}

main() {
    ensure_in_repository_root
    ensure_required_tools_installed

    local args=$(parse_arguments "$@")
    local target_version=$(echo "$args" | cut -d'|' -f1)
    local check_only=$(echo "$args" | cut -d'|' -f2)

    local current_version=$(get_current_version)
    local latest_version

    if [ -n "$target_version" ]; then
        latest_version="$target_version"
    else
        ensure_curl_is_installed
        latest_version=$(get_latest_version_from_release_channel) || true
        if [ -z "$latest_version" ]; then
            log_error "Failed to read the latest version from the release channel after $MAX_RETRIES attempts"
            exit 1
        fi
    fi

    log_info "Current version: $current_version"
    log_info "Latest version: $latest_version"

    if [ "$current_version" = "$latest_version" ]; then
        log_info "Already up to date!"
        exit 0
    fi

    if [ "$check_only" = true ]; then
        log_info "Update available: $current_version → $latest_version"
        exit 1  # Non-zero signals that an update is available
    fi

    ensure_curl_is_installed
    update_to_version "$latest_version"

    log_info "Successfully updated claude-code from $current_version to $latest_version"

    show_changes
}

main "$@"
