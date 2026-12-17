# Six-axis estimation
The provisional live default is adaptive Madgwick. It was chosen for lower dynamic error than the other gravity-corrected candidates on the two synthetic turn cases, simplicity and causal variable-step support. A gyro-only mode measures the short-run baseline. No production accuracy claim is justified.

The update is normalize(q + Δt (q⊗[0,ω]/2 − β w Jᵀf/‖Jᵀf‖)). f is predicted up in boot coordinates minus normalized specific force. Use a zero correction for a zero gradient. β=0.025 and w=max(0,1−|‖a‖−g|/1.5) max(0,1−‖f‖/0.25). The norm and direction gates reduce false gravity updates during lateral acceleration. They also slow recovery after real drift. Sustained acceleration cannot generally be distinguished from tilt. Gyro-only integration benefits from the simulator's known calibration and can diverge under residual bias.

Python compares the upstream MIT-licensed vqf 2.1.2 six-axis implementation on a regular grid within a contiguous segment, the adaptive update, a gyro baseline and a right-local six-state error filter. The latter propagates attitude error and residual gyro bias with Fθθ≈I−[ω]×Δt, Fθb=−IΔt and H=[ [predicted up]× 0 ]. It uses a gated normalized up observation, Joseph covariance update and a first-order reset. Process noise, gates and initial covariance in python/analysis/filters.py are experimental. Only the two Swift modes are deployed. The optional offline temperature fit needs repeated stationary windows over at least 5°C and refuses extrapolation.

Swift requires validated coefficients, mounting and 450 ms of level quiet data. Missing, clipped or invalid samples and clock epochs interrupt estimation. Sampling intervals use the extended device counter. Clock fits align the streams for comparison. Midpoint delay assumptions fail on asymmetric links. Pairs require mapped separation ≤3 ms and separation plus both estimated uncertainties below 5 ms. This conservative policy can withhold all paired output under normal BLE scheduling. Even accepted pairs require independent clock validation.

## Scientific starting points
- [Hummel et al., 2024](https://ciss-journal.org/article/download/9901/14115?inline=1) motivates careful alignment and roll evaluation. A boot mounting differs from a ski-mounted experiment.
- [Madgwick, 2010](https://x-io.co.uk/downloads/madgwick_internal_report.pdf) gives the quaternion gradient. The confidence multiplier above is a project modification.
- [Laidig and Seel](https://arxiv.org/abs/2203.17024) describe VQF. Only the six-axis output is evaluated.
- [Field gyroscope turn study](https://pmc.ncbi.nlm.nih.gov/articles/PMC7739568/) motivates event-based comparison against independent timing. Our detector differs and inherits no reported performance.
- [Ski style classification, 2020](https://pmc.ncbi.nlm.nih.gov/articles/PMC7435691/) motivates windowed inertial descriptors. GNSS features and reported mixed-sensor accuracies are excluded.
