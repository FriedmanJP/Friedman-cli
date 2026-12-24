---
page_id: frdc_ref_presets_datasets
tier: core
pillars: [data, structural]
live_cmd: "frdc structural.preset --list && frdc data.example --list && frdc data.simulate --list && frdc data.truth --list"
mems_ref: "https://api.friedman.jp/MacroEconometricModels.jl/stable/api/structural/"
source_url: "https://api.friedman.jp/Friedman-cli/stable/reference/presets-and-datasets.md"
---

# Presets, Datasets & Structural Catalog

Auto-generated from live `Friedman` v2.1.0 / `MacroEconometricModels.jl` v2.2.0 (`docs/generate_reference.jl`). Covers **33** structural presets (**9** families), **15** blocks, **16** solvers, **10** estimators, **23** datasets, **36** DGPs, and **8** truth oracles.

## Structural Model Presets (33 Models, 9 Families)

Inspect live override kwargs via `frdc structural.preset --list`.

| Preset (`--name`) | Family | Summary |
| :--- | :--- | :--- |
| `afrouzi_yang_2021` | `ge_ri` | Afrouzi-Yang (2021) dynamic GE rational inattention Phillips curve economy |
| `arellano_2008` | `sovereign` | Arellano (2008) one-period sovereign default and bond-pricing economy |
| `bansal_yaron_2004` | `macro_finance` | Bansal-Yaron (2004) long-run risks Epstein-Zin asset-pricing economy |
| `basu_bundick_2017` | `macro_finance` | Basu-Bundick (2017) sticky-price NK DSGE with demand uncertainty |
| `bewley_banks` | `ha` | Heterogeneous intermediary economy (Jamilov-Monacelli) |
| `blanchard_olg` | `ct_olg` | Blanchard-Yaari perpetual-youth overlapping generations economy |
| `caldara_ez_rbc` | `macro_finance` | Caldara et al. (2012) recursive Epstein-Zin RBC economy |
| `cet_2016_sam` | `sam` | Christiano-Eichenbaum-Trabandt (2016) alternating-offer NK-SAM DSGE |
| `chatterjee_eyigungor_2012` | `sovereign` | Chatterjee-Eyigungor (2012) long-term sovereign default economy |
| `continuous_aiyagari` | `ct_olg` | Continuous-time Aiyagari HJB-KFE economy (Achdou et al. 2022) |
| `dcegm_retirement` | `ha` | Discrete-continuous retirement choice economy (Iskhakov et al. 2017) |
| `dmp_hagedorn_manovskii_2008` | `sam` | Hagedorn-Manovskii (2008) small-surplus DMP search-and-matching economy |
| `dmp_shimer_2005` | `sam` | Shimer (2005) baseline DMP search-and-matching labor-market economy |
| `hank_ri` | `ge_ri` | One-asset HANK economy with rationally inattentive households |
| `hank_sam_gkn` | `sam` | Gornemann-Kuester-Nakajima (2021) HANK-SAM economy with unemployment risk |
| `hatchondo_martinez_2009` | `sovereign` | Hatchondo-Martinez (2009) long-duration interpolated sovereign default economy |
| `huggett` | `ha` | Huggett (1993) pure-exchange incomplete-markets economy |
| `khan_thomas` | `ha` | Khan-Thomas (2008) lumpy investment heterogeneous-plant economy |
| `kmv_two_asset` | `ct_olg` | Kaplan-Moll-Violante (2018) continuous-time two-asset HANK economy |
| `krusell_smith` | `ha` | Krusell-Smith (1998) heterogeneous-agent RBC economy |
| `lifecycle_olg` | `ct_olg` | Finite-age life-cycle overlapping generations economy |
| `luo_2008` | `ri` | Luo (2008) permanent-income rational inattention consumption model |
| `mackowiak_wiederholt_2009` | `ri` | Mackowiak-Wiederholt (2009) rational inattention price-setting model |
| `mackowiak_wiederholt_2015` | `ge_ri` | Mackowiak-Wiederholt (2015) GE business-cycle rational inattention DSGE |
| `mankiw_reis_2002` | `sticky_info` | Mankiw-Reis (2002) Sticky-Information Phillips Curve economy |
| `mankiw_reis_2007` | `sticky_info` | Mankiw-Reis (2007) three-sector pervasive sticky-information DSGE |
| `one_asset_hank` | `ha` | One-asset heterogeneous-agent New Keynesian economy |
| `rudebusch_swanson_2012` | `macro_finance` | Rudebusch-Swanson (2012) sticky-price NK Epstein-Zin bond-pricing economy |
| `sims_2003` | `ri` | Sims (2003) linear-quadratic-Gaussian rational inattention model |
| `smets_wouters_2007` | `dsge` | Smets-Wouters (2007) medium-scale New Keynesian DSGE economy |
| `trabandt_2007` | `sticky_info` | Trabandt (2007) habit-augmented sticky-information NK DSGE |
| `two_asset_hank` | `ha` | Two-asset liquid/illiquid heterogeneous-agent New Keynesian economy |
| `woodford_2003` | `ge_ri` | Woodford (2003) exogenous dispersed-information beauty-contest economy |

## Modular Structural Blocks (15 Blocks)

In Mode B `.jl` DSL, qualify the 7 shared blocks as `Presets.<name>(...)`, and call the 8 SAM blocks bare as `<name>(...)` (not under `Presets.`).

| Block (`--name`) | DSL Namespace | Summary |
| :--- | :--- | :--- |
| `asset_market_block` | `Presets.asset_market_block` | Aggregate capital and optional labor market-clearing block |
| `bond_market_block` | `Presets.bond_market_block` | Pure-exchange risk-free bond market-clearing block |
| `cobb_douglas_firm_block` | `Presets.cobb_douglas_firm_block` | Competitive Cobb-Douglas production block |
| `credit_market_block` | `Presets.credit_market_block` | Aggregate bank credit market-clearing block |
| `kt_wage_clearing_block` | `Presets.kt_wage_clearing_block` | Hansen-Rogerson wage market-clearing block |
| `two_asset_firm_block` | `Presets.two_asset_firm_block` | Two-asset Cobb-Douglas firm and fiscal bond block |
| `two_asset_market_block` | `Presets.two_asset_market_block` | Simultaneous illiquid-capital and liquid-bond market-clearing block |
| `cet_alternating_offer_wage_block` | bare `cet_alternating_offer_wage_block` | CET (2016) alternating-offer wage-bargaining block |
| `cobb_douglas_matching_block` | bare `cobb_douglas_matching_block` | Cobb-Douglas labor-market matching-function block |
| `dmp_job_creation_block` | bare `dmp_job_creation_block` | DMP free-entry job-creation block with optional vacancy ZLB |
| `dmp_labor_flow_block` | bare `dmp_labor_flow_block` | DMP labor-flow and optional endogenous separation block |
| `drw_matching_block` | bare `drw_matching_block` | Den Haan-Ramey-Watson (2000) probability-bounded matching block |
| `gertler_trigari_wage_block` | bare `gertler_trigari_wage_block` | Gertler-Trigari (2009) staggered Nash wage-bargaining block |
| `hall_wage_norm_block` | bare `hall_wage_norm_block` | Hall (2005) sticky real-wage norm block |
| `nash_wage_block` | bare `nash_wage_block` | Continuous period-by-period Nash wage-bargaining block |

## Structural Solvers, Estimators & Likelihood Methods

| Operation & Flag | Normative CLI Values |
| :--- | :--- |
| `structural.solve --solver` (16) | `perturbation`, `egm`, `two_asset_egm`, `dcegm`, `howard_vfi`, `upwind_hjb`, `lifecycle_egm`, `ssj`, `reiter`, `krusell_smith`, `projection`, `pfi`, `vfi`, `rational_inattention`, `sticky_info`, `dispersed_info` |
| `structural.estimate --estimator` (10) | `mle`, `rwmh`, `hmc`, `nuts`, `smc`, `smc2`, `dsge-var`, `irf-matching`, `smm`, `analytical-gmm` |
| `structural.estimate --filter` (7) | `auto`, `kalman`, `inversion`, `qkf`, `ckf`, `bootstrap`, `tpf` |
| `structural.estimate --mutation` (3) | `rwmh`, `mala`, `hmc` |
| `structural.estimate --prefilter` (6) | `none`, `demean`, `first_diff`, `hp`, `hamilton`, `bk` |
| `structural.estimate --parallel` (3) | `auto`, `threads`, `distributed` |
| `structural.likelihood --method` (6) | `kalman-gradient`, `inversion`, `qkf`, `ckf`, `tpf`, `whittle` |

## Bundled Example Datasets (23 Datasets)

Pass `--data :<name>` on any estimation/test op (leading colon required), or `frdc data.example --dataset <name>` (no colon).

| Dataset | Kind | Description |
| :--- | :--- | :--- |
| `:bea_io` | `io` | US BEA 15-sector IO accounts (default 2022; supports --year 2017 or 2022) with BLS employment & EPA CO2. |
| `:bea_io_2017` | `io` | US BEA 15-sector IO accounts for 2017 with BLS employment & EPA CO2 satellites. |
| `:bea_io_2022` | `io` | US BEA 15-sector IO accounts for 2022 with BLS employment & EPA CO2 satellites. |
| `:ddcg` | `panel` | Acemoglu et al. (2019) Democracy-GDP panel (184 countries x 51 years). |
| `:denmark` | `timeseries` | Johansen & Juselius (1990) Danish money demand (55 obs x 5 vars). |
| `:frb_daily` | `timeseries` | Federal Reserve Board H.10 FX & H.15 Treasury yields (1,743 daily obs, 2019-2025). |
| `:fred_md` | `timeseries` | FRED-MD monthly macroeconomic database (114 vars x 804 months). |
| `:fred_qd` | `timeseries` | FRED-QD quarterly macroeconomic database (226 vars x 268 quarters). |
| `:gnp_hamilton` | `timeseries` | Hamilton (1989) US real GNP growth (135 quarterly obs). |
| `:grunfeld` | `panel` | Grunfeld (1958) investment panel (10 firms x 20 years). |
| `:head_start_rd` | `cross-section` | Ludwig & Miller (2007) Head Start RDD benchmark (639 counties x 10 vars). |
| `:mp_shocks` | `timeseries` | McKay & Wolf (2023) US monetary panel with policy shocks (240 obs x 8 vars). |
| `:mpdta` | `panel` | Callaway & Sant'Anna (2021) minimum-wage panel (500 counties x 5 years). |
| `:mroz` | `cross-section` | Mroz (1987) female labor-supply cross-section (753 obs x 22 vars). |
| `:nile` | `timeseries` | Annual flow of the river Nile at Aswan, 1871-1970 (100 obs). |
| `:nls_wages` | `panel` | BLS NLS Young Women wage panel (320 women x 6 waves, 10 vars, 1980-1988). |
| `:pwt` | `panel` | Penn World Table 10.01 OECD panel (38 countries x 74 years, 42 vars). |
| `:stackloss` | `cross-section` | Brownlee (1965) stack-loss plant data (21 obs x 4 vars). |
| `:us_counties` | `cross-section` | 2022 US county CBP/BEA/BLS spatial cross-section (238 counties x 9 vars). |
| `:us_nsa` | `timeseries` | US Census NSA monthly retail & housing (408 obs; supports --frequency quarterly). |
| `:us_nsa_q` | `timeseries` | US BEA NIPA Table 8.1.6 NSA quarterly real GDP (96 obs, 2002Q1-2025Q4). |
| `:wiod_mrio` | `io` | WIOD 2013 global 5-region x 6-sector MRIO (2009, CC-BY-4.0) with CO2 & employment. |
| `:wiot` | `io` | Miller & Blair (2009) two-sector IO table with employment & CO2 satellites. |

## Synthetic Data DGPs (`data.simulate --dgp`, 36 DGPs)

Run `frdc data.simulate --list` for full per-DGP `--dgp-params` kwargs.

| DGP | Container | Upstream |
| :--- | :--- | :--- |
| `ar2_peak` | `timeseries` | `dgp_ar2_peak` |
| `ardl` | `timeseries` | `dgp_ardl` |
| `arima` | `timeseries` | `dgp_arima` |
| `cointreg` | `timeseries` | `dgp_cointreg` |
| `cross_section` | `cross-section` | `dgp_cross_section` |
| `dsge_observed` | `timeseries` | `dgp_dsge_observed` |
| `dynamic_factors` | `timeseries` | `dgp_dynamic_factors` |
| `garch_family` | `timeseries` | `dgp_garch_family` |
| `gmm` | `cross-section` | `dgp_gmm` |
| `hac` | `timeseries` | `dgp_hac` |
| `heteroskedastic_var` | `timeseries` | `dgp_heteroskedastic_var` |
| `infinite_gdfm` | `timeseries` | `dgp_infinite_gdfm` |
| `lagged_pair` | `timeseries` | `dgp_lagged_pair` |
| `lp_iv` | `timeseries` | `dgp_lp_iv` |
| `mgarch` | `timeseries` | `dgp_mgarch` |
| `midas` | `timeseries` | `dgp_midas` |
| `mixed_frequency_panel` | `timeseries` | `dgp_mixed_frequency_panel` |
| `nardl` | `timeseries` | `dgp_nardl` |
| `nongaussian_var` | `timeseries` | `dgp_nongaussian_var` |
| `panel` | `panel` | `dgp_panel` |
| `panel_var` | `panel` | `dgp_panel_var` |
| `pce_draws` | `cross-section` | `dgp_pce_draws` |
| `pmg` | `panel` | `dgp_pmg` |
| `propensity` | `cross-section` | `dgp_propensity` |
| `qfavar` | `timeseries` | `dgp_qfavar` |
| `quantile_factors` | `timeseries` | `dgp_quantile_factors` |
| `regime_switching` | `timeseries` | `dgp_regime_switching` |
| `ssvarma` | `timeseries` | `dgp_ssvarma` |
| `staggered_did` | `panel` | `dgp_staggered_did` |
| `state_dependent_var` | `timeseries` | `dgp_state_dependent_var` |
| `state_space` | `timeseries` | `dgp_state_space` |
| `sv` | `timeseries` | `dgp_sv` |
| `trend_cycle` | `timeseries` | `dgp_trend_cycle` |
| `unit_root_pair` | `timeseries` | `dgp_unit_root_pair` |
| `var` | `timeseries` | `dgp_var` |
| `vecm` | `timeseries` | `dgp_vecm` |

## Analytical Truth Oracles (`data.truth --truth`, 8 Oracles)

| Oracle | Upstream | Required / Key Inputs |
| :--- | :--- | :--- |
| `var_irf` | `true_var_irf` | A (matrix or lag list), B0 (matrix), horizon (int) |
| `var_fevd` | `true_var_fevd` | A (matrix or lag list), B0 (matrix), horizon (int) |
| `var_hd` | `true_var_hd` | A (matrix or lag list), B0 (matrix), eps (T x n matrix), optional c (vector) |
| `lyapunov_gamma0` | `true_lyapunov_gamma0` | A (k x k matrix), Sigma (k x k matrix) |
| `arma_spectrum` | `true_arma_spectrum` | phi (vector), theta (vector), sigma (float), freqs (vector or n_freqs) |
| `logit_ame` | `true_logit_ame` | X (N x k matrix), beta (length-k vector) |
| `probit_ame` | `true_probit_ame` | X (N x k matrix), beta (length-k vector) |
| `mm_aggregate` | `true_mm_aggregate` | F (T x r matrix), Lambda_Q (nQ x r matrix), optional weights (length-5 vector) |
