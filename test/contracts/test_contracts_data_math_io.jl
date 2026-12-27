# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

using Test
using Random
using LinearAlgebra
using Statistics
using JSON3
using MacroEconometricModels
using Friedman

const _MEM = MacroEconometricModels

function _dmi_write_csv(path::AbstractString, cols::NamedTuple)::Nothing
    open(path, "w") do io
        Friedman.write_csv_columns(io, cols)
    end
    return nothing
end

function _dmi_pair_table_to_matrix(
    tbl_dict::AbstractDict,
    sectors::Vector{String},
    val_col::String,
)::Matrix{Float64}
    cols = tbl_dict["columns"]
    si = cols["sector_i"]
    sj = cols["sector_j"]
    vs = cols[val_col]
    n = length(sectors)
    pos = Dict{String,Int}(s => idx for (idx, s) in enumerate(sectors))
    M = fill(NaN, n, n)
    for k in eachindex(si)
        i = pos[String(si[k])]
        j = pos[String(sj[k])]
        M[i, j] = Float64(vs[k])
    end
    return M
end

function _dmi_exec_ok(
    op_id::String,
    params::Dict{String,Any},
    ctx::Friedman.ExecutionContext;
    save = nothing,
)
    env = Friedman.execute_op(op_id, params, ctx; save = save)
    @test env.status == "ok"
    @test env.op == op_id
    @test env.error === nothing
    raw_json = Friedman.render_output(env, ctx)
    parsed = assert_envelope_v2(raw_json)
    @test parsed["status"] == "ok"
    @test parsed["op"] == op_id
    return env, parsed
end

function _dmi_table_to_matrix(tbl_dict::AbstractDict, col_names::Vector{String})::Matrix{Float64}
    cols = tbl_dict["columns"]
    nr = Int(tbl_dict["nrows_returned"])
    nc = length(col_names)
    M = Matrix{Float64}(undef, nr, nc)
    for (j, nm) in enumerate(col_names)
        v = cols[nm]
        for i in 1:nr
            M[i, j] = Float64(v[i])
        end
    end
    return M
end

@testset "Contracts & Mathematical Oracles: Math, Data, and IO Pillars" begin
    mktempdir() do dir
        ctx = Friedman.ExecutionContext(;
            cwd = dir,
            data_root = dir,
            seed = UInt64(3031),
            rng = Random.Xoshiro(3031),
        )

        @testset "Math pillar ops and closed-form MIDAS/Cholesky/inverse oracles" begin
            rng_m = Random.Xoshiro(201)
            n_m = 160
            x1 = zeros(Float64, n_m)
            x2 = zeros(Float64, n_m)
            for t in 2:n_m
                x1[t] = 0.5 * x1[t - 1] + randn(rng_m)
                x2[t] = 0.3 * x2[t - 1] + 0.4 * x1[t] + randn(rng_m)
            end
            _dmi_write_csv(joinpath(dir, "math_series.csv"), (x1 = x1, x2 = x2))

            # math.lrvar (univariate & multivariate)
            _, env_lrv1 = _dmi_exec_ok(
                "math.lrvar",
                Dict{String,Any}("data" => "math_series.csv", "col" => "x1", "kernel" => "bartlett", "bandwidth" => "andrews"),
                ctx,
            )
            lrv_val = Float64(env_lrv1["tables"][1]["columns"]["lrvar"][1])
            @test isfinite(lrv_val) && lrv_val > 0.0
            @test isapprox(lrv_val, _MEM.lrvar(x1; kernel = :bartlett, bandwidth = :andrews); atol = 1e-12)

            _, env_lrv2 = _dmi_exec_ok(
                "math.lrvar",
                Dict{String,Any}("data" => "math_series.csv", "kernel" => "qs", "bandwidth" => "nw94"),
                ctx,
            )
            lrv_mat = _dmi_table_to_matrix(env_lrv2["tables"][1], ["x1", "x2"])
            @test size(lrv_mat) == (2, 2)
            @test isapprox(lrv_mat, lrv_mat'; atol = 1e-10)

            # math.lrcov (two-sided and one-sided)
            _, env_lrc = _dmi_exec_ok(
                "math.lrcov",
                Dict{String,Any}("data" => "math_series.csv", "kernel" => "bartlett", "bandwidth" => "4"),
                ctx,
            )
            omega_mat = _dmi_table_to_matrix(env_lrc["tables"][1], ["x1", "x2"])
            omega_ref = _MEM.lrcov(hcat(x1, x2); kernel = :bartlett, bandwidth = 4.0)
            @test maximum(abs.(omega_mat .- omega_ref)) < 1e-10

            _dmi_exec_ok(
                "math.lrcov",
                Dict{String,Any}("data" => "math_series.csv", "oneside" => true, "bandwidth" => "4"),
                ctx,
            )

            # math.midas-weights + closed-form sum-to-1 and exact exponential-Almon oracle
            k_lags = 12
            theta_ea = [-0.15, -0.02]
            _, env_mw = _dmi_exec_ok(
                "math.midas-weights",
                Dict{String,Any}("theta" => theta_ea, "n_lags" => k_lags, "kind" => "expalmon"),
                ctx,
            )
            w_cli = Float64.(env_mw["tables"][1]["columns"]["weight"])
            @test length(w_cli) == k_lags
            @test all(w -> isfinite(w) && w > 0.0, w_cli)
            @test abs(sum(w_cli) - 1.0) < 1e-12

            k_grid = Float64.(1:k_lags)
            raw_ea = exp.(theta_ea[1] .* k_grid .+ theta_ea[2] .* (k_grid .^ 2))
            w_oracle = raw_ea ./ sum(raw_ea)
            @test maximum(abs.(w_cli .- w_oracle)) < 1e-12

            # Beta2 MIDAS weights sum-to-1 oracle
            _, env_mw_b2 = _dmi_exec_ok(
                "math.midas-weights",
                Dict{String,Any}("theta" => [1.5, 4.0], "n_lags" => 8, "kind" => "beta2"),
                ctx,
            )
            w_b2 = Float64.(env_mw_b2["tables"][1]["columns"]["weight"])
            @test length(w_b2) == 8
            @test abs(sum(w_b2) - 1.0) < 1e-12

            # math.robust-inv + exact inverse oracle A * Ainv == I
            A_spd = [4.0 1.2 0.3; 1.2 3.0 0.5; 0.3 0.5 2.5]
            _dmi_write_csv(
                joinpath(dir, "spd3.csv"),
                (c1 = A_spd[:, 1], c2 = A_spd[:, 2], c3 = A_spd[:, 3]),
            )
            _, env_inv = _dmi_exec_ok(
                "math.robust-inv",
                Dict{String,Any}("matrix" => "spd3.csv", "silent" => true),
                ctx,
            )
            A_inv = _dmi_table_to_matrix(env_inv["tables"][1], ["c1", "c2", "c3"])
            @test maximum(abs.(A_spd * A_inv .- Matrix{Float64}(I, 3, 3))) < 1e-10

            # math.safe-cholesky + closed-form L * L' == A oracle (SPD and near-singular PSD)
            _, env_chol = _dmi_exec_ok(
                "math.safe-cholesky",
                Dict{String,Any}("matrix" => "spd3.csv", "silent" => true),
                ctx,
            )
            L_mat = _dmi_table_to_matrix(env_chol["tables"][1], ["c1", "c2", "c3"])
            @test maximum(abs.(UpperTriangular(L_mat) .- Diagonal(diag(L_mat)))) < 1e-12
            @test maximum(abs.(L_mat * L_mat' .- A_spd)) < 1e-10

            # Rank-deficient PSD matrix regularized cleanly via safe-cholesky
            A_psd = [1.0 1.0; 1.0 1.0]
            _dmi_write_csv(joinpath(dir, "psd2.csv"), (a = A_psd[:, 1], b = A_psd[:, 2]))
            _, env_chol_psd = _dmi_exec_ok(
                "math.safe-cholesky",
                Dict{String,Any}("matrix" => "psd2.csv", "rel_jitter" => 1.0e-8, "silent" => true),
                ctx,
            )
            L_psd = _dmi_table_to_matrix(env_chol_psd["tables"][1], ["a", "b"])
            @test maximum(abs.(L_psd * L_psd' .- A_psd)) < 1e-5
        end

        @testset "Data pillar ops, bundled datasets, deterministic simulation, truth, and export" begin
            # data.example --list and real bundled datasets (fred_md, mpdta, pwt, and v2.2.0 datasets)
            _, env_list = _dmi_exec_ok("data.example", Dict{String,Any}("list" => true), ctx)
            @test Int(env_list["tables"][1]["nrows_total"]) == 23

            _dmi_exec_ok("data.example", Dict{String,Any}("dataset" => "fred_md"), ctx; save = "fred_md.jld2")
            fred_obj = Friedman.load_handle("fred_md.jld2"; ctx = ctx, cache = nothing)
            @test fred_obj isa _MEM.TimeSeriesData

            _dmi_exec_ok("data.example", Dict{String,Any}("dataset" => "mpdta"), ctx; save = "mpdta.jld2")
            mpdta_obj = Friedman.load_handle("mpdta.jld2"; ctx = ctx, cache = nothing)
            @test mpdta_obj isa _MEM.PanelData

            _dmi_exec_ok("data.example", Dict{String,Any}("dataset" => "pwt"), ctx; save = "pwt.jld2")
            pwt_obj = Friedman.load_handle("pwt.jld2"; ctx = ctx, cache = nothing)
            @test pwt_obj isa _MEM.PanelData

            _dmi_exec_ok("data.example", Dict{String,Any}("dataset" => "bea_io", "year" => 2017), ctx; save = "bea_io_2017.jld2")
            bea17 = Friedman.load_handle("bea_io_2017.jld2"; ctx = ctx, cache = nothing)
            @test bea17 isa _MEM.IOData && bea17.year == 2017 && length(bea17.sectors) == 15

            _dmi_exec_ok("data.example", Dict{String,Any}("dataset" => "wiod_mrio"), ctx; save = "wiod_mrio.jld2")
            wiod_obj = Friedman.load_handle("wiod_mrio.jld2"; ctx = ctx, cache = nothing)
            @test wiod_obj isa _MEM.IOData && wiod_obj.year == 2009 && length(wiod_obj.sectors) == 30 && length(wiod_obj.regions) == 5

            _dmi_exec_ok("data.example", Dict{String,Any}("dataset" => "frb_daily"), ctx; save = "frb_daily.jld2")
            frb_obj = Friedman.load_handle("frb_daily.jld2"; ctx = ctx, cache = nothing)
            @test frb_obj isa _MEM.TimeSeriesData && frb_obj.frequency == _MEM.Daily

            _dmi_exec_ok("data.example", Dict{String,Any}("dataset" => "us_nsa", "frequency" => "quarterly"), ctx; save = "us_nsa_q.jld2")
            nsaq_obj = Friedman.load_handle("us_nsa_q.jld2"; ctx = ctx, cache = nothing)
            @test nsaq_obj isa _MEM.TimeSeriesData && nsaq_obj.frequency == _MEM.Quarterly && nsaq_obj.T_obs == 96

            _dmi_exec_ok("data.example", Dict{String,Any}("dataset" => "head_start_rd"), ctx; save = "head_start_rd.jld2")
            hs_obj = Friedman.load_handle("head_start_rd.jld2"; ctx = ctx, cache = nothing)
            @test hs_obj isa _MEM.CrossSectionData && hs_obj.N_obs == 639 && hs_obj.n_vars == 10

            _dmi_exec_ok("data.example", Dict{String,Any}("dataset" => "us_counties"), ctx; save = "us_counties.jld2")
            cnty_obj = Friedman.load_handle("us_counties.jld2"; ctx = ctx, cache = nothing)
            @test cnty_obj isa _MEM.CrossSectionData && cnty_obj.N_obs == 238 && cnty_obj.n_vars == 9

            _dmi_exec_ok("data.example", Dict{String,Any}("dataset" => "nls_wages"), ctx; save = "nls_wages.jld2")
            nls_obj = Friedman.load_handle("nls_wages.jld2"; ctx = ctx, cache = nothing)
            @test nls_obj isa _MEM.PanelData && nls_obj.T_obs == 1920 && nls_obj.n_groups == 320 && nls_obj.n_vars == 10

            # data.load from CSV -> TimeSeriesData
            rng_d = Random.Xoshiro(202)
            n_d = 40
            s1 = 10.0 .+ cumsum(0.5 .+ 0.2 .* randn(rng_d, n_d))
            s2 = 20.0 .+ cumsum(0.3 .* randn(rng_d, n_d))
            _dmi_write_csv(joinpath(dir, "sample_ts.csv"), (v1 = s1, v2 = s2))

            _dmi_exec_ok(
                "data.load",
                Dict{String,Any}("path" => "sample_ts.csv", "kind" => "timeseries", "frequency" => "quarterly"),
                ctx;
                save = "loaded_ts.jld2",
            )
            ts_obj = Friedman.load_handle("loaded_ts.jld2"; ctx = ctx, cache = nothing)
            @test ts_obj isa _MEM.TimeSeriesData
            @test ts_obj.T_obs == n_d
            @test ts_obj.varnames == ["v1", "v2"]

            # data.describe
            _dmi_exec_ok(
                "data.describe",
                Dict{String,Any}("handle" => "loaded_ts.jld2"),
                ctx;
                save = "desc_ts.jld2",
            )
            desc_obj = Friedman.load_handle("desc_ts.jld2"; ctx = ctx, cache = nothing)
            @test desc_obj isa _MEM.DataSummary
            @test isapprox(desc_obj.mean[1], mean(s1); atol = 1e-10)
            @test isapprox(desc_obj.mean[2], mean(s2); atol = 1e-10)

            # data.transform (FRED tcode=2 first difference + inverse round-trip)
            _dmi_exec_ok(
                "data.transform",
                Dict{String,Any}("handle" => "loaded_ts.jld2", "tcode" => [2, 2]),
                ctx;
                save = "diff_ts.jld2",
            )
            diff_obj = Friedman.load_handle("diff_ts.jld2"; ctx = ctx, cache = nothing)
            @test diff_obj isa _MEM.TimeSeriesData
            @test diff_obj.T_obs == n_d - 1
            @test maximum(abs.(diff_obj.data[:, 1] .- diff(s1))) < 1e-12

            _dmi_exec_ok(
                "data.transform",
                Dict{String,Any}(
                    "handle" => "diff_ts.jld2",
                    "tcode" => [2, 2],
                    "inverse" => true,
                    "x_prev" => [[s1[1], s2[1]]],
                ),
                ctx;
                save = "inv_ts.jld2",
            )
            inv_obj = Friedman.load_handle("inv_ts.jld2"; ctx = ctx, cache = nothing)
            @test maximum(abs.(inv_obj.data .- ts_obj.data[2:end, :])) < 1e-10

            # data.diagnose (clean handle vs NaN-containing CSV)
            _dmi_exec_ok("data.diagnose", Dict{String,Any}("handle" => "loaded_ts.jld2"), ctx; save = "diag_clean.jld2")
            diag_clean = Friedman.load_handle("diag_clean.jld2"; ctx = ctx, cache = nothing)
            @test diag_clean isa _MEM.DataDiagnostic
            @test diag_clean.is_clean === true

            s1_bad = copy(s1)
            s1_bad[5] = NaN
            _dmi_write_csv(joinpath(dir, "dirty_ts.csv"), (v1 = s1_bad, v2 = s2))
            _dmi_exec_ok("data.diagnose", Dict{String,Any}("handle" => "dirty_ts.csv"), ctx; save = "diag_dirty.jld2")
            diag_dirty = Friedman.load_handle("diag_dirty.jld2"; ctx = ctx, cache = nothing)
            @test diag_dirty.is_clean === false
            @test diag_dirty.n_nan[1] == 1

            # data.simulate: list 36 DGPs + multi-DGP execution + 1T deterministic seed repeatability
            _, env_dgp_list = _dmi_exec_ok("data.simulate", Dict{String,Any}("list" => true), ctx)
            @test Int(env_dgp_list["tables"][1]["nrows_total"]) == 36

            ctx_seed_a = Friedman.ExecutionContext(; cwd = dir, data_root = dir, seed = UInt64(777), rng = Random.Xoshiro(777))
            ctx_seed_b = Friedman.ExecutionContext(; cwd = dir, data_root = dir, seed = UInt64(777), rng = Random.Xoshiro(777))
            ctx_seed_c = Friedman.ExecutionContext(; cwd = dir, data_root = dir, seed = UInt64(778), rng = Random.Xoshiro(778))

            _dmi_exec_ok("data.simulate", Dict{String,Any}("dgp" => "var", "n_obs" => 60, "burn" => 20), ctx_seed_a; save = "sim_var_a.jld2")
            _dmi_exec_ok("data.simulate", Dict{String,Any}("dgp" => "var", "n_obs" => 60, "burn" => 20), ctx_seed_b; save = "sim_var_b.jld2")
            _dmi_exec_ok("data.simulate", Dict{String,Any}("dgp" => "var", "n_obs" => 60, "burn" => 20), ctx_seed_c; save = "sim_var_c.jld2")

            sim_a = Friedman.load_handle("sim_var_a.jld2"; ctx = ctx, cache = nothing)
            sim_b = Friedman.load_handle("sim_var_b.jld2"; ctx = ctx, cache = nothing)
            sim_c = Friedman.load_handle("sim_var_c.jld2"; ctx = ctx, cache = nothing)
            @test sim_a.data == sim_b.data
            @test sim_a.data != sim_c.data

            # Additional DGPs: arima, panel, cross_section
            _dmi_exec_ok("data.simulate", Dict{String,Any}("dgp" => "arima", "n_obs" => 60, "burn" => 20), ctx; save = "sim_arima.jld2")
            @test Friedman.load_handle("sim_arima.jld2"; ctx = ctx, cache = nothing) isa _MEM.TimeSeriesData

            _dmi_exec_ok("data.simulate", Dict{String,Any}("dgp" => "panel", "n_obs" => 8, "n_units" => 6), ctx; save = "sim_panel.jld2")
            @test Friedman.load_handle("sim_panel.jld2"; ctx = ctx, cache = nothing) isa _MEM.PanelData

            _dmi_exec_ok("data.simulate", Dict{String,Any}("dgp" => "cross_section", "n_obs" => 50), ctx; save = "sim_cs.jld2")
            @test Friedman.load_handle("sim_cs.jld2"; ctx = ctx, cache = nothing) isa _MEM.CrossSectionData

            # data.truth: list 8 oracles + Lyapunov equation analytical oracle + ARMA spectrum
            _, env_tr_list = _dmi_exec_ok("data.truth", Dict{String,Any}("list" => true), ctx)
            @test Int(env_tr_list["tables"][1]["nrows_total"]) == 8

            A_lyap = [0.5 0.1; 0.0 0.4]
            S_lyap = [1.0 0.2; 0.2 0.8]
            _, env_lyap = _dmi_exec_ok(
                "data.truth",
                Dict{String,Any}(
                    "truth" => "lyapunov_gamma0",
                    "spec" => Dict{String,Any}(
                        "A" => [[0.5, 0.1], [0.0, 0.4]],
                        "Sigma" => [[1.0, 0.2], [0.2, 0.8]],
                    ),
                ),
                ctx,
            )
            G0_cli = _dmi_table_to_matrix(env_lyap["tables"][1], ["x1", "x2"])
            @test maximum(abs.(G0_cli .- A_lyap * G0_cli * A_lyap' .- S_lyap)) < 1e-10

            _, env_tspec = _dmi_exec_ok(
                "data.truth",
                Dict{String,Any}("truth" => "arma_spectrum", "phi" => [0.6], "theta" => [0.2], "sigma" => 1.0, "n_freqs" => 16),
                ctx,
            )
            @test Int(env_tspec["tables"][1]["nrows_total"]) == 16

            # data.export CSV & JSON round-trip
            _, env_exp_csv = _dmi_exec_ok(
                "data.export",
                Dict{String,Any}("handle" => "loaded_ts.jld2", "out" => "exported.csv"),
                ctx,
            )
            @test length(env_exp_csv["artifacts"]) == 1
            @test isfile(joinpath(dir, "exported.csv"))
            exp_cols = Friedman.read_csv_columns(joinpath(dir, "exported.csv"))
            @test maximum(abs.(Float64.(exp_cols.v1) .- s1)) < 1e-10
            @test maximum(abs.(Float64.(exp_cols.v2) .- s2)) < 1e-10

            _, env_exp_json = _dmi_exec_ok(
                "data.export",
                Dict{String,Any}("handle" => "loaded_ts.jld2", "out" => "exported.json"),
                ctx,
            )
            @test length(env_exp_json["artifacts"]) == 1
            exp_j = JSON3.read(read(joinpath(dir, "exported.json"), String))
            @test maximum(abs.(Float64.(exp_j[:v1]) .- s1)) < 1e-10
        end

        @testset "IO pillar ops, closed-form Leontief oracle, and Baqaee-Farhi Hulten theorem oracle" begin
            # Balanced 3-sector IO economy: x = [100, 200, 150], GDP = 275
            Z3 = [10.0 20.0 10.0; 15.0 40.0 25.0; 10.0 30.0 15.0]
            Y3 = reshape([60.0, 120.0, 95.0], 3, 1)
            va3 = reshape([65.0, 110.0, 100.0], 1, 3)
            x3 = [100.0, 200.0, 150.0]
            sectors3 = ["agri", "mfg", "serv"]

            _dmi_exec_ok(
                "io.build",
                Dict{String,Any}(
                    "spec" => Dict{String,Any}(
                        "Z" => [[10.0, 20.0, 10.0], [15.0, 40.0, 25.0], [10.0, 30.0, 15.0]],
                        "Y" => [[60.0], [120.0], [95.0]],
                        "va" => [[65.0, 110.0, 100.0]],
                        "sectors" => sectors3,
                        "fd_cats" => ["consumption"],
                        "va_cats" => ["labor"],
                        "unit" => "USD",
                        "year" => 2025,
                    ),
                ),
                ctx;
                save = "io3.jld2",
            )
            io3 = Friedman.load_handle("io3.jld2"; ctx = ctx, cache = nothing)
            @test io3 isa _MEM.IOData
            @test io3.sectors == sectors3
            @test maximum(abs.(io3.x .- x3)) < 1e-12

            # io.leontief + closed-form (I - A)^(-1) analytical oracle via wire JSON table
            _, env_leo = _dmi_exec_ok("io.leontief", Dict{String,Any}("handle" => "io3.jld2"), ctx)
            A_exact = Z3 * Diagonal(1.0 ./ x3)
            L_exact = inv(Matrix{Float64}(I, 3, 3) - A_exact)
            A_cli = _dmi_pair_table_to_matrix(env_leo["tables"][1], sectors3, "A")
            L_cli = _dmi_pair_table_to_matrix(env_leo["tables"][1], sectors3, "L")
            @test maximum(abs.(A_cli .- A_exact)) < 1e-12
            @test maximum(abs.(L_cli .- L_exact)) < 1e-10
            @test maximum(abs.(L_cli * vec(Y3) .- x3)) < 1e-10

            # LeontiefModel & GhoshModel are JLD2 v2 serializable in MEM v2.2.2 (M222-03)
            _dmi_exec_ok("io.leontief", Dict{String,Any}("handle" => "io3.jld2"), ctx; save = "leo3.jld2")
            leo3 = Friedman.load_handle("leo3.jld2"; ctx = ctx, cache = nothing)
            @test leo3 isa _MEM.LeontiefModel
            @test maximum(abs.(leo3.L .- L_exact)) < 1e-10

            # io.ghosh + closed-form (I - B)^(-1) analytical oracle via wire JSON table + JLD2 save/load + plot
            _, env_gh = _dmi_exec_ok("io.ghosh", Dict{String,Any}("handle" => "io3.jld2"), ctx; save = "gh3.jld2")
            gh3 = Friedman.load_handle("gh3.jld2"; ctx = ctx, cache = nothing)
            @test gh3 isa _MEM.GhoshModel
            B_exact = Diagonal(1.0 ./ x3) * Z3
            G_exact = inv(Matrix{Float64}(I, 3, 3) - B_exact)
            B_cli = _dmi_pair_table_to_matrix(env_gh["tables"][1], sectors3, "B")
            G_cli = _dmi_pair_table_to_matrix(env_gh["tables"][1], sectors3, "G")
            @test maximum(abs.(B_cli .- B_exact)) < 1e-12
            @test maximum(abs.(G_cli .- G_exact)) < 1e-10
            @test maximum(abs.(gh3.G .- G_exact)) < 1e-10
            _dmi_exec_ok("plot", Dict{String,Any}("handle" => "gh3.jld2", "out" => "gh3.svg"), ctx)
            @test isfile(joinpath(dir, "gh3.svg")) && filesize(joinpath(dir, "gh3.svg")) > 100

            # io.multipliers (output multipliers equal column sums of Leontief inverse)
            _dmi_exec_ok(
                "io.multipliers",
                Dict{String,Any}("handle" => "io3.jld2", "kind" => "output"),
                ctx;
                save = "mult3.jld2",
            )
            mult3 = Friedman.load_handle("mult3.jld2"; ctx = ctx, cache = nothing)
            @test mult3 isa _MEM.IOMultipliers
            @test maximum(abs.(mult3.values .- vec(sum(L_exact; dims = 1)))) < 1e-10

            # io.linkages & io.key-sectors
            _dmi_exec_ok(
                "io.linkages",
                Dict{String,Any}("handle" => "io3.jld2", "forward" => "ghosh"),
                ctx;
                save = "link3.jld2",
            )
            link3 = Friedman.load_handle("link3.jld2"; ctx = ctx, cache = nothing)
            @test link3 isa _MEM.LinkageResult
            @test length(link3.Ui) == 3 && length(link3.Uj) == 3

            _, env_ks = _dmi_exec_ok("io.key-sectors", Dict{String,Any}("handle" => "io3.jld2"), ctx)
            @test Int(env_ks["tables"][1]["nrows_total"]) == 3

            # io.hypothetical-extraction
            _dmi_exec_ok(
                "io.hypothetical-extraction",
                Dict{String,Any}("handle" => "io3.jld2", "sectors" => ["mfg"], "mode" => "complete"),
                ctx;
                save = "ext3.jld2",
            )
            ext3 = Friedman.load_handle("ext3.jld2"; ctx = ctx, cache = nothing)
            @test ext3 isa _MEM.ExtractionResult
            @test ext3.total_loss > 0.0

            # io.price-model (cost-push dual oracle: dp = L' * dv)
            dv_shock = [0.10, 0.0, 0.0]
            _dmi_exec_ok(
                "io.price-model",
                Dict{String,Any}("handle" => "io3.jld2", "dva" => dv_shock, "mode" => "leontief"),
                ctx;
                save = "price3.jld2",
            )
            price3 = Friedman.load_handle("price3.jld2"; ctx = ctx, cache = nothing)
            @test price3 isa _MEM.PriceModelResult
            @test maximum(abs.(price3.dp .- (L_exact' * dv_shock))) < 1e-10

            # Baqaee-Farhi production network + Hulten first-order theorem oracle
            _dmi_exec_ok(
                "io.bf.network",
                Dict{String,Any}("handle" => "io3.jld2", "theta" => 1.0, "sigma" => 1.0, "mu" => 1.0),
                ctx;
                save = "bf_cd.jld2",
            )
            domar_exact = x3 ./ sum(va3)

            _, env_domar = _dmi_exec_ok("io.bf.domar", Dict{String,Any}("handle" => "bf_cd.jld2"), ctx)
            @test maximum(abs.(Float64.(env_domar["tables"][1]["columns"]["cost_domar"]) .- domar_exact)) < 1e-10

            _dmi_exec_ok(
                "io.bf.hulten",
                Dict{String,Any}("handle" => "bf_cd.jld2", "hessian" => "full", "elasticities" => true),
                ctx;
                save = "bf_hulten.jld2",
            )
            hulten_obj = Friedman.load_handle("bf_hulten.jld2"; ctx = ctx, cache = nothing)
            @test hulten_obj isa _MEM.BFLocal
            @test maximum(abs.(hulten_obj.first_order .- domar_exact)) < 1e-10

            # Under Cobb-Douglas efficient economy (theta=sigma=mu=1), Hulten is exact: dlogY == lambda' * dlogA
            dlogA = [0.05, -0.02, 0.03]
            hulten_exact = dot(domar_exact, dlogA)
            _dmi_exec_ok(
                "io.bf.equilibrium",
                Dict{String,Any}("handle" => "bf_cd.jld2", "dlog_a" => dlogA),
                ctx;
                save = "bf_eq_cd.jld2",
            )
            eq_cd = Friedman.load_handle("bf_eq_cd.jld2"; ctx = ctx, cache = nothing)
            @test eq_cd isa _MEM.BFEquilibrium
            @test eq_cd.converged === true
            @test abs(eq_cd.hulten - hulten_exact) < 1e-10
            @test abs(eq_cd.dlogY - hulten_exact) < 1e-10

            # Under non-unit CES elasticities (theta=0.5, sigma=0.5), small shock agrees with Hulten to O(eps^2)
            _dmi_exec_ok(
                "io.bf.network",
                Dict{String,Any}("handle" => "io3.jld2", "theta" => 0.5, "sigma" => 0.5, "mu" => 1.0),
                ctx;
                save = "bf_ces.jld2",
            )
            dlogA_small = [1.0e-4, 0.0, 0.0]
            _dmi_exec_ok(
                "io.bf.equilibrium",
                Dict{String,Any}("handle" => "bf_ces.jld2", "dlog_a" => dlogA_small),
                ctx;
                save = "bf_eq_ces.jld2",
            )
            eq_ces = Friedman.load_handle("bf_eq_ces.jld2"; ctx = ctx, cache = nothing)
            @test eq_ces.converged === true
            @test abs(eq_ces.dlogY - dot(domar_exact, dlogA_small)) < 1e-6

            # End-to-end CLI dispatch check for io.leontief
            code_io, out_io = Friedman.dispatch(["io", "leontief", "--handle", "io3.jld2"]; ctx = ctx)
            @test code_io == 0
            @test assert_envelope_v2(out_io)["op"] == "io.leontief"
        end

        @testset "JLD2 round-trip and report parity across data & IO handles" begin
            ts_obj = Friedman.load_handle("loaded_ts.jld2"; ctx = ctx, cache = nothing)
            desc_obj = Friedman.load_handle("desc_ts.jld2"; ctx = ctx, cache = nothing)
            io3 = Friedman.load_handle("io3.jld2"; ctx = ctx, cache = nothing)
            mult3 = Friedman.load_handle("mult3.jld2"; ctx = ctx, cache = nothing)
            price3 = Friedman.load_handle("price3.jld2"; ctx = ctx, cache = nothing)
            eq_cd = Friedman.load_handle("bf_eq_cd.jld2"; ctx = ctx, cache = nothing)

            @test assert_jld2_roundtrip(ts_obj, dir) isa _MEM.TimeSeriesData
            @test assert_jld2_roundtrip(io3, dir) isa _MEM.IOData
            @test assert_jld2_roundtrip(mult3, dir) isa _MEM.IOMultipliers
            @test assert_jld2_roundtrip(price3, dir) isa _MEM.PriceModelResult
            @test assert_jld2_roundtrip(eq_cd, dir) isa _MEM.BFEquilibrium

            for (fname, target) in (("desc_ts.jld2", desc_obj), ("mult3.jld2", mult3), ("price3.jld2", price3), ("bf_eq_cd.jld2", eq_cd))
                code_r, rep_txt = Friedman.dispatch(["report", "--handle", fname, "--format", "text"]; ctx = ctx)
                @test code_r == 0
                assert_report_parity(target, rep_txt; backend = :text)
            end
        end
    end
end
