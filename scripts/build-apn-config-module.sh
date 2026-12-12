#!/usr/bin/env bash
# Build the MagicNet APN Config companion Magisk module.
#
# MagicNet's own module keeps shipping the maintained template (so every
# packaging, routing and startup contract of the upstream project still
# holds). This companion module carries the standalone APN free-data config
# and activates it once at boot through MagicNet's config editor, which is the
# supported way to run MagicNet without a subscription.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="${1:?Usage: build-apn-config-module.sh output.zip}"

# Refuse to package a config that is not valid JSON.
python3 -m json.tool "$ROOT/apn-config/config.json" >/dev/null

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/module" "$(dirname "$OUT")"
# The boot script re-activates the bundled config once per companion upgrade.
# Its version must match module.prop, or an upgrade would never be applied.
SERVICE_VERSION="$(tr -d '\r' <"$ROOT/apn-config/service.sh" | sed -n 's/^VERSION=\([0-9][0-9]*\)$/\1/p')"
[ -n "$SERVICE_VERSION" ] || { echo "apn-config/service.sh has no numeric VERSION" >&2; exit 1; }
cp "$ROOT/apn-config/service.sh" "$WORK/module/service.sh"
cp "$ROOT/apn-config/config.json" "$WORK/module/apn-config.json"
chmod 755 "$WORK/module/service.sh"
cat >"$WORK/module/module.prop" <<PROP
id=MagicNetAPNConfig
name=MagicNet APN Config
version=v1.1
versionCode=$SERVICE_VERSION
author=MagicNet
description=Activates the standalone APN free-data sing-box config at boot (TCP via the MMS/ctwap PDN, UDP via ctnet), so MagicNet starts without any subscription setup. Requires MagicNet and the MMS keeper.
PROP
(cd "$WORK/module" && zip -q -r "$OUT" .)
echo "Built MagicNet APN Config companion module: $OUT"
