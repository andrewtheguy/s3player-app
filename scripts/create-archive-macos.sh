#!/usr/bin/env bash
set -euo pipefail

APP_NAME="s3player-app"
PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

usage() {
  cat <<USAGE
Usage:
  scripts/create-archive-macos.sh [TEAM_ID] [options]
  scripts/create-archive-macos.sh --team-id <TEAM_ID> [options]

Builds a macOS .xcarchive of the app. No Apple Developer team is needed: with
none, the app is ad-hoc signed ("Sign to Run Locally"), which runs on this Mac
and on any other Apple Silicon Mac it is copied to. With a team it is signed
with that team's development identity instead.

Options:
  -t, --team-id TEAM_ID       Developer Team ID. Optional.
                              Defaults to DEVELOPMENT_TEAM from Developer.local.xcconfig,
                              if that file sets one.
  --adhoc                     Ad-hoc sign even when a team is configured (no
                              keychain access needed, e.g. over ssh).
  -a, --archive-path PATH     Output path for the macOS .xcarchive.
                              Defaults to ./build/${APP_NAME}-macos.xcarchive.
  -c, --configuration NAME    Build configuration. Defaults to Release.
  --allow-provisioning-updates
                              Let xcodebuild create or update signing assets.
  --no-generate               Skip 'xcodegen generate' (use the project as-is).
  -h, --help                  Show this help.

Environment overrides:
  TEAM_ID, ARCHIVE_PATH, CONFIGURATION, ALLOW_PROVISIONING_UPDATES, GENERATE,
  ADHOC
USAGE
}

die() {
  echo "error: $*" >&2
  exit 1
}

TEAM_ID="${TEAM_ID:-}"
ARCHIVE_PATH="${ARCHIVE_PATH:-$PROJECT_ROOT/build/${APP_NAME}-macos.xcarchive}"
CONFIGURATION="${CONFIGURATION:-Release}"
ALLOW_PROVISIONING_UPDATES="${ALLOW_PROVISIONING_UPDATES:-0}"
GENERATE="${GENERATE:-1}"
ADHOC="${ADHOC:-0}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    -t|--team-id)
      [[ $# -ge 2 ]] || die "$1 requires a value"
      TEAM_ID="$2"
      shift 2
      ;;
    -a|--archive-path)
      [[ $# -ge 2 ]] || die "$1 requires a value"
      ARCHIVE_PATH="$2"
      shift 2
      ;;
    -c|--configuration)
      [[ $# -ge 2 ]] || die "$1 requires a value"
      CONFIGURATION="$2"
      shift 2
      ;;
    --allow-provisioning-updates)
      ALLOW_PROVISIONING_UPDATES=1
      shift
      ;;
    --no-generate)
      GENERATE=0
      shift
      ;;
    --adhoc)
      ADHOC=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    -*)
      usage >&2
      die "unknown option: $1"
      ;;
    *)
      if [[ -n "$TEAM_ID" ]]; then
        usage >&2
        die "unexpected argument: $1"
      fi
      TEAM_ID="$1"
      shift
      ;;
  esac
done

detect_project_team_id() {
  local xcconfig="$PROJECT_ROOT/Developer.local.xcconfig"
  [[ -f "$xcconfig" ]] || return 1

  /usr/bin/awk '
    /^[[:space:]]*DEVELOPMENT_TEAM[[:space:]]*=/ {
      sub(/\/\/.*$/, "")
      sub(/.*DEVELOPMENT_TEAM[[:space:]]*=[[:space:]]*/, "")
      gsub(/[[:space:]"]+$/, "")
      gsub(/^[[:space:]"]+/, "")
      if ($0 != "") {
        print $0
        found = 1
        exit 0
      }
    }
    END { if (!found) exit 1 }
  ' "$xcconfig"
}

if [[ "$ADHOC" == "1" ]]; then
  [[ -z "$TEAM_ID" ]] || die "--adhoc signs without a team — pass it or a team ID, not both"
elif [[ -z "$TEAM_ID" ]]; then
  TEAM_ID="$(detect_project_team_id || true)"
fi

# A Mac app needs no team: without one it is ad-hoc signed, the same "Sign to
# Run Locally" Xcode offers. The overrides also blank a team that
# Developer.local.xcconfig would otherwise supply (for --adhoc).
if [[ -n "$TEAM_ID" ]]; then
  signing_args=(DEVELOPMENT_TEAM="$TEAM_ID")
  signing_label="team $TEAM_ID"
else
  signing_args=(DEVELOPMENT_TEAM= CODE_SIGN_IDENTITY=-)
  signing_label="ad-hoc (no team)"
fi

[[ "$ARCHIVE_PATH" == *.xcarchive ]] || die "--archive-path must end in .xcarchive"

# The .xcodeproj is generated output (gitignored), so it can lag behind
# project.yml — an archive built from a stale one would silently carry the old
# version or settings. Regenerate unless told not to.
if [[ "$GENERATE" == "1" ]]; then
  command -v xcodegen >/dev/null 2>&1 || die "xcodegen not found (brew install xcodegen)"
  echo "Generating project from project.yml ..."
  ( cd "$PROJECT_ROOT" && xcodegen generate )
fi

[[ -e "$PROJECT_ROOT/${APP_NAME}.xcodeproj" ]] || \
  die "${APP_NAME}.xcodeproj not found — drop --no-generate or run 'xcodegen generate'"

/bin/mkdir -p "$(/usr/bin/dirname "$ARCHIVE_PATH")"

if [[ -e "$ARCHIVE_PATH" ]]; then
  echo "Replacing existing archive: $ARCHIVE_PATH"
  /bin/rm -rf "$ARCHIVE_PATH"
fi

provisioning_args=()
if [[ "$ALLOW_PROVISIONING_UPDATES" == "1" ]]; then
  provisioning_args=(-allowProvisioningUpdates)
fi

echo "Creating macOS archive:"
printf '  archive:       %s\n' "$ARCHIVE_PATH"
printf '  configuration: %s\n' "$CONFIGURATION"
printf '  signing:       %s\n' "$signing_label"

xcodebuild archive \
  -project "$PROJECT_ROOT/${APP_NAME}.xcodeproj" \
  -scheme "$APP_NAME" \
  -configuration "$CONFIGURATION" \
  -destination "generic/platform=macOS" \
  -sdk macosx \
  -archivePath "$ARCHIVE_PATH" \
  ${provisioning_args[@]+"${provisioning_args[@]}"} \
  "${signing_args[@]}"
