#!/usr/bin/env bash
# Build the Android APK for the standalone app as a Trusted Web Activity
# (Bubblewrap). The APK is left UNSIGNED: signing is a separate step, done by
# sign-android-apk.sh with the release keystore held in repository secrets.
#
#   usage: build-android-twa.sh <output.apk>
#
# Environment:
#   STANDALONE_URL   URL of the hosted standalone app, e.g.
#                    https://socrtwo.github.io/whereyoubin-SF/
#   APP_NAME         launcher name (default: Travel Log)
#   RELEASE_TAG      release tag such as v1.0.9. Anything that is not
#                    MAJOR.MINOR.PATCH builds as version 0.0.0, code 1.
#   TWA_PACKAGE_ID   Android application id (default: app.travellog.twa)
#   JAVA_HOME        a JDK 17
#   ANDROID_HOME     the Android SDK (ANDROID_SDK_ROOT is used if unset)

set -euo pipefail

out="${1:?usage: build-android-twa.sh <output.apk>}"
case "$out" in /*) ;; *) out="$PWD/$out" ;; esac

: "${STANDALONE_URL:?STANDALONE_URL is not set}"
: "${JAVA_HOME:?JAVA_HOME is not set}"
sdk="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
if [ -z "$sdk" ] || [ ! -d "$sdk" ]; then
  echo "::error::Android SDK not found: set ANDROID_HOME." >&2
  exit 1
fi

# The version Bubblewrap is pinned to. BUILD_TOOLS must be the build-tools
# version that release of Bubblewrap runs zipalign from.
BUBBLEWRAP_VERSION="1.28.1"
BUILD_TOOLS="36.1.0"

# Bubblewrap accepts an SDK only if $ANDROID_HOME/tools or $ANDROID_HOME/bin
# exists, and runs sdkmanager from one of them. Current SDKs keep sdkmanager
# under cmdline-tools/<version>/bin, so give it a bin/sdkmanager that links
# to the real one. The link is to the file, not the directory: sdkmanager
# finds its own libraries by resolving the link it was started through.
if [ ! -e "$sdk/tools" ] && [ ! -e "$sdk/bin" ]; then
  sdkmanager="$(find "$sdk/cmdline-tools" -type f -name sdkmanager -print -quit 2>/dev/null || true)"
  if [ -z "$sdkmanager" ]; then
    echo "::error::No sdkmanager under $sdk/cmdline-tools." >&2
    exit 1
  fi
  mkdir "$sdk/bin"
  ln -s "$sdkmanager" "$sdk/bin/sdkmanager"
  echo "Linked $sdk/bin/sdkmanager -> $sdkmanager"
fi
if [ ! -d "$sdk/build-tools/$BUILD_TOOLS" ]; then
  echo "::warning::build-tools $BUILD_TOOLS is not installed; Bubblewrap will try to install it."
fi

manifest_url="${STANDALONE_URL%/}/manifest.webmanifest"
echo ">>> Checking $manifest_url"
if ! curl --fail --location --silent --show-error --retry 5 --retry-delay 5 \
       "$manifest_url" > /dev/null; then
  echo "::error::Cannot fetch $manifest_url. The standalone app must be published before the Android build." >&2
  exit 1
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cd "$work"

# Tell Bubblewrap where the JDK and SDK are, so it never asks to install them.
mkdir -p "$HOME/.bubblewrap"
JAVA_HOME="$JAVA_HOME" SDK="$sdk" python3 - <<'PY'
import json
import os

path = os.path.join(os.path.expanduser("~"), ".bubblewrap", "config.json")
with open(path, "w", encoding="utf-8") as handle:
    json.dump({"jdkPath": os.environ["JAVA_HOME"], "androidSdkPath": os.environ["SDK"]}, handle)
PY

# `bubblewrap init` is interactive, so write the complete twa-manifest.json
# ourselves and let `bubblewrap update` generate the Android project from it.
APP_NAME="${APP_NAME:-Travel Log}" \
RELEASE_TAG="${RELEASE_TAG:-}" \
TWA_PACKAGE_ID="${TWA_PACKAGE_ID:-app.travellog.twa}" \
STANDALONE_URL="$STANDALONE_URL" python3 - <<'PY'
import json
import os
import re
from urllib.parse import urlsplit

url = os.environ["STANDALONE_URL"]
if not url.endswith("/"):
    url += "/"
parts = urlsplit(url)
if parts.scheme != "https" or not parts.netloc:
    raise SystemExit(f"STANDALONE_URL must be an https URL, got {url!r}")

# The tag is the version of record. versionCode has to rise with every
# release or Android refuses the update: 1.0.9 -> 10009.
match = re.fullmatch(r"v?(\d+)\.(\d+)\.(\d+)", os.environ["RELEASE_TAG"].strip())
if match:
    major, minor, patch = (int(group) for group in match.groups())
    version_name = f"{major}.{minor}.{patch}"
    version_code = major * 10000 + minor * 100 + patch
else:
    version_name, version_code = "0.0.0", 1

name = os.environ["APP_NAME"]
manifest = {
    "packageId": os.environ["TWA_PACKAGE_ID"],
    "host": parts.netloc,
    "name": name,
    "launcherName": name[:12],
    "display": "standalone",
    "themeColor": "#0ea5e9",
    "themeColorDark": "#0b1220",
    "navigationColor": "#0b1220",
    "navigationColorDark": "#0b1220",
    "navigationDividerColor": "#0b1220",
    "navigationDividerColorDark": "#0b1220",
    "backgroundColor": "#0b1220",
    "enableNotifications": False,
    "startUrl": parts.path,
    "iconUrl": url + "icons/icon-512.png",
    "maskableIconUrl": url + "icons/icon-512.png",
    "splashScreenFadeOutDuration": 300,
    # Never read: the build below passes --skipSigning.
    "signingKey": {"path": "./android.keystore", "alias": "release"},
    "appVersionName": version_name,
    "appVersionCode": version_code,
    "shortcuts": [],
    "generatorApp": "bubblewrap-cli",
    "webManifestUrl": url + "manifest.webmanifest",
    "fallbackType": "customtabs",
    "features": {},
    "alphaDependencies": {"enabled": False},
    "enableSiteSettingsShortcut": True,
    "isChromeOSOnly": False,
    "isMetaQuest": False,
    "fullScopeUrl": url,
    "minSdkVersion": 24,
    "orientation": "default",
    "fingerprints": [],
    "additionalTrustedOrigins": [],
    "retainedBundles": [],
    "appVersion": version_name,
}
with open("twa-manifest.json", "w", encoding="utf-8") as handle:
    json.dump(manifest, handle, indent=2)
    handle.write("\n")
print(f">>> {manifest['packageId']} {version_name} (versionCode {version_code}) for {url}")
PY

npm install --no-fund --no-audit --silent "@bubblewrap/cli@$BUBBLEWRAP_VERSION"

# Bubblewrap can still stop on a prompt. A finite run of blank lines accepts
# the default of any such prompt and then ends, where an open stdin would
# hang the job and `yes` would answer "y" to free-text questions.
answers() { printf '\n%.0s' {1..20}; }

answers | npx bubblewrap update --skipVersionUpgrade
answers | npx bubblewrap build --skipPwaValidation --skipSigning

apk="app-release-unsigned-aligned.apk"
if [ ! -f "$apk" ]; then
  echo "::error::Bubblewrap did not produce $apk. APKs found:" >&2
  find . -name '*.apk' -not -path './node_modules/*' -print >&2 || true
  exit 1
fi
mkdir -p "$(dirname "$out")"
cp "$apk" "$out"
echo ">>> Built $(basename "$out") (unsigned)"
ls -lh "$out"
