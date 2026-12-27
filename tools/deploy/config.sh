# Tailspot deploy-loop config.
# Sourced by bin/deploy, bin/log-start, bin/log-stop, bin/log-tail,
# bin/aim-eval, bin/aim-pull.
#
# To override any value locally (e.g. a different device UDID for
# someone else's clone), copy this file to tools/deploy/config.local.sh
# and edit the values there. config.local.sh is gitignored.

TAILSPOT_DEVICE_ID="B88009FD-BC73-575C-BF03-02A46C9DDC98"
TAILSPOT_DEVICE_NAME="Noah's iPhone"
# Legacy 40-char iOS UDID — used by idevicesyslog (libimobiledevice).
# Different from TAILSPOT_DEVICE_ID, which is Apple's newer CoreDevice
# UUID used by xcrun devicectl. Find with `idevice_id -l` after the
# device is paired via Xcode.
TAILSPOT_IOS_UDID="00008140-001A71D22113001C"

TAILSPOT_SCHEME="Tailspot"
TAILSPOT_PROJECT="ios/Tailspot/Tailspot.xcodeproj"
TAILSPOT_BUNDLE_ID="com.landesberg.Tailspot"
TAILSPOT_LOG_SUBSYSTEM="com.landesberg.tailspot"

# Build artifacts live outside the repo (and outside the iCloud-synced
# Desktop) because macOS's fileprovider tags any file under an iCloud-
# managed folder with com.apple.FinderInfo / fpfs#P xattrs, which
# codesign refuses to sign ("resource fork, Finder information, or
# similar detritus not allowed"). Absolute path, not relative to $here.
TAILSPOT_BUILD_DIR="$HOME/Library/Caches/tailspot-build"
TAILSPOT_LOG_DIR="$HOME/Library/Logs/tailspot"
TAILSPOT_LOG_FILE="$TAILSPOT_LOG_DIR/device.log"
TAILSPOT_LOG_PIDFILE="$TAILSPOT_LOG_DIR/log-stream.pid"

# Optional local override (gitignored)
__cfg_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[ -f "$__cfg_dir/config.local.sh" ] && source "$__cfg_dir/config.local.sh"
unset __cfg_dir
