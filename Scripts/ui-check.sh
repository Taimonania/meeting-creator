#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

usage() {
    echo 'Usage: Scripts/ui-check.sh [--require-ax] [--pr NUMBER]'
}

require_ax=false
pr=
while [[ $# -gt 0 ]]; do
    case "$1" in
        --require-ax) require_ax=true; shift ;;
        --pr)
            if [[ ! ${2:-} =~ ^[1-9][0-9]*$ ]]; then usage >&2; exit 2; fi
            pr=$2
            shift 2
            ;;
        -h|--help) usage; exit 0 ;;
        *) usage >&2; exit 2 ;;
    esac
done

repo=Taimonania/meeting-creator
if [[ -n "$pr" ]]; then
    export GH_TOKEN="$(gh auth token --user Taimonania)"
    test -n "$GH_TOKEN"
    revision=$(git rev-parse HEAD)
    if [[ -n "$(git status --porcelain)" ||
          "$(gh pr view "$pr" --repo "$repo" --json headRefOid --jq .headRefOid)" != "$revision" ]]; then
        echo 'To post evidence, check out the clean PR head.' >&2
        exit 1
    fi
fi

umask 077
mkdir -p "$PWD/.build/ui-check"
output=$(mktemp -d "$PWD/.build/ui-check/run.XXXXXX")
scratch=$(mktemp -d "${TMPDIR:-/tmp}/meeting-creator-ui-check.XXXXXX")
app="$scratch/MeetingCreator UI Test.app"
binary="$app/Contents/MacOS/meeting-creator"
pid=
capture_path="$scratch/popover.png"
peekaboo=${PEEKABOO_BIN:-/opt/homebrew/bin/peekaboo}
bridge=${PEEKABOO_BRIDGE_SOCKET:-"$HOME/Library/Application Support/Peekaboo/bridge.sock"}

stop_app() {
    if [[ -n "$pid" ]]; then
        kill -TERM "$pid" 2>/dev/null || true
        wait "$pid" 2>/dev/null || true
        pid=
    fi
}

wait_for_capture() {
    local attempt
    for ((attempt=0; attempt<60; attempt++)); do
        if [[ -s "$capture_path" ]]; then return 0; fi
        if ! kill -0 "$pid" 2>/dev/null; then break; fi
        sleep 0.2
    done
    echo "The fixture app did not write a screenshot. See $output/app.log." >&2
    return 1
}

capture() {
    local name=$1
    rm -f "$capture_path"
    kill -USR1 "$pid"
    wait_for_capture
    cp "$capture_path" "$output/$name.png"
}

cleanup() {
    local status=$?
    if [[ "$status" != 0 && -n "$pid" ]]; then capture failure || true; fi
    stop_app
    rm -rf "$scratch"
    if ! Scripts/ensure-installed-app.sh 2>&1 | tee "$output/installed-app.log"; then
        if [[ "$status" == 0 ]]; then status=1; fi
    fi
    echo "Evidence: $output"
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

echo "Building an ad-hoc fixture app."
env -u DEVELOPER_ID_APPLICATION -u MACOS_PROVISIONING_PROFILE -u SPARKLE_FEED_URL -u SPARKLE_PUBLIC_KEY \
    MEETING_CREATOR_UI_FIXTURE_BUILD=1 CONFIGURATION=debug UNIVERSAL=0 MEETING_CREATOR_APP_OUTPUT="$app" \
    ./Scripts/build-app.sh > "$output/build.log" 2>&1 || { cat "$output/build.log" >&2; exit 1; }
plist="$app/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string com.taimonania.meetingcreator.uitest "$plist"
plutil -replace CFBundleName -string 'MeetingCreator UI Test' "$plist"
plutil -replace CFBundleDisplayName -string 'MeetingCreator UI Test' "$plist"
plutil -remove CFBundleURLTypes "$plist"
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"

start_app() {
    stop_app
    rm -f "$capture_path"
    TMPDIR="$scratch/" "$binary" --ui-test --screenshot "$capture_path" "$@" >> "$output/app.log" 2>&1 &
    pid=$!
    wait_for_capture
}

snapshot() {
    local name=$1
    shift
    TMPDIR="$scratch/" "$binary" --ui-test --ui-test-snapshot-only \
        --screenshot "$output/$name.png" "$@" >> "$output/app.log" 2>&1
    if [[ ! -s "$output/$name.png" ]]; then
        echo "The fixture app did not write $name.png. See $output/app.log." >&2
        return 1
    fi
}

bridge_run() {
    "$peekaboo" "$@" --bridge-socket "$bridge" --input-strategy actionOnly --json
}

verify() {
    bridge_run verify --pid "$pid" --timeout 5s "$@" >> "$output/ax.log"
}

press() {
    bridge_run action AXPress --pid "$pid" --on "$1" >> "$output/ax.log"
}

set_value() {
    bridge_run set-value "$2" --pid "$pid" --on "$1" --no-auto-focus >> "$output/ax.log"
}

ax_available=false
if [[ -x "$peekaboo" ]] && command -v jq >/dev/null &&
   bridge_run bridge status > "$output/bridge.json" &&
   jq -e '.data.selected.source | strings | select(. != "local")' "$output/bridge.json" >/dev/null &&
   bridge_run permissions > "$output/permissions.json" &&
   jq -e 'any(.data.permissions[]; .name == "Accessibility" and .isGranted == true)' "$output/permissions.json" >/dev/null; then
    ax_available=true
fi

if $ax_available; then
    start_app
    cp "$capture_path" "$output/01-new-meeting.png"
    verify --on meeting.title --exists
    verify --on meeting.sentence --exists
    verify --on meeting.week --exists
    verify --on week.day.0 --exists
    verify --on meeting.time-band --exists
    verify --on time.band.earlier --exists
    verify --on time.band.later --exists
    verify --on time.input.start --exists
    verify --on time.input.end --exists
    verify --on time.input.duration --exists
    verify --on meeting.record-automatically --exists
    set_value meeting.sentence 'Nora sprechen morgen 13:30'
    verify --on attendees.suggestion.nora@example.invalid --exists
    capture 14-suggested-person
    press attendees.suggestion.nora@example.invalid
    verify --on attendees.remove.person.nora@example.invalid --exists
    set_value meeting.sentence 'UI fixture meeting morgen 13:30'
    verify --on meeting.title --value-equals 'UI fixture meeting'
    set_value attendees.search 'Team Alle'
    verify --on 'attendees.result.preset.team alle' --exists
    press 'attendees.result.preset.team alle'
    press 'attendees.expand.team alle'
    verify --on 'attendees.member.team alle.jonas@example.invalid' --exists
    press 'attendees.member.team alle.jonas@example.invalid'
    verify --on meeting.sentence --value-equals 'UI fixture meeting morgen 13:30 mit Team Alle ohne Jonas Keller, 30 min'
    press 'attendees.member.team alle.jonas@example.invalid'
    capture 02-preset-members
    press 'attendees.remove.preset.team alle'
    set_value attendees.search Anna
    verify --on attendees.result.anna@example.invalid --exists
    press attendees.result.anna@example.invalid
    verify --on attendees.remove.person.anna@example.invalid --exists
    capture 02-attendee-chip
    press meeting.record-automatically
    press week.next
    press week.previous
    verify --on meeting.create --enabled
    press meeting.create
    verify --on meeting.join --exists
    capture 03-created-meeting

    press navigation.invite-presets
    verify --on presets.saved --exists
    press presets.new
    set_value presets.name 'UI fixture preset'
    set_value presets.people.search Carla
    verify --on presets.people.result.carla@example.invalid --exists
    press presets.people.result.carla@example.invalid
    press presets.save
    verify --on presets.delete --exists
    verify --on presets.people.remove.person.carla@example.invalid --exists
    capture 04-saved-preset
    set_value presets.name 'Team Alle'
    verify --on presets.name --value-equals "Team Alle"
    press presets.delete
    press presets.cancel-delete
    press presets.delete
    press presets.confirm-delete
    verify --on presets.new --exists
    press navigation.new-meeting
    verify --on meeting.sentence --exists

    start_app --ui-test-signed-out
    cp "$capture_path" "$output/05-signed-out.png"
    verify --on account.sign-in --exists
    press account.sign-in
    verify --on meeting.sentence --exists
    capture 06-signed-in
    press settings.open
    press settings.tab.accounts
    verify --on account.username --exists
    press settings.tab.app
    verify --on settings.quit --exists
    verify --on settings.start-at-login --exists
    verify --on settings.automatic-updates --exists
    verify --on settings.automatic-install --exists
    verify --on settings.check-for-updates --exists
    press settings.tab.recognition
    verify --on recognition.jev.enabled --exists
    verify --on recognition.jev.key --exists
    verify --on recognition.claude.status --exists
    verify --on recognition.apple.enabled --exists
    press settings.tab.meetings
    verify --on settings.time-band-start --exists
    verify --on settings.time-band-hours --exists
    verify --on settings.record-default --exists
    press settings.tab.mcp
    verify --on settings.mcp-config --exists
    press settings.tab.app
    verify --on settings.start-at-login --exists
    press settings.tab.accounts
    press account.sign-out
    verify --on account.confirm-sign-out --exists
    capture 22-sign-out-confirmation
    press account.cancel-sign-out
    verify --on account.username --exists
    result='Peekaboo Accessibility flows and app-rendered screenshots passed.'
else
    snapshot 01-new-meeting
    snapshot 02-preset-members --ui-test-filled
    snapshot 04-invite-presets --ui-test-presets expanded
    snapshot 05-signed-out --ui-test-signed-out
    snapshot 06-presets-empty --ui-test-presets empty
    snapshot 07-presets-many --ui-test-presets many
    snapshot 08-presets-conflict --ui-test-presets conflict
    snapshot 09-time-normal --ui-test-times normal
    snapshot 10-time-dragging --ui-test-times dragging
    snapshot 11-time-edited --ui-test-times edited
    snapshot 12-time-overlap --ui-test-times overlap
    snapshot 13-time-invalid --ui-test-times invalid
    snapshot 15-long-title --ui-test-times long-title
    snapshot 16-settings-recognition --ui-test-settings recognition
    snapshot 17-settings-meetings --ui-test-settings meetings
    snapshot 19-settings-mcp --ui-test-settings mcp
    snapshot 20-settings-app --ui-test-settings app
    snapshot 21-settings-signed-out --ui-test-settings recognition --ui-test-signed-out
    snapshot 22-sign-out-confirmation --ui-test-sign-out-confirmation
    result='App-rendered screenshots only. Peekaboo Bridge Accessibility was unavailable.'
fi
stop_app
echo "$result" | tee "$output/result.txt"

if ! $ax_available && $require_ax; then exit 1; fi

if [[ -n "$pr" ]]; then
    "$PWD/Scripts/post-ui-check.sh" "$pr" "$output"
fi
