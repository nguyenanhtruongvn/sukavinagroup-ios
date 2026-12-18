#!/usr/bin/env bash
# Finds the iOS app in this repository so the release workflows need no per-app editing.
#
# Writes to $GITHUB_ENV (and $GITHUB_OUTPUT when set):
#   IOS_CONTAINER_FLAG   -project or -workspace
#   IOS_CONTAINER        path to the .xcodeproj (or .xcworkspace when a Podfile is used)
#   IOS_PROJECT_DIR      folder that holds the .xcodeproj (entitlement paths are relative to it)
#   IOS_SCHEME           scheme that builds the app
#   IOS_APP_BUNDLE_ID    bundle ID of the app target (Release)
#   IOS_APP_WRAPPER      built product name, e.g. App.app
#   IOS_APP_ENTITLEMENTS entitlements file of the app, relative to the repo root ('' when none)
#   IOS_APP_NAME         display name of the app (CFBundleDisplayName, else PRODUCT_NAME)
#   IOS_IPA_NAME         file-safe name for the .ipa (ASCII, no spaces)
#   IOS_EXTENSIONS       one line per app extension: "<Product>.appex|<bundle id>|<entitlements or ''>"
#                        (multi-line value, written with a heredoc delimiter)
#
# Values can be forced with repository variables vars.IOS_PROJECT / IOS_SCHEME / IOS_APP_BUNDLE_ID /
# IOS_IPA_NAME, which the workflows pass in as IOS_OVERRIDE_PROJECT / _SCHEME / _BUNDLE_ID / _IPA_NAME
# (different names, so they never shadow the detected values written to $GITHUB_ENV).
set -euo pipefail

say() { printf '%s\n' "$*" >&2; }

# ---------- 1. project ----------
PROJECT="${IOS_OVERRIDE_PROJECT:-}"
if [ -z "$PROJECT" ]; then
  PROJECT="$(
    find . -name '*.xcodeproj' -type d \
      -not -path '*/Pods/*' -not -path '*/node_modules/*' -not -path '*/build/*' \
      -not -path '*/DerivedData/*' -not -path '*/.build/*' -not -path '*/Carthage/*' \
      -not -path '*.xcodeproj/*' 2>/dev/null \
    | awk '{ n = gsub("/", "/"); print n "\t" $0 }' | sort -n | head -n 1 | cut -f2
  )"
fi
PROJECT="${PROJECT#./}"
[ -n "$PROJECT" ] && [ -d "$PROJECT" ] || { say "ERROR: no .xcodeproj found (set the IOS_PROJECT repository variable)."; exit 1; }
PROJECT_DIR="$(dirname "$PROJECT")"

CONTAINER_FLAG="-project"
CONTAINER="$PROJECT"
if [ -f "$PROJECT_DIR/Podfile" ]; then
  if ! ls -d "$PROJECT_DIR"/*.xcworkspace >/dev/null 2>&1 || [ ! -d "$PROJECT_DIR/Pods" ]; then
    say "Podfile found: running pod install"
    (cd "$PROJECT_DIR" && pod install)
  fi
  WS="$(ls -d "$PROJECT_DIR"/*.xcworkspace 2>/dev/null | head -n 1 || true)"
  if [ -n "$WS" ]; then CONTAINER_FLAG="-workspace"; CONTAINER="$WS"; fi
fi

# ---------- 2. scheme + build settings ----------
settings_json() {   # $1 = scheme
  xcodebuild "$CONTAINER_FLAG" "$CONTAINER" -scheme "$1" -configuration Release -sdk iphoneos \
    -showBuildSettings -json 2>/dev/null
}
has_app_target() {  # stdin = settings json, prints the app's bundle id when the scheme builds an app
  python3 -c '
import json, sys
try: data = json.load(sys.stdin)
except Exception: sys.exit(1)
for t in data:
    s = t.get("buildSettings", {})
    if s.get("WRAPPER_EXTENSION") == "app" and s.get("PRODUCT_TYPE", "").startswith("com.apple.product-type.application"):
        print(s.get("PRODUCT_BUNDLE_IDENTIFIER", "")); sys.exit(0)
sys.exit(1)'
}

SCHEME="${IOS_OVERRIDE_SCHEME:-}"
SETTINGS=""
if [ -n "$SCHEME" ]; then
  SETTINGS="$(settings_json "$SCHEME")"
else
  SCHEMES="$(
    xcodebuild "$CONTAINER_FLAG" "$CONTAINER" -list -json 2>/dev/null | python3 -c '
import json, sys, os
d = json.load(sys.stdin); d = d.get("project") or d.get("workspace") or {}
schemes = d.get("schemes", [])
base = os.path.splitext(os.path.basename(sys.argv[1]))[0]
# the scheme named like the project first, test-only schemes last
order = {s: i for i, s in enumerate(schemes)}
schemes = sorted(schemes, key=lambda s: (s != base, "test" in s.lower(), order[s]))
print("\n".join(schemes))' "$CONTAINER"
  )"
  while IFS= read -r s; do
    [ -n "$s" ] || continue
    J="$(settings_json "$s" || true)"
    if printf '%s' "$J" | has_app_target >/dev/null; then SCHEME="$s"; SETTINGS="$J"; break; fi
  done <<< "$SCHEMES"
fi
[ -n "$SCHEME" ] && [ -n "$SETTINGS" ] || { say "ERROR: no scheme builds an iOS app (set the IOS_SCHEME repository variable)."; exit 1; }

# ---------- 3. app + extensions from the build settings ----------
# A scheme's settings list only the app target, so extensions come from every target of the project.
ALL_SETTINGS="$(xcodebuild -project "$PROJECT" -alltargets -configuration Release -sdk iphoneos -showBuildSettings -json 2>/dev/null || echo '[]')"
PARSED="$(
  { printf '%s' "$SETTINGS"; printf '\n%s\n' "__ALL__"; printf '%s' "$ALL_SETTINGS"; } | PROJECT_DIR="$PROJECT_DIR" python3 -c '
import json, os, re, sys, unicodedata
raw = sys.stdin.read().split("\n__ALL__\n", 1)
data = json.loads(raw[0]); pdir = os.environ["PROJECT_DIR"]
try: alltargets = json.loads(raw[1]) if len(raw) > 1 and raw[1].strip() else []
except Exception: alltargets = []
def rel(p):
    if not p: return ""
    p = os.path.normpath(os.path.join(pdir, p)) if not os.path.isabs(p) else p
    return p if os.path.isfile(p) else ""
app = None; exts = []; seen = set()
for t in data + alltargets:
    s = t.get("buildSettings", {})
    w = s.get("WRAPPER_EXTENSION")
    if w == "app" and s.get("PRODUCT_TYPE", "").startswith("com.apple.product-type.application") and app is None:
        app = s
    elif w == "appex" and s.get("PRODUCT_BUNDLE_IDENTIFIER") and s.get("FULL_PRODUCT_NAME") not in seen:
        seen.add(s.get("FULL_PRODUCT_NAME"))
        exts.append("%s|%s|%s" % (s.get("FULL_PRODUCT_NAME", ""), s.get("PRODUCT_BUNDLE_IDENTIFIER", ""), rel(s.get("CODE_SIGN_ENTITLEMENTS"))))
# only extensions that belong to this app (bundle ID prefix)
bid = app.get("PRODUCT_BUNDLE_IDENTIFIER", "") if app else ""
if bid: exts = [e for e in exts if e.split("|")[1].startswith(bid + ".")]
if app is None: sys.exit("no app target")
name = app.get("INFOPLIST_KEY_CFBundleDisplayName") or app.get("PRODUCT_NAME") or "App"
info = app.get("INFOPLIST_FILE")
if info:
    ip = os.path.join(pdir, info)
    if os.path.isfile(ip):
        import plistlib
        try:
            v = plistlib.load(open(ip, "rb")).get("CFBundleDisplayName")
            if v and "$(" not in v: name = v
        except Exception: pass
ipa = unicodedata.normalize("NFKD", name).encode("ascii", "ignore").decode()
ipa = re.sub(r"[^A-Za-z0-9._-]+", "", ipa) or "App"
print("BUNDLE=" + app.get("PRODUCT_BUNDLE_IDENTIFIER", ""))
print("WRAPPER=" + app.get("FULL_PRODUCT_NAME", ""))
print("ENT=" + rel(app.get("CODE_SIGN_ENTITLEMENTS")))
print("NAME=" + name)
print("IPA=" + ipa)
for e in exts: print("EXT=" + e)'
)"
get() { printf '%s\n' "$PARSED" | sed -n "s/^$1=//p" | head -n 1; }
APP_BUNDLE_ID="${IOS_OVERRIDE_BUNDLE_ID:-$(get BUNDLE)}"
APP_WRAPPER="$(get WRAPPER)"
APP_ENT="$(get ENT)"
APP_NAME="$(get NAME)"
IPA_NAME="${IOS_OVERRIDE_IPA_NAME:-$(get IPA)}"
EXTENSIONS="$(printf '%s\n' "$PARSED" | sed -n 's/^EXT=//p')"
[ -n "$APP_BUNDLE_ID" ] && [ -n "$APP_WRAPPER" ] || { say "ERROR: could not read the app bundle ID / product name."; exit 1; }

# ---------- 4. publish ----------
emit() {   # name value (value may be multi-line)
  local f
  for f in "${GITHUB_ENV:-}" "${GITHUB_OUTPUT:-}"; do
    [ -n "$f" ] || continue
    { echo "$1<<__IOS_DETECT__"; printf '%s\n' "$2"; echo "__IOS_DETECT__"; } >> "$f"
  done
}
emit IOS_CONTAINER_FLAG "$CONTAINER_FLAG"
emit IOS_CONTAINER "$CONTAINER"
emit IOS_PROJECT_DIR "$PROJECT_DIR"
emit IOS_SCHEME "$SCHEME"
emit IOS_APP_BUNDLE_ID "$APP_BUNDLE_ID"
emit IOS_APP_WRAPPER "$APP_WRAPPER"
emit IOS_APP_ENTITLEMENTS "$APP_ENT"
emit IOS_APP_NAME "$APP_NAME"
emit IOS_IPA_NAME "$IPA_NAME"
emit IOS_EXTENSIONS "$EXTENSIONS"

{
  echo "======================================"
  echo "Detected iOS app"
  echo "Container  : $CONTAINER_FLAG $CONTAINER"
  echo "Scheme     : $SCHEME"
  echo "Bundle ID  : $APP_BUNDLE_ID"
  echo "Product    : $APP_WRAPPER"
  echo "Name / IPA : $APP_NAME / $IPA_NAME.ipa"
  echo "Entitlements: ${APP_ENT:-none}"
  echo "Extensions :"
  if [ -n "$EXTENSIONS" ]; then printf '  %s\n' $EXTENSIONS; else echo "  (none)"; fi
  echo "======================================"
} >&2
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  {
    echo "### Detected iOS app"
    echo "| | |"; echo "|---|---|"
    echo "| Project | \`$CONTAINER\` |"; echo "| Scheme | \`$SCHEME\` |"
    echo "| Bundle ID | \`$APP_BUNDLE_ID\` |"; echo "| Name | $APP_NAME |"
    echo "| Extensions | $(printf '%s' "$EXTENSIONS" | cut -d'|' -f1-2 | tr '\n' ' ') |"
  } >> "$GITHUB_STEP_SUMMARY"
fi
