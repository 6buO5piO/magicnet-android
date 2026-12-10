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
cp "$ROOT/apn-config/service.sh" "$WORK/module/service.sh"
cp "$ROOT/apn-config/config.json" "$WORK/module/apn-config.json"
chmod 755 "$WORK/module/service.sh"
cat >"$WORK/module/module.prop" <<'PROP'
id=MagicNetAPNConfig
name=MagicNet APN Config
version=v1.0
versionCode=1
author=MagicNet
description=Activates the standalone APN free-data sing-box config once at boot (TCP via the MMS/ctwap PDN, UDP via ctnet), so MagicNet starts without any subscription setup. Requires MagicNet and the MMS keeper.
PROP
(cd "$WORK/module" && zip -q -r "$OUT" .)
echo "Built MagicNet APN Config companion module: $OUT"
