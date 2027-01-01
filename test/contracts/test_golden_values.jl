# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

using Test
using Random
using LinearAlgebra
using Statistics
using Printf
using JSON3
using MacroEconometricModels
using Friedman

const _GV_MEM = MacroEconometricModels

function _gv_exec_ok(op_id::String, params::Dict{String,Any}, ctx::Friedman.ExecutionContext; save = nothing)
    env = Friedman.execute_op(op_id, params, ctx; save = save)
    @test env.status == "ok" && env.op == op_id && env.error === nothing
    parsed = assert_envelope_v2(Friedman.render_output(env, ctx))
    @test parsed["status"] == "ok" && parsed["op"] == op_id
    return env, parsed
end

function _gv_dispatch_ok(args::Vector{String}, ctx::Friedman.ExecutionContext)::String
    code, out = Friedman.dispatch(args; ctx = ctx)
    @test code == 0
    return out
end

_gv_fval(x)::Float64 = x === nothing ? NaN : (x isa AbstractString ? (x == "NaN" ? NaN : x == "Inf" ? Inf : x == "-Inf" ? -Inf : parse(Float64, String(x))) : Float64(x))
function _gv_fcol(tbl::AbstractDict, col::String)::Vector{Float64}
    raw_col = tbl["columns"][col]
    nf_all = get(tbl, "nonfinite", nothing)
    nf_col = nf_all isa AbstractDict ? get(nf_all, col, nothing) : nothing
    out = Vector{Float64}(undef, length(raw_col))
    for (i, x) in enumerate(raw_col)
        if x === nothing && nf_col isa AbstractDict
            lbl = get(nf_col, string(i - 1), nothing)
            if lbl !== nothing
                out[i] = _gv_fval(String(lbl))
                continue
            end
        end
        out[i] = _gv_fval(x)
    end
    return out
end
_gv_scol(tbl::AbstractDict, col::String)::Vector{String} = String[String(x) for x in tbl["columns"][col]]

function _gv_lookup3(tbl::AbstractDict, h::Int, v::String, s::String, vcol::String = "value")::Float64
    cols = tbl["columns"]
    hs, vs, ss, vals = cols["horizon"], cols["variable"], cols["shock"], cols[vcol]
    for i in eachindex(hs)
        if Int(hs[i]) == h && String(vs[i]) == v && String(ss[i]) == s
            return _gv_fval(vals[i])
        end
    end
    return NaN
end

function _gv_lookup2(tbl::AbstractDict, h::Int, v::String, vcol::String = "value")::Float64
    cols = tbl["columns"]
    hs, vs, vals = cols["horizon"], cols["variable"], cols[vcol]
    for i in eachindex(hs)
        if Int(hs[i]) == h && String(vs[i]) == v
            return _gv_fval(vals[i])
        end
    end
    return NaN
end

function _gv_pair_matrix(tbl::AbstractDict, labels::Vector{String}, vcol::String)::Matrix{Float64}
    cols = tbl["columns"]
    si, sj, vs = cols["sector_i"], cols["sector_j"], cols[vcol]
    pos = Dict{String,Int}(lbl => i for (i, lbl) in enumerate(labels))
    M = fill(NaN, length(labels), length(labels))
    for k in eachindex(si)
        M[pos[String(si[k])], pos[String(sj[k])]] = Float64(vs[k])
    end
    return M
end

function _gv_fmt4(x::Float64)::String
    isnan(x) && return "NaN"
    isinf(x) && return x > 0 ? "Inf" : "-Inf"
    xf = x == 0.0 ? 0.0 : x
    ax = abs(xf)
    if ax < 5e-5
        return "0.0000"
    elseif ax >= 1e9
        return Printf.@sprintf("%.2e", xf)
    end
    s = Printf.@sprintf("%.4f", xf)
    return s == "-0.0000" ? "0.0000" : s
end

function _gv_hp_diff2(n::Int)::Matrix{Float64}
    D = zeros(Float64, n - 2, n)
    for i in 1:(n - 2)
        D[i, i] = 1.0; D[i, i + 1] = -2.0; D[i, i + 2] = 1.0
    end
    return D
end

@testset "Golden-Value Numerical & Contract Suite (20 Headline Operations)" begin
    mktempdir() do dir
        ctx = Friedman.ExecutionContext(;
            request_id = "golden-values", cwd = dir, data_root = dir,
            seed = UInt64(202606), rng = Random.Xoshiro(202606),
        )

        sl_ds = _GV_MEM.load_example(:stackloss)
        mroz_ds = _GV_MEM.load_example(:mroz)
        gr_ds = _GV_MEM.load_example(:grunfeld)
        dk_ds = _GV_MEM.load_example(:denmark)
        nile_ds = _GV_MEM.load_example(:nile)
        gnp_ds = _GV_MEM.load_example(:gnp_hamilton)
        wiot_ds = _GV_MEM.load_example(:wiot)

        @testset "1. OLS + HC1 (:stackloss & cleaned :mroz, 95%/90% CI & text parity)" begin
            _, p_sl = _gv_exec_ok("estimate.regression.reg",
                Dict{String,Any}("data" => ":stackloss", "depvar" => "stack.loss", "cov_type" => "hc1"),
                ctx; save = "ols_sl.jld2")
            tbl_sl = p_sl["tables"][1]
            yi = findfirst(==("stack.loss"), sl_ds.varnames)
            xi = Int[j for j in eachindex(sl_ds.varnames) if j != yi]
            y_sl = Vector{Float64}(sl_ds.data[:, yi])
            X_sl = hcat(ones(Float64, length(y_sl)), Matrix{Float64}(sl_ds.data[:, xi]))
            n_sl, k_sl = size(X_sl)
            XtXi_sl = inv(X_sl' * X_sl)
            b_sl = (X_sl' * X_sl) \ (X_sl' * y_sl)
            e_sl = y_sl .- X_sl * b_sl
            se_sl = sqrt.(diag((n_sl / (n_sl - k_sl)) * XtXi_sl * (X_sl' * Diagonal(e_sl .^ 2) * X_sl) * XtXi_sl))
            m_sl = Friedman.load_handle("ols_sl.jld2"; ctx = ctx, cache = nothing)
            ci95_sl = _GV_MEM.confint(m_sl; level = 0.95)
            est_sl, sec_sl = _gv_fcol(tbl_sl, "estimate"), _gv_fcol(tbl_sl, "std_error")
            lo95_sl, hi95_sl = _gv_fcol(tbl_sl, "ci_lower"), _gv_fcol(tbl_sl, "ci_upper")
            for j in 1:k_sl
                @test isapprox(est_sl[j], b_sl[j]; atol = 1e-10)
                @test isapprox(sec_sl[j], se_sl[j]; atol = 1e-10)
                @test isapprox(lo95_sl[j], ci95_sl[j, 1]; atol = 1e-10)
                @test isapprox(hi95_sl[j], ci95_sl[j, 2]; atol = 1e-10)
            end
            @test isapprox(est_sl, b_sl; atol = 1e-10)
            @test isapprox(sec_sl, se_sl; atol = 1e-10)
            @test isapprox(lo95_sl, ci95_sl[:, 1]; atol = 1e-10)
            @test isapprox(hi95_sl, ci95_sl[:, 2]; atol = 1e-10)
            @test isapprox(sum(e_sl), 0.0; atol = 1e-10)
            @test isapprox(X_sl' * e_sl, zeros(k_sl); atol = 1e-10)

            _, p_sl90 = _gv_exec_ok("estimate.regression.reg",
                Dict{String,Any}("data" => ":stackloss", "depvar" => "stack.loss", "cov_type" => "hc1", "conf_level" => 0.90), ctx)
            ci90_sl = _GV_MEM.confint(m_sl; level = 0.90)
            @test isapprox(_gv_fcol(p_sl90["tables"][1], "ci_lower"), ci90_sl[:, 1]; atol = 1e-10)
            @test isapprox(_gv_fcol(p_sl90["tables"][1], "ci_upper"), ci90_sl[:, 2]; atol = 1e-10)

            txt_sl95 = _gv_dispatch_ok(["--format", "text", "estimate", "regression", "reg", "--data", ":stackloss", "--depvar", "stack.loss"], ctx)
            @test occursin("95%", txt_sl95) && occursin(_gv_fmt4(b_sl[1]), txt_sl95) && occursin(_gv_fmt4(b_sl[2]), txt_sl95)

            _gv_exec_ok("data.dropna",
                Dict{String,Any}("handle" => ":mroz", "vars" => ["lwage", "educ", "exper", "expersq", "fatheduc", "motheduc"]),
                ctx; save = "mroz_clean.jld2")
            mroz_c = Friedman.load_handle("mroz_clean.jld2"; ctx = ctx, cache = nothing)
            @test size(mroz_c.data, 1) == 428
            _, p_mr = _gv_exec_ok("estimate.regression.reg",
                Dict{String,Any}("data" => "mroz_clean.jld2", "depvar" => "lwage", "indepvars" => ["educ", "exper", "expersq"], "cov_type" => "hc1"),
                ctx; save = "ols_mroz.jld2")
            tbl_mr = p_mr["tables"][1]
            y_mr = Vector{Float64}(mroz_c.data[:, findfirst(==("lwage"), mroz_c.varnames)])
            X_mr = hcat(ones(Float64, length(y_mr)), Matrix{Float64}(mroz_c.data[:, [findfirst(==(c), mroz_c.varnames) for c in ("educ", "exper", "expersq")]]))
            n_mr, k_mr = size(X_mr)
            b_mr = (X_mr' * X_mr) \ (X_mr' * y_mr)
            e_mr = y_mr .- X_mr * b_mr
            XtXi_mr = inv(X_mr' * X_mr)
            se_mr = sqrt.(diag((n_mr / (n_mr - k_mr)) * XtXi_mr * (X_mr' * Diagonal(e_mr .^ 2) * X_mr) * XtXi_mr))
            ci95_mr = _GV_MEM.confint(Friedman.load_handle("ols_mroz.jld2"; ctx = ctx, cache = nothing); level = 0.95)
            est_mr, sec_mr = _gv_fcol(tbl_mr, "estimate"), _gv_fcol(tbl_mr, "std_error")
            @test isapprox(est_mr, b_mr; atol = 1e-10)
            @test isapprox(est_mr[2], b_mr[2]; atol = 1e-10)
            @test isapprox(sec_mr, se_mr; atol = 1e-10)
            @test isapprox(sec_mr[2], se_mr[2]; atol = 1e-10)
            @test isapprox(_gv_fcol(tbl_mr, "ci_lower"), ci95_mr[:, 1]; atol = 1e-10)
            @test isapprox(_gv_fcol(tbl_mr, "ci_upper"), ci95_mr[:, 2]; atol = 1e-10)
        end

        @testset "2. IV / 2SLS (cleaned :mroz closed-form 2SLS, HC1 SE & 95% CIs)" begin
            mroz_c = Friedman.load_handle("mroz_clean.jld2"; ctx = ctx, cache = nothing)
            _, p_iv = _gv_exec_ok("estimate.regression.iv",
                Dict{String,Any}("data" => "mroz_clean.jld2", "depvar" => "lwage", "exog" => ["exper", "expersq"],
                    "endog" => ["educ"], "instruments" => ["fatheduc", "motheduc"], "cov_type" => "hc1"),
                ctx; save = "iv_mroz.jld2")
            tbl_iv = p_iv["tables"][1]
            ci_fn(nm) = findfirst(==(nm), mroz_c.varnames)
            y_iv = Vector{Float64}(mroz_c.data[:, ci_fn("lwage")])
            n_iv = length(y_iv)
            X_iv = hcat(ones(n_iv), mroz_c.data[:, ci_fn("exper")], mroz_c.data[:, ci_fn("expersq")], mroz_c.data[:, ci_fn("educ")])
            Z_iv = hcat(ones(n_iv), mroz_c.data[:, ci_fn("exper")], mroz_c.data[:, ci_fn("expersq")], mroz_c.data[:, ci_fn("fatheduc")], mroz_c.data[:, ci_fn("motheduc")])
            X_hat = Z_iv * ((Z_iv' * Z_iv) \ (Z_iv' * X_iv))
            bread = inv(X_hat' * X_iv)
            b_iv = bread * (X_hat' * y_iv)
            e_iv = y_iv .- X_iv * b_iv
            k_iv = size(X_iv, 2)
            se_iv = sqrt.(diag((n_iv / (n_iv - k_iv)) * bread * (X_hat' * Diagonal(e_iv .^ 2) * X_hat) * bread))
            ci95_iv = _GV_MEM.confint(Friedman.load_handle("iv_mroz.jld2"; ctx = ctx, cache = nothing); level = 0.95)
            est_iv, sec_iv = _gv_fcol(tbl_iv, "estimate"), _gv_fcol(tbl_iv, "std_error")
            @test isapprox(est_iv, b_iv; atol = 1e-9)
            @test isapprox(est_iv[1], b_iv[1]; atol = 1e-9)
            @test isapprox(est_iv[4], b_iv[4]; atol = 1e-9)
            @test isapprox(sec_iv, se_iv; atol = 1e-9)
            @test isapprox(sec_iv[4], se_iv[4]; atol = 1e-9)
            @test isapprox(_gv_fcol(tbl_iv, "ci_lower"), ci95_iv[:, 1]; atol = 1e-10)
            @test isapprox(_gv_fcol(tbl_iv, "ci_upper"), ci95_iv[:, 2]; atol = 1e-10)
            @test isapprox(X_hat' * e_iv, zeros(k_iv); atol = 1e-8)
        end

        @testset "3. Panel Fixed Effects (:grunfeld within-demeaned OLS & 95% CIs)" begin
            _, p_fe = _gv_exec_ok("estimate.regression.panel-reg",
                Dict{String,Any}("data" => ":grunfeld", "depvar" => "invest", "indepvars" => ["value", "capital"], "model" => "fe"),
                ctx; save = "fe_grunfeld.jld2")
            tbl_fe = p_fe["tables"][1]
            yi, v1, v2 = findfirst(==("invest"), gr_ds.varnames), findfirst(==("value"), gr_ds.varnames), findfirst(==("capital"), gr_ds.varnames)
            y_w = copy(Float64.(gr_ds.data[:, yi]))
            X_w = hcat(Float64.(gr_ds.data[:, v1]), Float64.(gr_ds.data[:, v2]))
            for g in unique(gr_ds.group_id)
                idx = findall(==(g), gr_ds.group_id)
                y_w[idx] .-= mean(y_w[idx]); X_w[idx, 1] .-= mean(X_w[idx, 1]); X_w[idx, 2] .-= mean(X_w[idx, 2])
            end
            b_fe = (X_w' * X_w) \ (X_w' * y_w)
            est_fe = _gv_fcol(tbl_fe, "estimate")
            ci95_fe = _GV_MEM.confint(Friedman.load_handle("fe_grunfeld.jld2"; ctx = ctx, cache = nothing); level = 0.95)
            @test isapprox(est_fe[1], b_fe[1]; atol = 1e-9)
            @test isapprox(est_fe[2], b_fe[2]; atol = 1e-9)
            @test isapprox(est_fe, b_fe; atol = 1e-9)
            @test isapprox(_gv_fcol(tbl_fe, "ci_lower"), ci95_fe[:, 1]; atol = 1e-10)
            @test isapprox(_gv_fcol(tbl_fe, "ci_upper"), ci95_fe[:, 2]; atol = 1e-10)
        end

        @testset "4. Difference-in-Differences (:mpdta Callaway-Sant'Anna)" begin
            _, p_did = _gv_exec_ok("estimate.regression.did",
                Dict{String,Any}("data" => ":mpdta", "outcome" => "lemp", "treatment" => "first_treat",
                    "method" => "callaway_santanna", "n_boot" => 50),
                ctx; save = "did_mpdta.jld2")
            tbl_did = p_did["tables"][1]
            m_did = Friedman.load_handle("did_mpdta.jld2"; ctx = ctx, cache = nothing)
            ref_did = _GV_MEM.estimate_did(_GV_MEM.load_example(:mpdta), "lemp", "first_treat";
                method = :callaway_santanna, n_boot = 50, rng = Random.Xoshiro(111))
            est_did, se_did = _gv_fcol(tbl_did, "estimate"), _gv_fcol(tbl_did, "std_error")
            lo_did, hi_did = _gv_fcol(tbl_did, "ci_lower"), _gv_fcol(tbl_did, "ci_upper")
            @test isapprox(est_did, Float64.(ref_did.att); atol = 1e-10, nans = true)
            @test isapprox(m_did.overall_att, ref_did.overall_att; atol = 1e-10)
            @test isapprox(est_did, Float64.(m_did.att); atol = 1e-12, nans = true)
            @test isapprox(se_did, Float64.(m_did.se); atol = 1e-12, nans = true)
            @test isapprox(lo_did, Float64.(m_did.ci_lower); atol = 1e-12, nans = true)
            @test isapprox(hi_did, Float64.(m_did.ci_upper); atol = 1e-12, nans = true)
            om_did = length(m_did.omitted) == length(est_did) ? Bool.(m_did.omitted) : falses(length(est_did))
            active_did = findall(!, om_did)
            @test all(i -> isfinite(se_did[i]) && se_did[i] >= 0.0, active_did) && count(i -> se_did[i] > 0.0, active_did) >= 4
            @test all(i -> se_did[i] == 0.0 ? (lo_did[i] == est_did[i] == hi_did[i]) : (lo_did[i] < est_did[i] < hi_did[i]), active_did)
            for i in findall(om_did)
                @test isnan(est_did[i]) && isnan(se_did[i]) && isnan(lo_did[i]) && isnan(hi_did[i])
            end
        end

        @testset "5. VAR(2) (:denmark closed-form OLS B, ML vs df Sigma, 95%/68% CI & text parity)" begin
            _, p_var = _gv_exec_ok("estimate.multivariate.var",
                Dict{String,Any}("data" => ":denmark", "lags" => 2), ctx; save = "var_dk.jld2")
            vm = Friedman.load_handle("var_dk.jld2"; ctx = ctx, cache = nothing)
            Y_dk = Matrix{Float64}(dk_ds.data)
            T_dk, nv_dk = size(Y_dk)
            T_eff = T_dk - 2
            Y_dep = Y_dk[3:end, :]
            X_var = hcat(ones(Float64, T_eff), Y_dk[2:(T_dk - 1), :], Y_dk[1:(T_dk - 2), :])
            XtXi_v = inv(X_var' * X_var)
            B_cf = (X_var' * X_var) \ (X_var' * Y_dep)
            U_cf = Y_dep .- X_var * B_cf
            Sigma_ml = (U_cf' * U_cf) / T_eff
            Sigma_df = (U_cf' * U_cf) / (T_eff - size(X_var, 2))
            se_df_vec = vcat([sqrt.(diag(XtXi_v) .* Sigma_df[j, j]) for j in 1:nv_dk]...)

            @test isapprox(vm.B, B_cf; atol = 1e-8)
            @test isapprox(vm.Sigma, Sigma_ml; atol = 1e-10)
            @test isapprox(_GV_MEM.vcov(vm), kron(Sigma_df, XtXi_v); atol = 1e-9)
            @test isapprox(_GV_MEM.stderror(vm), sqrt.(diag(kron(Sigma_df, XtXi_v))); atol = 1e-9)

            tbl_var = p_var["tables"][1]
            ct95_var = _GV_MEM.coef_table(vm; conf_level = 0.95)
            @test isapprox(_gv_fcol(tbl_var, "estimate"), vec(B_cf); atol = 1e-8)
            @test isapprox(_gv_fcol(tbl_var, "std_error"), se_df_vec; atol = 1e-10)
            @test isapprox(_gv_fcol(tbl_var, "ci_lower"), Float64.(ct95_var.ci_lower); atol = 1e-10)
            @test isapprox(_gv_fcol(tbl_var, "ci_upper"), Float64.(ct95_var.ci_upper); atol = 1e-10)

            _, p_var68 = _gv_exec_ok("estimate.multivariate.var",
                Dict{String,Any}("data" => ":denmark", "lags" => 2, "conf_level" => 0.68), ctx)
            ct68_var = _GV_MEM.coef_table(vm; conf_level = 0.68)
            @test isapprox(_gv_fcol(p_var68["tables"][1], "ci_lower"), Float64.(ct68_var.ci_lower); atol = 1e-10)
            @test isapprox(_gv_fcol(p_var68["tables"][1], "ci_upper"), Float64.(ct68_var.ci_upper); atol = 1e-10)
            @test all(_gv_fcol(p_var68["tables"][1], "ci_lower") .> _gv_fcol(tbl_var, "ci_lower"))

            txt_var = _gv_dispatch_ok(["--format", "text", "estimate", "multivariate", "var", "--data", ":denmark", "--lags", "2"], ctx)
            @test occursin("95%", txt_var) && occursin(_gv_fmt4(B_cf[2, 1]), txt_var)
        end

        @testset "6. Cholesky IRF (:denmark VAR(2), L impact, MA recursion & 0-based text parity)" begin
            vm = Friedman.load_handle("var_dk.jld2"; ctx = ctx, cache = nothing)
            _, p_irf = _gv_exec_ok("irf",
                Dict{String,Any}("handle" => "var_dk.jld2", "horizons" => 8, "method" => "cholesky", "ci_method" => "none"),
                ctx; save = "irf_dk.jld2")
            tbl_irf = p_irf["tables"][1]
            @test sort!(unique(Int[Int(h) for h in tbl_irf["columns"]["horizon"]])) == collect(0:7)

            L_chol = Matrix(cholesky(Symmetric(vm.Sigma)).L)
            vnames = vm.varnames
            nv = length(vnames)
            A1, A2 = vm.B[2:(1 + nv), :]', vm.B[(2 + nv):(1 + 2 * nv), :]'
            Phi1, Phi2 = A1 * L_chol, (A1 * A1 + A2) * L_chol
            for i in 1:nv, j in 1:nv
                @test isapprox(_gv_lookup3(tbl_irf, 0, vnames[i], vnames[j]), L_chol[i, j]; atol = 1e-10)
            end
            @test isapprox(_gv_lookup3(tbl_irf, 1, vnames[1], vnames[1]), Phi1[1, 1]; atol = 1e-10)
            @test isapprox(_gv_lookup3(tbl_irf, 1, vnames[2], vnames[1]), Phi1[2, 1]; atol = 1e-10)
            @test isapprox(_gv_lookup3(tbl_irf, 1, vnames[3], vnames[2]), Phi1[3, 2]; atol = 1e-10)
            @test isapprox(_gv_lookup3(tbl_irf, 2, vnames[1], vnames[1]), Phi2[1, 1]; atol = 1e-10)
            @test isapprox(_gv_lookup3(tbl_irf, 2, vnames[2], vnames[1]), Phi2[2, 1]; atol = 1e-10)
            @test isapprox(_gv_lookup3(tbl_irf, 2, vnames[3], vnames[2]), Phi2[3, 2]; atol = 1e-10)

            txt_irf = _gv_dispatch_ok(["--format", "text", "report", "--handle", "irf_dk.jld2"], ctx)
            @test occursin("8 (h = 0..7)", txt_irf)
            @test occursin("h=0", txt_irf) && occursin("h=1", txt_irf) && occursin("h=4", txt_irf) && occursin("h=7", txt_irf) && !occursin("h=8", txt_irf)
            @test occursin(_gv_fmt4(_gv_lookup3(tbl_irf, 0, vnames[1], vnames[1])), txt_irf)
            @test occursin(_gv_fmt4(_gv_lookup3(tbl_irf, 4, vnames[1], vnames[1])), txt_irf)
            @test occursin(_gv_fmt4(_gv_lookup3(tbl_irf, 7, vnames[1], vnames[1])), txt_irf)
        end

        @testset "7. FEVD & data.truth --truth var_fevd (row sums == 1 & triangular h=1)" begin
            vm = Friedman.load_handle("var_dk.jld2"; ctx = ctx, cache = nothing)
            _, p_fevd = _gv_exec_ok("fevd",
                Dict{String,Any}("handle" => "var_dk.jld2", "horizons" => 8, "method" => "cholesky"),
                ctx; save = "fevd_dk.jld2")
            tbl_fevd = p_fevd["tables"][1]
            vnames = vm.varnames
            nv = length(vnames)
            @test sort!(unique(Int[Int(h) for h in tbl_fevd["columns"]["horizon"]])) == collect(1:8)
            for h in (1, 2, 4, 8), vn in vnames
                @test isapprox(sum(_gv_lookup3(tbl_fevd, h, vn, sn) for sn in vnames), 1.0; atol = 1e-10)
            end
            @test isapprox(_gv_lookup3(tbl_fevd, 1, vnames[1], vnames[1]), 1.0; atol = 1e-12)
            for j in 2:nv
                @test isapprox(_gv_lookup3(tbl_fevd, 1, vnames[1], vnames[j]), 0.0; atol = 1e-12)
            end

            L_chol = Matrix(cholesky(Symmetric(vm.Sigma)).L)
            A1, A2 = Matrix{Float64}(vm.B[2:(1 + nv), :]'), Matrix{Float64}(vm.B[(2 + nv):(1 + 2 * nv), :]')
            to_rows(M) = [Float64[M[r, c] for c in 1:size(M, 2)] for r in 1:size(M, 1)]
            _, p_tr = _gv_exec_ok("data.truth",
                Dict{String,Any}("truth" => "var_fevd", "horizon" => 4,
                    "spec" => Dict{String,Any}("A" => [to_rows(A1), to_rows(A2)], "B0" => to_rows(L_chol))), ctx)
            tbl_tr = p_tr["tables"][1]
            @test sort!(unique(Int[Int(h) for h in tbl_tr["columns"]["horizon"]])) == collect(1:4)
            for h in 1:4, i in 1:2, j in 1:2
                @test isapprox(_gv_lookup3(tbl_tr, h, "v$(i)", "s$(j)", "share"),
                    _gv_lookup3(tbl_fevd, h, vnames[i], vnames[j], "value"); atol = 1e-9)
            end
        end

        @testset "8. Historical Decomposition (:denmark VAR(2) exact accounting identity)" begin
            _, p_hd = _gv_exec_ok("hd", Dict{String,Any}("handle" => "var_dk.jld2", "horizons" => 20), ctx; save = "hd_dk.jld2")
            hd_obj = Friedman.load_handle("hd_dk.jld2"; ctx = ctx, cache = nothing)
            recon = dropdims(sum(hd_obj.contributions; dims = 3); dims = 3) .+ hd_obj.initial_conditions
            @test isapprox(recon, hd_obj.actual; atol = 1e-9)
            @test isapprox(recon[:, 1], hd_obj.actual[:, 1]; atol = 1e-9)
            @test isapprox(recon[:, 2], hd_obj.actual[:, 2]; atol = 1e-9)
            @test isapprox(recon[:, 3], hd_obj.actual[:, 3]; atol = 1e-9)
            @test isapprox(Float64(p_hd["tables"][1]["columns"]["value"][1]), hd_obj.contributions[1, 1, 1]; atol = 1e-10)
        end

        @testset "9. Local Projections (:denmark 0..6, 95% JSON & irf on saved LPModel)" begin
            _, p_lp = _gv_exec_ok("estimate.multivariate.lp",
                Dict{String,Any}("data" => ":denmark", "shock" => "1", "horizons" => 6, "lags" => 2),
                ctx; save = "lp_dk.jld2")
            tbl_lp = p_lp["tables"][1]
            lp_obj = Friedman.load_handle("lp_dk.jld2"; ctx = ctx, cache = nothing)
            @test sort!(unique(Int[Int(h) for h in tbl_lp["columns"]["horizon"]])) == collect(0:6)
            ct95_lp = _GV_MEM.coef_table(lp_obj; conf_level = 0.95)
            @test isapprox(_gv_lookup2(tbl_lp, 0, lp_obj.varnames[1], "estimate"), 1.0; atol = 1e-8)
            @test isapprox(_gv_lookup2(tbl_lp, 1, lp_obj.varnames[1], "estimate"), lp_obj.B[2][2, 1]; atol = 1e-8)
            @test isapprox(_gv_lookup2(tbl_lp, 3, lp_obj.varnames[2], "estimate"), lp_obj.B[4][2, 2]; atol = 1e-8)
            @test isapprox(_gv_fcol(tbl_lp, "ci_lower"), Float64.(ct95_lp.ci_lower); atol = 1e-8, nans = true)
            @test isapprox(_gv_fcol(tbl_lp, "ci_upper"), Float64.(ct95_lp.ci_upper); atol = 1e-8, nans = true)

            txt_lp = _gv_dispatch_ok(["--format", "text", "report", "--handle", "lp_dk.jld2"], ctx)
            @test occursin("h=0", txt_lp) && occursin(_gv_fmt4(1.0), txt_lp)

            _, p_lpirf = _gv_exec_ok("irf", Dict{String,Any}("handle" => "lp_dk.jld2", "conf_level" => 0.95), ctx; save = "lp_irf.jld2")
            lp_irf = Friedman.load_handle("lp_irf.jld2"; ctx = ctx, cache = nothing)
            @test isapprox(lp_irf.conf_level, 0.95; atol = 1e-12)
            tbl_lpirf = p_lpirf["tables"][1]
            ref_lpirf = _GV_MEM.irf(lp_obj; conf_level = 0.95)
            for h in (0, 2, 6), v in 1:2
                vn = lp_obj.varnames[v]
                @test isapprox(_gv_lookup2(tbl_lpirf, h, vn, "value"), ref_lpirf.values[h + 1, v]; atol = 1e-10)
                @test isapprox(_gv_lookup2(tbl_lpirf, h, vn, "lower"), ref_lpirf.ci_lower[h + 1, v]; atol = 1e-10)
                @test isapprox(_gv_lookup2(tbl_lpirf, h, vn, "upper"), ref_lpirf.ci_upper[h + 1, v]; atol = 1e-10)
            end
            txt_lpirf = _gv_dispatch_ok(["--format", "text", "report", "--handle", "lp_irf.jld2"], ctx)
            @test occursin("95", txt_lpirf) && occursin("h=0", txt_lpirf)
        end

        @testset "10. VAR Forecast (:denmark 1-step & 2-step closed-form recursion)" begin
            vm = Friedman.load_handle("var_dk.jld2"; ctx = ctx, cache = nothing)
            _, p_fc = _gv_exec_ok("forecast.run",
                Dict{String,Any}("handle" => "var_dk.jld2", "horizons" => 4, "ci_method" => "none"),
                ctx; save = "fc_dk.jld2")
            tbl_fc = p_fc["tables"][1]
            vnames = vm.varnames
            nv = length(vnames)
            c_vec = vec(vm.B[1, :])
            A1, A2 = vm.B[2:(1 + nv), :]', vm.B[(2 + nv):(1 + 2 * nv), :]'
            y_T, y_Tm1 = vec(vm.Y[end, :]), vec(vm.Y[end - 1, :])
            fc1 = c_vec .+ A1 * y_T .+ A2 * y_Tm1
            fc2 = c_vec .+ A1 * fc1 .+ A2 * y_T
            for i in 1:nv
                @test isapprox(_gv_lookup2(tbl_fc, 1, vnames[i], "value"), fc1[i]; atol = 1e-10)
                @test isapprox(_gv_lookup2(tbl_fc, 2, vnames[i], "value"), fc2[i]; atol = 1e-10)
            end
            @test isapprox(Float64[_gv_lookup2(tbl_fc, 1, vn, "value") for vn in vnames], fc1; atol = 1e-10)
            @test isapprox(Float64[_gv_lookup2(tbl_fc, 2, vn, "value") for vn in vnames], fc2; atol = 1e-10)
        end

        @testset "11. Unit Root & Cointegration (test.adf, test.kpss, test.pp, test.johansen)" begin
            lrm = Vector{Float64}(dk_ds.data[:, 1])
            _, p_adf = _gv_exec_ok("test.adf", Dict{String,Any}("data" => ":denmark", "col" => "LRM", "lags" => "2", "trend" => "constant"), ctx)
            ref_adf = _GV_MEM.test_adf(lrm; lags = 2, trend = :constant)
            @test isapprox(_gv_fcol(p_adf["tables"][1], "statistic")[1], ref_adf.statistic; atol = 1e-10)
            @test isapprox(_gv_fcol(p_adf["tables"][1], "p_value")[1], ref_adf.pvalue; atol = 1e-10)

            _, p_kpss = _gv_exec_ok("test.kpss", Dict{String,Any}("data" => ":denmark", "col" => "LRM", "trend" => "constant"), ctx)
            ref_kpss = _GV_MEM.test_kpss(lrm; trend = :constant)
            @test isapprox(_gv_fcol(p_kpss["tables"][1], "statistic")[1], ref_kpss.statistic; atol = 1e-10)
            @test isapprox(_gv_fcol(p_kpss["tables"][1], "p_value")[1], ref_kpss.pvalue; atol = 1e-10)

            _, p_pp = _gv_exec_ok("test.pp", Dict{String,Any}("data" => ":denmark", "col" => "LRM", "trend" => "constant"), ctx)
            ref_pp = _GV_MEM.test_pp(lrm; trend = :constant)
            @test isapprox(_gv_fcol(p_pp["tables"][1], "statistic")[1], ref_pp.statistic; atol = 1e-10)
            @test isapprox(_gv_fcol(p_pp["tables"][1], "p_value")[1], ref_pp.pvalue; atol = 1e-10)

            _, p_joh = _gv_exec_ok("test.johansen", Dict{String,Any}("data" => ":denmark", "lags" => 2, "trend" => "constant"), ctx)
            ref_joh = _GV_MEM.test_johansen(Matrix{Float64}(dk_ds.data), 2; trend = :constant)
            tbl_joh = p_joh["tables"][1]
            joh_kinds, joh_stats, joh_pvals = _gv_scol(tbl_joh, "kind"), _gv_fcol(tbl_joh, "statistic"), _gv_fcol(tbl_joh, "p_value")
            tr_idx, me_idx = findall(==("trace"), joh_kinds), findall(==("max"), joh_kinds)
            @test isapprox(joh_stats[tr_idx], Float64.(ref_joh.trace_stats); atol = 1e-10)
            @test isapprox(joh_pvals[tr_idx], Float64.(ref_joh.trace_pvalues); atol = 1e-10)
            @test isapprox(joh_stats[me_idx], Float64.(ref_joh.max_eigen_stats); atol = 1e-10)
            @test isapprox(joh_pvals[me_idx], Float64.(ref_joh.max_eigen_pvalues); atol = 1e-10)
            @test isapprox(joh_stats[tr_idx[1]], ref_joh.trace_stats[1]; atol = 1e-10)
            @test isapprox(joh_stats[me_idx[1]], ref_joh.max_eigen_stats[1]; atol = 1e-10)
        end

        @testset "12. ARIMA (:nile) & GARCH (:denmark --col IBO)" begin
            _, p_ari = _gv_exec_ok("estimate.timeseries.arima",
                Dict{String,Any}("data" => ":nile", "ar_order" => 1, "diff_order" => 1, "ma_order" => 1),
                ctx; save = "arima_nile.jld2")
            y_nile = vec(Float64.(nile_ds.data[:, 1]))
            ref_ari = _GV_MEM.estimate_arima(y_nile, 1, 1, 1; method = :css_mle, include_intercept = true)
            m_ari = Friedman.load_handle("arima_nile.jld2"; ctx = ctx, cache = nothing)
            ari_est = _gv_fcol(p_ari["tables"][1], "estimate")
            @test isapprox(m_ari.phi, ref_ari.phi; atol = 1e-8)
            @test isapprox(m_ari.theta, ref_ari.theta; atol = 1e-8)
            @test isapprox(m_ari.sigma2, ref_ari.sigma2; atol = 1e-8)
            @test isapprox(m_ari.loglik, ref_ari.loglik; atol = 1e-8)
            @test isapprox(ari_est[1], ref_ari.c; atol = 1e-8)
            @test isapprox(ari_est[2], ref_ari.phi[1]; atol = 1e-8)
            @test isapprox(ari_est[3], ref_ari.theta[1]; atol = 1e-8)

            _, p_gar = _gv_exec_ok("estimate.timeseries.garch",
                Dict{String,Any}("data" => ":denmark", "col" => "IBO", "garch_order" => 1, "arch_order" => 1),
                ctx; save = "garch_ibo.jld2")
            y_ibo = vec(Float64.(dk_ds.data[:, findfirst(==("IBO"), dk_ds.varnames)]))
            ref_gar = _GV_MEM.estimate_garch(y_ibo, 1, 1)
            m_gar = Friedman.load_handle("garch_ibo.jld2"; ctx = ctx, cache = nothing)
            gar_est = _gv_fcol(p_gar["tables"][1], "estimate")
            @test isapprox(m_gar.mu, ref_gar.mu; atol = 1e-7)
            @test isapprox(m_gar.omega, ref_gar.omega; atol = 1e-7)
            @test isapprox(m_gar.alpha, ref_gar.alpha; atol = 1e-7)
            @test isapprox(m_gar.beta, ref_gar.beta; atol = 1e-7)
            @test isapprox(m_gar.loglik, ref_gar.loglik; atol = 1e-7)
            @test isapprox(gar_est[1], ref_gar.mu; atol = 1e-7)
            @test isapprox(gar_est[2], ref_gar.omega; atol = 1e-7)
        end

        @testset "13. HP & Hamilton Filters (:gnp_hamilton exact decomposition & linear system)" begin
            y_gnp = vec(Float64.(gnp_ds.data[:, 1]))
            _, p_hp = _gv_exec_ok("filter.hp", Dict{String,Any}("data" => ":gnp_hamilton", "lambda" => 1600.0), ctx)
            tr_hp, cy_hp = _gv_fcol(p_hp["tables"][1], "trend"), _gv_fcol(p_hp["tables"][1], "cycle")
            D_hp = _gv_hp_diff2(length(y_gnp))
            tr_exact = (Matrix{Float64}(I, length(y_gnp), length(y_gnp)) + 1600.0 * (D_hp' * D_hp)) \ y_gnp
            @test isapprox(tr_hp .+ cy_hp, y_gnp; atol = 1e-10)
            @test isapprox(tr_hp, tr_exact; atol = 1e-10)
            @test isapprox(cy_hp, y_gnp .- tr_exact; atol = 1e-10)
            @test isapprox((Matrix{Float64}(I, length(y_gnp), length(y_gnp)) + 1600.0 * (D_hp' * D_hp)) * tr_hp, y_gnp; atol = 1e-9)

            _, p_ham = _gv_exec_ok("filter.hamilton", Dict{String,Any}("data" => ":gnp_hamilton", "horizon" => 8, "lags" => 4), ctx)
            tr_ham, cy_ham = _gv_fcol(p_ham["tables"][1], "trend"), _gv_fcol(p_ham["tables"][1], "cycle")
            ref_ham = _GV_MEM.filter_hamilton(y_gnp; h = 8, p = 4)
            @test isapprox(tr_ham .+ cy_ham, y_gnp[ref_ham.valid_range]; atol = 1e-10)
            @test isapprox(tr_ham, Float64.(ref_ham.trend); atol = 1e-10)
            @test isapprox(cy_ham, Float64.(ref_ham.cycle); atol = 1e-10)
        end

        @testset "14. Factors / PCA (:denmark orthogonality & eigendecomposition shares)" begin
            _, p_fac = _gv_exec_ok("estimate.multivariate.factors",
                Dict{String,Any}("data" => ":denmark", "factors" => 2, "standardize" => true),
                ctx; save = "fac_dk.jld2")
            fm = Friedman.load_handle("fac_dk.jld2"; ctx = ctx, cache = nothing)
            T_f = size(fm.factors, 1)
            @test isapprox((fm.factors' * fm.factors) / T_f, Matrix{Float64}(I, 2, 2); atol = 1e-10)
            @test isapprox(sum(fm.explained_variance), 1.0; atol = 1e-10)
            @test isapprox(fm.explained_variance, fm.eigenvalues ./ sum(fm.eigenvalues); atol = 1e-10)
            @test isapprox(fm.cumulative_variance[end], 1.0; atol = 1e-10)
            @test all(v -> 0.0 < v <= 1.0, fm.explained_variance)
            ev_col = _gv_fcol(p_fac["tables"][1], "explained_variance")
            @test isapprox(ev_col[1], fm.explained_variance[1]; atol = 1e-10)
            @test isapprox(ev_col[end], fm.explained_variance[2]; atol = 1e-10)
        end

        @testset "15. DSGE (smets_wouters_2007 solve, determinacy & analytical IRF impact)" begin
            _gv_exec_ok("structural.preset", Dict{String,Any}("name" => "smets_wouters_2007"), ctx; save = "sw07.jld2")
            _gv_exec_ok("structural.solve", Dict{String,Any}("handle" => "sw07.jld2", "order" => 1), ctx; save = "sw07_sol.jld2")
            sw_sol = Friedman.load_handle("sw07_sol.jld2"; ctx = ctx, cache = nothing)
            @test sw_sol isa _GV_MEM.DSGESolution && _GV_MEM.is_determined(sw_sol)
            @test all(isfinite, sw_sol.G1) && all(isfinite, sw_sol.impact)

            _, p_swirf = _gv_exec_ok("irf", Dict{String,Any}("handle" => "sw07_sol.jld2", "horizons" => 8), ctx)
            tbl_sw = p_swirf["tables"][1]
            ref_swirf = _GV_MEM.irf(sw_sol, 8)
            orig_idx = sw_sol.spec.augmented ? _GV_MEM._original_var_indices(sw_sol.spec) : collect(1:size(sw_sol.impact, 1))
            imp0 = sw_sol.impact[orig_idx, :]
            imp1 = (sw_sol.G1 * sw_sol.impact)[orig_idx, :]
            imp2 = (sw_sol.G1 * sw_sol.G1 * sw_sol.impact)[orig_idx, :]
            v0, v1, s0 = ref_swirf.variables[1], ref_swirf.variables[2], ref_swirf.shocks[1]
            @test isapprox(_gv_lookup3(tbl_sw, 0, v0, s0), imp0[1, 1]; atol = 1e-10)
            @test isapprox(_gv_lookup3(tbl_sw, 0, v1, s0), imp0[2, 1]; atol = 1e-10)
            @test isapprox(_gv_lookup3(tbl_sw, 1, v0, s0), imp1[1, 1]; atol = 1e-10)
            @test isapprox(_gv_lookup3(tbl_sw, 1, v1, s0), imp1[2, 1]; atol = 1e-10)
            @test isapprox(_gv_lookup3(tbl_sw, 2, v0, s0), imp2[1, 1]; atol = 1e-10)
            @test isapprox(_gv_lookup3(tbl_sw, 2, v1, s0), imp2[2, 1]; atol = 1e-10)
        end

        @testset "16. Heterogeneous-Agent (huggett steady-state & SSJ Jacobian + HANK SSJ solve)" begin
            _gv_exec_ok("structural.preset",
                Dict{String,Any}("name" => "huggett", "overrides" => Dict{String,Any}("n_a" => 25)),
                ctx; save = "huggett.jld2")
            _gv_exec_ok("structural.steady-state",
                Dict{String,Any}("handle" => "huggett.jld2"),
                ctx; save = "huggett_ss.jld2")
            h_ss = Friedman.load_handle("huggett_ss.jld2"; ctx = ctx, cache = nothing)
            @test h_ss isa _GV_MEM.MultiBlockSteadyState && h_ss.converged === true
            @test h_ss.residual_norm < 1e-4
            @test isapprox(h_ss.aggregates[:A], 0.0; atol = 1e-3)
            r_ss = Float64(h_ss.prices[:r])
            @test isfinite(r_ss) && r_ss < (1.0 / 0.99322 - 1.0)

            _, p_jac = _gv_exec_ok("structural.ssj-jacobian",
                Dict{String,Any}("handle" => "huggett.jld2", "periods" => 8,
                    "unknowns" => ["r"], "targets" => ["bond_mkt"], "shock_ports" => ["w"],
                    "exogenous" => Dict{String,Any}("r" => r_ss, "w" => 1.0)), ctx)
            hug_econ = Friedman.load_handle("huggett.jld2"; ctx = ctx, cache = nothing)
            ref_jac = _GV_MEM.economy_ssj_jacobian(hug_econ, 8; unknowns = [:r], targets = [:bond_mkt], shocks = [:w],
                exogenous = Dict{Symbol,Float64}(:r => r_ss, :w => 1.0))
            @test isapprox(ref_jac.H_U * ref_jac.G_U, -ref_jac.H_Z; atol = 1e-6)
            @test isapprox(Float64(p_jac["tables"][1]["columns"]["H_U_norm"][1]), norm(ref_jac.H_U); atol = 1e-8)
            @test isapprox(Float64(p_jac["tables"][1]["columns"]["G_U_norm"][1]), norm(ref_jac.G_U); atol = 1e-8)

            _gv_exec_ok("structural.preset",
                Dict{String,Any}("name" => "hank_sam_gkn", "overrides" => Dict{String,Any}("n_a" => 20)),
                ctx; save = "hsam.jld2")
            _gv_exec_ok("structural.solve",
                Dict{String,Any}("handle" => "hsam.jld2", "solver" => "ssj",
                    "solver_opts" => Dict{String,Any}("T_horizon" => 15, "n_reduced" => 6)),
                ctx; save = "hsam_sol.jld2")
            hsam_sol = Friedman.load_handle("hsam_sol.jld2"; ctx = ctx, cache = nothing)
            @test hsam_sol isa _GV_MEM.SSJEconomySolution
            @test all(isfinite, hsam_sol.irf_paths[:m_shock][:C])
        end

        @testset "17. Input-Output (io.leontief :wiot exact (I - A) * L == I)" begin
            _, p_leo = _gv_exec_ok("io.leontief", Dict{String,Any}("handle" => ":wiot"), ctx)
            tbl_leo = p_leo["tables"][1]
            secs = copy(wiot_ds.sectors)
            n_s = length(secs)
            A_exact = wiot_ds.Z * Diagonal(1.0 ./ wiot_ds.x)
            L_exact = inv(Matrix{Float64}(I, n_s, n_s) - A_exact)
            A_cli, L_cli = _gv_pair_matrix(tbl_leo, secs, "A"), _gv_pair_matrix(tbl_leo, secs, "L")
            @test isapprox(A_cli, A_exact; atol = 1e-12)
            @test isapprox(L_cli, L_exact; atol = 1e-10)
            @test isapprox((Matrix{Float64}(I, n_s, n_s) - A_cli) * L_cli, Matrix{Float64}(I, n_s, n_s); atol = 1e-10)
            @test isapprox(L_cli * (Matrix{Float64}(I, n_s, n_s) - A_cli), Matrix{Float64}(I, n_s, n_s); atol = 1e-10)
            @test isapprox(L_cli * vec(sum(wiot_ds.Y; dims = 2)), wiot_ds.x; atol = 1e-10)
        end

        @testset "18. State-Space & Kalman (local-level & statespace on :nile)" begin
            y_nile = vec(Float64.(nile_ds.data[:, 1]))
            _, p_ll = _gv_exec_ok("estimate.timeseries.local-level", Dict{String,Any}("data" => ":nile"), ctx; save = "ll_nile.jld2")
            ll_obj = Friedman.load_handle("ll_nile.jld2"; ctx = ctx, cache = nothing)
            ref_ll = _GV_MEM.estimate_local_level(y_nile; init_mode = :kappa, kappa = 1.0e6)
            @test ll_obj.converged === true
            @test isapprox(ll_obj.theta, ref_ll.theta; atol = 1e-6)
            @test isapprox(ll_obj.loglik, ref_ll.loglik; atol = 1e-6)
            @test isapprox(_gv_fcol(p_ll["tables"][1], "estimate"), Float64.(ref_ll.theta); atol = 1e-6)
            @test isapprox(ll_obj.theta[1], 15099.0; rtol = 0.02)
            @test isapprox(ll_obj.theta[2], 1469.1; rtol = 0.02)

            ss_spec = Dict{String,Any}("Z" => [[1.0]], "H" => [[15099.0]], "T" => [[1.0]], "Q" => [[1469.1]])
            _gv_exec_ok("estimate.timeseries.statespace", Dict{String,Any}("data" => ":nile", "spec" => ss_spec), ctx; save = "ss_nile.jld2")
            ss_obj = Friedman.load_handle("ss_nile.jld2"; ctx = ctx, cache = nothing)
            ref_ss_mod = _GV_MEM.StateSpaceModel([1.0;;], [15099.0;;], [1.0;;], [1469.1;;]; init_mode = :kappa, kappa = 1.0e6)
            ref_ss = _GV_MEM.estimate_statespace(reshape(y_nile, :, 1), ref_ss_mod)
            @test isapprox(ss_obj.loglik, ref_ss.loglik; atol = 1e-10)
            @test isapprox(ss_obj.filtered_state, ref_ss.filtered_state; atol = 1e-10)
            @test isapprox(ss_obj.smoothed_state, ref_ss.smoothed_state; atol = 1e-10)
            @test isapprox(ss_obj.filtered_state[end, 1], ref_ss.filtered_state[end, 1]; atol = 1e-10)
            @test isapprox(ss_obj.smoothed_state[1, 1], ref_ss.smoothed_state[1, 1]; atol = 1e-10)
        end

        @testset "19. Logit (:mroz MLE score == 0 & 95% CIs) & Quantile Reg (:stackloss 95% CIs)" begin
            lg_indep = ["nwifeinc", "educ", "exper", "expersq", "age", "kidslt6", "kidsge6"]
            _, p_lg = _gv_exec_ok("estimate.regression.logit",
                Dict{String,Any}("data" => ":mroz", "depvar" => "inlf", "indepvars" => lg_indep),
                ctx; save = "logit_mroz.jld2")
            m_lg = Friedman.load_handle("logit_mroz.jld2"; ctx = ctx, cache = nothing)
            tbl_lg = p_lg["tables"][1]
            y_lg = Vector{Float64}(mroz_ds.data[:, findfirst(==("inlf"), mroz_ds.varnames)])
            X_lg = hcat(ones(Float64, length(y_lg)), Matrix{Float64}(mroz_ds.data[:, [findfirst(==(c), mroz_ds.varnames) for c in lg_indep]]))
            b_lg = _gv_fcol(tbl_lg, "estimate")
            p_hat = 1.0 ./ (1.0 .+ exp.(-(X_lg * b_lg)))
            @test isapprox(X_lg' * (y_lg .- p_hat), zeros(length(b_lg)); atol = 1e-4)
            @test isapprox(sum(y_lg .- p_hat), 0.0; atol = 1e-5)
            ci95_lg = _GV_MEM.confint(m_lg; level = 0.95)
            @test isapprox(_gv_fcol(tbl_lg, "ci_lower"), ci95_lg[:, 1]; atol = 1e-10)
            @test isapprox(_gv_fcol(tbl_lg, "ci_upper"), ci95_lg[:, 2]; atol = 1e-10)

            _, p_qr = _gv_exec_ok("estimate.regression.qreg",
                Dict{String,Any}("data" => ":stackloss", "depvar" => "stack.loss", "tau" => [0.5]),
                ctx; save = "qreg_sl.jld2")
            m_qr = Friedman.load_handle("qreg_sl.jld2"; ctx = ctx, cache = nothing)
            tbl_qr = p_qr["tables"][1]
            ci95_qr = _GV_MEM.confint(m_qr; level = 0.95)
            @test isapprox(_gv_fcol(tbl_qr, "estimate"), vec(Float64.(m_qr.beta)); atol = 1e-10)
            @test isapprox(_gv_fcol(tbl_qr, "ci_lower"), ci95_qr[:, 1]; atol = 1e-10)
            @test isapprox(_gv_fcol(tbl_qr, "ci_upper"), ci95_qr[:, 2]; atol = 1e-10)
        end

        @testset "20. Contract Hardening Regression Guards (#397/#398/#402/#403/#404)" begin
            c_dep, out_dep = Friedman.dispatch(["estimate", "regression", "reg", "--data", ":stackloss"]; ctx = ctx)
            @test c_dep == 2 && assert_envelope_v2(out_dep)["error"]["code"] == "usage/missing-required"

            csv_yr = joinpath(dir, "macro_year.csv")
            open(csv_yr, "w") do io
                println(io, "year,gdp,rate")
                rng_y = Random.Xoshiro(77)
                g_v, r_v = 100.0, 2.0
                for t in 1:40
                    g_v = 0.6 * g_v + 40.0 + randn(rng_y)
                    r_v = 0.5 * r_v + 1.0 + 0.2 * randn(rng_y)
                    println(io, "$(1980 + t),$(g_v),$(r_v)")
                end
            end
            _gv_exec_ok("estimate.multivariate.var", Dict{String,Any}("data" => csv_yr, "lags" => 1), ctx; save = "var_yr.jld2")
            @test Friedman.load_handle("var_yr.jld2"; ctx = ctx, cache = nothing).varnames == ["gdp", "rate"]

            _, p_pvar = _gv_exec_ok("estimate.multivariate.pvar",
                Dict{String,Any}("data" => ":grunfeld", "cols" => ["invest", "value"], "lags" => 1, "collapse" => true), ctx)
            @test sort!(unique(_gv_scol(p_pvar["tables"][1], "equation"))) == ["invest", "value"]

            c_sgn, out_sgn = Friedman.dispatch(["identify", "sign", "--handle", "var_dk.jld2",
                "--restrictions", """[{"type":"zero","variable":"LRM","shock":"1","horizon":0}]"""]; ctx = ctx)
            @test c_sgn == 2 && assert_envelope_v2(out_sgn)["error"]["code"] == "usage/invalid-choice"

            _, p_sw = _gv_exec_ok("sweep",
                Dict{String,Any}("preset" => "caldara_ez_rbc", "grid" => Dict{String,Any}("rho_z" => Any[0.90, 0.95]),
                    "metrics" => ["determined", "irf.C.0"]), ctx)
            @test all(==("ok"), _gv_scol(p_sw["tables"][1], "status"))
            sw_imp = _gv_fcol(p_sw["tables"][1], "irf.C.0")
            @test length(sw_imp) == 2 && all(isfinite, sw_imp) && all(!iszero, sw_imp)
            @test isapprox(_gv_fcol(p_sw["tables"][1], "determined"), [1.0, 1.0]; atol = 1e-12)

            c_neg, out_neg = Friedman.dispatch(["estimate", "multivariate", "var", "--data", ":denmark", "--lags", "-1"]; ctx = ctx)
            @test c_neg == 2 && assert_envelope_v2(out_neg)["error"]["code"] == "usage/out-of-range"

            c_ex, out_ex = Friedman.dispatch(["data", "example", "--dataset", "denmark", "--out", "x.csv"]; ctx = ctx)
            @test c_ex == 2
            e_ex = assert_envelope_v2(out_ex)
            @test e_ex["error"]["code"] == "usage/unknown-param"
            sp_ex = e_ex["error"]["suggested_patch"]
            @test sp_ex !== nothing && length(sp_ex) == 1 && sp_ex[1]["op"] == "remove" && sp_ex[1]["path"] == "/params/out"

            txt_ref = _gv_dispatch_ok(["report", "refs", "--key", "johansen", "--format", "bibtex", "--out-format", "text"], ctx)
            @test occursin("@article", lowercase(txt_ref))
            raw_slh = _gv_dispatch_ok(["irf", "--handle", "var_dk.jld2", "--horizons", "8", "--method", "cholesky", "--ci-method", "none", "--slice-horizons", "0,1,4"], ctx)
            @test sort!(unique(Int[Int(h) for h in assert_envelope_v2(raw_slh)["tables"][1]["columns"]["horizon"]])) == [0, 1, 4]

            _, p_pd = _gv_exec_ok("plot", Dict{String,Any}("handle" => "irf_dk.jld2", "describe" => true), ctx)
            pd_map = Dict{String,Any}(String(k) => v for (k, v) in zip(p_pd["tables"][1]["columns"]["key"], p_pd["tables"][1]["columns"]["value"]))
            @test pd_map["plottable"] === true

            env_full, _ = _gv_exec_ok("irf", Dict{String,Any}("handle" => "var_dk.jld2", "horizons" => 8, "method" => "cholesky", "ci_method" => "none"), ctx)
            env_sp = Friedman.apply_output_budget_spill(env_full, Friedman.child_context(ctx; max_output_bytes = 512); obj = nothing)
            sp_arts = [a for a in env_sp.artifacts if a.kind == "spill"]
            @test length(sp_arts) == 1 && isfile(sp_arts[1].path)
            _, p_back = _gv_exec_ok("handle.show", Dict{String,Any}("handle" => sp_arts[1].path, "view" => "result"), ctx)
            @test Int(p_back["tables"][1]["nrows_total"]) == env_full.tables[1].nrows_total
            @test isapprox(_gv_fcol(p_back["tables"][1], "value"), Float64.(env_full.tables[1].columns.value); atol = 1e-12)

            @test Friedman.search_ops("ordinary least squares"; limit = 3)[1]["op"] == "estimate.regression.reg"
            @test Friedman.search_ops("local projections"; limit = 3)[1]["op"] == "estimate.multivariate.lp"
            @test Friedman.search_ops("vector autoregression"; limit = 3)[1]["op"] == "estimate.multivariate.var"
            @test Friedman.search_ops("smets wouters"; limit = 3)[1]["op"] == "structural.preset"
        end
    end
end
