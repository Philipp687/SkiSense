# SkiSense
Use herdr-astra-orchestrator for development. Controller owns integration, acceptance and BLE_PROTOCOL.md. Assign firmware/, ios/, reference algorithms and tests to named exclusive owners. Review the integrated candidate independently. Preserve raw counts and separate clock epochs. Use SI, right handed forward/left/up, active Hamilton boot-to-world, upright reads +g Z. Distinguish synthetic, measured, estimated and experimental outputs. No positioning, phone sensors, force or snow-angle claims. No flashing or publishing. Record commands and known failures in DEVELOPMENT_STATUS.md.

## Ownership and acceptance
- Controller owns contract versions, mounting convention, integration, analytics, project spec, test entry points and release records.
- Embedded owner maintains firmware and the hardware and flashing guides. Check native tests and the actual target, then run the UF2 verifier.
- Transport owner maintains ios/Bluetooth, ios/Storage and tests/GATT. Exercise disconnect, calibration changes, malformed packets, rollover and partial writes.
- UI owner maintains ios/DesignSystem and ios/Features. Keep simulated provenance, local and paired validity, accessibility and units visible.
- Reference owner maintains algorithms, Python and MATLAB. Preserve held-out inputs and record thresholds and provenance.
- Fresh reviewers reproduce against the combined file manifest. Keep signed firmware data, timing bounds and uncertainty independent of presentation.
- Run bash tools/check.sh after integration, bash tools/endurance.sh after recording changes, and use DEVELOPMENT_STATUS.md for the current host and review gaps.
