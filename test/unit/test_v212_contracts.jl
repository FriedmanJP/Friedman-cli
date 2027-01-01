# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

using Test
using JSON3
using LinearAlgebra
using Printf
using Random
using Tables
using MacroEconometricModels
using Friedman

const _V212_MEM = MacroEconometricModels

function _v212_kv_map(tbl)::Dict{String,Any}
    cols = tbl.columns
    ks = cols[:key]
    vs = cols[:value]
    return Dict{String,Any}(String(k) => v for (k, v) in zip(ks, vs))
end

function _v212_fmt4(x::Float64)::String
    xf = x == 0.0 ? 0.0 : x
    s = Printf.@sprintf("%.4f", xf)
    return s == "-0.0000" ? "0.0000" : s
end

function _v212_collect_static_error_codes(src_dir::AbstractString)::Vector{String}
    rx = r"FrdcError\s*\(\s*\"((?:internal|usage|data|spec|model|env)/[a-z0-9-]+)\""
    codes = Set{String}()
    for (dir, _, files) in walkdir(src_dir)
        for f in files
            endswith(f, ".jl") || continue
            raw = read(joinpath(dir, f), String)
            for m in eachmatch(rx, raw)
                push!(codes, String(m.captures[1]))
            end
        end
    end
    return sort!(collect(codes))
end

function _v212_str_dict(obj)::Dict{String,String}
    return Dict{String,String}(String(k) => String(v) for (k, v) in pairs(obj))
end

function _v212_report_no_conf_level_types()::Vector{DataType}
    out = Set{DataType}()
    for m in methods(_V212_MEM.report)
        sig = Base.unwrap_unionall(m.sig)
        (sig isa DataType && length(sig.parameters) == 3 && sig.parameters[2] <: IO) || continue
        t = Base.unwrap_unionall(sig.parameters[3])
        (t isa DataType && !isabstracttype(t)) || continue
        eff_m = m
        if isconcretetype(t)
            eff_m = try
                which(_V212_MEM.report, Tuple{IO,t})
            catch
                m
            end
        end
        kws = try
            Base.kwarg_decl(eff_m)
        catch
            Symbol[]
        end
        if !(:conf_level in kws) && !any(k -> endswith(string(k), "..."), kws)
            push!(out, t)
        end
    end
    return sort!(collect(out); by = t -> string(nameof(t)))
end

function _v212_write_csv(path::String, cols::Vector{Pair{String,Vector{Float64}}})
    n = length(last(cols[1]))
    open(path, "w") do io
        println(io, join([first(c) for c in cols], ","))
        for i in 1:n
            println(io, join([Printf.@sprintf("%.17g", last(c)[i]) for c in cols], ","))
        end
    end
    return path
end

@testset "v2.1.2 / MEM v2.2.3 Regression Contracts (#446-#455)" begin
    repo_root = normpath(joinpath(@__DIR__, "..", ".."))

    mktempdir() do dir
        ctx = Friedman.ExecutionContext(;
            request_id = "v212-contracts",
            cwd = dir,
            data_root = dir,
            seed = UInt64(212),
        )
        var_fit = fixture_var_fit()
        ts_fit = fixture_ts_data()
        Friedman.save_handle(var_fit, "var.jld2"; ctx = ctx)
        Friedman.save_handle(ts_fit, "ts.jld2"; ctx = ctx)
        Friedman.save_handle(var_fit, "ws.jld2#v1"; ctx = ctx)

        @testset "1. #446 Fail-closed post-estimation enums & pvar min_lag_endo default" begin
            env_svar = Friedman.execute_op("estimate.multivariate.svar", Dict{String,Any}(
                "handle" => "var.jld2", "pattern" => "recursive", "n_starts" => 1, "max_iter" => 100,
            ), ctx; save = "svar.jld2")
            @test env_svar.status == "ok"

            env_lp = Friedman.execute_op("estimate.multivariate.lp", Dict{String,Any}(
                "data" => "ts.jld2", "shock" => var_fit.varnames[1], "horizons" => 4, "lags" => 2,
            ), ctx; save = "lp.jld2")
            @test env_lp.status == "ok"

            # Unknown irf --ci-method fails closed with exit 2
            e_ban = Friedman.execute_op("irf", Dict{String,Any}(
                "handle" => "var.jld2", "horizons" => 4, "ci_method" => "banana",
            ), ctx)
            @test e_ban.status == "error" && e_ban.error.code == "usage/invalid-choice" && e_ban.error.exit_code == 2
            @test e_ban.error.retryable === false && e_ban.error.fixable_by_args === true
            assert_error_self_healing(e_ban.error; expected_exit = 2)

            # VARModel rejects LP-only analytical bands; accepts theoretical cholesky bands with finite non-zero widths
            e_va = Friedman.execute_op("irf", Dict{String,Any}(
                "handle" => "var.jld2", "horizons" => 4, "ci_method" => "analytical",
            ), ctx)
            @test e_va.status == "error" && e_va.error.code == "spec/unsupported-model" && e_va.error.exit_code == 4

            env_vth = Friedman.execute_op("irf", Dict{String,Any}(
                "handle" => "var.jld2", "horizons" => 4, "method" => "cholesky", "ci_method" => "theoretical",
            ), ctx)
            @test env_vth.status == "ok"
            cols_th = env_vth.tables[1].columns
            lo_th = hasproperty(cols_th, :lower) ? Float64.(cols_th.lower) : Float64.(cols_th.ci_lower)
            hi_th = hasproperty(cols_th, :upper) ? Float64.(cols_th.upper) : Float64.(cols_th.ci_upper)
            @test all(isfinite, lo_th) && all(isfinite, hi_th) && any(i -> hi_th[i] > lo_th[i], eachindex(lo_th))

            # SVARModel rejects theoretical (previously silent zero bands); LPModel accepts analytical
            e_st = Friedman.execute_op("irf", Dict{String,Any}(
                "handle" => "svar.jld2", "horizons" => 4, "ci_method" => "theoretical",
            ), ctx)
            @test e_st.status == "error" && e_st.error.code == "spec/unsupported-model" && e_st.error.exit_code == 4

            env_lpa = Friedman.execute_op("irf", Dict{String,Any}(
                "handle" => "lp.jld2", "horizons" => 4, "ci_method" => "analytical",
            ), ctx)
            @test env_lpa.status == "ok"

            # fevd, hd, forecast.run, residuals --kind fail-closed validation
            for (op_id, kw_bad, kw_unsup) in (
                ("fevd", Dict{String,Any}("handle" => "var.jld2", "horizons" => 4, "ci_method" => "banana"),
                         Dict{String,Any}("handle" => "var.jld2", "horizons" => 4, "method" => "r2")),
                ("hd", Dict{String,Any}("handle" => "var.jld2", "ci_method" => "banana"),
                       Dict{String,Any}("handle" => "var.jld2", "ci_method" => "bootstrap")),
                ("forecast.run", Dict{String,Any}("handle" => "var.jld2", "horizons" => 3, "ci_method" => "banana"),
                                 Dict{String,Any}("handle" => "var.jld2", "horizons" => 3, "ci_method" => "analytical")),
                ("residuals", Dict{String,Any}("handle" => "var.jld2", "kind" => "banana"),
                              Dict{String,Any}("handle" => "var.jld2", "kind" => "response")),
            )
                eb = Friedman.execute_op(op_id, kw_bad, ctx)
                @test eb.status == "error" && eb.error.code == "usage/invalid-choice" && eb.error.exit_code == 2
                eu = Friedman.execute_op(op_id, kw_unsup, ctx)
                @test eu.status == "error" && eu.error.code == "spec/unsupported-model" && eu.error.exit_code == 4
            end
            @test Friedman.execute_op("forecast.run", Dict{String,Any}(
                "handle" => "var.jld2", "horizons" => 3, "ci_method" => "analytic",
            ), ctx).status == "ok"

            # MEM v2.2.3 (#1171): estimate.multivariate.pvar --min-lag-endo defaults to nothing
            pvar_spec = Friedman.get_op("estimate.multivariate.pvar")
            @test pvar_spec !== nothing
            mle_param = only(filter(p -> p.name === :min_lag_endo, pvar_spec.params))
            @test mle_param.default === nothing
        end

        @testset "2. #447 Near-singular conditioning, omitted row masking & task-scoped @warn capture" begin
            n = 40
            x1 = collect(1.0:Float64(n))
            # res_norm/c_norm ~ 1.49e-9 > MEM's 1e-10 MGS threshold, while cond_eq ~ 6.7e8 > 1e7
            x2_near = 2.0 .* x1 .+ 1e-7 .* cos.(x1)
            y_near = 1.0 .+ 3.0 .* x1 .+ 0.2 .* sin.(2.0 .* x1)
            _v212_write_csv(joinpath(dir, "near_collin.csv"), ["y" => y_near, "x1" => x1, "x2" => x2_near])

            e_sing = Friedman.execute_op("estimate.regression.reg", Dict{String,Any}(
                "data" => "near_collin.csv", "depvar" => "y", "indepvars" => ["x1", "x2"], "collinearity" => "error",
            ), ctx)
            @test e_sing.status == "error" && e_sing.error.code == "model/singular" && e_sing.error.exit_code == 5
            @test e_sing.error.retryable === false && e_sing.error.fixable_by_args === true

            x2_exact = 2.0 .* x1
            y_exact = 1.5 .+ 2.5 .* x1 .+ 0.3 .* sin.(x1)
            _v212_write_csv(joinpath(dir, "exact_collin.csv"), ["y" => y_exact, "x1" => x1, "x2" => x2_exact])

            ctx_om = Friedman.child_context(ctx)
            env_om = Friedman.execute_op("estimate.regression.reg", Dict{String,Any}(
                "data" => "exact_collin.csv", "depvar" => "y", "indepvars" => ["x1", "x2"], "collinearity" => "omit",
            ), ctx_om)
            @test env_om.status == "ok"
            @test !isempty(env_om.warnings)
            @test any(w -> occursin("Omitted collinear", w), env_om.warnings)
            @test isempty(strip(Friedman.take_stderr_string!(ctx_om)))

            parsed_om = assert_envelope_v2(Friedman.render_output(env_om, ctx_om))
            tbl_om = parsed_om["tables"][1]
            @test tbl_om["columns"]["omitted"] == [false, false, true]
            nf_om = tbl_om["nonfinite"]
            for mc in ("estimate", "std_error", "stat", "p_value", "ci_lower", "ci_upper")
                @test tbl_om["columns"][mc][3] === nothing
                @test nf_om[mc]["2"] == "NaN"
            end

            # Task-scoped @warn capture across execute_op, dag, and sweep with empty raw stderr
            ctx_opw = Friedman.child_context(ctx)
            rc_opw, out_opw = Friedman.dispatch(String["math", "lrvar", "--data", ":denmark", "--col", "LRM", "--prewhiten"]; ctx = ctx_opw)
            @test rc_opw == 0 && !isempty(assert_envelope_v2(out_opw)["warnings"])
            @test isempty(strip(Friedman.take_stderr_string!(ctx_opw)))

            warn_dag = Dict{String,Any}(
                "schema_version" => 2,
                "nodes" => Any[Dict{String,Any}(
                    "id" => "lr1", "op" => "math.lrvar",
                    "params" => Dict{String,Any}("data" => ":denmark", "col" => "LRM", "prewhiten" => true),
                )],
            )
            ctx_dw = Friedman.child_context(ctx)
            rc_dw, out_dw = Friedman.dispatch(String["run", JSON3.write(warn_dag)]; ctx = ctx_dw)
            env_dw = assert_envelope_v2(out_dw)
            @test rc_dw == 0 && !isempty(env_dw["warnings"])
            @test !isempty(env_dw["nodes"]["lr1"]["warnings"])
            @test isempty(strip(Friedman.take_stderr_string!(ctx_dw)))

            ctx_sw = Friedman.child_context(ctx)
            rc_sw, out_sw = Friedman.dispatch(String[
                "sweep", "--op", "math.lrvar",
                "--base-params", "{\"data\":\":denmark\",\"col\":\"LRM\",\"prewhiten\":true}",
                "--grid", "{\"kernel\":[\"bartlett\"]}",
            ]; ctx = ctx_sw)
            @test rc_sw == 0 && !isempty(assert_envelope_v2(out_sw)["warnings"])
            @test isempty(strip(Friedman.take_stderr_string!(ctx_sw)))
        end

        @testset "3. #448 Hypothesis test methodology metadata disclosure" begin
            env_adf = Friedman.execute_op("test.adf", Dict{String,Any}("data" => ":nile", "lags" => "1", "trend" => "constant"), ctx)
            @test env_adf.status == "ok" && haskey(env_adf.meta, "test_metadata")
            md_adf = env_adf.meta["test_metadata"]
            @test md_adf["cv_method"] == "mackinnon1996+cheung_lai1995"
            @test md_adf["pvalue_method"] == "mackinnon1996+cheung_lai1995"
            @test md_adf["lags"] == 1 && md_adf["nobs"] == 98

            env_pp = Friedman.execute_op("test.pp", Dict{String,Any}("data" => ":nile", "trend" => "constant"), ctx)
            @test env_pp.status == "ok" && env_pp.meta["test_metadata"]["cv_method"] == "mackinnon1996+cheung_lai1995"

            env_urs = Friedman.execute_op("test.unit-root-summary", Dict{String,Any}("data" => ":nile", "trend" => "none"), ctx)
            @test env_urs.status == "ok" && haskey(env_urs.meta, "test_metadata")
            md_urs = env_urs.meta["test_metadata"]
            @test md_urs["test"] == "unit_root_summary"
            @test md_urs["per_test"]["adf"]["cv_method"] == "mackinnon1996+cheung_lai1995"
            @test md_urs["per_test"]["pp"]["cv_method"] == "mackinnon1996+cheung_lai1995"
            @test occursin("trend=:none", md_urs["note"])

            env_norm = Friedman.execute_op("test.normality-summary", Dict{String,Any}("handle" => "var.jld2"), ctx)
            @test env_norm.status == "ok" && haskey(env_norm.meta, "test_metadata")
            @test env_norm.meta["test_metadata"]["test"] == "normality_summary"
            @test haskey(env_norm.meta["test_metadata"], "h0")

            env_wiv = Friedman.execute_op("test.weak-instruments", Dict{String,Any}("f_stats" => [6.5, 14.2], "threshold" => 10.0), ctx)
            @test env_wiv.status == "ok" && haskey(env_wiv.meta, "test_metadata")
            md_wiv = env_wiv.meta["test_metadata"]
            @test md_wiv["cv_method"] == "staiger_stock_rule_of_thumb"
            @test md_wiv["threshold"] == 10.0
        end

        @testset "4. #449 MSModel 6 views, 68% CI parity & _report_supports_conf_level invariant" begin
            env_ms = Friedman.execute_op("estimate.timeseries.ms-ar", Dict{String,Any}(
                "data" => ":gnp_hamilton", "ar_order" => 4, "k_regimes" => 2,
                "switching_variance" => false, "max_iter" => 100,
            ), ctx; save = "ms_gnp.jld2")
            @test env_ms.status == "ok"
            @test [t.name for t in env_ms.tables] == [
                "result", "transition", "regime_dynamics", "fit", "smoothed_probs", "filtered_probs",
            ]
            @test env_ms.tables[1].conf_level !== nothing && isapprox(env_ms.tables[1].conf_level, 0.68; atol = 1e-12)

            ms_obj = Friedman.load_handle("ms_gnp.jld2"; ctx = ctx, cache = nothing)
            @test !Friedman._report_supports_conf_level(typeof(ms_obj))
            @test Friedman.default_coef_conf_level(ms_obj) === nothing
            rep_ms, _ = Friedman.render_report(ms_obj; backend = :text)
            lo1 = _v212_fmt4(Float64(env_ms.tables[1].columns.ci_lower[1]))
            hi1 = _v212_fmt4(Float64(env_ms.tables[1].columns.ci_upper[1]))
            @test occursin(lo1, rep_ms) && occursin(hi1, rep_ms)

            # Verify >= 28 report-bearing MEM types lacking conf_level kwarg are never forced to 0.95
            no_cl_types = _v212_report_no_conf_level_types()
            @test length(no_cl_types) >= 28
            for dt in no_cl_types
                if isconcretetype(dt)
                    @test !Friedman._report_supports_conf_level(dt)
                end
            end
        end

        @testset "5. #450 Callaway-Sant'Anna uniform bands, cband, aggregates & MEM v2.2.3 omitted horizons" begin
            env_cs = Friedman.execute_op("estimate.regression.did", Dict{String,Any}(
                "data" => ":mpdta", "outcome" => "lemp", "treatment" => "first_treat",
                "method" => "callaway_santanna", "n_boot" => 50,
            ), ctx)
            @test env_cs.status == "ok"
            @test env_cs.tables[1].band_type == "uniform"
            @test isapprox(env_cs.tables[1].conf_level, 0.90; atol = 1e-12)
            @test env_cs.tables[1].crit_value !== nothing && env_cs.tables[1].crit_value > 1.7
            tnames_cs = String[t.name for t in env_cs.tables]
            @test "overall" in tnames_cs && "group_time_att" in tnames_cs

            env_cs95 = Friedman.execute_op("estimate.regression.did", Dict{String,Any}(
                "data" => ":mpdta", "outcome" => "lemp", "treatment" => "first_treat",
                "method" => "callaway_santanna", "n_boot" => 50, "conf_level" => 0.95,
            ), ctx)
            @test env_cs95.status == "ok" && env_cs95.tables[1].band_type == "uniform"
            @test env_cs95.tables[1].crit_value > env_cs.tables[1].crit_value

            env_pw = Friedman.execute_op("estimate.regression.did", Dict{String,Any}(
                "data" => ":mpdta", "outcome" => "lemp", "treatment" => "first_treat",
                "method" => "callaway_santanna", "n_boot" => 50, "cband" => false,
            ), ctx)
            @test env_pw.status == "ok" && env_pw.tables[1].band_type == "pointwise"
            @test isapprox(env_pw.tables[1].crit_value, 1.6448536269514722; atol = 1e-4)

            env_agg = Friedman.execute_op("estimate.regression.did", Dict{String,Any}(
                "data" => ":mpdta", "outcome" => "lemp", "treatment" => "first_treat",
                "method" => "callaway_santanna", "n_boot" => 50, "aggregate" => "all",
            ), ctx)
            @test env_agg.status == "ok"
            agg_names = Set(String[t.name for t in env_agg.tables])
            @test issubset(Set(["result", "overall", "group_time_att", "simple", "group", "calendar"]), agg_names)
            p_agg = assert_envelope_v2(Friedman.render_output(env_agg, ctx))
            simple_tbl = only(filter(t -> t["name"] == "simple", p_agg["tables"]))
            @test simple_tbl["columns"]["std_error"][1] === nothing
            @test simple_tbl["nonfinite"]["std_error"]["0"] == "NaN"

            # MEM v2.2.3 (#1176): --horizon 5 --leads 3 triggers omitted horizons e=4,5 as null + nonfinite="NaN"
            env_omh = Friedman.execute_op("estimate.regression.did", Dict{String,Any}(
                "data" => ":mpdta", "outcome" => "lemp", "treatment" => "first_treat",
                "method" => "callaway_santanna", "n_boot" => 50, "horizon" => 5, "leads" => 3,
            ), ctx)
            @test env_omh.status == "ok"
            p_omh = assert_envelope_v2(Friedman.render_output(env_omh, ctx))
            r_omh = p_omh["tables"][1]
            et_col = Int[Int(x) for x in r_omh["columns"]["event_time"]]
            for h_miss in (4, 5)
                idx = findfirst(==(h_miss), et_col)
                @test idx !== nothing
                @test r_omh["columns"]["estimate"][idx] === nothing
                @test r_omh["nonfinite"]["estimate"][string(idx - 1)] == "NaN"
            end

            # Single-op head truncation & spill preserve conf_level, band_type, crit_value
            tp_cs_orig = env_cs.tables[1]
            tp_cs_head = Friedman._truncate_table_head(tp_cs_orig, 1)
            @test tp_cs_head.nrows_returned == 1 && tp_cs_head.truncated === true
            @test tp_cs_head.conf_level == tp_cs_orig.conf_level
            @test tp_cs_head.band_type == tp_cs_orig.band_type
            @test tp_cs_head.crit_value == tp_cs_orig.crit_value
            orig_cs_bytes = ncodeunits(Friedman.render_output(env_cs, ctx))
            ctx_cs_sp = Friedman.child_context(ctx; max_output_bytes = max(1, orig_cs_bytes - 100))
            env_cs_sp = Friedman.apply_output_budget_spill(env_cs, ctx_cs_sp)
            @test any(a -> a.kind == "spill", env_cs_sp.artifacts)
            @test !isempty(env_cs_sp.tables) && env_cs_sp.tables[1].name == "result"
            @test env_cs_sp.tables[1].conf_level == tp_cs_orig.conf_level
            @test env_cs_sp.tables[1].band_type == tp_cs_orig.band_type
            @test env_cs_sp.tables[1].crit_value == tp_cs_orig.crit_value
        end

        @testset "6. #451 --data alias on data/io ops, conflict guard & RFC 6902 move patch" begin
            @test Friedman.execute_op("data.describe", Dict{String,Any}("data" => ":fred_md"), ctx).status == "ok"
            @test Friedman.execute_op("io.leontief", Dict{String,Any}("data" => ":wiot"), ctx).status == "ok"

            e_conf = Friedman.execute_op("io.leontief", Dict{String,Any}("data" => ":wiot", "handle" => ":wiot"), ctx)
            @test e_conf.status == "error" && e_conf.error.code == "usage/conflicting-options" && e_conf.error.exit_code == 2

            e_typo = Friedman.execute_op("estimate.regression.reg", Dict{String,Any}(
                "data" => ":stackloss", "depvar" => "stack_loss", "indepvar" => ["Air_Flow"],
            ), ctx)
            @test e_typo.status == "error" && e_typo.error.code == "usage/unknown-param" && e_typo.error.exit_code == 2
            @test e_typo.error.retryable === false && e_typo.error.fixable_by_args === true
            @test e_typo.error.suggested_patch == Dict{String,Any}[
                Dict{String,Any}("op" => "move", "from" => "/params/indepvar", "path" => "/params/indepvars"),
            ]
        end

        @testset "7. #452 Non-finite null + nonfinite/_nonfinite in columnar, rows, ndjson & DAG" begin
            nt_nf = (
                k = ["a", "b", "c", "d", "e"],
                x = Union{Missing,Float64}[1.5, NaN, Inf, -Inf, missing],
            )
            ctx_col = Friedman.child_context(ctx; format = :json, table_layout = :columnar)
            p_col = assert_envelope_v2(Friedman.render_output(Friedman.ok_envelope("test.nf", nt_nf, ctx_col), ctx_col))
            @test p_col["tables"][1]["columns"]["x"] == Any[1.5, nothing, nothing, nothing, nothing]
            @test _v212_str_dict(p_col["tables"][1]["nonfinite"]["x"]) == Dict("1" => "NaN", "2" => "Inf", "3" => "-Inf")

            ctx_row = Friedman.child_context(ctx; format = :json, table_layout = :rows)
            p_row = assert_envelope_v2(Friedman.render_output(Friedman.ok_envelope("test.nf", nt_nf, ctx_row), ctx_row))
            @test [r[2] for r in p_row["tables"][1]["rows"]] == Any[1.5, nothing, nothing, nothing, nothing]
            @test _v212_str_dict(p_row["tables"][1]["nonfinite"]["x"]) == Dict("1" => "NaN", "2" => "Inf", "3" => "-Inf")

            ctx_nd = Friedman.child_context(ctx; format = :ndjson)
            nd_lines = filter(!isempty, split(Friedman.render_output(Friedman.ok_envelope("test.nf", nt_nf, ctx_nd), ctx_nd), '\n'))
            @test length(nd_lines) == 5
            @test JSON3.read(nd_lines[2])["x"] === nothing && JSON3.read(nd_lines[2])["_nonfinite"]["x"] == "NaN"
            @test JSON3.read(nd_lines[3])["x"] === nothing && JSON3.read(nd_lines[3])["_nonfinite"]["x"] == "Inf"
            @test JSON3.read(nd_lines[4])["x"] === nothing && JSON3.read(nd_lines[4])["_nonfinite"]["x"] == "-Inf"
            @test JSON3.read(nd_lines[5])["x"] === nothing && get(JSON3.read(nd_lines[5]), :_nonfinite, nothing) === nothing

            # DAG node table preserves null + 0-based nonfinite side-channel
            nf_dag = Dict{String,Any}(
                "schema_version" => 2,
                "nodes" => Any[Dict{String,Any}(
                    "id" => "did_nf", "op" => "estimate.regression.did", "emit" => true,
                    "params" => Dict{String,Any}(
                        "data" => ":mpdta", "outcome" => "lemp", "treatment" => "first_treat",
                        "method" => "callaway_santanna", "n_boot" => 30, "horizon" => 5, "leads" => 3,
                    ),
                )],
            )
            rc_nf, out_nf = Friedman.dispatch(String["run", JSON3.write(nf_dag)]; ctx = ctx)
            p_nf_dag = assert_envelope_v2(out_nf)
            @test rc_nf == 0 && haskey(p_nf_dag["nodes"]["did_nf"]["tables"][1], "nonfinite")
            @test any(==("NaN"), values(p_nf_dag["nodes"]["did_nf"]["tables"][1]["nonfinite"]["estimate"]))

            # Truncated/spilled DAG CS-DiD table prunes out-of-bounds nonfinite keys and omits empty nonfinite
            orig_did_tbl = p_nf_dag["nodes"]["did_nf"]["tables"][1]
            t_dag0 = Friedman._truncate_dag_table_dict(orig_did_tbl, 0)
            @test t_dag0["nrows_returned"] == 0 && t_dag0["truncated"] === true && !haskey(t_dag0, "nonfinite")
            est_nan_idxs = sort!(Int[parse(Int, string(k)) for (k, v) in pairs(orig_did_tbl["nonfinite"]["estimate"]) if string(v) == "NaN"])
            @test !isempty(est_nan_idxs)
            t_dag_mid = Friedman._truncate_dag_table_dict(orig_did_tbl, est_nan_idxs[1] + 1)
            @test haskey(t_dag_mid, "nonfinite")
            @test haskey(t_dag_mid["nonfinite"]["estimate"], string(est_nan_idxs[1]))
            for (_, cmap) in pairs(t_dag_mid["nonfinite"])
                @test !isempty(cmap)
                @test all(k -> 0 <= parse(Int, string(k)) < t_dag_mid["nrows_returned"], keys(cmap))
            end
            t_dag_pre = Friedman._truncate_dag_table_dict(orig_did_tbl, est_nan_idxs[1])
            if haskey(t_dag_pre, "nonfinite")
                for (_, cmap) in pairs(t_dag_pre["nonfinite"])
                    @test !isempty(cmap)
                    @test all(k -> 0 <= parse(Int, string(k)) < t_dag_pre["nrows_returned"], keys(cmap))
                end
            else
                @test !haskey(t_dag_pre, "nonfinite")
            end
            t_stale_nf = Friedman._truncate_dag_table_dict(Dict{String,Any}(
                "name" => "result", "nrows_total" => 2, "nrows_returned" => 0, "truncated" => true,
                "columns" => Dict{String,Any}("estimate" => Any[]),
                "nonfinite" => Dict{String,Any}("estimate" => Dict{String,String}("0" => "NaN")),
            ), 0)
            @test !haskey(t_stale_nf, "nonfinite")

            ctx_dag_sp = Friedman.child_context(ctx; max_output_bytes = 3500)
            rc_sp, out_sp = Friedman.dispatch(String["run", JSON3.write(nf_dag)]; ctx = ctx_dag_sp)
            p_sp = assert_envelope_v2(out_sp)
            @test rc_sp == 0 && any(a -> a["kind"] == "spill", p_sp["artifacts"])
            for tbl_sp in get(p_sp["nodes"]["did_nf"], "tables", Any[])
                if haskey(tbl_sp, "nonfinite")
                    nr_sp = Int(tbl_sp["nrows_returned"])
                    @test nr_sp > 0 && !isempty(tbl_sp["nonfinite"])
                    for (_, cmap) in pairs(tbl_sp["nonfinite"])
                        @test !isempty(cmap)
                        @test all(k -> 0 <= parse(Int, string(k)) < nr_sp, keys(cmap))
                    end
                end
            end
        end

        @testset "8. #453 Exhaustive error_policy determinism & data list ranking" begin
            src_codes = _v212_collect_static_error_codes(joinpath(repo_root, "src"))
            @test length(src_codes) >= 140
            extra_codes = String[
                "env/unsupported-platform", "env/missing-binary", "env/permission-denied",
                "env/timeout", "env/budget-exceeded", "env/queue-full",
                "data/corrupt-handle", "data/integrity-failed", "data/io-error", "data/not-found",
            ]
            for code in unique!(vcat(src_codes, extra_codes))
                pol = Friedman.error_policy(code)
                fe = Friedman.FrdcError(code, "policy probe"; retryable = !pol.retryable, fixable_by_args = !pol.fixable_by_args)
                @test fe.exit_code == pol.exit_code
                @test fe.retryable === pol.retryable
                @test fe.fixable_by_args === pol.fixable_by_args
                d = Friedman.error_to_dict(fe)
                @test d["retryable"] === pol.retryable && d["fixable_by_args"] === pol.fixable_by_args
            end

            e_dl = try
                Friedman.parse_cli_args(["data", "list"])
                nothing
            catch ex
                ex
            end
            @test e_dl isa Friedman.FrdcError && e_dl.code == "usage/unknown-command" && e_dl.exit_code == 2
            @test e_dl.retryable === false && e_dl.fixable_by_args === true
            @test e_dl.suggested_patch !== nothing
            @test any(p -> get(p, "op", "") == "replace" && get(p, "path", "") == "/op" && get(p, "value", "") == "data.example", e_dl.suggested_patch)
            @test any(p -> get(p, "op", "") == "add" && get(p, "path", "") == "/params/list" && get(p, "value", false) === true, e_dl.suggested_patch)

            e_ss = try
                Friedman.parse_cli_args(["structural", "steady_state"])
                nothing
            catch ex
                ex
            end
            @test e_ss isa Friedman.FrdcError && e_ss.code == "usage/unknown-command"
            @test e_ss.suggested_patch !== nothing
            @test any(p -> get(p, "op", "") == "replace" && get(p, "path", "") == "/op" && get(p, "value", "") == "structural.steady-state", e_ss.suggested_patch)
        end

        @testset "9. #454 Provenance stamps, diff_manifests ambiguity & export-script" begin
            for ref in ("var.jld2", "ws.jld2#v1")
                env_info = Friedman.execute_op("handle.info", Dict{String,Any}("handle" => ref), ctx)
                @test env_info.status == "ok"
                imap = _v212_kv_map(env_info.tables[1])
                @test imap["package_version"] == "2.2.3"
                @test imap["cli_version"] == "2.1.2"
                @test imap["mems_version"] == "2.2.3"
                @test !isempty(String(imap["cli_git_sha"]))
                if ispath(joinpath(repo_root, ".git")) || isfile(joinpath(repo_root, "share", "frdc", "build_info.json"))
                    @test lowercase(String(imap["cli_git_sha"])) != "unknown"
                end
                if isfile(joinpath(repo_root, "Manifest.toml"))
                    @test occursin(r"^[0-9a-f]{40}$", String(imap["mems_tree_sha1"]))
                end
            end

            # Verify build_info.json stamp parsing works on all hosts (including non-git reljobs/)
            stamp_path = joinpath(dir, "build_info.json")
            fake_tree = repeat("a", 40)
            write(stamp_path, JSON3.write(Dict{String,Any}(
                "cli_version" => "2.1.2",
                "cli_git_sha" => "deadbeef1234",
                "mems_version" => "2.2.3",
                "mems_tree_sha1" => fake_tree,
                "julia_version" => string(VERSION),
                "cpu_target" => "generic",
            )))
            st = Friedman._bi_read_stamp_file(stamp_path)
            @test st !== nothing
            @test st.cli_version == "2.1.2" && st.cli_git_sha == "deadbeef1234"
            @test st.mems_version == "2.2.3" && st.mems_tree_sha1 == fake_tree
            @test st.julia_version == string(VERSION) && st.cpu_target == "generic"

            reloaded = _V212_MEM.load_model(joinpath(dir, "var.jld2"); verify_integrity = true)
            @test reloaded isa _V212_MEM.VARModel

            dm_amb = Friedman.diff_manifests(
                Dict{String,Any}("package_version" => "unknown", "seed" => 1),
                Dict{String,Any}("package_version" => "2.2.3", "seed" => 1),
            )
            @test get(dm_amb, "provenance_ambiguous", false) === true
            @test dm_amb["matched"] === false

            env_es = Friedman.execute_op("handle.export-script", Dict{String,Any}("handle" => "var.jld2"), ctx)
            @test env_es.status == "ok" && haskey(env_es.reports, "text")
            script_txt = env_es.reports["text"]
            @test !occursin("unknown", lowercase(script_txt))
            @test Meta.parseall(script_txt) isa Expr
        end

        @testset "10. Reopen regressions (#82): DAG conf_level forwarding & structural.abcd choices" begin
            env_r90 = Friedman.execute_op("estimate.regression.reg", Dict{String,Any}(
                "data" => ":stackloss", "depvar" => "stack.loss", "conf_level" => 0.90,
            ), ctx)
            env_r95 = Friedman.execute_op("estimate.regression.reg", Dict{String,Any}(
                "data" => ":stackloss", "depvar" => "stack.loss", "conf_level" => 0.95,
            ), ctx)
            @test env_r90.status == "ok" && env_r95.status == "ok"
            lo90 = Float64(env_r90.tables[1].columns.ci_lower[1])
            lo95 = Float64(env_r95.tables[1].columns.ci_lower[1])
            @test !isapprox(lo90, lo95; atol = 1e-3)

            reg_dag = Dict{String,Any}(
                "schema_version" => 2,
                "nodes" => Any[Dict{String,Any}(
                    "id" => "r90", "op" => "estimate.regression.reg", "emit" => true, "report" => "text",
                    "params" => Dict{String,Any}("data" => ":stackloss", "depvar" => "stack.loss", "conf_level" => 0.90),
                )],
            )
            rc_r90, out_r90 = Friedman.dispatch(String["run", JSON3.write(reg_dag)]; ctx = ctx)
            p_r90 = assert_envelope_v2(out_r90)
            @test rc_r90 == 0
            r90_tbl = p_r90["nodes"]["r90"]["tables"][1]
            @test isapprox(Float64(r90_tbl["conf_level"]), 0.90; atol = 1e-12)
            @test isapprox(Float64(r90_tbl["columns"]["ci_lower"][1]), lo90; atol = 1e-10)
            @test !isapprox(Float64(r90_tbl["columns"]["ci_lower"][1]), lo95; atol = 1e-3)
            @test occursin(_v212_fmt4(lo90), p_r90["nodes"]["r90"]["reports"]["text"])

            abcd_spec = Friedman.get_op("structural.abcd")
            @test abcd_spec !== nothing
            red_p = only(filter(p -> p.name === :reduction, abcd_spec.params))
            @test red_p.choices == ["predetermined", "minimal", "none"]
        end
    end
end
