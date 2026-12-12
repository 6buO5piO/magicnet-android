#!/system/bin/sh
# MagicNet APN Config companion module.
#
# MagicNet's template-mode startup intentionally refuses to launch without a
# configured subscription. The APN free-data edition does not use
# subscriptions: this module activates the bundled standalone sing-box config
# through MagicNet's own config editor, so a fresh install boots straight
# into the free-data configuration (TCP via the MMS/ctwap PDN, UDP via ctnet).
#
# The config is activated on a fresh install and once whenever this module is
# upgraded, so a newer bundled config replaces the one an earlier version
# activated. Between upgrades nothing is written, so runtime state is untouched.

# Keep in sync with versionCode in module.prop (scripts/build-apn-config-module.sh).
VERSION=2

MODDIR=${0%/*}
TARGET=/data/adb/modules/MagicNet
CLI="$TARGET/cli"
MARK="$TARGET/.config/sing-box/standalone-config"
STAMP="$MODDIR/activated.version"
LOG="$MODDIR/activate.log"

# Wait for MagicNet to be installed and its CLI to become available.
waited=0
while [ "$waited" -lt 90 ] && [ ! -x "$CLI" ]; do
    sleep 2
    waited=$((waited + 2))
done
[ -x "$CLI" ] || exit 0

# Already activated by this version of the companion: keep it.
if [ -e "$MARK" ] && [ -f "$STAMP" ] && [ "$(cat "$STAMP" 2>/dev/null)" = "$VERSION" ]; then
    exit 0
fi

PAYLOAD="$(base64 "$MODDIR/apn-config.json" | tr -d '\n')"
[ -n "$PAYLOAD" ] || exit 1

# MagicNet may still be inside its startup/subscription retries and hold the
# config apply lock; retry until the editor accepts the commit.
attempt=0
while [ "$attempt" -lt 8 ]; do
    if "$CLI" config-editor save sing-box "$PAYLOAD" >>"$LOG" 2>&1; then
        echo "$VERSION" >"$STAMP"
        "$CLI" service restart sing-box >>"$LOG" 2>&1 || true
        exit 0
    fi
    attempt=$((attempt + 1))
    sleep 20
done
exit 0
