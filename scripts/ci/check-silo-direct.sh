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

# The app target each spec builds.
app_target() {
    case "$1" in
        iosApp/project-ios.yml) echo Vivid ;;
        iosApp/project.yml) echo VividTV ;;
    esac
}

# Loads a spec with the files it includes, such as the Apple TV test target
# in project-tv-tests.yml, merged as XcodeGen does: the including file wins
# and lists are joined. Defined once for the Ruby checks below.
read_spec='
    def read_spec(path)
      doc = YAML.safe_load(File.read(path), aliases: true) || {}
      join = lambda do |_, old, new|
        if old.is_a?(Hash) && new.is_a?(Hash) then old.merge(new, &join)
        elsif old.is_a?(Array) && new.is_a?(Array) then old + new
        else new
        end
      end
      included = [doc["include"]].flatten.compact.map do |entry|
        read_spec(File.join(File.dirname(path), entry.is_a?(Hash) ? entry["path"] : entry))
      end
      (included + [doc]).reduce { |merged, file| merged.merge(file, &join) }
    end
'

# Reads a spec's targets with Ruby's YAML parser, as XcodeGen does.
# The setting is resolved for Debug and Release the way XcodeGen layers it
# (flat settings, or `base` under per-configuration `configs`, recursively),
# and counts as on only in the forms XcodeGen writes as YES, which is all the
# embed phase accepts. "check" prints a problem and fails unless the app
# target has the SiloDirect product, the setting on in both configurations
# and the embed phase together (or the product and setting both absent, with
# the phase kept), and no other target has any of them. "embeds" prints yes
# or no for the app target.
silo_direct_spec() {
    ruby -ryaml -e "$read_spec" -e '
        spec, mode, app = ARGV
        doc = read_spec(spec)
        targets = doc["targets"] || {}
        def lookup(settings, config)
          return nil unless settings.is_a?(Hash)
          if settings.key?("base") || settings.key?("configs") || settings.key?("groups")
            configs = settings["configs"].is_a?(Hash) ? settings["configs"] : {}
            name = configs.keys.find { |key| key.to_s.casecmp?(config) }
            value = name ? lookup(configs[name], config) : nil
            value.nil? ? lookup(settings["base"], config) : value
          else
            settings["SILO_DIRECT_ENGINE"]
          end
        end
        def setting(target)
          states = %w[Debug Release].map { |config| [true, "YES"].include?(lookup((target || {})["settings"], config)) }
          states.all? ? :on : (states.none? ? :off : :mixed)
        end
        def product(target)
          ((target || {})["dependencies"] || []).any? { |d| d.is_a?(Hash) && d["product"] == "SiloDirect" }
        end
        def phase(target)
          %w[preBuildScripts postCompileScripts postBuildScripts buildPhases].any? do |key|
            ((target || {})[key] || []).to_s.include?("embed-silo-direct-engine.sh")
          end
        end
        app_target = targets[app]
        if mode == "embeds"
          puts(setting(app_target) == :on ? "yes" : "no")
          exit 0
        end
        if setting(app_target) == :mixed
          puts "the #{app} target sets SILO_DIRECT_ENGINE: \"YES\" for only one of Debug and Release"
          exit 1
        end
        if product(app_target) != (setting(app_target) == :on)
          puts "the #{app} target must set SILO_DIRECT_ENGINE: \"YES\" exactly when it depends on the SiloDirect product"
          exit 1
        end
        unless phase(app_target)
          puts "the #{app} target has no build phase running scripts/xcode/embed-silo-direct-engine.sh"
          exit 1
        end
        others = targets.keys.reject { |name| name == app }.select do |name|
          product(targets[name]) || setting(targets[name]) != :off || phase(targets[name])
        end
        unless others.empty?
          puts "only the #{app} target may depend on SiloDirect, set SILO_DIRECT_ENGINE or embed the engine, not #{others.join(", ")}"
          exit 1
        end
    ' "$1" "$2" "$(app_target "$1")"
}

# Whether a spec's app should carry the engine.
spec_embeds() {
    [ "$(silo_direct_spec "$1" embeds)" = yes ]
}

# 1. Project specs.
for spec in iosApp/project-ios.yml iosApp/project.yml; do
    if ! grep -q 'embed-silo-direct-engine.sh' "$spec"; then
        fail "$spec has no build phase running scripts/xcode/embed-silo-direct-engine.sh"
    fi
    # Every dependency naming the SiloDirect product must set both
    # `link: false` and `embed: false`, whatever the key order, comments or
    # flow style. Ruby's YAML parser reads the spec as XcodeGen does.
    if ! ruby -ryaml -e "$read_spec" -e '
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
        exit(walk(read_spec(ARGV[0]), []).empty? ? 0 : 1)
    ' "$spec"; then
        fail "$spec names the SiloDirect product without both 'link: false' and 'embed: false'"
    fi
    # The setting that turns the embed phase on and the product it embeds
    # belong to the app target together: one without the other ships no
    # engine, or a stale one, and no other target (tests, extensions) may
    # have either. Read per target with the YAML parser, so any equivalent
    # spelling of the setting counts the same.
    if ! problem=$(silo_direct_spec "$spec" check); then
        fail "$spec: $problem"
    fi
done
# XcodeGen drops what a spec included when a key ends in :REPLACE, which the
# checks above do not follow.
if replaced=$(grep -lE ':REPLACE["'"'"']?[[:space:]]*:' iosApp/project*.yml); then
    fail "$replaced uses a :REPLACE key"
fi
if linked=$(grep -lE '(framework|sdk):[[:space:]]*VDC' iosApp/project*.yml); then
    fail "$linked links VDC.framework directly"
fi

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
