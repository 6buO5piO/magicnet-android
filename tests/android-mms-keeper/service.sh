#!/system/bin/sh
# Start the MMS keeper explicitly at every boot.
#
# The keeper app is started by its BOOT_COMPLETED receiver, but an app that is
# in the stopped state (after a force-stop, a crash dialog "close", or an
# OEM-initiated stop) never receives that broadcast. Without the keeper the
# cellular MMS/ctwap PDN is never brought up, and MagicNet's
# android_network_tcp: "mms" binding cannot reach the free-data gateway.
#
# An explicit start from this root service clears the stopped state and starts
# the foreground service regardless of the app's previous state.

MODDIR=${0%/*}
LOG="$MODDIR/start.log"
COMPONENT=best.lmm.magicnet.keeper/.KeeperService

# Give the system a moment to finish booting before touching the activity manager.
sleep 15
attempt=0
while [ "$attempt" -lt 12 ]; do
    if am start-foreground-service -n "$COMPONENT" >>"$LOG" 2>&1; then
        exit 0
    fi
    attempt=$((attempt + 1))
    sleep 10
done
exit 0
