#!/usr/bin/env bash
# Guards the boundaries of Silo direct connections.
#
# The direct-connection engine (VDC.framework, the SiloDirect product of
# Lucid Engine) is a Go library. It must never be linked into the app: its
# runtime would then start at launch for everyone, switch or no switch. The
# app embeds it and loads it on demand (SiloDirectVDC.swift).
#
# Without arguments this checks the source tree:
#   1. The project specs never link or auto-embed the product, and both app
#      targets carry the build phase that embeds it by hand.
#   2. The engine is opened in one file only.
#   3. Code that must never use the direct path doesn't mention it: downloads,
#      Emby, Jellyfin, the AirPlay receiver, the embedded-subtitle probe and
#      the extensions.
#
# With --app <path to .app> (repeatable) it also checks each built app: no
# Mach-O file in the bundle, other than the framework itself, may name the
# framework in its load commands. An app whose spec sets
# `SILO_DIRECT_ENGINE: "YES"` (Vivid.app from project-ios.yml, VividTV.app
# from project.yml) must carry Frameworks/VDC.framework with its binary and
# privacy manifest and without Headers or Modules; any other app must not
# carry it. No app may embed the product's empty SiloDirect or
# SiloDirectShim framework, and no extension may carry the engine.
#
# Usage: scripts/ci/check-silo-direct.sh [--app Vivid.app] [--app VividTV.app]
set -euo pipefail
cd "$(dirname "$0")/../.."

apps=()
while [ $# -gt 0 ]; do
    case "$1" in
        --app)
            [ $# -ge 2 ] || { echo "error: --app needs a path" >&2; exit 2; }
            apps+=("$2")
            shift 2
            ;;
        *)
            echo "error: unknown argument $1" >&2
            exit 2
            ;;
    esac
done

failures=0
fail() {
    echo "error: $1" >&2
    failures=$((failures + 1))
}

# 1. Project specs.
for spec in iosApp/project-ios.yml iosApp/project.yml; do
    if ! grep -q 'embed-silo-direct-engine.sh' "$spec"; then
        fail "$spec has no build phase running scripts/xcode/embed-silo-direct-engine.sh"
    fi
    # Every dependency naming the SiloDirect product must set both
    # `link: false` and `embed: false`, whatever the key order, comments or
    # flow style. Ruby's YAML parser reads the spec as XcodeGen does.
    if ! ruby -ryaml -e '
        def walk(node, bad)
          case node
          when Hash
            if node["product"] == "SiloDirect" && !(node["link"] == false && node["embed"] == false)
              bad << node
            end
            node.each_value { |value| walk(value, bad) }
          when Array
            node.each { |value| walk(value, bad) }
          end
          bad
        end
        exit(walk(YAML.safe_load(File.read(ARGV[0]), aliases: true), []).empty? ? 0 : 1)
    ' "$spec"; then
        fail "$spec names the SiloDirect product without both 'link: false' and 'embed: false'"
    fi
    if grep -nE '(framework|sdk):[[:space:]]*VDC' "$spec" >/dev/null; then
        fail "$spec links VDC.framework directly"
    fi
    # The setting that turns the embed phase on and the product it embeds
    # come together: one without the other ships no engine, or a stale one.
    if ! ruby -ryaml -e '
        def walk(node, found)
          case node
          when Hash
            found[:product] = true if node["product"] == "SiloDirect"
            found[:setting] = true if node.key?("SILO_DIRECT_ENGINE") && node["SILO_DIRECT_ENGINE"].to_s == "YES"
            node.each_value { |value| walk(value, found) }
          when Array
            node.each { |value| walk(value, found) }
          end
          found
        end
        found = walk(YAML.safe_load(File.read(ARGV[0]), aliases: true), {})
        exit(found[:product] == found[:setting] ? 0 : 1)
    ' "$spec"; then
        fail "$spec must set SILO_DIRECT_ENGINE: \"YES\" exactly when it depends on the SiloDirect product"
    fi
done

# Whether a spec's app should carry the engine.
spec_embeds() {
    grep -qE '^[[:space:]]+SILO_DIRECT_ENGINE:[[:space:]]*"?YES"?[[:space:]]*$' "$1"
}

# 2. One file opens the engine.
opened=$(grep -rlE '\bdlopen\(' iosApp/iosApp iosApp/TopShelf iosApp/DownloadsActivity --include='*.swift' || true)
if [ "$opened" != "iosApp/iosApp/Networking/SiloDirect/SiloDirectVDC.swift" ]; then
    fail "dlopen is called outside SiloDirectVDC.swift: ${opened:-nowhere at all}"
fi
if grep -rnE '\bdlclose\(' iosApp/iosApp --include='*.swift' >/dev/null; then
    fail "dlclose is called: the engine's Go runtime can't be unloaded"
fi
if grep -rnE '^[[:space:]]*import[[:space:]]+(VDC|SiloDirect)\b' iosApp --include='*.swift' >/dev/null; then
    fail "a Swift file imports the engine module, which would link it"
fi

# 3. Code that never uses the direct path.
never=$(
    {
        find iosApp/iosApp/Downloads iosApp/TopShelf iosApp/DownloadsActivity -name '*.swift'
        find iosApp/iosApp -name 'Emby*.swift' -o -name 'Jellyfin*.swift'
        echo iosApp/iosApp/Screens/Player/ProtocolV3/SiloAirPlayReceiver.swift
        echo iosApp/iosApp/Playback/MPV/LucidSubtitleInventory.swift
    } | sort -u
)
while IFS= read -r file; do
    [ -f "$file" ] || continue
    if grep -nE 'SiloDirect|mediaTransport|media_transport|directGateway|allowsDirectTransport' "$file" >/dev/null; then
        fail "$file mentions Silo's direct path, which it must never use"
    fi
done <<< "$never"

# 4. Built apps.
for app in ${apps[@]+"${apps[@]}"}; do
    if [ ! -d "$app" ]; then
        fail "$app is not an app bundle"
        continue
    fi
    checked=0
    while IFS= read -r -d '' file; do
        case "$file" in
            */VDC.framework/*) continue ;;
        esac
        # Only Mach-O files have load commands.
        libraries=$(otool -L "$file" 2>/dev/null) || continue
        case "$libraries" in
            *"is not an object file"*) continue ;;
        esac
        checked=$((checked + 1))
        if printf '%s\n' "$libraries" | tail -n +2 | grep -E 'VDC\.framework|/VDC( |$)|SiloDirect|libvdc' >/dev/null; then
            fail "${file#"$app"/} in $(basename "$app") links the direct-connection engine"
        fi
    done < <(find "$app" -type f \( -perm -u+x -o -name '*.dylib' \) -print0)
    if [ "$checked" = 0 ]; then
        fail "$app has no Mach-O file to check"
        continue
    fi
    # What the app's spec says it should carry.
    case "$(basename "$app")" in
        Vivid.app) spec=iosApp/project-ios.yml ;;
        VividTV.app) spec=iosApp/project.yml ;;
        *) spec="" ;;
    esac
    framework="$app/Frameworks/VDC.framework"
    if [ -n "$spec" ] && spec_embeds "$spec"; then
        [ -f "$framework/VDC" ] || fail "$(basename "$app") doesn't carry Frameworks/VDC.framework/VDC, which $spec asks for"
        [ -f "$framework/PrivacyInfo.xcprivacy" ] || fail "$(basename "$app")'s VDC.framework has no privacy manifest"
        for folder in Headers Modules PrivateHeaders; do
            [ ! -e "$framework/$folder" ] || fail "$(basename "$app")'s VDC.framework carries $folder"
        done
    elif [ -e "$framework" ]; then
        fail "$(basename "$app") carries VDC.framework, which its spec doesn't ask for"
    fi
    if [ -n "$(find "$app" \( -name 'SiloDirect.framework' -o -name 'SiloDirectShim*' \) -print -quit)" ]; then
        fail "$(basename "$app") embeds the SiloDirect product's own framework, which must not ship"
    fi
    if [ -d "$app/PlugIns" ] && [ -n "$(find "$app/PlugIns" -name 'VDC.framework' -print -quit)" ]; then
        fail "an extension in $(basename "$app") carries VDC.framework"
    fi
    embedded="absent"
    [ -d "$framework" ] && embedded="embedded"
    echo "$(basename "$app"): $checked binaries checked, none links the engine (framework $embedded)"
done

if [ "$failures" -gt 0 ]; then
    echo "$failures Silo direct-connection check(s) failed" >&2
    exit 1
fi
echo "Silo direct-connection checks passed"
