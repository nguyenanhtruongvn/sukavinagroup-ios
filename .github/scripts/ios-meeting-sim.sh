#!/bin/bash
# Helpers for .github/workflows/ios-meeting-test.yml (public log: no secrets,
# no account data; only step names and short reasons).
#
#   ios-meeting-sim.sh create <ios major> <name>   -> prints the booted simulator's UDID
#   ios-meeting-sim.sh grant <udid>                 -> micro and camera for the app
#   ios-meeting-sim.sh crashes <since epoch>        -> the app's crash reports, summarised; exit 1 if any
set -uo pipefail

BUNDLE=net.sukavinagroup.user

find_runtime() {
  xcrun simctl list runtimes -j | python3 -c "
import json, sys
major = sys.argv[1]
rts = [r for r in json.load(sys.stdin)['runtimes'] if r.get('platform') == 'iOS' and r.get('isAvailable') and r['version'].split('.')[0] == major]
# Plain runtimes first (not device-specific ones such as iOS-27-2-iPhone19-4).
rts.sort(key=lambda r: ('iPhone' not in r['identifier'].split('SimRuntime.')[-1], [int(x) for x in r['version'].split('.')]))
print(rts[-1]['identifier'] if rts else '')
" "$1"
}

create() {
  local major="$1" name="$2" runtime version
  runtime="$(find_runtime "$major")"
  if [ -z "$runtime" ]; then
    case "$major" in 16) version=16.4 ;; 17) version=17.5 ;; 18) version=18.6 ;; 26) version=26.0 ;; *) version="" ;; esac
    echo "Downloading the iOS $version simulator runtime" >&2
    if [ -n "$version" ]; then
      sudo xcodebuild -downloadPlatform iOS -buildVersion "$version" 2>&1 | grep -vE "%|Preparing" | tail -n 5 >&2
    fi
    if [ -z "$(find_runtime "$major")" ]; then
      command -v xcodes >/dev/null || brew install xcodesorg/made/xcodes >/dev/null 2>&1
      sudo xcodes runtimes install "iOS $version" 2>&1 | grep -v "%" | tail -n 10 >&2
    fi
    runtime="$(find_runtime "$major")"
  fi
  if [ -z "$runtime" ]; then
    echo "::error::No iOS $major simulator runtime." >&2
    exit 1
  fi
  # An iPhone this runtime supports (an iPhone 16 cannot run iOS 17).
  local device_type udid
  device_type="$(xcrun simctl list runtimes -j | python3 -c "
import json, sys
rt = [r for r in json.load(sys.stdin)['runtimes'] if r['identifier'] == sys.argv[1]][0]
phones = [d['identifier'] for d in rt.get('supportedDeviceTypes', []) if d['name'].startswith('iPhone')]
preferred = [x for x in phones if any(m in x for m in ('iPhone-14', 'iPhone-13', 'iPhone-15', 'iPhone-11'))]
print((preferred or phones)[-1])
" "$runtime")"
  udid="$(xcrun simctl create "$name" "$device_type" "$runtime")"
  xcrun simctl boot "$udid" >&2
  xcrun simctl bootstatus "$udid" -b > /dev/null
  echo "Using $runtime on $device_type" >&2
  echo "$udid"
}

grant() {
  # Before the app is installed some runtimes refuse; it is granted again
  # after installing.
  for service in microphone camera; do
    xcrun simctl privacy "$1" grant "$service" "$BUNDLE" 2>/dev/null || echo "MEETING: could not grant $service yet" >&2
  done
}

crashes() {
  local since="$1" found=""
  for f in ~/Library/Logs/DiagnosticReports/*.ips; do
    [ -e "$f" ] || continue
    [ "$(stat -f %m "$f")" -ge "$since" ] || continue
    grep -qE "$BUNDLE|AppUITests-Runner" "$f" || continue
    found=1
    echo "==== crash report $(basename "$f")"
    python3 - "$f" <<'PY'
import json, sys
text = open(sys.argv[1]).read()
try:
    body = json.loads(text.split(chr(10), 1)[1])
except Exception:
    print('unreadable report'); sys.exit(0)
print('exception:', body.get('exception'))
print('termination:', body.get('termination', {}).get('indicator'))
images = body.get('usedImages', [])
thread = next((t for t in body.get('threads', []) if t.get('triggered')), None)
if thread:
    for frame in thread.get('frames', [])[:30]:
        image = images[frame.get('imageIndex', 0)].get('name', '?') if images else '?'
        print('  ', image, frame.get('symbol', ''), '+', frame.get('symbolLocation', ''))
PY
  done
  [ -z "$found" ]
}

case "${1:-}" in
  create) create "$2" "$3" ;;
  grant) grant "$2" ;;
  crashes) crashes "$2" ;;
  *) echo "usage: $0 create|grant|crashes ..." >&2; exit 2 ;;
esac
