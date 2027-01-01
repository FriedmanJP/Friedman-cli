---
page_id: frdc_ref_ops_index
tier: optional
pillars: [core, math, data, timeseries, multivariate, regression, teststat, structural, io, reporting, plotting, control]
live_cmd: "frdc schema --op <op_id>"
mems_ref: "https://api.friedman.jp/MacroEconometricModels.jl/stable/"
source_url: "https://api.friedman.jp/Friedman-cli/stable/reference/ops-index.md"
---

# Operation Index (461 Operations)

Auto-generated from live `Friedman` v2.1.2 / `MacroEconometricModels.jl` v2.2.3 (461 ops across 11 domain pillars + `control`; MCP tools: 18 `all` / 6 `minimal`). Run `frdc schema --op <id>` for full Draft 2020-12 JSON Schema and `--kebab-case` flags. Cost: `F`=fast, `S`=standard, `H`=heavy. Flags: `H`=`accepts_handle`, `O`=`produces_handle`, `P`=`supports_plot`, `C`=`pure_compute`.

## core

Bit `0x0001` | 8 ops | `frdc schema --pillar core` | [MEMs core](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/core/)

|Op ID|Cost|Flags|Summary|
|:---|:---|:---|:---|
|`handle.compare`|F|HC|Load two or more handles via cache and compare scalar fit metrics and deltas in one...|
|`handle.diff-manifests`|F|H|Compare provenance manifests between two handles and list differences|
|`handle.export-script`|F|H|Generate a standalone Julia reproduction script from handle metadata|
|`handle.info`|F|H|Inspect JLD2 handle metadata and SHA-256 digest in O(1) without deserializing payload|
|`handle.keys`|F|H|List entry keys stored in a JLD2 handle or multi-object workspace bundle|
|`handle.manifest`|F|H|Extract the embedded ReproManifest provenance metadata from a handle|
|`handle.reproduce`|F|H|Re-verify handle SHA-256 payload integrity and format validity from disk|
|`handle.show`|F|HP|Load a handle and return its structured tabular summary or selected view|

## math

Bit `0x0002` | 9 ops | `frdc schema --pillar math` | [MEMs math](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/math/)

|Op ID|Cost|Flags|Summary|
|:---|:---|:---|:---|
|`math.conley-se`|F|HC|Compute Conley (1999) spatial-HAC covariance and standard errors for a RegModel handle|
|`math.lrcov`|F|HC|Estimate two-sided (or one-sided) long-run covariance matrix with PSD projection|
|`math.lrvar`|F|HC|Estimate kernel HAC two-sided long-run variance (univariate) or covariance (multiva...|
|`math.midas-weights`|F|HC|Evaluate normalized MIDAS lag weights from parameters or a fitted MIDASModel handle|
|`math.news-impact`|F|HC|Compute the news impact curve mapping lagged shocks to conditional variance for GAR...|
|`math.robust-inv`|F|HC|Compute matrix inverse with condition-number guard and Moore-Penrose pseudoinverse...|
|`math.safe-cholesky`|F|HC|Compute lower Cholesky factor with automatic scale-relative diagonal jitter regular...|
|`math.vcov`|F|HC|Compute robust covariance matrix via Newey-West, White HC0-HC3, Driscoll-Kraay, or...|
|`math.wild-cluster`|F|HOPC|Run Cameron-Gelbach-Miller wild cluster bootstrap inference on a RegModel or PanelR...|

## data

Bit `0x0004` | 66 ops | `frdc schema --pillar data` | [MEMs data](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/data/)

|Op ID|Cost|Flags|Summary|
|:---|:---|:---|:---|
|`data.add-interactions`|F|HOP|Append interaction product columns specified as JSON pairs (e.g. [["x1","x2"]] or [...|
|`data.add-polynomials`|F|HOP|Append raw or orthogonal polynomial expansion columns (degrees 2..degree) for selec...|
|`data.aggregate-freq`|F|HOP|Temporally aggregate a TimeSeriesData or PanelData container to a lower calendar fr...|
|`data.align`|F|HOP|Align and merge multiple TimeSeriesData handles onto a common calendar or time grid|
|`data.apply-transform`|F|HOP|Apply a saved DataTransform handle forward to a container or numeric matrix|
|`data.balance`|F|HOPC|Balance a PanelData or TimeSeriesData container via DFM Kalman smoothing or panel a...|
|`data.bin-quantiles`|F|HOP|Append quantile bin index or weighted midpoint column to a CrossSectionData or Pane...|
|`data.clean-outliers`|F|HOP|Replace detected outliers with NaN, clipped bounds, global median, or local median|
|`data.compose-transforms`|F|HO|Compose one or more compatible DataTransform handles into a single multi-stage Data...|
|`data.cumulate`|F|HOP|Cumulate selected variables via sum, product, or log-return compounding|
|`data.demean`|F|HOP|Demean selected variables reversibly and capture a DataTransform|
|`data.describe`|F|HOC|Compute per-variable descriptive summary statistics (N, mean, std, quantiles, skewn...|
|`data.detrend`|F|HOP|Remove a polynomial trend (with optional breaks) reversibly and capture a DataTrans...|
|`data.diagnose`|F|HOC|Scan a data container for NaN, Inf, constant columns, and short-series issues|
|`data.diagnose-missing`|F|HOP|Compute missingness pattern, leading/interior/trailing counts, and co-missing matrix|
|`data.diff`|F|HOP|Compute k-period, higher-order, or log differences on TimeSeriesData or PanelData|
|`data.disaggregate-freq`|F|HOP|Temporally disaggregate a low-frequency TimeSeriesData container (Denton, Chow-Lin,...|
|`data.drop-missing`|F|HOP|Drop rows containing NaN or Inf values across all or selected variables (immutable...|
|`data.drop-vars`|F|HOP|Return a copy removing the specified variable columns|
|`data.dropna`|F|HOPC|Drop rows containing NaN or Inf values across all or selected variables|
|`data.encode-dummies`|F|HOP|One-hot encode categorical/discrete columns in a CrossSectionData or PanelData cont...|
|`data.example`|F|OPC|Load one of the 23 bundled MacroEconometricModels example datasets (20 files) or li...|
|`data.export`|F|H|Export any handle's primary or selected table view to pure-Base RFC-4180 CSV, TSV,...|
|`data.extract-balanced`|F|HOP|Extract the longest contiguous subperiod in which all selected variables are finite|
|`data.fix`|F|HOPC|Clean missing/Inf observations via listwise deletion, linear interpolation, or mean...|
|`data.growth`|F|HOP|Compute percentage, log, annualized, or YoY growth rates on TimeSeriesData or Panel...|
|`data.impute`|F|HOP|Single-imputation across 27 methods (plus :auto), returning the imputed container o...|
|`data.impute-multiple`|F|HO|Generate M multiply imputed datasets via Rubin-compatible methods (default single-t...|
|`data.invert-transform`|F|HOP|Invert a saved DataTransform on a container, matrix, forecast (14 types), or IRF (5...|
|`data.keep-vars`|F|HOP|Return a copy retaining only the specified variable columns|
|`data.keeprows`|F|HOPC|Subset a data container to specified 1-based row indices or an inclusive start/end...|
|`data.lag`|F|HOP|Construct one or more calendar- or unit-stepped lag columns on TimeSeriesData or Pa...|
|`data.lead`|F|HOP|Construct one or more calendar- or unit-stepped lead columns on TimeSeriesData or P...|
|`data.load`|F|HOP|Load delimited, JSON, or JLD2 data into a typed TimeSeriesData, PanelData, CrossSec...|
|`data.outliers`|F|HO|Detect outliers via IQR, MAD, or z-score rules and return an OutlierDiagnostic|
|`data.pad-horizon`|F|HOP|Append horizon trailing NaN rows with extrapolated calendar dates and extended time...|
|`data.panel.between`|F|HOPC|Compute entity-level between means as a CrossSectionData container|
|`data.panel.collapse`|F|HOPC|Collapse a PanelData container by group, time, or cohort using summary statistics|
|`data.panel.diff`|F|HOPC|Append a within-entity k-period differenced variable column to a PanelData container|
|`data.panel.event-indicators`|F|HOPC|Append staggered-adoption event-study indicator columns over an inclusive window|
|`data.panel.event-time`|F|HOPC|Append relative event-time column (time_id - cohort_id) to a cohort-tagged PanelDat...|
|`data.panel.fod`|F|HOPC|Apply Arellano-Bover (1995) forward orthogonal deviations (FOD) within each panel e...|
|`data.panel.lag`|F|HOPC|Append a within-entity k-period lagged variable column to a PanelData container|
|`data.panel.lead`|F|HOPC|Append a within-entity k-period lead variable column to a PanelData container|
|`data.panel.mundlak`|F|HOPC|Append entity-level Mundlak/Chamberlain within-group means to a PanelData container|
|`data.panel.slice`|F|HOPC|Extract a single period cross-section (CrossSectionData) from a PanelData container|
|`data.panel.summary`|F|HOC|Report entity count, balance status, period bounds, and cohort structure of a Panel...|
|`data.panel.within`|F|HOPC|Apply one-way or two-way fixed-effects within demeaning to a PanelData container|
|`data.pool-mi`|F|HO|Pool M fitted model handles via Rubin's rules and Barnard-Rubin degrees of freedom|
|`data.ragged-edge`|F|HO|Inspect leading, interior, and trailing missingness bounds (RaggedEdgeSummary) of a...|
|`data.ratio`|F|HOP|Compute elementwise ratio scale*(num/den) or scale*log(num/den)|
|`data.rebase`|F|HOP|Rebase index series to base_value at a base period or window and capture a DataTran...|
|`data.rename-vars`|F|HOP|Rename variables using a full replacement vector (--names) or old-to-new map (--map...|
|`data.rolling-corr`|F|HOP|Compute rolling-window correlation between two variables on TimeSeriesData or Panel...|
|`data.rolling-stats`|F|HOP|Compute rolling-window summary statistics (symbol stat choices only) on TimeSeriesD...|
|`data.scale`|F|HOP|Scale selected variables reversibly (zscore, demean, minmax, iqr, mad) and capture...|
|`data.set-labels`|F|HOP|Attach or clear observation labels on a CrossSectionData container|
|`data.set-weights`|F|HOP|Attach or clear sampling weights on a CrossSectionData container|
|`data.simulate`|F|OPC|Simulate synthetic datasets across all 36 MacroEconometricModels DGPs using determi...|
|`data.subset`|F|HOP|Declaratively subset rows, date/period windows, panel entities, and/or variables wi...|
|`data.transform`|F|HOPC|Apply or invert FRED transformation codes (1..7) on a TimeSeriesData or PanelData c...|
|`data.transform-tcode`|F|HOP|Apply FRED transformation codes reversibly and capture a DataTransform|
|`data.trim`|F|HOP|Trim observations outside quantile limits by setting values to NaN or dropping rows|
|`data.trim-ragged-edge`|F|HOP|Trim leading and trailing missing rows according to all_missing or balanced_core mode|
|`data.truth`|F|C|Evaluate closed-form analytical population truth oracles across all 8 MacroEconomet...|
|`data.winsorize`|F|HOP|Winsorize selected variables at lower and upper quantile limits|

## timeseries

Bit `0x0008` | 56 ops | `frdc schema --pillar timeseries` | [MEMs timeseries](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/timeseries/)

|Op ID|Cost|Flags|Summary|
|:---|:---|:---|:---|
|`estimate.timeseries.aparch`|S|OPC|Estimate an Asymmetric Power APARCH(p, q) volatility model|
|`estimate.timeseries.ar`|S|OPC|Estimate an autoregressive AR(p) model via OLS or MLE|
|`estimate.timeseries.arch`|S|OPC|Estimate an ARCH(q) conditional heteroskedasticity model via MLE|
|`estimate.timeseries.ardl`|S|OPC|Estimate an Autoregressive Distributed Lag ARDL(p, q) model with PSS long-run levels|
|`estimate.timeseries.arfima`|S|OPC|Estimate a fractionally integrated long-memory ARFIMA(p, d, q) model|
|`estimate.timeseries.arima`|S|OPC|Estimate an integrated ARIMA(p, d, q) model|
|`estimate.timeseries.arma`|S|OPC|Estimate a stationary ARMA(p, q) model|
|`estimate.timeseries.auto-arima`|S|OPC|Automatic ARIMA(p, d, q) order selection and estimation|
|`estimate.timeseries.auto-sarima`|S|OPC|Automatic seasonal SARIMA order selection and estimation|
|`estimate.timeseries.bekk`|S|OPC|Estimate a scalar or diagonal BEKK multivariate GARCH covariance model|
|`estimate.timeseries.bsm`|S|HOPC|Estimate Harvey's (1989) Basic Structural Model (level + slope + seasonal + irregul...|
|`estimate.timeseries.ccc`|S|OPC|Estimate a Bollerslev Constant Conditional Correlation (CCC) multivariate GARCH model|
|`estimate.timeseries.cgarch`|S|OPC|Estimate an Engle-Lee permanent-transitory Component GARCH (CGARCH) model|
|`estimate.timeseries.cointreg`|S|OPC|Estimate a cointegrating regression via FMOLS, CCR, or DOLS|
|`estimate.timeseries.dcc`|S|OPC|Estimate an Engle / Aielli Dynamic Conditional Correlation (DCC) multivariate GARCH...|
|`estimate.timeseries.egarch`|S|OPC|Estimate an asymmetric exponential EGARCH(p, q) volatility model|
|`estimate.timeseries.fiegarch`|S|OPC|Estimate a Fractionally Integrated Exponential FIEGARCH(p, d, q) model|
|`estimate.timeseries.figarch`|S|OPC|Estimate a Fractionally Integrated long-memory FIGARCH(p, d, q) model|
|`estimate.timeseries.garch`|S|OPC|Estimate a symmetric GARCH(p, q) volatility model with normal, Student-t, or GED er...|
|`estimate.timeseries.garch-midas`|S|OPC|Estimate a mixed-frequency GARCH-MIDAS (Engle-Ghysels-Sohn) volatility model|
|`estimate.timeseries.gjr-garch`|S|OPC|Estimate a threshold-asymmetric GJR-GARCH(p, q) volatility model|
|`estimate.timeseries.igarch`|S|OPC|Estimate an Integrated IGARCH(p, q) unit-persistence volatility model|
|`estimate.timeseries.local-level`|S|OPC|Estimate a local-level (random-walk plus noise) structural state-space model via MLE|
|`estimate.timeseries.local-linear-trend`|S|OPC|Estimate a local-linear-trend structural state-space model via MLE|
|`estimate.timeseries.ma`|S|OPC|Estimate a moving-average MA(q) model via CSS, MLE, or CSS-MLE|
|`estimate.timeseries.midas`|S|OPC|Estimate a mixed-frequency MIDAS / ADL-MIDAS regression|
|`estimate.timeseries.ms`|S|OPC|Estimate a Markov-Switching mean or regression model via Hamilton EM / MLE|
|`estimate.timeseries.ms-ar`|S|OPC|Estimate a Hamilton Markov-Switching autoregressive MS-AR(p) model|
|`estimate.timeseries.nardl`|S|OPC|Estimate a Nonlinear ARDL (Shin-Yu-Greenwood-Nimmo 2014) asymmetric cointegration m...|
|`estimate.timeseries.panel-cointreg`|S|OPC|Estimate a panel cointegrating regression (Pedroni FMOLS / Kao-Chiang-Mark-Sul DOLS)|
|`estimate.timeseries.pmg`|S|OPC|Estimate a panel ARDL error-correction model via PMG, MG, or DFE (Pesaran-Shin-Smith)|
|`estimate.timeseries.sarima`|S|OPC|Estimate a seasonal SARIMA(p, d, q)(P, D, Q)_s model|
|`estimate.timeseries.setar`|S|OPC|Estimate a Self-Exciting Threshold Autoregressive SETAR(p, d) model|
|`estimate.timeseries.sim-smooth`|S|HC|Draw posterior state (and optional completed observation) paths via Durbin-Koopman...|
|`estimate.timeseries.star`|S|OPC|Estimate a Smooth Transition Autoregressive STAR (LSTR1/LSTR2/ESTR) model|
|`estimate.timeseries.statespace`|S|HOPC|Filter and smooth a linear-Gaussian state-space model from a handle or JSON matrix...|
|`estimate.timeseries.sv`|S|OPC|Estimate a Bayesian Stochastic Volatility (SV) model via Gibbs sampling|
|`estimate.timeseries.threshold`|S|OPC|Estimate a Hansen (2000) two-regime threshold regression with bootstrap linearity test|
|`estimate.timeseries.tvp-reg`|S|OPC|Estimate a time-varying-parameter (TVP) state-space regression via MLE and Kalman s...|
|`filter.bandpass`|F|OPC|Ideal frequency-domain FFT bandpass filter over [f_low, f_high] radians|
|`filter.baxter-king`|F|OPC|Baxter-King symmetric moving-average bandpass filter|
|`filter.beveridge-nelson`|F|OPC|Beveridge-Nelson permanent-transitory decomposition via ARIMA or correlated state-s...|
|`filter.boosted-hp`|F|OPC|Phillips-Shi (2021) iterative boosted Hodrick-Prescott filter|
|`filter.hamilton`|F|OPC|Hamilton (2018) regression-based trend-cycle filter|
|`filter.hp`|F|OPC|Hodrick-Prescott trend-cycle decomposition filter|
|`filter.x13`|F|OPC|X-13ARIMA-SEATS / X-11 seasonal adjustment decomposition|
|`select.arima-order`|F|OPC|Select optimal ARMA/ARIMA (p, q) orders via AIC/BIC grid search|
|`spectral.acf`|F|OPC|Sample autocorrelation function (ACF) with confidence bands and Ljung-Box Q statistics|
|`spectral.band-power`|F|HC|Integrate power of a SpectralDensityResult handle over frequency band [f_low, f_high]|
|`spectral.ccf`|F|OPC|Sample cross-correlation function (CCF) between two time series|
|`spectral.coherence`|F|C|Compute squared coherence spectrum between two time series|
|`spectral.cross`|F|OPC|Estimate Welch cross-spectral density, co-spectrum, quadrature, coherence, and phase|
|`spectral.density`|F|OPC|Estimate power spectral density via Welch, kernel-smoothed periodogram, or Burg AR|
|`spectral.pacf`|F|OPC|Partial autocorrelation function (PACF) via Levinson-Durbin or OLS|
|`spectral.periodogram`|F|OPC|Compute raw or tapered FFT periodogram with chi-squared confidence intervals|
|`spectral.transfer`|F|OPC|Analytical frequency-domain transfer function (gain and phase) of HP, Baxter-King,...|

## multivariate

Bit `0x0010` | 83 ops | `frdc schema --pillar multivariate` | [MEMs multivariate](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/multivariate/)

|Op ID|Cost|Flags|Summary|
|:---|:---|:---|:---|
|`estimate.multivariate.bvar`|S|HOPC|Estimate a Bayesian VAR(p) posterior with diffuse or Minnesota prior|
|`estimate.multivariate.doubly-robust-lp`|S|HOPC|Estimate doubly-robust AIPW Local Projections for binary treatments|
|`estimate.multivariate.dynamic-factors`|S|HOPC|Estimate a Dynamic Factor Model (DFM) by two-step PCA or Kalman EM|
|`estimate.multivariate.factors`|S|HOPC|Estimate a static approximate factor model by Principal Components|
|`estimate.multivariate.favar`|S|HOPC|Estimate a Factor-Augmented VAR (Bernanke-Boivin-Eliasz 2005)|
|`estimate.multivariate.gdfm`|S|HOPC|Estimate a Generalized Dynamic Factor Model (Forni-Hallin-Lippi-Reichlin 2000)|
|`estimate.multivariate.gdfm-fhlz`|S|HOPC|Estimate a one-sided FHLZ (2015/2017) Generalized Dynamic Factor Model|
|`estimate.multivariate.gdfm-i1`|S|HOPC|Estimate a cointegrated I(1) Generalized Dynamic Factor Model (Barigozzi-Lippi-Luci...|
|`estimate.multivariate.lms-svar`|S|HOPC|Estimate a Lanne-Meitz-Saikkonen non-Gaussian ML structural VAR|
|`estimate.multivariate.lp`|S|HOPC|Estimate Jordà (2005) Local Projections for a target shock variable|
|`estimate.multivariate.lp-cholesky`|S|HC|Estimate Local Projections for all Cholesky-orthogonalized VAR shocks|
|`estimate.multivariate.lp-gmm`|S|HC|Estimate horizon-by-horizon Local Projections by GMM|
|`estimate.multivariate.lp-iv`|S|HOPC|Estimate Instrumental-Variables Local Projections (LP-IV / 2SLS)|
|`estimate.multivariate.lp-multi`|S|HC|Estimate Local Projections across multiple specified shock variables|
|`estimate.multivariate.mfvar`|H|HOPC|Estimate a mixed-frequency Bayesian VAR via Durbin-Koopman Gibbs sampling|
|`estimate.multivariate.nowcast-bridge`|S|HOPC|Estimate a Bridge Equation Nowcasting model linking monthly indicators to quarterly...|
|`estimate.multivariate.nowcast-bvar`|S|HOPC|Estimate a mixed-frequency Nowcasting Bayesian VAR|
|`estimate.multivariate.nowcast-dfm`|S|HOPC|Estimate a Bańbura-Modugno mixed-frequency Nowcasting DFM via Kalman EM|
|`estimate.multivariate.panel-qfm`|S|HOPC|Estimate a Panel Quantile Factor Model with interactive fixed effects|
|`estimate.multivariate.propensity-lp`|S|HOPC|Estimate inverse-propensity-weighted Local Projections|
|`estimate.multivariate.pvar`|S|HOPC|Estimate a dynamic Panel VAR by Arellano-Bond / Blundell-Bond GMM|
|`estimate.multivariate.pvar-feols`|S|HOPC|Estimate a Panel VAR by fixed-effects within-group OLS|
|`estimate.multivariate.qfavar`|S|HOPC|Estimate a Quantile Factor-Augmented VAR (two-step or Variational Bayes)|
|`estimate.multivariate.qfm`|S|HOPC|Estimate a Quantile Factor Model (single tau or multi-quantile QuantileFactorGrid)|
|`estimate.multivariate.qvar`|S|HOPC|Estimate a Quantile VAR(p) across conditional quantile levels|
|`estimate.multivariate.smooth-lp`|S|HOPC|Estimate B-spline smoothed Local Projections (Barnichon & Brownlees 2019)|
|`estimate.multivariate.state-lp`|S|HOPC|Estimate state-dependent smooth-transition Local Projections|
|`estimate.multivariate.structural-dfm`|S|HOPC|Estimate a Structural Dynamic Factor Model (FGLR / FHLZ) with structural identifica...|
|`estimate.multivariate.structural-lp`|S|HOPC|Estimate structural Local Projections with VAR-identified shocks|
|`estimate.multivariate.sv-svar`|S|HOPC|Estimate a Bertsche-Braun stochastic-volatility structural VAR via KSC EM|
|`estimate.multivariate.svar`|S|HOPC|Estimate an Amisano-Giannini A/B/AB structural VAR by maximum likelihood|
|`estimate.multivariate.svarma`|S|HOPC|Estimate a non-Gaussian structural VARMA(p, q) model|
|`estimate.multivariate.tv-gdfm`|S|HOPC|Estimate a locally stationary Time-Varying Generalized Dynamic Factor Model|
|`estimate.multivariate.tvpvar`|H|HOPC|Estimate a Primiceri time-varying parameter VAR with stochastic volatility|
|`estimate.multivariate.var`|S|HOPC|Estimate a frequentist reduced-form VAR(p) model by OLS. Uses ML residual covarianc...|
|`estimate.multivariate.vecm`|S|HOPC|Estimate a Vector Error Correction Model (VECM) by Johansen ML or Engle-Granger|
|`fevd`|S|HOPC|Compute standard or Pesaran-Shin generalized forecast error variance decomposition...|
|`forecast.combine`|S|HOC|Combine competing forecast paths via Equal, Bates-Granger, or Granger-Ramanathan we...|
|`forecast.conditional`|S|HOPC|Compute Waggoner-Zha conditional forecasts given hard or soft JSON target paths|
|`forecast.evaluate`|S|HOC|Evaluate point forecast accuracy (RMSE, MAE, MAPE, sMAPE, Theil U, Mincer-Zarnowitz...|
|`forecast.gar`|S|HOPC|Compute Adrian-Boyarchenko-Giannone Growth-at-Risk predictive quantiles and skewed-...|
|`forecast.run`|S|HOPC|Compute multi-step unconditional forecasts with uncertainty bands for any supported...|
|`hd`|S|HOPC|Compute historical shock decomposition for any supported VAR, BVAR, VECM, FAVAR, or...|
|`identify.arias`|S|HOPC|Identify structural VAR via Arias-Rubio-Ramírez-Waggoner zero + sign importance sam...|
|`identify.arias-bayesian`|S|HOPC|Identify a Bayesian VAR posterior via Arias-Rubio-Ramírez-Waggoner importance sampling|
|`identify.cholesky`|S|HC|Identify structural shocks via recursive lower-triangular Cholesky decomposition (r...|
|`identify.cvm`|S|HOPC|Identify structural VAR by minimizing Cramér-von Mises independence distance|
|`identify.dcov`|S|HOPC|Identify structural VAR by minimizing Matteson-Tsay distance covariance across shocks|
|`identify.external-volatility`|S|HOPC|Identify structural VAR via Rigobon external volatility regime indicator|
|`identify.fastica`|S|HOPC|Identify structural VAR shocks via FastICA independent component analysis|
|`identify.garch`|S|HOPC|Identify structural VAR via Normandin-Phaneuf GARCH volatility heteroskedasticity|
|`identify.gmm-moments`|S|HOPC|Identify structural VAR via higher-order coskewness/cokurtosis moment GMM|
|`identify.hsic`|S|HOPC|Identify structural VAR by minimizing Hilbert-Schmidt Independence Criterion (HSIC)|
|`identify.jade`|S|HOPC|Identify structural VAR via JADE joint diagonalization of fourth-order cumulants|
|`identify.lewis-tvv`|S|HOPC|Identify structural VAR via Lewis (2021) time-varying volatility autocovariance GMM|
|`identify.long-run`|S|HC|Identify structural shocks via Blanchard-Quah long-run restrictions (returns Q/B0 r...|
|`identify.markov-switching`|S|HOPC|Identify structural VAR via Lanne-Lütkepohl-Maciejowska Markov-switching volatility...|
|`identify.max-share`|S|HOPC|Identify structural shock(s) maximizing target FEVD share over horizons or frequenc...|
|`identify.mixture-normal`|S|HOPC|Identify structural VAR via mixture-of-normals non-Gaussian maximum likelihood|
|`identify.narrative`|S|HOPC|Identify structural VAR via Antolín-Díaz & Rubio-Ramírez narrative + sign/zero rest...|
|`identify.nongaussian-ml`|S|HOPC|Identify structural VAR via non-Gaussian maximum likelihood with selectable shock d...|
|`identify.pml`|S|HOPC|Identify structural VAR via Gouriéroux-Monfort-Renne pseudo-maximum likelihood (Pea...|
|`identify.proxy`|S|HOPC|Identify structural shocks via Mertens-Ravn / Stock-Watson external instruments (Pr...|
|`identify.robust-bayes`|S|HOPC|Compute Giacomini-Kitagawa prior-robust Bayesian identified-set bounds for a BVAR p...|
|`identify.sign`|S|HOPC|Identify structural VAR via Haar random rotations satisfying JSON sign restrictions|
|`identify.skew-normal`|S|HOPC|Identify structural VAR via Azzalini skew-normal maximum likelihood|
|`identify.smooth-transition`|S|HOPC|Identify structural VAR via Lütkepohl-Netšunajev smooth-transition heteroskedasticity|
|`identify.sobi`|S|HOPC|Identify structural VAR via SOBI second-order blind identification across lags|
|`identify.student-t`|S|HOPC|Identify structural VAR via Student-t non-Gaussian maximum likelihood|
|`identify.svec`|S|HOPC|Identify permanent and transitory shocks in a VECM (Structural VEC / KPSW)|
|`identify.uhlig`|S|HOPC|Identify structural VAR via Mountford-Uhlig penalty-function optimization|
|`irf`|S|HOPC|Compute structural or reduced-form impulse response functions for any supported mod...|
|`nowcast.news`|S|HOPC|Decompose nowcast revisions between two data vintages into data-release news contri...|
|`nowcast.run`|S|HOPC|Compute current-quarter nowcast from a NowcastDFM, NowcastBVAR, NowcastBridge, or G...|
|`predict`|S|H|Compute in-sample fitted values or out-of-sample predictions from any estimated mod...|
|`residuals`|S|H|Extract model residuals from any estimated model handle|
|`select.dynamic-factors`|F|HC|Jointly select Dynamic Factor Model factor count r and lag order p via AIC/BIC|
|`select.factors`|F|HPC|Select optimal number of static factors via Bai-Ng IC, Ahn-Horenstein ER/GR, or Ona...|
|`select.gdfm-factors`|F|HPC|Select dynamic factor count q for a GDFM via Hallin-Liška, Onatski, Bai-Ng, or Amen...|
|`select.lag-order`|F|HC|Select optimal VAR lag order p via AIC, BIC, or HQIC|
|`select.pvar-lags`|F|HC|Select optimal Panel VAR lag order via Andrews-Lu MMSC-BIC/AIC/HQIC|
|`select.qfm-factors`|F|HPC|Select number of quantile factors at quantile tau via rank-minimization and IC1-IC3|
|`select.vecm-rank`|F|HC|Select VECM cointegrating rank via sequential Johansen trace or max-eigenvalue test|

## regression

Bit `0x0020` | 45 ops | `frdc schema --pillar regression` | [MEMs regression](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/regression/)

|Op ID|Cost|Flags|Summary|
|:---|:---|:---|:---|
|`estimate.regression.3sls`|S|OPC|Estimate simultaneous equations via Three-Stage Least Squares (3SLS)|
|`estimate.regression.did`|S|OPC|Estimate staggered Difference-in-Differences (TWFE, CS, SA, BJS, dCDH)|
|`estimate.regression.did-event-study`|S|OPC|Estimate dynamic DiD event-study local-projection regressions|
|`estimate.regression.did-lp`|S|OPC|Estimate Local Projections Difference-in-Differences (LP-DiD)|
|`estimate.regression.elastic-net`|S|OPC|Estimate elastic-net penalized regression|
|`estimate.regression.gmm`|S|OPC|Estimate Generalized Method of Moments (1-step, 2-step, iterated, CUE)|
|`estimate.regression.heckman`|S|OPC|Estimate Heckman sample-selection model (two-step or MLE)|
|`estimate.regression.iv`|F|OPC|Estimate instrumental-variables regression (2SLS, LIML, Fuller, k-class)|
|`estimate.regression.kde`|S|OPC|Estimate univariate nonparametric kernel density (KDE)|
|`estimate.regression.kernel-reg`|S|OPC|Estimate nonparametric kernel regression (NW, local linear, local polynomial)|
|`estimate.regression.lanne-luoto-gmm`|S|HOPC|Estimate Lanne-Luoto non-Gaussian SVAR by higher-order moment GMM|
|`estimate.regression.lasso`|S|OPC|Estimate L1-penalized LASSO regression|
|`estimate.regression.logit`|F|OPC|Estimate binary logistic regression via MLE|
|`estimate.regression.lowess`|S|OPC|Estimate Cleveland locally weighted scatterplot smoothing (LOWESS)|
|`estimate.regression.mlogit`|S|OPC|Estimate multinomial logistic regression via MLE|
|`estimate.regression.negbin`|S|OPC|Estimate Negative-Binomial-2 count-data regression|
|`estimate.regression.ologit`|S|OPC|Estimate ordered logistic regression via MLE|
|`estimate.regression.oprobit`|S|OPC|Estimate ordered probit regression via MLE|
|`estimate.regression.panel-iv`|S|OPC|Estimate panel instrumental-variables regression (FE-IV, RE-IV, FD-IV, Hausman-Taylor)|
|`estimate.regression.panel-logit`|S|OPC|Estimate panel binary logit (pooled, conditional FE, RE, Mundlak CRE)|
|`estimate.regression.panel-probit`|S|OPC|Estimate panel binary probit (pooled, RE, Mundlak CRE)|
|`estimate.regression.panel-reg`|S|OPC|Estimate linear panel regression (FE, RE, FD, Between, CRE, Arellano-Bond, Blundell...|
|`estimate.regression.poisson`|S|OPC|Estimate Poisson count-data regression|
|`estimate.regression.probit`|F|OPC|Estimate binary probit regression via MLE|
|`estimate.regression.propensity-score`|S|C|Estimate treatment propensity scores via logit or probit|
|`estimate.regression.qreg`|S|OPC|Estimate linear quantile regression at one or multiple quantiles|
|`estimate.regression.rdd`|S|OPC|Estimate sharp or fuzzy Regression Discontinuity Design|
|`estimate.regression.reg`|F|OPC|Estimate OLS/WLS regression with classical, HC0-HC3, clustered, or Conley SEs|
|`estimate.regression.ri-logit`|S|OPC|Estimate Matejka-McKay rationally inattentive discrete-choice logit model|
|`estimate.regression.ridge`|S|OPC|Estimate L2-penalized ridge regression|
|`estimate.regression.robust`|S|OPC|Estimate Huber or Tukey bisquare M/MM robust regression|
|`estimate.regression.smm`|S|OPC|Estimate Simulated Method of Moments (SMM) with common random numbers|
|`estimate.regression.sur`|S|OPC|Estimate Zellner Seemingly Unrelated Regressions (SUR)|
|`estimate.regression.tobit`|S|OPC|Estimate censored Tobit regression via MLE|
|`estimate.regression.truncreg`|S|OPC|Estimate truncated-normal regression (Hausman-Wise)|
|`regression.bacon`|S|OP|Compute Goodman-Bacon (2021) decomposition of staggered TWFE DiD weights|
|`regression.honest-did`|S|HOP|Compute Rambachan-Roth HonestDiD robust confidence sets for parallel-trends violations|
|`regression.influence`|S|HOP|Compute Belsley-Kuh-Welsch leverage, studentized residuals, DFFITS, Cook's D, and D...|
|`regression.irr`|S|HO|Compute count-model Incidence Rate Ratios (IRR) with delta-method CIs|
|`regression.marginal-effects`|S|HOP|Compute average/mean/representative marginal effects with delta-method SEs|
|`regression.odds-ratio`|S|HO|Compute logit odds ratios with delta-method standard errors and CIs|
|`regression.vif`|S|H|Compute Variance Inflation Factors (VIF) for multicollinearity diagnostics|
|`select.gmm-mmsc`|F|HC|Compute Andrews-Lu Moment and Model Selection Criteria (MMSC-AIC/BIC/HQIC) for PVAR|
|`select.gmm-moments`|F|HOPC|Select informative non-Gaussian SVAR GMM moment conditions (MSC/RMSC)|
|`select.variables`|F|OPC|Perform forward, backward, stepwise, best-subset, or Hendry GETS variable selection|

## teststat

Bit `0x0040` | 111 ops | `frdc schema --pillar teststat` | [MEMs teststat](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/teststat/)

|Op ID|Cost|Flags|Summary|
|:---|:---|:---|:---|
|`test.adf`|F|OPC|Augmented Dickey-Fuller (ADF) unit-root test (Cheung-Lai 1995 finite-sample lag-adj...|
|`test.adf-2break`|F|OPC|Two-break endogenous unit-root test (Narayan-Popp / Lumsdaine-Papell)|
|`test.alpha-restriction`|F|HOPC|Johansen LR test of linear alpha restrictions|
|`test.anderson-rubin`|F|HOPC|Anderson-Rubin weak-instrument-robust test|
|`test.andrews`|F|OPC|Andrews / Andrews-Ploberger unknown-date structural-break test|
|`test.anova`|F|OPC|One-way classical or Welch ANOVA|
|`test.arch-lm`|F|HOC|Engle (1982) ARCH-LM conditional heteroskedasticity test|
|`test.arellano-bond-ar`|F|HOPC|Arellano-Bond AR(1)/AR(2) test on dynamic panel or PVARModel residuals|
|`test.bai-perron`|F|OPC|Bai-Perron multiple structural-change detection and estimation|
|`test.bartlett-white-noise`|F|HOPC|Bartlett cumulative periodogram white-noise test|
|`test.bds`|F|HOPC|BDS test for i.i.d. and nonlinear dependence|
|`test.beta-restriction`|F|HOPC|Johansen LR test of linear beta restrictions|
|`test.bounds`|F|HOPC|Pesaran-Shin-Smith (2001) ARDL bounds test for level cointegration|
|`test.box-pierce`|F|HOPC|Box-Pierce portmanteau serial correlation test|
|`test.brant`|F|HOPC|Brant parallel-lines test for OrderedLogitModel|
|`test.breitung`|F|OPC|Breitung (2000) pooled panel unit-root test|
|`test.breusch-godfrey`|F|HOPC|Breusch-Godfrey LM serial correlation test|
|`test.breusch-pagan`|F|HOPC|Breusch-Pagan / Koenker heteroskedasticity test|
|`test.breusch-pagan-lm`|F|HOPC|Breusch-Pagan LM test for random effects|
|`test.chow`|F|HOPC|Chow (1960) known-breakpoint or predictive-failure structural stability test|
|`test.clark-west`|F|OPC|Clark-West (2007) nested-model forecast accuracy test|
|`test.cor`|F|OPC|Pearson, Spearman, or Kendall correlation test|
|`test.cusum`|F|HOPC|Brown-Durbin-Evans CUSUM recursive-residual parameter stability test|
|`test.cusumsq`|F|HOPC|Brown-Durbin-Evans CUSUM-of-Squares variance stability test|
|`test.dfgls`|F|OPC|Elliott-Rothenberg-Stock DF-GLS unit-root test|
|`test.dh-causality`|F|OPC|Dumitrescu-Hurlin (2012) panel Granger non-causality test|
|`test.diebold-mariano`|F|OPC|Diebold-Mariano / HLN equal predictive accuracy test|
|`test.dispersion`|F|HOPC|Cameron-Trivedi overdispersion test for PoissonModel|
|`test.doornik-hansen`|F|HOPC|Doornik-Hansen multivariate normality test|
|`test.durbin-watson`|F|HOPC|Durbin-Watson first-order autocorrelation test|
|`test.encompassing`|F|OPC|Chong-Hendry / HLN forecast encompassing test|
|`test.engle-granger`|F|OPC|Engle-Granger two-step residual-based cointegration test|
|`test.equality`|F|OPC|Unified group location and variance equality tests|
|`test.ers`|F|OPC|Elliott-Rothenberg-Stock feasible point-optimal P_T unit-root test|
|`test.factor-break`|F|HOPC|Test for structural breaks in factor model loadings|
|`test.fisher-johansen`|F|OPC|Maddala-Wu Fisher-Johansen panel cointegration test|
|`test.fisher-panel`|F|OPC|Maddala-Wu / Choi Fisher panel unit-root test|
|`test.fixed-effects`|F|HOPC|F-test for panel entity fixed effects|
|`test.fourier-adf`|F|OPC|Enders-Lee Fourier-ADF unit-root test for smooth nonlinear breaks|
|`test.fourier-kpss`|F|OPC|Becker-Enders-Lee Fourier-KPSS stationarity test|
|`test.fundamentalness`|F|HOPC|Higher-order moment test of structural shock fundamentalness|
|`test.gaussian-vs-nongaussian`|F|HOPC|LR test of Gaussian vs non-Gaussian SVAR shocks|
|`test.glejser`|F|HOPC|Glejser absolute-residual heteroskedasticity test|
|`test.gph`|F|OPC|Geweke-Porter-Hudak (GPH) log-periodogram long-memory test|
|`test.granger`|F|HOPC|Pairwise or block Granger non-causality test (VAR/VECM)|
|`test.granger-all`|F|HC|All pairwise Granger non-causality tests for VARModel|
|`test.gregory-hansen`|F|OPC|Gregory-Hansen cointegration test allowing an endogenous regime shift|
|`test.gsadf`|F|OPC|Phillips-Shi-Yu (2015) generalized sup-ADF (GSADF) bubble test|
|`test.hadri`|F|OPC|Hadri (2000) LM panel stationarity test|
|`test.hansen-instability`|F|HOPC|Hansen (1992) L_c cointegrating parameter instability test|
|`test.hansen-j`|F|HOPC|Hansen J-test for overidentifying restrictions (GMM/SMM/PVAR)|
|`test.hansen-linearity`|F|OPC|Hansen sup-LM bootstrap threshold linearity test|
|`test.harvey`|F|HOPC|Harvey multiplicative heteroskedasticity test|
|`test.hausman`|F|HOPC|Hausman specification test (FE vs RE, or PMG vs MG)|
|`test.hausman-iia`|F|HOPC|Hausman-McFadden IIA test for multinomial logit|
|`test.hegy`|F|OPC|HEGY seasonal unit-root test for quarterly or monthly series|
|`test.henze-zirkler`|F|HOPC|Henze-Zirkler multivariate normality test|
|`test.ips`|F|OPC|Im-Pesaran-Shin (2003) heterogeneous panel unit-root test|
|`test.jarque-bera`|F|HOPC|Multivariate or componentwise Jarque-Bera normality test|
|`test.johansen`|F|OPC|Johansen trace and maximum-eigenvalue cointegration rank test|
|`test.kao`|F|OPC|Kao (1999) homogeneous panel cointegration test|
|`test.kpss`|F|OPC|KPSS stationarity test (H0: stationary)|
|`test.ljung-box`|F|HOPC|Ljung-Box Q serial correlation test|
|`test.ljung-box-squared`|F|HOC|McLeod-Li Ljung-Box test on squared series/residuals|
|`test.llc`|F|OPC|Levin-Lin-Chu (2002) panel unit-root test|
|`test.lm`|F|HOPC|Lagrange-multiplier (Rao score) test for nested models|
|`test.lm-unitroot`|F|OPC|Schmidt-Phillips / Lee-Strazicich LM unit-root test with 0-2 breaks|
|`test.local-whittle`|F|OPC|Robinson (1995) semiparametric local Whittle long-memory test|
|`test.lr`|F|HOPC|Likelihood-ratio (LR) test for nested models|
|`test.mardia`|F|HOPC|Mardia multivariate skewness and kurtosis test|
|`test.mcar`|F|HOC|Run Little's (1988) EM chi-squared test for Missing Completely at Random (MCAR)|
|`test.mincer-zarnowitz`|F|OPC|Mincer-Zarnowitz forecast unbiasedness test|
|`test.modified-wald`|F|HOPC|Modified Wald groupwise heteroskedasticity test|
|`test.moon-perron`|F|OPC|Moon-Perron (2004) factor-defactored panel unit-root test|
|`test.negative-weights`|F|OPC|de Chaisemartin-D'Haultfoeuille TWFE negative-weights diagnostic|
|`test.ng-perron`|F|OPC|Ng-Perron GLS-detrended M-class unit-root test suite|
|`test.normality-summary`|F|HOPC|Full 7-test multivariate normality battery|
|`test.nyblom`|F|HOPC|Nyblom (1989) score-based parameter constancy test for volatility models|
|`test.overidentification`|F|HOPC|Overidentification test for structural SVAR/SVEC models|
|`test.panel-unit-root-summary`|F|OPC|Comprehensive 1st- and 2nd-generation panel unit-root battery|
|`test.panic`|F|OPC|Bai-Ng (2004) PANIC panel unit-root test|
|`test.park-added`|F|HOPC|Park (1990/1992) variable-addition test of the cointegration null|
|`test.pedroni`|F|OPC|Pedroni (1999, 2004) 7-statistic panel cointegration test|
|`test.pesaran-cd`|F|HOPC|Pesaran (2004) cross-sectional dependence test|
|`test.pesaran-cips`|F|OPC|Pesaran (2007) CIPS panel unit-root test|
|`test.phillips-ouliaris`|F|OPC|Phillips-Ouliaris (1990) Z_t / Z_alpha residual cointegration test|
|`test.pp`|F|OPC|Phillips-Perron (PP) nonparametric unit-root test (Cheung-Lai 1995 0-lag CVs; MacKi...|
|`test.pretrend`|F|HOPC|Joint pre-treatment parallel-trends test for DiD / LP-DiD|
|`test.qfm-loading-constancy`|F|HOPC|Bootstrap test of quantile-factor loading constancy across quantiles|
|`test.qfm-spanning`|F|HOPC|Test whether quantile factors are spanned by PCA factors|
|`test.reset`|F|HOPC|Ramsey RESET functional-form misspecification test|
|`test.sadf`|F|OPC|Phillips-Wu-Yu (2011) supremum ADF (SADF) explosive-bubble test|
|`test.sargan`|F|HC|Sargan-Hansen J-test for overidentifying IV restrictions|
|`test.shock-gaussianity`|F|HOPC|Test recovered SVAR shocks for non-Gaussianity|
|`test.shock-independence`|F|HOPC|Portmanteau and distance-covariance shock independence test|
|`test.sign-bias`|F|HOPC|Engle-Ng sign and size bias asymmetry test|
|`test.star-linearity`|F|OPC|Luukkonen-Saikkonen-Terasvirta STAR linearity test|
|`test.stationarity-summary`|F|HOPC|Check VAR companion-matrix eigenvalues and dynamic stability|
|`test.sufficient-information`|F|HOPC|Forni-Gambetti (2014) sufficient-information test|
|`test.svar-hypothesis`|F|HOPC|Structural hypothesis test on non-Gaussian SVAR models|
|`test.symmetry`|F|HOPC|Long-run and short-run asymmetry Wald tests for NARDLModel|
|`test.t`|F|OPC|Student's one-sample, paired, or two-sample t-test|
|`test.unit-root-summary`|F|C|Run a combined unit-root test battery and synthesize a stationarity conclusion (ADF...|
|`test.variance-ratio`|F|OPC|Lo-MacKinlay / Wright variance-ratio random-walk test|
|`test.wald-mi`|F|HOC|Run Li-Raghunathan-Rubin (1991) pooled multivariate Wald D1 test on a MIPooledModel|
|`test.weak-exogeneity`|F|HOPC|Johansen LR test of weak exogeneity|
|`test.weak-instruments`|F|HC|Staiger-Stock rule-of-thumb weak-instrument F diagnostic (default threshold 10.0; n...|
|`test.westerlund`|F|OPC|Westerlund (2007) ECM panel cointegration test|
|`test.white`|F|HOPC|White general heteroskedasticity test|
|`test.wooldridge-ar`|F|HOPC|Wooldridge (2002) panel serial correlation test|
|`test.za`|F|OPC|Zivot-Andrews endogenous one-break unit-root test|

## structural

Bit `0x0080` | 38 ops | `frdc schema --pillar structural` | [MEMs structural](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/structural/)

|Op ID|Cost|Flags|Summary|
|:---|:---|:---|:---|
|`structural.abcd`|S|HOPC|Extract ABCD state-space representation and test invertibility, shock recoverabilit...|
|`structural.asset-pricing`|S|HOC|Compute annualized asset-pricing moments, Hansen-Jagannathan bound, and real/nomina...|
|`structural.autocovariance`|S|HC|Compute exact theoretical MA(infinity) population autocovariances from a StickyInfo...|
|`structural.build`|S|O|Build a structural Economy, ObservationModel, or PriorSpec from zero-eval .jl DSL o...|
|`structural.compile`|S|HC|Compile an Economy handle through the IR pass pipeline and return a structural summ...|
|`structural.debt-laffer`|S|HOC|Evaluate the sovereign debt-issuance Laffer curve and peak revenue across the debt...|
|`structural.default-event-study`|S|HOC|Compute averaged macroeconomic and spread trajectories around simulated sovereign d...|
|`structural.determinacy`|F|HC|Check Blanchard-Kahn / Sims determinacy status and human-readable verdict label on...|
|`structural.estimate`|H|HOPC|Estimate a structural Economy via MLE, RWMH, HMC, NUTS, SMC, SMC2, DSGE-VAR, IRF-ma...|
|`structural.ha-diagnostics`|S|HPC|Run heterogeneous-agent and SAM diagnostics (grid, euler, htm, dist-irf, ineq-irf,...|
|`structural.identification`|S|HPC|Run Iskrev (2010) local-identification rank diagnostics or search for invertible ob...|
|`structural.information`|S|HOPC|Attach rational-inattention/dispersed-information structures, inspect Shannon capac...|
|`structural.likelihood`|S|HC|Evaluate structural DSGE log-likelihoods and exact Kalman gradients across linear,...|
|`structural.observe`|S|OC|Build a declarative ObservationModel from @observe .jl DSL, JSON specification, or...|
|`structural.occbin`|S|HOPC|Solve piecewise-linear occasionally binding constraint (OccBin) transitions or IRFs|
|`structural.policy.causal-effects`|S|HOPC|Construct PolicyCausalEffects from 15+ empirical (VAR/BVAR/SVAR/LP/VECM/TVPVAR/SVAR...|
|`structural.policy.counterfactual-rule`|S|HOPC|Compute McKay-Wolf (:news) or Sims-Zha (:surprise) rule counterfactuals, forecasts,...|
|`structural.policy.lucas-wedge`|S|HOPC|Decompose a policy-rule counterfactual into Sims-Zha :surprise and McKay-Wolf :news...|
|`structural.policy.model-average`|S|HOPC|Pool a bank of structural PolicyCausalEffects across models or audit DSGE vs popula...|
|`structural.policy.modesty`|S|HOPC|Run the Leeper-Zha (2003) modesty diagnostic (ModestyDiagnostic) against forecast-e...|
|`structural.policy.news-matrix`|S|HOPC|Assemble a square McKay-Wolf policy news matrix (PolicyCausalEffects) from DSGE, pe...|
|`structural.policy.opp`|S|HOPC|Compute Barnichon-Mesters Optimal Policy Perturbations (unconstrained, ZLB-constrai...|
|`structural.policy.optimal`|S|HOPC|Compute optimal policy paths (MEM.optimal_policy) or implied optimal targeting rule...|
|`structural.policy.spanning`|S|HOPC|Compare empirical vs square full-model counterfactuals to quantify causal-menu span...|
|`structural.posterior-summary`|S|HPC|Inspect Bayesian DSGE posterior summaries, MCMC diagnostics, prior-posterior tables...|
|`structural.predictive`|S|HPC|Run prior predictive simulation, posterior predictive path fans, or Gelman-Meng-Ste...|
|`structural.preset`|F|OC|Instantiate any of the 48 structural presets and blocks (33 full models + 15 compos...|
|`structural.priors`|S|OC|Build a structural PriorSpec or JointPrior from @priors .jl DSL or declarative JSON|
|`structural.simulate`|S|HOPC|Simulate stochastic time series from a solved structural model with deterministic R...|
|`structural.smoother`|S|HOPC|Run the Durbin-Koopman Rauch-Tung-Striebel Kalman state and shock smoother on a lin...|
|`structural.solve`|S|HOC|Solve a structural Economy using perturbation (1-3), Klein, Gensys, SSJ, Reiter, KS...|
|`structural.sovereign-moments`|S|HOC|Simulate ergodic sovereign business-cycle, default-frequency, and bond-spread moments|
|`structural.ssj-jacobian`|S|HC|Compute sequence-space Jacobians (H_U, H_Z) and linear GE impulse operator G_U for...|
|`structural.steady-state`|F|HOC|Compute the deterministic or stationary steady state of a structural Economy handle|
|`structural.sticky-truncate`|S|HOC|Lower a sticky-information Economy to a finite cohort-truncation rational-expectati...|
|`structural.stochastic-steady-state`|S|HOC|Compute the stochastic (risky) steady state and precautionary shifts for a perturba...|
|`structural.transition`|S|HOPC|Compute a deterministic perfect-foresight, MIT-shock, or SSJ transition path for a...|
|`structural.update-params`|S|HOC|Update parameter values on a structural Economy handle cleanly without mutating the...|

## io

Bit `0x0100` | 24 ops | `frdc schema --pillar io` | [MEMs io](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/io/)

|Op ID|Cost|Flags|Summary|
|:---|:---|:---|:---|
|`io.aggregate`|F|HOPC|Aggregate an IOData or MRIO table across regions and/or sector types|
|`io.balance`|F|HOPC|Rebalance intermediate flows in an IOData table via RAS or sign-preserving GRAS|
|`io.bf.domar`|F|HC|Compute Hulten/Domar weights on IOData or cost-based and revenue-based Domar weight...|
|`io.bf.equilibrium`|F|HOPC|Solve exact nonlinear nested-CES Baqaee-Farhi general equilibrium under productivit...|
|`io.bf.hulten`|F|HOPC|Compute Baqaee-Farhi (2019) Hulten first-order weights, second-order macro Hessian,...|
|`io.bf.misallocation`|F|HOPC|Compute Baqaee-Farhi (2020) Proposition 5 Harberger distance to frontier and markup...|
|`io.bf.network`|F|HOPC|Calibrate a Baqaee-Farhi nested-CES ProductionNetwork from an IOData table|
|`io.bf.shock`|F|HOPC|Sweep a sectoral productivity shock grid comparing exact nonlinear dlogY, Hulten fi...|
|`io.bf.wedge-decomp`|F|HOPC|Compute Baqaee-Farhi (2020) Theorem 1 technology vs allocative efficiency decomposi...|
|`io.build`|F|OPC|Construct a balanced IOData handle from intermediate flows Z, final demand Y, and v...|
|`io.direct-coefficients`|F|HC|Extract direct technical coefficients A = Z x_hat^(-1) or allocation coefficients B...|
|`io.export-decomp`|F|HOPC|Compute Koopman-Wang-Wei (2014) value-added export decomposition (DVA, RDV, FVA, PD...|
|`io.footprint`|F|HOPC|Compute consumption-based environmental or satellite footprints by sector or by MRI...|
|`io.ghosh`|F|HOPC|Compute supply-driven Ghosh allocation coefficients B and inverse G = (I - B)^(-1)|
|`io.hypothetical-extraction`|F|HOPC|Measure output loss from complete, backward, forward, or partial hypothetical secto...|
|`io.impact`|F|HOPC|Compute open, household-closed, or mixed-model production/VA/employment impacts of...|
|`io.key-sectors`|F|HC|Classify sectors into Rasmussen linkage quadrants (key, backward, forward, weak)|
|`io.leontief`|F|HOPC|Compute demand-driven Leontief technical coefficients A and inverse L = (I - A)^(-1)|
|`io.linkages`|F|HOPC|Compute backward/forward linkages, Rasmussen dispersion indices (Ui, Uj), and secto...|
|`io.multipliers`|F|HOPC|Compute Type I (open) or Type II (household-closed) output, income, or employment m...|
|`io.network-stats`|F|HOPC|Compute Domar weights, Herfindahl concentration, APL, degree structure, and upstrea...|
|`io.price-model`|F|HOPC|Compute sectoral price pass-through from primary value-added or production-tax cost...|
|`io.sda`|F|HOPC|Perform two-polar additive or multiplicative Structural Decomposition Analysis betw...|
|`io.vertical-spec`|F|HOPC|Compute Hummels-Ishii-Yi / KWW vertical specialization (VS, VS1, domestic content)...|

## reporting

Bit `0x0200` | 2 ops | `frdc schema --pillar reporting` | [MEMs reporting](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/reporting/)

|Op ID|Cost|Flags|Summary|
|:---|:---|:---|:---|
|`report`|F|H|Render a formatted text, LaTeX, or HTML report for any model or result handle|
|`report.refs`|F|H|Emit bibliographic citations for a model handle or econometric method key|

## plotting

Bit `0x0400` | 1 ops | `frdc schema --pillar plotting` | [MEMs plotting](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/plotting/)

|Op ID|Cost|Flags|Summary|
|:---|:---|:---|:---|
|`plot`|S|HP|Render headless SVG, PNG, PDF, or interactive HTML plots for any plottable handle|

## control

Bit `0x0800` | 18 ops | `frdc schema --pillar control`

|Op ID|Cost|Flags|Summary|
|:---|:---|:---|:---|
|`cache.clear`|F|-|Evict all entries from the content-addressed handle cache|
|`cache.stats`|F|-|Report content-addressed handle cache utilization, hits, misses, and evictions|
|`daemon.restart`|F|-|Stop any running daemon instance and start a fresh resident engine|
|`daemon.start`|F|-|Start the concurrent resident engine daemon listening on the IPC socket|
|`daemon.status`|F|-|Ping the resident engine daemon and report liveness and pool stats|
|`daemon.stop`|F|-|Request graceful shutdown of the resident engine daemon|
|`job.cancel`|F|-|Cancel a queued or running Overwatch async job cooperatively|
|`job.list`|F|-|List active and recent Overwatch async jobs with optional status and agent filters|
|`job.result`|F|-|Retrieve the stored terminal result envelope for a completed async job|
|`job.status`|F|-|Query live status and timing metadata for a detached Overwatch async job|
|`job.submit`|F|-|Submit a detached async job to Overwatch and return its job ID immediately|
|`job.wait`|F|-|Park event-driven until one (--any) or all (--all) async jobs reach a terminal state|
|`run`|H|-|Execute a declarative multi-step JSON DAG pipeline with zero-copy arena sharing|
|`schema`|F|-|Progressive 3-depth Draft 2020-12 JSON Schema discovery and operation search|
|`serve`|F|-|Start the concurrent multiplexed JSON-RPC 2.0 MCP server|
|`skill.install`|F|-|Install the offline 5-file Friedman-cli Agent Skill bundle to a target or agent dir...|
|`skill.print`|F|C|Print an embedded Friedman-cli Agent Skill Markdown file offline|
|`sweep`|H|H|Run native multi-point parameter sweeps with CompiledEconomy IR caching, homotopy c...|
