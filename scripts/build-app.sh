#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
: "${BIMERON_CORE_SOURCE:?Set BIMERON_CORE_SOURCE to the read-only Core Git repository}"
if [ "$#" -eq 1 ] && [ "$1" = "--universal2" ]; then
    case "$(uname -m)" in arm64) other=x86_64 ;; x86_64) other=arm64 ;; *) exit 1 ;; esac
    swift build -c release --arch "$other"
    bin=$(swift build -c release --arch "$other" --show-bin-path)
elif [ "$#" -ne 0 ] && { [ "$#" -ne 2 ] || [ "$1" != "--local-core-revision" ]; }; then
    echo "Expected --local-core-revision COMMIT or --universal2" >&2
    exit 2
fi
swift build -c release
APP="${BIMERON_STAGING_APP:-$PWD/dist/Bimeron.app}"
CONTENTS="$APP/Contents"
if [ -n "${BIMERON_STAGING_APP:-}" ]; then
    test ! -e "$APP" && test ! -L "$APP" || exit 1
else
    rm -rf "$APP"
fi
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources"
cp .build/release/CoreDetach "$CONTENTS/MacOS/bimeron-detach"
cp .build/release/Bimeron "$CONTENTS/MacOS/Bimeron"
cp -R .build/release/Bimeron_BimeronApp.bundle "$CONTENTS/Resources/"
if [ "$#" -eq 1 ]; then
    lipo -create "$CONTENTS/MacOS/Bimeron" "$bin/Bimeron" -output "$CONTENTS/MacOS/Bimeron"
    lipo -create "$CONTENTS/MacOS/bimeron-detach" "$bin/CoreDetach" -output "$CONTENTS/MacOS/bimeron-detach"
fi
cp Sources/BimeronApp/Resources/Brand/bimeron.icns "$CONTENTS/Resources/bimeron.icns"
printf 'APPL????' > "$CONTENTS/PkgInfo"
cat > "$CONTENTS/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>org.bimeron.apple.dev</string>
  <key>CFBundleName</key><string>Bimeron</string>
  <key>CFBundleDisplayName</key><string>Bimeron</string>
  <key>CFBundleExecutable</key><string>Bimeron</string>
  <key>CFBundleIconFile</key><string>bimeron</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$(cat Sources/BimeronApp/Resources/ProductVersion.txt)</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
python3 scripts/build-bundled-core.py --source "$BIMERON_CORE_SOURCE" --output "$CONTENTS/Resources/CoreInstall" --go "${BIMERON_GO:-go}" --git "${BIMERON_GIT:-git}" "$@"
cp "$CONTENTS/Resources/CoreInstall/bimeron-core" "$CONTENTS/MacOS/bimeron-core"
rm "$CONTENTS/Resources/CoreInstall/bimeron-core"
python3 - "$CONTENTS" <<'PYCODE'
import hashlib, json, pathlib, plistlib, sys
contents = pathlib.Path(sys.argv[1])
path = contents / 'Resources/CoreInstall/manifest.json'
manifest = json.loads(path.read_text())
manifest['product_version'] = plistlib.loads((contents / 'Info.plist').read_bytes())['CFBundleShortVersionString']
manifest['detach_sha256'] = hashlib.sha256((contents / 'MacOS/bimeron-detach').read_bytes()).hexdigest()
path.write_text(json.dumps(manifest, indent=2) + '\n')
PYCODE
touch "$APP"
if [ "$#" -eq 2 ]; then
    set -- --intermediate-cli-revision "$2"
else
    set --
fi
python3 scripts/check-app-bundle.py "$APP" "$@"
echo "$APP"
