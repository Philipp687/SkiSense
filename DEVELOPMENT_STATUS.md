# SkiSense development handoff · 17 December 2026

**Acceptance is limited to the Zephyr build and portable synthetic path.** No board was programmed. No physical skiing measurements exist. Xcode, iPhone, Apple simulator and MATLAB were unavailable. See [known limitations](KNOWN_LIMITATIONS.md) before interpreting results.

## Candidate
Initial checkout was an empty non-Git directory in WSL2 Ubuntu 24.04. All project sources, tests, build descriptions and guides are new. No pre-existing work was replaced. No hardware deployment or remote recording storage. Use `sha256sum -c docs/source.sha256` for the tested source files. Manifest digest `c2fd464b61df08dc3313cc2d8a365d517ddf332e9f9fb6b4f2aaaab62048e981`. Generated dependencies, Swift, west, SDK and outputs are isolated in ignored .venv and .build directories.

## Herdr assignments

All tasks used the initial workspace w1 and the shared v1 byte fixture. Early independent work proceeded in parallel. Separate paths were assigned to the native views while the transport and firmware were in progress. The controller took integration ownership after specialist handoffs.

|ID and actual model|Scope and dependencies|Evidence and state|
|---|---|---|
|ARCH / integration · GPT-6.3 Astra p1|AGENTS, contract, architecture, acquisition time model, Swift fusion, metrics, demo, store, Python and MATLAB references, guides|Portable integration verified. MATLAB execution pending.|
|FW · GPT-6.2 Sol high p2|firmware, hardware, flashing and calibration guides. v1 and Zephyr 4.2|C tests, target link, UF2 verified. Electrical and radio tests pending.|
|APP · GPT-6.2 Sol high p3|ios/Bluetooth, ios/Storage, transport tests and tests/GATT. v1 and stable device IDs|Swift host suites and callback doubles verified. Apple SDK pending.|
|TEST · GPT-6 Luna medium p4|Independent byte, temperature and bandwidth arithmetic, read only|Verified fixture after correcting initial expected temperature.|
|UI · GPT-6.2 Sol medium p5|ios/DesignSystem and ios/Features against the store API|Swift parse verified. No native build, screenshots or performance claim.|
|REV · independent GPT-6.2 Sol high p6|Read-only combined source, protocol and numerical checks over five review passes|Reproduced clock, calibration and validity defects. Final narrow recheck confirmed queued-sample and training fixes.|

## Commands and results

- `bash tools/check.sh` built C with C11 warnings as errors, parsed Swift app sources, passed five portable transport suites, six simulated GATT scenarios, clock tests, binary replay, redacted export, pause, chart gaps and solo preview. Four Python numerical tests and three metrics tests passed. Offline replay emitted 13 descriptors. See [validation](VALIDATION.md) for units, error distributions and coverage.
- Swift 6.1.2 on Linux produced 13 complete synthetic turns, 1,459 paired frames and 0.808° left roll RMSE. The synthetic held-out jitter experiment admitted 875/898 events under small delays and 0/898 under larger delays. Pair suppression is intentional. No measured synchronization result.
- `bash tools/endurance.sh` passed the 75-minute virtual binary writer and streaming reader test for 1,872,000 raw samples. The test excluded rendering and actual Bluetooth.
- `.venv/bin/python -B -m python.testing.training` passed three classifier smoke runs and negative provenance, split and timing cases. Artificial values only. No fitted model is shipped.
- [Target commands](FLASHING.md) built xiao_ble/nrf52840/sense with Zephyr 4.2.0, west 1.5.0 and SDK 0.17.2. 146,744 B flash and 39,796 B RAM. `python3 tools/verify_uf2.py .build/target/zephyr/zephyr.uf2` passed all 574 blocks. SHA-256 `75c77ec116d71934765662ad35962b3d7f8018919a26427c696ae9c135dce9ff`.
- Current logs are .build/release.log, .build/endurance.log and .build/target/fw2.log. Older logs contain intermediate failures. The new synthetic export can be located with `grep '^Export ' .build/release.log`. Temporary export paths are local and may expire.

## Defects and resolutions

Setup originally lacked ensurepip and used an unsupported west init option. Resolved with a local pip bootstrap and forwarded depth option. Early builds encountered an incomplete firmware tree, stale CMake state, CDC defaults, an unbound ADC node and a nonconstant initializer. Corrected the device tree and initializer and rebuilt separately. Fixed FIFO DS4 selection from 0x01 to 0x08. Swift property wrapper declarations and a timeout assertion needed correction. Transient compilations during edits were rerun with settled inputs.

Independent review reproduced mixed-delay skew, a false turn under pitch plus roll, stale calibration after tag changes, battery-only invalidation, blocked mounting on historical flags, missing pause boundaries, premature wizard advancement, and FFT attenuation from cross-device resampling. Repairs use echo interval bounds and expiry, Euler heading derivative, tagged calibration and full revision refresh, current sensor error gating, recorded pause events, explicit capture completion and device-local spectral analysis. A subsequent contradictory echo can invalidate a previously good fit. The transport now immediately records a clock discontinuity and flushes queued comparisons. Independent replay confirmed zero new pairs under that rejected fit. Feature exports include source and turn window times. The label join rejects shifted intervals and synthetic inputs. Timeout tests cover stalled ATT reads and reconnect.

## Next acceptance decision

Start with [iOS setup](IOS_SETUP.md), [roadmap](ROADMAP.md) and [bench procedures](VALIDATION.md). Generate the native target and exercise the real app before any deployment. Verify FIFO and calibrated signs, timing under load, disconnect recovery, long recording, screen lock and power. Field comparison and labelled video require dedicated evidence before classifier, edge or coaching claims. Preserve original raw recordings and their config sidecars.

The five assigned Herdr worker panes were idle after their final reports and closed. The controller remains in the original pane. A local handoff ZIP in .build/SkiSense-prototype.zip includes project files, a copy of the application-only UF2 and the synthetic verification logs. It excludes dependencies, private agent records and recordings.
