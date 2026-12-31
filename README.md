# claude-code-nix

Always up-to-date Nix package for [Claude Code](https://claude.ai/code) - AI coding assistant in your terminal.

**🚀 Automatically updated hourly** to ensure you always have the latest Claude Code version.

## Why this package?

### Primary Goal: Always Up-to-Date Claude Code for Nix Users

While both this flake and upstream nixpkgs provide Claude Code as a Nix package, this flake focuses on:

1. **Immediate Updates**: New Claude Code versions available within 1 hour of release
2. **Dedicated Maintenance**: Focused repository for quick fixes when Claude Code changes
3. **Flake-First Design**: Direct flake usage with Cachix binary cache
4. **Custom Wrapper Control**: Ready to adapt when Claude Code adds new validations or requirements
5. **Native Binary**: Self-contained binary with no runtime dependencies

### Why Not Just Use npm Global?

While `npm install -g @anthropic-ai/claude-code` works, it has critical limitations:
- **Disappears on Node.js Switch**: When projects use different Node.js versions (via asdf/nvm), Claude Code becomes unavailable
- **Must Reinstall Per Version**: Need to install Claude Code separately for each Node.js version
- **Not Declarative**: Can't be managed in your Nix configuration
- **Not Reproducible**: Different Node.js versions can cause inconsistencies
- **Outside Nix**: Doesn't integrate with Nix's dependency management

**Example Problem**: You're working on a legacy project that uses Node.js 16 via asdf. When you switch to that project, your globally installed Claude Code (from Node.js 22) disappears from your PATH. Both this flake and upstream nixpkgs solve this by bundling Node.js with Claude Code.

### The Reality of nixpkgs Updates

While nixpkgs provides Claude Code, the update cycle can be slow:
- Pull requests can take days to weeks for review and merge
- Updates depend on maintainer availability
- You're tied to your nixpkgs channel's update schedule
- Emergency fixes for breaking changes can be delayed

### Our Approach: Dedicated Flake Repository

This repository provides:

- **Hourly Automated Updates**: GitHub Actions checks for new versions every hour
- **Instant Availability**: Updates are automatically built and cached to Cachix
- **Quick Fixes**: When Claude Code breaks or adds new requirements, we can fix immediately

### Why Not Just Use Upstream nixpkgs?

While Claude Code exists in nixpkgs, our approach offers specific advantages:

1. **Always Latest Version**: Hourly automated checks vs waiting for nixpkgs PR reviews and merges
2. **Native Binary**: Self-contained ~180MB binary with no runtime dependencies
3. **Flake with Binary Cache**: Direct flake usage with Cachix means instant installation
4. **Dedicated Repository**: Focused maintenance without the complexity of nixpkgs contribution process

### Comparison Table

| Feature | npm global | nixpkgs upstream | llm-agents.nix | This Flake |
|---------|------------|------------------|----------------|------------|
| **Latest Version** | ✅ Always | ❌ Delayed | ✅ 4x daily checks | ✅ Hourly checks |
| **No Runtime Dependency** | ❌ Requires Node.js | ❌ Bundles Node.js | ✅ Self-contained native binary | ✅ Self-contained native binary |
| **Survives Node Switch** | ❌ Lost on switch | ✅ Always available | ✅ Always available | ✅ Always available |
| **Binary Cache** | ❌ None | ✅ NixOS cache | ✅ Numtide cache | ✅ Cachix |
| **Declarative Config** | ❌ None | ✅ Yes | ✅ Yes | ✅ Yes |
| **Exact Version Pinning** | ⚠️ Manual | ✅ Nixpkgs revision | ⚠️ flake.lock commit only | ✅ Exact tags (`v2.1.71`) or commit SHAs |
| **Update Frequency** | ✅ Immediate | ⚠️ Weeks | ✅ < 6 hours | ✅ < 1 hour |
| **Reproducible** | ❌ No | ✅ Yes | ✅ Yes | ✅ Yes |
| **Sandbox Builds** | ❌ N/A | ✅ Yes | ✅ Yes | ✅ Yes |

See [numtide/llm-agents.nix](#numtidellm-agentsnix) under Alternatives for how this flake compares to numtide's multi-agent package set.

### Key Features

- **Always Up-to-Date**: Automated hourly checks and updates via GitHub Actions
- **Pre-built Binaries**: Cachix provides instant installation without compilation
- **Flake-native**: Modern Nix flake for composable, reproducible deployments
- **Home Manager Example**: Sample configuration for permission persistence on macOS
- **Custom Build Process**: Optimized for Claude Code's specific requirements

## Quick Start

### Nix Flake Prerequisites

This repository uses Nix flakes, which require Nix 2.4 or newer with the
`nix-command` and `flakes` experimental features enabled.

For a single command, place
`--extra-experimental-features 'nix-command flakes'` immediately after `nix`,
as shown below.

To enable these features permanently on NixOS, add this to your system
configuration and rebuild:

```nix
{
  nix.settings.experimental-features = [ "nix-command" "flakes" ];
}
```

```bash
sudo nixos-rebuild switch
```

For a standalone Nix installation, add this line to
`~/.config/nix/nix.conf` (or `/etc/nix/nix.conf` for a system-wide setting):

```ini
experimental-features = nix-command flakes
```

### Fastest Installation (Try it now!)

```bash
# Run Claude Code directly without installing
nix --extra-experimental-features 'nix-command flakes' run github:sadjow/claude-code-nix
```

### Install to Your System

```bash
# Install to your profile (survives reboots)
nix --extra-experimental-features 'nix-command flakes' profile install github:sadjow/claude-code-nix
```

## Standalone Installation (Without Home Manager)

If you're not using Home Manager or NixOS, here's the complete workflow for managing Claude Code with `nix profile`.

These commands assume the experimental features described above are enabled
permanently. Otherwise, add the same `--extra-experimental-features` option
immediately after `nix` in each command.

### Install

```bash
nix profile install github:sadjow/claude-code-nix
```

### Verify Installation

```bash
which claude
claude --version
```

### Update to Latest Version

```bash
# Update all flake-based packages
nix profile upgrade --all

# Or update only claude-code
nix profile upgrade '.*claude-code.*'
```

### Rollback

```bash
# Revert to previous profile state
nix profile rollback
```

### Uninstall

```bash
nix profile remove '.*claude-code.*'
```

### Troubleshooting PATH

If `claude` command is not found after installation, ensure `~/.nix-profile/bin` is in your PATH:

```bash
# Check if nix-profile/bin is in PATH
echo $PATH | tr ':' '\n' | grep nix-profile

# If not found, add to your shell config (~/.bashrc, ~/.zshrc, etc.)
export PATH="$HOME/.nix-profile/bin:$PATH"
```

For multi-user Nix installations, the PATH is typically configured by `/etc/profile.d/nix.sh` or similar. Ensure your shell sources this file.

### Using Overlay

```nix
{
  nixpkgs.overlays = [ claude-code.overlays.default ];
  # pkgs.claude-code is now available
}
```

### Custom Binary Name

You can override the binary name when building:

```nix
pkgs.claude-code.override { binName = "cc"; }
```

### Optional: Enable Binary Cache for Faster Installation

To download pre-built binaries instead of compiling:

```bash
# Install cachix if you haven't already
nix-env -iA cachix -f https://cachix.org/api/v1/install

# Configure the claude-code cache
cachix use claude-code
```

Using Cachix adds trust in this project's binary cache. If you prefer to verify builds locally from pinned source, skip Cachix and let Nix build locally instead.

Or add to your Nix configuration:

```nix
{
  nix.settings = {
    substituters = [ "https://claude-code.cachix.org" ];
    trusted-public-keys = [ "claude-code.cachix.org-1:YeXf2aNu7UTX8Vwrze0za1WEDS+4DuI2kVeWEE4fsRk=" ];
  };
}
```

#### Using Nix Flakes

Add to your `flake.nix`:

```nix
{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    claude-code.url = "github:sadjow/claude-code-nix";
  };

  outputs = { self, nixpkgs, claude-code, ... }: {
    # Use as an overlay
    nixosConfigurations.myhost = nixpkgs.lib.nixosSystem {
      modules = [
        {
          nixpkgs.overlays = [ claude-code.overlays.default ];
          environment.systemPackages = [ pkgs.claude-code ];
        }
      ];
    };
  };
}
```

#### Using Home Manager

With Home Manager, add to your configuration:

```nix
{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    home-manager.url = "github:nix-community/home-manager";
    claude-code.url = "github:sadjow/claude-code-nix";
  };

  outputs = { self, nixpkgs, home-manager, claude-code, ... }: {
    homeConfigurations."username" = home-manager.lib.homeManagerConfiguration {
      modules = [
        {
          nixpkgs.overlays = [ claude-code.overlays.default ];
          home.packages = [ pkgs.claude-code ];
        }
      ];
    };
  };
}
```

## Version Pinning and Update Channels

Choose between immutable pins and moving update channels using git refs.

Only exact version tags such as `v2.1.71` or an exact commit SHA are true pins. `v2`, `latest`, and the bare `github:sadjow/claude-code-nix` reference are moving refs that intentionally follow newer commits over time.

### Available Refs

| Ref | Example | Behavior | Security Posture |
|-----|---------|----------|------------------|
| Exact version tag | `v2.1.71` | Immutable release tag | Best default for reproducible installs |
| Major tag | `v2` | Latest release in that major line | Moving channel, updates over time |
| `latest` tag | `latest` | Newest release | Moving channel, updates over time |
| Default branch | `github:sadjow/claude-code-nix` | Tracks repository `main` | Moving channel, fastest updates |

### Usage Examples

```bash
# Always latest from the default branch
nix run github:sadjow/claude-code-nix

# Pin to an exact immutable release
nix run github:sadjow/claude-code-nix?ref=v2.1.71

# Track latest v2.x (auto-updates)
nix run github:sadjow/claude-code-nix?ref=v2

# Track latest v1.x
nix run github:sadjow/claude-code-nix?ref=v1
```

### In Flake Inputs

```nix
{
  inputs = {
    # Always latest from the default branch
    claude-code.url = "github:sadjow/claude-code-nix";

    # Pin to an exact immutable release
    claude-code.url = "github:sadjow/claude-code-nix?ref=v2.1.71";

    # Track major version
    claude-code.url = "github:sadjow/claude-code-nix?ref=v2";
  };
}
```

All versions from v1.0.35 onwards are tagged.

If you use this repository as a flake input, your own `flake.lock` records the resolved commit. Exact tags and commit SHAs give the strongest control; moving refs such as `main`, `v2`, and `latest` only change when you update your own lock file.

## Security / Trust Model

This repository is optimized for fast Claude Code updates. That makes the trust model worth stating explicitly.

### What is verified today

- `release.json` holds the SHA-256 checksums that Anthropic publishes with each release, and `package.nix` fetches the native binaries with them. A build only succeeds if the downloaded file matches.
- `flake.lock` pins the flake inputs for a given repository revision.
- The packaged binary disables Claude's built-in auto-updater, so updates happen through Nix rather than self-modification.
- The update workflow builds the package on Linux before it opens a version bump PR, and CI builds and smoke-tests the merged commit on Ubuntu and macOS before any release tag moves.

### What still requires trust

- Trusting this repo means trusting the maintainer account and the GitHub Actions update workflow that creates and merges version bump PRs without waiting for pull request checks.
- The upstream artifacts come from Anthropic's native binary distribution, and its `latest` release channel decides which version is packaged.
- Using the `claude-code` Cachix cache adds trust in this project's substituter key. Building locally avoids that extra trust layer.
- Moving refs such as `main`, `v2`, and `latest` trade stricter change control for convenience and freshness.

### Recommended setups

| Goal | Recommended Setup |
|------|-------------------|
| Highest assurance | Pin an exact commit SHA, skip Cachix, and build locally |
| Balanced default | Pin an exact version tag and optionally use Cachix for faster installs |
| Fastest updates | Track the default branch, `vX`, or `latest` and accept the faster update cadence |

### Forking

Forking is a valid option if you want to fully control update cadence, review upstream diffs yourself, or add additional policy checks before merging updates.

For most users, pinning an exact version tag is simpler and usually enough. A fork only meaningfully improves security if you also add your own review gate instead of automatically tracking upstream.

### Prefer Broader Review Over Speed?

If you prefer a slower update cadence with broader community review, upstream `nixpkgs` may be a better fit than this flake.

## Technical Details

### Package Architecture

- Downloads the pre-built native binary from Anthropic's CDN in compressed form, which is less than half the size of the plain binary
- Self-contained Bun single-file executable (~180MB)
- Uses `patchelf` on Linux for NixOS compatibility
- No external runtime dependencies
- Same binary as the official `claude.ai/install.sh` installer

### Intel Macs

[![Intel Mac](https://github.com/sadjow/claude-code-nix/actions/workflows/intel-mac.yml/badge.svg)](https://github.com/sadjow/claude-code-nix/actions/workflows/intel-mac.yml)

The package still installs on Intel Macs, but they are not officially supported here:

- They will be dropped by August 2027 at the latest, when [GitHub retires its Intel runners](https://github.com/actions/runner-images/issues/13045) and the check below can no longer run. That happens sooner if Anthropic stops publishing Intel builds. Version tags from before then stay available.
- A daily check builds and starts Claude Code on an Intel Mac. The badge above shows its latest result. Updates and version tags do not wait for it, and Cachix has no Intel builds.
- If Anthropic publishes a release without an Intel binary, the build stops with a message. Install an earlier version tag instead, with `github:sadjow/claude-code-nix?ref=v<version>`. Tags up to v2.1.206 and tags released after this section was added install on Intel Macs. The ones in between do not.
- Claude Code is Anthropic's own binary, but its `ripgrep` and `ps` helpers come from Nixpkgs 26.05, the last release with Intel Mac packages. It gets no security fixes after December 31, 2026.
- Nix 2.36 and later have no Intel Mac installer. Nix 2.35.6 still does:

  ```bash
  curl -L https://releases.nixos.org/nix/nix-2.35.6/install | sh
  ```

### Environment Variables

The wrapper sets these environment variables:

| Variable | Purpose |
|----------|---------|
| `DISABLE_AUTOUPDATER=1` | Prevents auto-updates (managed by Nix) |
| `DISABLE_INSTALLATION_CHECKS=1` | Suppresses npm migration warning |
| `USE_BUILTIN_RIPGREP=0` | Uses the Nix-provided ripgrep |

### Package History

#### Removal of Node.js and Bun variants (v2.1.114)

Earlier releases of this flake shipped three variants: `claude-code` (native), `claude-code-node`, and `claude-code-bun`. The Node.js and Bun variants ran Claude Code from the npm package's JavaScript entry point (`cli.js`).

Starting with Claude Code `v2.1.113`, Anthropic restructured the `@anthropic-ai/claude-code` npm package. `cli.js` was removed. The npm package is now a thin wrapper whose `postinstall` copies a platform-specific native binary (shipped via `optionalDependencies`) over a placeholder, and whose `cli-wrapper.cjs` fallback spawns that same binary through a short-lived Node.js process.

As a result, the JS variants here broke: they tried to `exec node cli.js` and hit `MODULE_NOT_FOUND`. Keeping them alive would have meant re-implementing Anthropic's postinstall in Nix only to execute the same native binary the `native` variant already ships. The variants were removed in favor of the single, self-contained `claude-code` package.

If you were using `claude-code-node` or `claude-code-bun`, switch to `claude-code` and `claude`; behavior is identical.

## Development

```bash
# Clone the repository
git clone https://github.com/sadjow/claude-code-nix
cd claude-code-nix

# Build the package
nix build

# Build the package and check the version it reports
nix flake check

# Run it
nix run . -- --version

# Check for version updates
./scripts/update-version.sh --check

# Enter development shell
nix develop
```

## Updating Claude Code Version

### Automated Updates

This repository uses GitHub Actions to automatically check for new Claude Code versions every hour. The check reads Anthropic's `latest` release channel at `https://downloads.claude.ai/claude-code-releases/latest`, the same pointer the official installer reads. When a new version is detected:

1. The update script reads the binary checksums from Anthropic's release manifest and verifies the build on Linux
2. A pull request with the version update is created and squash-merged right away, because `main` has no required checks
3. The merged commit is built and smoke-tested on both Ubuntu and macOS and pushed to Cachix
4. Version tags are created and moved only after that build succeeds (`vX.Y.Z`, `vX`, `latest`)

The update branch is deleted on merge, so its pull request checks can show as failed with no jobs. The release gate is the build on `main`, and following `main` directly can pick up a version bump before that build has finished.

The automated update workflow runs:
- Every hour (at the top of the hour)
- On manual trigger via GitHub Actions UI

This workflow is designed for freshness and build validation, not for manual review of every upstream release. A new Claude Code version typically reaches this flake's `main` branch within an hour after Anthropic's `latest` release channel starts serving it.

A second workflow, Check Release Freshness, raises an alarm when these updates stop. Every hour, it compares the newest `vX.Y.Z` tag of this repository with the Claude Code releases that Anthropic publishes on GitHub, a source the update workflow does not read. When a release has been public for longer than the grace period (`GRACE_HOURS` in `scripts/check-release-freshness.sh`) and this repository has no tag for that version or a newer one, the workflow opens an issue labeled `release-alarm` and assigns the issue to the repository owner. The workflow closes the issue when no release that has been public for longer than the grace period is newer than the newest tag. Closing the issue as not planned stops the alarm for the two versions named in the issue's title. In a repository whose issues are disabled, which is the default for a fork, the workflow opens no issue.

### Manual Updates

#### Using the Update Script (Recommended)

```bash
# Check for updates
./scripts/update-version.sh --check

# Update to latest version
./scripts/update-version.sh

# Update to specific version
./scripts/update-version.sh --version 2.1.340

# Show help
./scripts/update-version.sh --help
```

The script automatically:
- Updates the version in `release.json`
- Reads the binary checksums for all platforms (darwin-arm64, darwin-x64, linux-x64, linux-arm64) from Anthropic's release manifest
- Updates `flake.lock` with latest nixpkgs
- Verifies that the build succeeds with that lock

#### Manual Process

If you prefer to update manually:

1. Edit `release.json` and change the `version` field
2. Copy the `checksum` of each platform from `https://downloads.claude.ai/claude-code-releases/VERSION/manifest.zst.json`
3. Update `flake.lock`: `nix flake update`
4. Build and test locally: `nix flake check && nix run . -- --version`
5. Submit a pull request

## Troubleshooting

### Claude asks for permissions after every update (macOS)

On macOS, Claude Code may ask for permissions after each Nix update because the binary path changes. To fix this:

1. Create a stable symlink: `ln -s $(which claude) ~/.local/bin/claude`
2. Add `~/.local/bin` to your PATH
3. Always run `claude` from `~/.local/bin/claude`
4. Your `.claude.json` and `.claude/` directory will be preserved

### Manual permission reset

If you need to reset Claude's permissions:

```bash
rm -rf ~/.claude ~/.claude.json
```

## Alternatives

### Official Native Install

Anthropic provides an official native installer:

```bash
curl -fsSL https://claude.ai/install.sh | sh
```

This downloads a self-contained binary bundled with Bun runtime.

#### Trade-offs

| Aspect | Official Native Install | This Nix Flake |
|--------|------------------------|----------------|
| **Simplicity** | ✅ One command | Requires Nix |
| **Same Binary** | ✅ Yes | ✅ Yes |
| **Latest Version** | ✅ Reads Anthropic's `latest` release channel directly | ✅ Hourly checks of the same channel |
| **Version Pinning** | ❌ No | ✅ Git tags |
| **Rollback** | ❌ Manual | ✅ `nix profile rollback` |
| **Declarative** | ❌ No | ✅ NixOS/Home Manager |
| **Windows** | Via WSL | Via WSL |

**Choose official native install if**: You want the simplest setup or don't use Nix.

**Choose this flake if**: You use NixOS/Home Manager, want declarative configuration, and are comfortable choosing between exact pins and faster-moving update channels.

### numtide/llm-agents.nix

[llm-agents.nix](https://github.com/numtide/llm-agents.nix) from numtide packages Claude Code alongside 30+ other AI coding agents, with automated updates 4 times a day and its own binary cache. Both projects ship the same upstream native binary with fixed hashes, so the installed Claude Code is equivalent. The practical differences are focus and cadence: this repository checks hourly and tags every release (`v2.1.71`), while llm-agents.nix pins only through flake.lock commits that mix updates for many packages. Across the 55 releases both projects shipped between May and July 2026, this flake landed the new version first 49 times, typically about 2 hours earlier. Choose llm-agents.nix if you want many agents from a single flake input; choose this flake if you want the fastest Claude Code updates, per-version tags, and a small dedicated change history that is easy to audit.

## License

The Nix packaging is MIT licensed. Claude Code itself is proprietary software by Anthropic.
