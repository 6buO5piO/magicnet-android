#!/system/bin/sh
# MagicNet APN Config companion module.
#
# MagicNet's template-mode startup intentionally refuses to launch without a
# configured subscription. The APN free-data edition does not use
# subscriptions: this module activates the bundled standalone sing-box config
# through MagicNet's own config editor once, so a fresh install boots straight
# into the free-data configuration (TCP via the MMS/ctwap PDN, UDP via ctnet).
#
# It is idempotent: once the standalone marker exists it never writes again,
# so config changes made later from the WebUI or CLI are preserved.

MODDIR=${0%/*}
TARGET=/data/adb/modules/MagicNet
CLI="$TARGET/cli"
MARK="$TARGET/.config/sing-box/standalone-config"
LOG="$MODDIR/activate.log"

# Wait for MagicNet to be installed and its CLI to become available.
waited=0
while [ "$waited" -lt 90 ] && [ ! -x "$CLI" ]; do
    sleep 2
    waited=$((waited + 2))
done
[ -x "$CLI" ] || exit 0

# Already in standalone mode (activated by an earlier boot): keep it.
[ -e "$MARK" ] && exit 0

PAYLOAD="$(base64 "$MODDIR/apn-config.json" | tr -d '\n')"
[ -n "$PAYLOAD" ] || exit 1

# MagicNet may still be inside its startup/subscription retries and hold the
# config apply lock; retry until the editor accepts the commit.
attempt=0
while [ "$attempt" -lt 8 ] && [ ! -e "$MARK" ]; do
    if "$CLI" config-editor save sing-box "$PAYLOAD" >>"$LOG" 2>&1; then
        "$CLI" service restart sing-box >>"$LOG" 2>&1 || true
        break
    fi
    attempt=$((attempt + 1))
    sleep 20
done
exit 0
