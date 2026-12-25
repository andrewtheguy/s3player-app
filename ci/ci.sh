#!/usr/bin/env bash
# Run this repo's CI checks natively on this Mac.
#
#   ci/ci.sh                      # the default jobs (see below)
#   ci/ci.sh simulator            # only these
#   ci/ci.sh --list               # what jobs exist
#
# Everything here runs on the machine you type it on and needs no physical
# device, so it works in a macOS VM too. From a Linux checkout,
# scripts/mac-ci.sh pushes the working tree to the Mac build host and runs
# this there. On GitHub, .github/workflows/ci.yml (manual) runs the simulator,
# macos and unsigned jobs of this same script.
#
# Jobs:
#   simulator  Debug build for the iOS Simulator (generic destination: needs
#              no particular simulator installed)
#   smoke      boot a simulator, install the build, launch it, check it stays up
#   macos      Release build of the native Mac app (compile check, unsigned)
#   unsigned   Release iOS device archive with signing off, plus assertions on
#              the archived bundle
#   device     signed Debug device-slice .app — what scripts/run-device-ios.sh
#              builds; proves the signing setup without a phone
#
# `device` is not in the default set: it signs, so it only works on a host
# holding the team's signing key, and the default set has to run anywhere.
#
# Products go under build/ci; S3PLAYER_CI_BUILD_DIR moves them (the GitHub
# workflow points it at the runner's temp dir).
#
# Dialect: bash 3.2 (what macOS ships).
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

ALL_JOBS=(simulator smoke macos unsigned device)
DEFAULT_JOBS=(simulator smoke macos unsigned)

PROJECT=s3player-app.xcodeproj
SCHEME=s3player-app
APP=s3player-app.app
RELEASE_BUNDLE_ID=andrewtheguy.s3player.s3player-app
# The simulator `smoke` runs on. A name rather than a UDID: whichever iOS
# runtime is installed gets used.
SIM_NAME=${S3PLAYER_CI_SIM:-iPhone 17}
BUILD_DIR=${S3PLAYER_CI_BUILD_DIR:-build/ci}
DERIVED_SIM=$BUILD_DIR/DerivedData-sim
DERIVED_MACOS=$BUILD_DIR/DerivedData-macos
DERIVED_DEVICE=$BUILD_DIR/DerivedData-device
ARCHIVE=$BUILD_DIR/s3player-app-ios-unsigned.xcarchive

usage() { echo "usage: $0 [--list] [${ALL_JOBS[*]}]" >&2; exit 2; }

jobs=()
while [ $# -gt 0 ]; do
    case $1 in
        --list)
            printf '%s\n' "available: ${ALL_JOBS[*]}" "default:   ${DEFAULT_JOBS[*]}"
            exit 0 ;;
        -h|--help) usage ;;
        *)
            for known in "${ALL_JOBS[@]}"; do
                [ "$1" = "$known" ] && { jobs+=("$1"); shift; continue 2; }
            done
            echo "unknown job: $1" >&2; usage ;;
    esac
done
if [ ${#jobs[@]} -eq 0 ]; then jobs=("${DEFAULT_JOBS[@]}"); fi

info() { echo "[ci] $*"; }
step() { echo; echo "=== $* ==="; }
die() { echo "[ci] error: $*" >&2; exit 1; }

command -v xcodebuild >/dev/null || die 'xcodebuild not found — install Xcode and run xcode-select'
command -v xcodegen >/dev/null || die 'xcodegen not found (brew install xcodegen)'

# The .xcodeproj is generated and gitignored, so every job starts from a
# project regenerated out of project.yml.
generate() { xcodegen generate; }

# A generic destination, so the build does not depend on which simulators the
# machine has (a GitHub runner's differ from a dev Mac's); it builds both
# simulator architectures, and `smoke` installs the result on $SIM_NAME.
job_simulator() {
    step 'simulator build'
    generate
    xcodebuild build \
        -project "$PROJECT" \
        -scheme "$SCHEME" \
        -configuration Debug \
        -destination 'generic/platform=iOS Simulator' \
        -derivedDataPath "$DERIVED_SIM" \
        CODE_SIGNING_ALLOWED=NO
}

# The only check here that proves the app gets past launch — everything else
# stops at compile and link.
job_smoke() {
    step "smoke run on the $SIM_NAME simulator"
    local app=$DERIVED_SIM/Build/Products/Debug-iphonesimulator/$APP
    [ -d "$app" ] || die "no simulator build at $app — run the 'simulator' job first"
    # Read from the build, not hardcoded: Debug carries its own bundle id.
    local bundle_id
    bundle_id=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Info.plist")

    # Unlike the rest of this script, this one changes machine state: it leaves a
    # simulator booted with the app installed. Booting an already-booted device
    # is an error, hence the || true, and bootstatus waits out the first boot of
    # a fresh runtime.
    xcrun simctl boot "$SIM_NAME" 2>/dev/null || true
    xcrun simctl bootstatus "$SIM_NAME" -b >/dev/null
    xcrun simctl install "$SIM_NAME" "$app"
    local pid
    pid=$(xcrun simctl launch "$SIM_NAME" "$bundle_id" | sed 's/.*: //')
    info "launched $bundle_id as pid $pid"

    # A crash on launch shows up as a process that is gone a moment later, which
    # a bare `launch` exit code will not tell you.
    sleep 5
    # Captured, not piped into grep -q: -q closes the pipe on the first match,
    # simctl dies of SIGPIPE, and under `set -o pipefail` that turns a live app
    # into a reported crash.
    local running
    running=$(xcrun simctl spawn "$SIM_NAME" launchctl list 2>/dev/null || true)
    case $running in
        *"$bundle_id"*) ;;
        *) die "$bundle_id did not survive 5s on the simulator — check the device's CrashReporter logs under ~/Library/Developer/CoreSimulator/Devices" ;;
    esac
    info 'still running after 5s'
    xcrun simctl terminate "$SIM_NAME" "$bundle_id" >/dev/null 2>&1 || true
}

# The Mac app shares every source file with the iOS one, so this is the only
# job that exercises the macOS SDK and `#if os(macOS)` paths.
job_macos() {
    step 'macOS release build'
    generate
    xcodebuild build \
        -project "$PROJECT" \
        -scheme "$SCHEME" \
        -configuration Release \
        -destination 'generic/platform=macOS' \
        -sdk macosx \
        -derivedDataPath "$DERIVED_MACOS" \
        CODE_SIGNING_ALLOWED=NO \
        CODE_SIGNING_REQUIRED=NO \
        DEVELOPMENT_TEAM=
    [ -d "$DERIVED_MACOS/Build/Products/Release/$APP" ] \
        || die "build did not produce $DERIVED_MACOS/Build/Products/Release/$APP"
}

# scripts/create-archive-ios.sh without the signing and the .ipa export, which
# need a team.
job_unsigned() {
    step 'unsigned release archive'
    generate
    rm -rf "$ARCHIVE"
    xcodebuild archive \
        -project "$PROJECT" \
        -scheme "$SCHEME" \
        -configuration Release \
        -destination 'generic/platform=iOS' \
        -sdk iphoneos \
        -archivePath "$ARCHIVE" \
        CODE_SIGNING_ALLOWED=NO \
        CODE_SIGNING_REQUIRED=NO \
        CODE_SIGN_IDENTITY= \
        DEVELOPMENT_TEAM=

    step 'unsigned archive assertions'
    local app=$ARCHIVE/Products/Applications/$APP
    [ -d "$app" ] || die "archived app not found at $app"

    ! codesign --display "$app" >/dev/null 2>&1 \
        || die "$app unexpectedly has a code signature"
    ! find "$app" -name embedded.mobileprovision -print -quit | grep -q . \
        || die 'the archived app unexpectedly embeds a profile'

    # Release must not ship under the Debug identity (project.yml sets the
    # bundle id and icon per configuration).
    [ "$(plutil -extract CFBundleIdentifier raw -o - "$app/Info.plist")" = "$RELEASE_BUNDLE_ID" ] \
        || die "the archived app is not $RELEASE_BUNDLE_ID"
    # Info.plist's one hand-written key: it is what keeps playback going on the
    # lock screen. A dropped key compiles and links and then quietly breaks
    # background audio on device only.
    [ "$(plutil -extract UIBackgroundModes.0 raw -o - "$app/Info.plist")" = audio ] \
        || die 'the archived app lost its background audio mode'
    info 'archive assertions passed'
}

# The signed device slice. `generic/platform=iOS` builds the device arm64 slice
# without the hardware UDID, which is what makes a device-less build machine
# work — the phone's UDID only has to be in the provisioning profile.
job_device() {
    step 'signed device build'
    local team=${S3PLAYER_CI_TEAM:-}
    if [ -z "$team" ]; then
        team=$(awk -F= '/^[[:space:]]*DEVELOPMENT_TEAM[[:space:]]*=/ {
            sub(/\/\/.*$/, "", $2); gsub(/[[:space:]"]/, "", $2); if ($2 != "") { print $2; exit } }' \
            Developer.local.xcconfig 2>/dev/null || true)
    fi
    [ -n "$team" ] || die 'no DEVELOPMENT_TEAM — copy Developer.local.xcconfig.sample to Developer.local.xcconfig and fill it in'
    info "team $team"
    generate
    xcodebuild build \
        -project "$PROJECT" \
        -scheme "$SCHEME" \
        -configuration Debug \
        -destination 'generic/platform=iOS' \
        -sdk iphoneos \
        -derivedDataPath "$DERIVED_DEVICE" \
        -allowProvisioningUpdates \
        DEVELOPMENT_TEAM="$team"

    local app=$DERIVED_DEVICE/Build/Products/Debug-iphoneos/$APP
    [ -d "$app" ] || die "build did not produce an app at $app"
    codesign --verify --strict "$app" || die "$app failed signature verification"
    # Captured whole and parsed after, for the same reason as the smoke check:
    # a `| head -1` closes the pipe early and SIGPIPEs codesign under pipefail.
    local details
    # --verbose=2: the default -dv does not print the Authority chain at all.
    details=$(codesign -dv --verbose=2 "$app" 2>&1)
    info "signed: $(awk -F= '/^Authority=/ { print $2; exit }' <<<"$details") (team $(awk -F= '/^TeamIdentifier=/ { print $2; exit }' <<<"$details"))"
    info "$app"
}

info "jobs: ${jobs[*]}"
for job in "${jobs[@]}"; do
    "job_$job"
done

echo
info 'all jobs passed'
