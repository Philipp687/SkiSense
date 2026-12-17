#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.."

compiler=${SWIFTC:-.build/swift/usr/bin/swiftc}
if [[ ! -x "$compiler" ]] && [[ -z "${SWIFTC:-}" ]]; then
    compiler=swiftc
fi

out=.build/gatt-only
mkdir -p "$out"
"$compiler" -swift-version 5 -warnings-as-errors -module-cache-path "$out/module-cache" \
    -emit-library -emit-module -module-name CoreBluetooth tests/GATT/CoreBluetooth.swift \
    -emit-module-path "$out/CoreBluetooth.swiftmodule" -o "$out/libCoreBluetooth.so"
"$compiler" -swift-version 5 -warnings-as-errors -module-cache-path "$out/module-cache" \
    -I "$out" -L "$out" -lCoreBluetooth -Xlinker -rpath -Xlinker '$ORIGIN' \
    ios/Bluetooth/*.swift tests/GATT/CentralCheck.swift -o "$out/central-check"
"$out/central-check"
