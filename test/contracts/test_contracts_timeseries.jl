# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

using Test
using Random
using LinearAlgebra
using Statistics
using MacroEconometricModels
using Friedman

const _MEM = MacroEconometricModels

function _ts_write_csv(path::AbstractString, cols::NamedTuple)::Nothing
    open(path, "w") do io
        Friedman.write_csv_columns(io, cols)
    end
    return nothing
end

function _ts_exec_ok(
    op_id::String,
    params::Dict{String,Any},
    ctx::Friedman.ExecutionContext;
    save = nothing,
    save_plot = nothing,
)
    env = Friedman.execute_op(op_id, params, ctx; save = save, save_plot = save_plot)
    @test env.status == "ok"
    @test env.op == op_id
    @test env.error === nothing
    raw_json = Friedman.render_output(env, ctx)
    parsed = assert_envelope_v2(raw_json)
    @test parsed["status"] == "ok"
    @test parsed["op"] == op_id
    return env, parsed
end

function _ts_hp_second_diff_matrix(n::Int)::Matrix{Float64}
    D = zeros(Float64, n - 2, n)
    for i in 1:(n - 2)
        D[i, i] = 1.0
        D[i, i + 1] = -2.0
        D[i, i + 2] = 1.0
    end
    return D
end

function _ts_sim_ar1(rng::Random.AbstractRNG, phi::Float64, sigma::Float64, n::Int; burn::Int = 80)::Vector{Float64}
    total = n + burn
    y = zeros(Float64, total)
    for t in 2:total
        y[t] = phi * y[t - 1] + sigma * randn(rng)
    end
    return y[(burn + 1):end]
end

function _ts_sim_garch11(
    rng::Random.AbstractRNG,
    n::Int;
    omega::Float64 = 0.05,
    alpha::Float64 = 0.12,
    beta::Float64 = 0.80,
    burn::Int = 100,
)::Vector{Float64}
    total = n + burn
    r = zeros(Float64, total)
    h = omega / (1.0 - alpha - beta)
    for t in 1:total
        z = randn(rng)
        r[t] = sqrt(h) * z
        h = omega + alpha * r[t]^2 + beta * h
    end
    return r[(burn + 1):end]
end

@testset "Contracts & Mathematical Oracles: Timeseries Pillar" begin
    mktempdir() do dir
        ctx = Friedman.ExecutionContext(;
            cwd = dir,
            data_root = dir,
            seed = UInt64(2025),
            rng = Random.Xoshiro(2025),
        )

        # Deterministic synthetic datasets written via pure-Base CSV writer
        rng_tc = Random.Xoshiro(101)
        n_tc = 120
        t_grid = collect(1.0:Float64(n_tc))
        y_tc = 0.05 .* t_grid .+ 2.0 .* sin.(2pi .* t_grid ./ 16.0) .+ 0.4 .* _ts_sim_ar1(rng_tc, 0.5, 1.0, n_tc)
        _ts_write_csv(joinpath(dir, "trend_cycle.csv"), (y = y_tc,))

        rng_ar = Random.Xoshiro(102)
        n_ar = 500
        phi_true = 0.7
        sigma_true = 1.0
        y_ar1 = _ts_sim_ar1(rng_ar, phi_true, sigma_true, n_ar; burn = 120)
        x_coh = 0.8 .* y_ar1 .+ 0.3 .* randn(rng_ar, n_ar)
        y_i1 = cumsum(y_ar1)
        _ts_write_csv(
            joinpath(dir, "ar1_pair.csv"),
            (y = y_ar1, x = x_coh, y_int = y_i1),
        )

        rng_ardl = Random.Xoshiro(103)
        n_ardl = 160
        x_ardl = _ts_sim_ar1(rng_ardl, 0.6, 1.0, n_ardl; burn = 40)
        y_ardl = zeros(Float64, n_ardl)
        for t in 2:n_ardl
            y_ardl[t] = 0.5 + 0.45 * y_ardl[t - 1] + 1.2 * x_ardl[t] - 0.35 * x_ardl[t - 1] + 0.5 * randn(rng_ardl)
        end
        _ts_write_csv(joinpath(dir, "ardl.csv"), (y = y_ardl, x = x_ardl))

        rng_garch = Random.Xoshiro(104)
        r_garch = _ts_sim_garch11(rng_garch, 320)
        _ts_write_csv(joinpath(dir, "returns.csv"), (ret = r_garch,))

        rng_ll = Random.Xoshiro(105)
        n_ll = 100
        mu_ll = cumsum(0.3 .* randn(rng_ll, n_ll))
        y_ll = mu_ll .+ 0.5 .* randn(rng_ll, n_ll)
        _ts_write_csv(joinpath(dir, "local_level.csv"), (y = y_ll,))

        rng_coint = Random.Xoshiro(106)
        n_coint = 180
        x_coint = cumsum(randn(rng_coint, n_coint))
        y_coint = 1.5 .+ 2.0 .* x_coint .+ 0.5 .* randn(rng_coint, n_coint)
        _ts_write_csv(joinpath(dir, "coint.csv"), (y = y_coint, x = x_coint))

        rng_thr = Random.Xoshiro(107)
        n_thr = 140
        q_thr = randn(rng_thr, n_thr)
        x_thr = randn(rng_thr, n_thr)
        y_thr = [
            (q_thr[i] <= 0.0 ? (0.5 + 1.5 * x_thr[i]) : (-0.5 - 1.2 * x_thr[i])) + 0.3 * randn(rng_thr)
            for i in 1:n_thr
        ]
        _ts_write_csv(
            joinpath(dir, "threshold.csv"),
            (y = y_thr, x = x_thr, q = q_thr),
        )

        @testset "Filters and closed-form HP trend + cycle identity oracle" begin
            lam = 1600.0
            _, _ = _ts_exec_ok(
                "filter.hp",
                Dict{String,Any}("data" => "trend_cycle.csv", "col" => "y", "lambda" => lam),
                ctx;
                save = "hp.jld2",
            )
            hp_obj = Friedman.load_handle("hp.jld2"; ctx = ctx, cache = nothing)
            @test hp_obj isa _MEM.HPFilterResult
            @test length(hp_obj.trend) == n_tc
            @test length(hp_obj.cycle) == n_tc

            # Closed-form identity oracle: trend + cycle == original series to 1e-10
            @test maximum(abs.(hp_obj.trend .+ hp_obj.cycle .- y_tc)) < 1e-10

            # Closed-form first-order condition oracle: (I + lambda * D'D) * trend == y
            D = _ts_hp_second_diff_matrix(n_tc)
            lhs = (Matrix{Float64}(I, n_tc, n_tc) + lam * (D' * D)) * hp_obj.trend
            @test maximum(abs.(lhs .- y_tc)) < 1e-8

            # End-to-end CLI dispatch check for filter.hp
            code_hp, out_hp = Friedman.dispatch(
                ["filter", "hp", "--data", "trend_cycle.csv", "--col", "y", "--lambda", "1600"];
                ctx = ctx,
            )
            @test code_hp == 0
            env_hp_cli = assert_envelope_v2(out_hp)
            @test env_hp_cli["op"] == "filter.hp"

            # Hamilton filter
            _ts_exec_ok(
                "filter.hamilton",
                Dict{String,Any}("data" => "trend_cycle.csv", "col" => "y", "horizon" => 8, "lags" => 4),
                ctx;
                save = "hamilton.jld2",
            )
            ham_obj = Friedman.load_handle("hamilton.jld2"; ctx = ctx, cache = nothing)
            @test ham_obj isa _MEM.HamiltonFilterResult
            @test all(isfinite, ham_obj.trend)
            @test all(isfinite, ham_obj.cycle)

            # Beveridge-Nelson filter
            _ts_exec_ok(
                "filter.beveridge-nelson",
                Dict{String,Any}(
                    "data" => "trend_cycle.csv",
                    "col" => "y",
                    "method" => "arima",
                    "ar_order" => "1",
                    "ma_order" => "0",
                ),
                ctx;
                save = "bn.jld2",
            )
            bn_obj = Friedman.load_handle("bn.jld2"; ctx = ctx, cache = nothing)
            @test bn_obj isa _MEM.BeveridgeNelsonFilterResult
            @test maximum(abs.(bn_obj.trend .+ bn_obj.cycle .- y_tc)) < 1e-8

            # Baxter-King filter
            _ts_exec_ok(
                "filter.baxter-king",
                Dict{String,Any}(
                    "data" => "trend_cycle.csv",
                    "col" => "y",
                    "pl" => 6,
                    "pu" => 32,
                    "truncation" => 8,
                ),
                ctx;
                save = "bk.jld2",
            )
            bk_obj = Friedman.load_handle("bk.jld2"; ctx = ctx, cache = nothing)
            @test bk_obj isa _MEM.BaxterKingFilterResult
            @test all(isfinite, bk_obj.cycle)

            # Boosted HP filter
            _ts_exec_ok(
                "filter.boosted-hp",
                Dict{String,Any}(
                    "data" => "trend_cycle.csv",
                    "col" => "y",
                    "lambda" => 1600.0,
                    "stopping" => "bic",
                    "max_iter" => 10,
                ),
                ctx;
                save = "bhp.jld2",
            )
            bhp_obj = Friedman.load_handle("bhp.jld2"; ctx = ctx, cache = nothing)
            @test bhp_obj isa _MEM.BoostedHPFilterResult
            @test maximum(abs.(bhp_obj.trend .+ bhp_obj.cycle .- y_tc)) < 1e-10

            # Ideal FFT bandpass filter
            _ts_exec_ok(
                "filter.bandpass",
                Dict{String,Any}(
                    "data" => "trend_cycle.csv",
                    "col" => "y",
                    "f_low" => 2pi / 32.0,
                    "f_high" => 2pi / 6.0,
                ),
                ctx;
                save = "bandpass.jld2",
            )
            bp_obj = Friedman.load_handle("bandpass.jld2"; ctx = ctx, cache = nothing)
            @test bp_obj isa _MEM.BandpassFilterResult
            @test all(isfinite, bp_obj.cycle)
        end

        @testset "Spectral ops and closed-form AR(1)/ARMA true_arma_spectrum oracle" begin
            # ACF & PACF
            _ts_exec_ok(
                "spectral.acf",
                Dict{String,Any}("data" => "ar1_pair.csv", "col" => "y", "lags" => 10),
                ctx;
                save = "acf.jld2",
            )
            acf_obj = Friedman.load_handle("acf.jld2"; ctx = ctx, cache = nothing)
            @test acf_obj isa _MEM.ACFResult
            @test length(acf_obj.acf) == 10
            @test abs(acf_obj.acf[1] - phi_true) < 0.15

            _ts_exec_ok(
                "spectral.pacf",
                Dict{String,Any}("data" => "ar1_pair.csv", "col" => "y", "lags" => 10, "method" => "levinson"),
                ctx;
                save = "pacf.jld2",
            )
            pacf_obj = Friedman.load_handle("pacf.jld2"; ctx = ctx, cache = nothing)
            @test pacf_obj isa _MEM.ACFResult
            @test abs(pacf_obj.pacf[1] - phi_true) < 0.15
            @test abs(pacf_obj.pacf[2]) < 0.20

            # Spectral density (Burg AR(1) and Welch)
            _ts_exec_ok(
                "spectral.density",
                Dict{String,Any}(
                    "data" => "ar1_pair.csv",
                    "col" => "y",
                    "method" => "ar",
                    "ar_order" => 1,
                    "n_freq" => 128,
                ),
                ctx;
                save = "spec_ar.jld2",
            )
            spec_ar = Friedman.load_handle("spec_ar.jld2"; ctx = ctx, cache = nothing)
            @test spec_ar isa _MEM.SpectralDensityResult
            @test length(spec_ar.freq) == 128
            @test all(d -> isfinite(d) && d > 0.0, spec_ar.density)

            # Closed-form AR(1) population spectrum oracle via true_arma_spectrum
            true_ar1_spec = _MEM.true_arma_spectrum([phi_true], Float64[], sigma_true, spec_ar.freq)
            @test cor(log.(spec_ar.density), log.(true_ar1_spec)) > 0.99
            rel_err = abs.(spec_ar.density .- true_ar1_spec) ./ true_ar1_spec
            @test median(rel_err) < 0.25
            @test spec_ar.density[1] > 10.0 * spec_ar.density[end]

            # Closed-form ARMA(1,1) exact complex algebraic identity against true_arma_spectrum
            phi_o = [0.65]
            theta_o = [0.35]
            sig_o = 1.25
            arma_spec = _MEM.true_arma_spectrum(phi_o, theta_o, sig_o, spec_ar.freq)
            expected_arma_spec = Float64[
                (sig_o^2 / (2pi)) * abs2(1.0 + theta_o[1] * exp(-im * w)) / abs2(1.0 - phi_o[1] * exp(-im * w))
                for w in spec_ar.freq
            ]
            @test maximum(abs.(arma_spec .- expected_arma_spec)) < 1e-12

            _ts_exec_ok(
                "spectral.density",
                Dict{String,Any}("data" => "ar1_pair.csv", "col" => "y", "method" => "welch"),
                ctx,
            )

            # Periodogram
            _ts_exec_ok(
                "spectral.periodogram",
                Dict{String,Any}("data" => "ar1_pair.csv", "col" => "y", "window" => "hann"),
                ctx;
                save = "pgram.jld2",
            )
            pgram_obj = Friedman.load_handle("pgram.jld2"; ctx = ctx, cache = nothing)
            @test pgram_obj isa _MEM.SpectralDensityResult
            @test all(d -> isfinite(d) && d >= 0.0, pgram_obj.density)

            # Coherence between correlated pair (y, x = 0.8y + 0.3e)
            _, env_coh = _ts_exec_ok(
                "spectral.coherence",
                Dict{String,Any}("data" => "ar1_pair.csv", "col_x" => "y", "col_y" => "x"),
                ctx,
            )
            coh_vals = Float64.(env_coh["tables"][1]["columns"]["coherence"])
            @test all(c -> isfinite(c) && 0.0 <= c <= 1.0 + 1e-10, coh_vals)
            @test mean(coh_vals) > 0.5

            # Transfer function + exact King-Rebelo HP cyclical gain oracle
            _ts_exec_ok(
                "spectral.transfer",
                Dict{String,Any}("filter" => "hp", "lambda" => 1600.0, "n_freq" => 64),
                ctx;
                save = "tf_hp.jld2",
            )
            tf_obj = Friedman.load_handle("tf_hp.jld2"; ctx = ctx, cache = nothing)
            @test tf_obj isa _MEM.TransferFunctionResult
            expected_gain = Float64[
                4.0 * 1600.0 * (1.0 - cos(w))^2 / (1.0 + 4.0 * 1600.0 * (1.0 - cos(w))^2)
                for w in tf_obj.freq
            ]
            @test maximum(abs.(tf_obj.gain .- expected_gain)) < 1e-12
        end

        @testset "Order selection and univariate/ARDL/volatility/state-space/cointreg/threshold estimators" begin
            # select.arima-order
            _ts_exec_ok(
                "select.arima-order",
                Dict{String,Any}(
                    "data" => "ar1_pair.csv",
                    "col" => "y",
                    "max_p" => 2,
                    "max_q" => 1,
                    "criterion" => "bic",
                    "method" => "css",
                ),
                ctx;
                save = "arima_sel.jld2",
            )
            sel_obj = Friedman.load_handle("arima_sel.jld2"; ctx = ctx, cache = nothing)
            @test sel_obj isa _MEM.ARIMAOrderSelection
            @test sel_obj.best_p_bic >= 1

            # estimate.timeseries.ar
            _ts_exec_ok(
                "estimate.timeseries.ar",
                Dict{String,Any}("data" => "ar1_pair.csv", "col" => "y", "ar_order" => 1, "method" => "ols"),
                ctx;
                save = "ar1.jld2",
            )
            ar_obj = Friedman.load_handle("ar1.jld2"; ctx = ctx, cache = nothing)
            @test ar_obj isa _MEM.ARModel
            @test length(ar_obj.phi) == 1
            @test abs(ar_obj.phi[1] - phi_true) < 0.12

            # estimate.timeseries.arma
            _ts_exec_ok(
                "estimate.timeseries.arma",
                Dict{String,Any}(
                    "data" => "ar1_pair.csv",
                    "col" => "y",
                    "ar_order" => 1,
                    "ma_order" => 1,
                    "method" => "css",
                ),
                ctx;
                save = "arma11.jld2",
            )
            arma_obj = Friedman.load_handle("arma11.jld2"; ctx = ctx, cache = nothing)
            @test arma_obj isa _MEM.ARMAModel

            # estimate.timeseries.arima
            _ts_exec_ok(
                "estimate.timeseries.arima",
                Dict{String,Any}(
                    "data" => "ar1_pair.csv",
                    "col" => "y_int",
                    "ar_order" => 1,
                    "diff_order" => 1,
                    "ma_order" => 0,
                    "method" => "css",
                ),
                ctx;
                save = "arima110.jld2",
            )
            arima_obj = Friedman.load_handle("arima110.jld2"; ctx = ctx, cache = nothing)
            @test arima_obj isa _MEM.ARIMAModel

            # estimate.timeseries.auto-arima
            _ts_exec_ok(
                "estimate.timeseries.auto-arima",
                Dict{String,Any}(
                    "data" => "ar1_pair.csv",
                    "col" => "y",
                    "max_p" => 2,
                    "max_q" => 1,
                    "max_d" => 1,
                    "criterion" => "bic",
                    "method" => "css",
                    "stepwise" => true,
                ),
                ctx,
            )

            # estimate.timeseries.ardl
            _ts_exec_ok(
                "estimate.timeseries.ardl",
                Dict{String,Any}(
                    "data" => "ardl.csv",
                    "dep" => "y",
                    "indep" => ["x"],
                    "ar_order" => "1",
                    "lag_order" => "1",
                    "case" => 3,
                ),
                ctx;
                save = "ardl.jld2",
            )
            ardl_obj = Friedman.load_handle("ardl.jld2"; ctx = ctx, cache = nothing)
            @test ardl_obj isa _MEM.ARDLModel

            # Volatility family: garch, egarch, gjr-garch
            _ts_exec_ok(
                "estimate.timeseries.garch",
                Dict{String,Any}(
                    "data" => "returns.csv",
                    "col" => "ret",
                    "garch_order" => 1,
                    "arch_order" => 1,
                    "max_iter" => 300,
                ),
                ctx;
                save = "garch.jld2",
            )
            garch_obj = Friedman.load_handle("garch.jld2"; ctx = ctx, cache = nothing)
            @test garch_obj isa _MEM.GARCHModel

            _ts_exec_ok(
                "estimate.timeseries.egarch",
                Dict{String,Any}(
                    "data" => "returns.csv",
                    "col" => "ret",
                    "garch_order" => 1,
                    "arch_order" => 1,
                    "max_iter" => 300,
                ),
                ctx,
            )

            _ts_exec_ok(
                "estimate.timeseries.gjr-garch",
                Dict{String,Any}(
                    "data" => "returns.csv",
                    "col" => "ret",
                    "garch_order" => 1,
                    "arch_order" => 1,
                    "max_iter" => 300,
                ),
                ctx,
            )

            # estimate.timeseries.local-level
            _ts_exec_ok(
                "estimate.timeseries.local-level",
                Dict{String,Any}("data" => "local_level.csv", "col" => "y"),
                ctx;
                save = "local_level.jld2",
            )
            ll_obj = Friedman.load_handle("local_level.jld2"; ctx = ctx, cache = nothing)
            @test ll_obj isa _MEM.StateSpaceModel

            # estimate.timeseries.cointreg (FMOLS slope recovery near 2.0)
            _ts_exec_ok(
                "estimate.timeseries.cointreg",
                Dict{String,Any}(
                    "data" => "coint.csv",
                    "dep" => "y",
                    "indep" => ["x"],
                    "method" => "fmols",
                    "trend" => "const",
                ),
                ctx;
                save = "cointreg.jld2",
            )
            coint_obj = Friedman.load_handle("cointreg.jld2"; ctx = ctx, cache = nothing)
            @test coint_obj isa _MEM.CointRegModel
            @test any(b -> abs(b - 2.0) < 0.25, coint_obj.coef)

            # estimate.timeseries.threshold (deterministic via ctx.rng)
            _ts_exec_ok(
                "estimate.timeseries.threshold",
                Dict{String,Any}(
                    "data" => "threshold.csv",
                    "dep" => "y",
                    "indep" => ["x"],
                    "threshold_col" => "q",
                    "linearity" => true,
                    "n_boot" => 40,
                ),
                ctx;
                save = "threshold.jld2",
            )
            thr_obj = Friedman.load_handle("threshold.jld2"; ctx = ctx, cache = nothing)
            @test thr_obj isa _MEM.ThresholdModel
            @test isfinite(thr_obj.gamma)
        end

        @testset "Report parity, headless SVG plot export, and JLD2 round-trip" begin
            hp_obj = Friedman.load_handle("hp.jld2"; ctx = ctx, cache = nothing)
            spec_ar = Friedman.load_handle("spec_ar.jld2"; ctx = ctx, cache = nothing)
            ar_obj = Friedman.load_handle("ar1.jld2"; ctx = ctx, cache = nothing)
            garch_obj = Friedman.load_handle("garch.jld2"; ctx = ctx, cache = nothing)
            coint_obj = Friedman.load_handle("cointreg.jld2"; ctx = ctx, cache = nothing)

            # Report byte parity via CLI dispatch across text & latex backends
            for (fname, target) in (("hp.jld2", hp_obj), ("ar1.jld2", ar_obj), ("cointreg.jld2", coint_obj))
                for fmt_str in ("text", "latex")
                    code_r, rep_out = Friedman.dispatch(
                        ["report", "--handle", fname, "--format", fmt_str];
                        ctx = ctx,
                    )
                    @test code_r == 0
                    assert_report_parity(target, rep_out; backend = Symbol(fmt_str))
                end
            end

            # Headless SVG plot export via CLI dispatch and contract harness
            code_p, plot_out = Friedman.dispatch(
                ["plot", "--handle", "hp.jld2", "--out", "hp_cli.svg"];
                ctx = ctx,
            )
            @test code_p == 0
            env_p = assert_envelope_v2(plot_out)
            @test length(env_p["artifacts"]) == 1
            @test env_p["artifacts"][1]["format"] == "svg"
            @test isfile(joinpath(dir, "hp_cli.svg"))
            svg_raw = read(joinpath(dir, "hp_cli.svg"), String)
            @test occursin("<svg", svg_raw) && occursin("</svg>", svg_raw)

            assert_plot_export(spec_ar, dir; formats = (:svg,))
            assert_plot_export(ar_obj, dir; formats = (:svg,))

            # Pure JLD2 v2 round-trip verification
            @test assert_jld2_roundtrip(hp_obj, dir) isa _MEM.HPFilterResult
            @test assert_jld2_roundtrip(ar_obj, dir) isa _MEM.ARModel
            @test assert_jld2_roundtrip(garch_obj, dir) isa _MEM.GARCHModel
            @test assert_jld2_roundtrip(coint_obj, dir) isa _MEM.CointRegModel
        end
    end
end
