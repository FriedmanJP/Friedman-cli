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
using SHA
using Tables
using MacroEconometricModels
using Friedman

const _SD_MEM = MacroEconometricModels

const _CONTRACT_RBC_DSL = """
@model ContractRBC begin
    @parameters begin
        α = 0.36 ∈ (0, 1)
        β = 0.99 ∈ (0, 1)
        δ = 0.025
        ρ = 0.95
        σ_a = 0.01
        r_ss := 1 / β - 1 + δ
        ky_ss := α / r_ss
    end
    @variables begin
        @var Y > 0 scale=:log
        @var C > 0 scale=:log
        @var K > 0 scale=:log
        @var A > 0 scale=:log
    end
    @shocks ε_a ~ Normal(0, σ_a)
    @equations begin
        :prod  => Y[t] = A[t] * K[t - 1]^α
        :res   => C[t] + K[t] = Y[t] + (1 - δ) * K[t - 1]
        :euler => 1 / C[t] = β * 𝔼[(1 / C[t + 1]) * (α * A[t + 1] * K[t]^(α - 1) + 1 - δ)]
        :tfp   => log(A[t]) = ρ * log(A[t - 1]) + ε_a[t]
    end
    @steady_state begin
        A = 1.0
        K = ky_ss^(1 / (1 - α))
        Y = K^α
        C = Y - δ * K
    end
end
"""

const _CONTRACT_NK_DSL = """
@model ContractNK begin
    @parameters begin
        beta = 0.99
        sigma = 1.0
        kappa = 0.15
        phi_pi = 1.5
        phi_y = 0.125
        rho_r = 0.5
        rho_a = 0.8
        sigma_r = 0.01
        sigma_a = 0.01
    end
    @variables y, pi_inf, r, a
    @shocks begin
        eps_r ~ Normal(0, sigma_r)
        eps_a ~ Normal(0, sigma_a)
    end
    @equations begin
        :is     => y[t] = 𝔼[y[t + 1]] - (1 / sigma) * (r[t] - 𝔼[pi_inf[t + 1]]) + a[t]
        :nkpc   => pi_inf[t] = beta * 𝔼[pi_inf[t + 1]] + kappa * y[t]
        :taylor => r[t] = rho_r * r[t - 1] + (1 - rho_r) * (phi_pi * pi_inf[t] + phi_y * y[t]) + eps_r[t]
        :demand => a[t] = rho_a * a[t - 1] + eps_a[t]
    end
    @steady_state begin
        y = 0.0
        pi_inf = 0.0
        r = 0.0
        a = 0.0
    end
end
"""

function _sd_exec_ok(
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

function _sd_canonical_dag_json(raw_json::AbstractString)::String
    return replace(String(raw_json), r"\"elapsed_ms\":[0-9]+(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?" => "\"elapsed_ms\":0")
end

function _sd_find_block_param(econ::_SD_MEM.Economy, pname::Symbol)::Union{Nothing,Float64}
    for blk in econ.blocks
        if blk isa _SD_MEM.EquationBlock
            for p in blk.ir.parameters
                if p.name === pname
                    return Float64(p.value)
                end
            end
        end
    end
    return nothing
end

function _sd_build_7node_dag(;
    seed::Int = 20260,
    persist_var::Union{Nothing,String} = nothing,
    plot_irf::Union{Nothing,String} = nothing,
    irf_boot::Bool = false,
)::Dict{String,Any}
    var_node = Dict{String,Any}(
        "id" => "fit_var",
        "op" => "estimate.multivariate.var",
        "params" => Dict{String,Any}("data" => "\$load_data", "lags" => 2),
    )
    persist_var !== nothing && (var_node["persist"] = persist_var)

    irf_params = Dict{String,Any}("handle" => "\$fit_var", "horizons" => 10)
    if irf_boot
        irf_params["ci_method"] = "bootstrap"
        irf_params["n_boot"] = 20
    end
    irf_node = Dict{String,Any}(
        "id" => "step_irf",
        "op" => "irf",
        "params" => irf_params,
    )
    plot_irf !== nothing && (irf_node["plot"] = plot_irf)

    return Dict{String,Any}(
        "schema_version" => 2,
        "seed" => seed,
        "on_error" => "fail_fast",
        "nodes" => Any[
            Dict{String,Any}(
                "id" => "load_data",
                "op" => "data.example",
                "params" => Dict{String,Any}("dataset" => "denmark"),
            ),
            var_node,
            irf_node,
            Dict{String,Any}(
                "id" => "step_fevd",
                "op" => "fevd",
                "params" => Dict{String,Any}("handle" => "\$fit_var", "horizons" => 10),
            ),
            Dict{String,Any}(
                "id" => "step_hd",
                "op" => "hd",
                "params" => Dict{String,Any}("handle" => "\$fit_var"),
            ),
            Dict{String,Any}(
                "id" => "step_fc",
                "op" => "forecast.run",
                "params" => Dict{String,Any}("handle" => "\$fit_var", "horizons" => 8),
            ),
            Dict{String,Any}(
                "id" => "step_rep",
                "op" => "report",
                "params" => Dict{String,Any}("handle" => "\$fit_var", "backend" => "text"),
            ),
        ],
    )
end

@testset "Contracts & Oracles: Pillar 8 Structural Macro & Parallel DAG Pipelines" begin
    mktempdir() do dir
        ctx = Friedman.ExecutionContext(;
            cwd = dir,
            data_root = dir,
            seed = UInt64(9101),
            rng = Random.Xoshiro(9101),
        )

        @testset "structural.preset catalog (48 entries), canonical presets, Economy report parity, and update-params" begin
            _, env_list = _sd_exec_ok("structural.preset", Dict{String,Any}("list" => true), ctx)
            @test Int(env_list["tables"][1]["nrows_total"]) == 48
            kinds_col = String[String(k) for k in env_list["tables"][1]["columns"]["kind"]]
            @test count(==("model"), kinds_col) == 33
            @test count(==("block"), kinds_col) == 15

            preset_cases = (
                ("smets_wouters_2007", "sw2007.jld2", Dict{String,Any}()),
                ("huggett", "huggett.jld2", Dict{String,Any}("n_a" => 40)),
                ("sims_2003", "sims2003.jld2", Dict{String,Any}("capacity" => 0.5, "units" => "bits")),
                ("luo_2008", "luo2008.jld2", Dict{String,Any}("capacity" => 0.5, "units" => "bits")),
                ("blanchard_olg", "blanchard_olg.jld2", Dict{String,Any}()),
            )
            for (pname, fname, ovs) in preset_cases
                p_args = isempty(ovs) ?
                    Dict{String,Any}("name" => pname) :
                    Dict{String,Any}("name" => pname, "overrides" => ovs)
                _sd_exec_ok("structural.preset", p_args, ctx; save = fname)
                econ = Friedman.load_handle(fname; ctx = ctx, cache = nothing)
                @test econ isa _SD_MEM.Economy

                env_rep, _ = _sd_exec_ok("report", Dict{String,Any}("handle" => fname, "backend" => "text"), ctx)
                @test haskey(env_rep.reports, "text")
                assert_report_parity(econ, env_rep.reports["text"]; backend = :text)
            end

            # Verify LaTeX report parity on Economy
            sims_obj = Friedman.load_handle("sims2003.jld2"; ctx = ctx, cache = nothing)
            env_tex, _ = _sd_exec_ok("report", Dict{String,Any}("handle" => "sims2003.jld2", "backend" => "latex"), ctx)
            assert_report_parity(sims_obj, env_tex.reports["latex"]; backend = :latex)

            # Verify structural.update-params updates multi-block Presets.huggett() cleanly without FieldError
            hug_orig = Friedman.load_handle("huggett.jld2"; ctx = ctx, cache = nothing)
            @test isapprox(_sd_find_block_param(hug_orig, :B_supply), 0.0; atol = 1e-12)

            _sd_exec_ok(
                "structural.update-params",
                Dict{String,Any}("handle" => "huggett.jld2", "overrides" => Dict{String,Any}("B_supply" => 0.25)),
                ctx;
                save = "huggett_upd.jld2",
            )
            hug_upd = Friedman.load_handle("huggett_upd.jld2"; ctx = ctx, cache = nothing)
            @test hug_upd isa _SD_MEM.Economy
            @test isapprox(_sd_find_block_param(hug_upd, :B_supply), 0.25; atol = 1e-12)
            @test isapprox(_sd_find_block_param(hug_orig, :B_supply), 0.0; atol = 1e-12)
            env_hrep, _ = _sd_exec_ok("report", Dict{String,Any}("handle" => "huggett_upd.jld2", "backend" => "text"), ctx)
            assert_report_parity(hug_upd, env_hrep.reports["text"]; backend = :text)
        end

        @testset "Canonical RBC: build -> compile -> steady-state analytical oracle -> solve -> ABCD -> IRF/FEVD -> simulate -> plot -> JLD2" begin
            write(joinpath(dir, "rbc.jl"), _CONTRACT_RBC_DSL)
            _sd_exec_ok("structural.build", Dict{String,Any}("dsl" => "rbc.jl"), ctx; save = "rbc_econ.jld2")
            rbc_econ = Friedman.load_handle("rbc_econ.jld2"; ctx = ctx, cache = nothing)
            @test rbc_econ isa _SD_MEM.Economy

            _, env_cmp = _sd_exec_ok("structural.compile", Dict{String,Any}("handle" => "rbc_econ.jld2"), ctx)
            cmp_cols = env_cmp["tables"][1]["columns"]
            @test Int(cmp_cols["n_vars"][1]) == 4
            @test Int(cmp_cols["n_shocks"][1]) == 1
            @test Int(cmp_cols["n_eqs"][1]) == 4
            @test Int(cmp_cols["n_blocks"][1]) == 1
            @test Bool(cmp_cols["compiled"][1]) === true

            _, env_ss = _sd_exec_ok("structural.steady-state", Dict{String,Any}("handle" => "rbc_econ.jld2"), ctx; save = "rbc_ss.jld2")
            rbc_ss = Friedman.load_handle("rbc_ss.jld2"; ctx = ctx, cache = nothing)
            @test rbc_ss isa _SD_MEM.EconomySteadyState
            @test rbc_ss.converged
            @test rbc_ss.residual_norm < 1e-10
            assert_tables_stream(rbc_ss, env_ss["tables"])

            # Closed-form RBC steady-state analytical oracle
            ce_rbc = _SD_MEM.compile(rbc_econ)
            ss_by_var = Dict{Symbol,Float64}(sym => rbc_ss.original[i] for (i, sym) in enumerate(ce_rbc.original_endog))
            alpha_v, beta_v, delta_v = 0.36, 0.99, 0.025
            K_star = (alpha_v / (1.0 / beta_v - 1.0 + delta_v))^(1.0 / (1.0 - alpha_v))
            Y_star = K_star^alpha_v
            C_star = Y_star - delta_v * K_star

            @test abs(ss_by_var[:A] - 1.0) < 1e-10
            @test abs(ss_by_var[:K] - K_star) < 1e-10
            @test abs(ss_by_var[:Y] - Y_star) < 1e-10
            @test abs(ss_by_var[:C] - C_star) < 1e-10
            @test abs(1.0 - beta_v * (alpha_v * ss_by_var[:K]^(alpha_v - 1.0) + 1.0 - delta_v)) < 1e-10
            @test abs(ss_by_var[:Y] - (ss_by_var[:C] + delta_v * ss_by_var[:K])) < 1e-10

            env_ss_rep, _ = _sd_exec_ok("report", Dict{String,Any}("handle" => "rbc_ss.jld2", "backend" => "text"), ctx)
            assert_report_parity(rbc_ss, env_ss_rep.reports["text"]; backend = :text)

            # Solve with Klein, Gensys, and order-1 Perturbation
            _sd_exec_ok(
                "structural.solve",
                Dict{String,Any}("handle" => "rbc_econ.jld2", "solver" => "klein", "order" => 1, "steady_state" => "rbc_ss.jld2"),
                ctx;
                save = "rbc_sol_klein.jld2",
            )
            _sd_exec_ok(
                "structural.solve",
                Dict{String,Any}("handle" => "rbc_econ.jld2", "solver" => "gensys", "order" => 1, "steady_state" => "rbc_ss.jld2"),
                ctx;
                save = "rbc_sol_gensys.jld2",
            )
            _sd_exec_ok(
                "structural.solve",
                Dict{String,Any}("handle" => "rbc_econ.jld2", "solver" => "perturbation", "order" => 1, "steady_state" => "rbc_ss.jld2"),
                ctx;
                save = "rbc_sol_pert.jld2",
            )
            rbc_sol_klein = Friedman.load_handle("rbc_sol_klein.jld2"; ctx = ctx, cache = nothing)
            @test rbc_sol_klein isa _SD_MEM.DSGESolution

            # Determinacy check across solvers
            for sol_ref in ("rbc_sol_klein.jld2", "rbc_sol_gensys.jld2", "rbc_sol_pert.jld2")
                _, env_det = _sd_exec_ok("structural.determinacy", Dict{String,Any}("handle" => sol_ref), ctx)
                dcols = env_det["tables"][1]["columns"]
                @test Bool(dcols["determined"][1]) === true
                @test Int(dcols["code"][1]) == 1
                @test Bool(dcols["exists"][1]) === true
                @test Bool(dcols["unique"][1]) === true
                @test !isempty(String(dcols["label"][1]))
            end

            # ABCD extraction & invertibility diagnostic
            _sd_exec_ok(
                "structural.abcd",
                Dict{String,Any}("handle" => "rbc_sol_klein.jld2", "action" => "abcd", "observables" => ["Y"]),
                ctx;
                save = "rbc_abcd.jld2",
            )
            rbc_abcd = Friedman.load_handle("rbc_abcd.jld2"; ctx = ctx, cache = nothing)
            @test rbc_abcd isa _SD_MEM.ABCDSystem
            @test size(rbc_abcd.D) == (1, 1)
            _sd_exec_ok(
                "structural.abcd",
                Dict{String,Any}("handle" => "rbc_abcd.jld2", "action" => "invertibility"),
                ctx,
            )

            # Pure generic IRF & FEVD on solved structural handles
            _, env_irf_k = _sd_exec_ok(
                "irf",
                Dict{String,Any}("handle" => "rbc_sol_klein.jld2", "horizons" => 12),
                ctx;
                save = "rbc_irf.jld2",
            )
            _sd_exec_ok(
                "irf",
                Dict{String,Any}("handle" => "rbc_sol_gensys.jld2", "horizons" => 12),
                ctx;
                save = "rbc_irf_gensys.jld2",
            )
            rbc_irf = Friedman.load_handle("rbc_irf.jld2"; ctx = ctx, cache = nothing)
            rbc_irf_g = Friedman.load_handle("rbc_irf_gensys.jld2"; ctx = ctx, cache = nothing)
            @test rbc_irf isa _SD_MEM.ImpulseResponse
            @test maximum(abs.(rbc_irf.values .- rbc_irf_g.values)) < 1e-8
            assert_tables_stream(rbc_irf, env_irf_k["tables"])

            # Positive TFP shock increases Y, C, and A on impact
            idx_Y = findfirst(==("Y"), rbc_irf.variables)
            idx_C = findfirst(==("C"), rbc_irf.variables)
            idx_A = findfirst(==("A"), rbc_irf.variables)
            @test rbc_irf.values[1, idx_Y, 1] > 0.0
            @test rbc_irf.values[1, idx_C, 1] > 0.0
            @test rbc_irf.values[1, idx_A, 1] > 0.0

            _, env_fevd = _sd_exec_ok(
                "fevd",
                Dict{String,Any}("handle" => "rbc_sol_klein.jld2", "horizons" => 12),
                ctx;
                save = "rbc_fevd.jld2",
            )
            rbc_fevd = Friedman.load_handle("rbc_fevd.jld2"; ctx = ctx, cache = nothing)
            @test rbc_fevd isa _SD_MEM.FEVD
            @test maximum(abs.(rbc_fevd.proportions .- 1.0)) < 1e-10
            assert_tables_stream(rbc_fevd, env_fevd["tables"])

            # Deterministic seed repeatability of structural.simulate
            sim_ctx1 = Friedman.ExecutionContext(; cwd = dir, data_root = dir, seed = UInt64(7777), rng = Random.Xoshiro(7777))
            sim_ctx2 = Friedman.ExecutionContext(; cwd = dir, data_root = dir, seed = UInt64(7777), rng = Random.Xoshiro(7777))
            sim_ctx3 = Friedman.ExecutionContext(; cwd = dir, data_root = dir, seed = UInt64(8888), rng = Random.Xoshiro(8888))
            _sd_exec_ok("structural.simulate", Dict{String,Any}("handle" => "rbc_sol_klein.jld2", "periods" => 40, "burn" => 10), sim_ctx1; save = "rbc_sim1.jld2")
            _sd_exec_ok("structural.simulate", Dict{String,Any}("handle" => "rbc_sol_klein.jld2", "periods" => 40, "burn" => 10), sim_ctx2; save = "rbc_sim2.jld2")
            _sd_exec_ok("structural.simulate", Dict{String,Any}("handle" => "rbc_sol_klein.jld2", "periods" => 40, "burn" => 10), sim_ctx3; save = "rbc_sim3.jld2")
            sim1 = Friedman.load_handle("rbc_sim1.jld2"; ctx = ctx, cache = nothing)
            sim2 = Friedman.load_handle("rbc_sim2.jld2"; ctx = ctx, cache = nothing)
            sim3 = Friedman.load_handle("rbc_sim3.jld2"; ctx = ctx, cache = nothing)
            @test sim1 isa _SD_MEM.TimeSeriesData
            @test size(sim1.data) == (40, 4)
            @test all(isfinite, sim1.data)
            @test sim1.data == sim2.data
            @test sim1.data != sim3.data

            # Headless SVG plot export via CLI op and contract harness
            env_plt, _ = _sd_exec_ok("plot", Dict{String,Any}("handle" => "rbc_irf.jld2", "out" => "rbc_irf_op.svg"), ctx)
            @test length(env_plt.artifacts) == 1
            @test isfile(joinpath(dir, "rbc_irf_op.svg"))
            svg_raw = read(joinpath(dir, "rbc_irf_op.svg"), String)
            @test occursin("<svg", svg_raw) && occursin("</svg>", svg_raw)
            assert_plot_export(rbc_irf, dir; formats = (:svg,))

            # Pure JLD2 v2 round-trip verification across structural handles
            assert_jld2_roundtrip(rbc_econ, dir)
            assert_jld2_roundtrip(rbc_sol_klein, dir)
            assert_jld2_roundtrip(rbc_irf, dir)
            assert_jld2_roundtrip(rbc_fevd, dir)
        end

        @testset "structural.information and structural.policy.{news-matrix,causal-effects,counterfactual-rule,opp}" begin
            # Information capacity bits on Sims (2003), Luo (2008), and nats->bits analytical conversion
            _, env_sc = _sd_exec_ok("structural.information", Dict{String,Any}("action" => "capacity", "handle" => "sims2003.jld2"), ctx)
            @test isapprox(Float64(env_sc["tables"][1]["columns"]["capacity_bits"][1]), 0.5; atol = 1e-10)

            _, env_lc = _sd_exec_ok("structural.information", Dict{String,Any}("action" => "capacity", "handle" => "luo2008.jld2"), ctx)
            @test isapprox(Float64(env_lc["tables"][1]["columns"]["capacity_bits"][1]), 0.5; atol = 1e-10)

            _, env_nat = _sd_exec_ok(
                "structural.information",
                Dict{String,Any}("action" => "capacity", "info" => Dict{String,Any}("type" => "shannon", "capacity" => 1.0, "units" => "nats")),
                ctx,
            )
            @test isapprox(Float64(env_nat["tables"][1]["columns"]["capacity_bits"][1]), 1.0 / log(2.0); atol = 1e-10)

            # Attach Shannon information via with_information and verify persisted capacity bits
            _sd_exec_ok(
                "structural.information",
                Dict{String,Any}(
                    "action" => "attach",
                    "handle" => "rbc_econ.jld2",
                    "info" => Dict{String,Any}("type" => "shannon", "capacity" => 0.75, "units" => "bits"),
                ),
                ctx;
                save = "rbc_ri.jld2",
            )
            rbc_ri = Friedman.load_handle("rbc_ri.jld2"; ctx = ctx, cache = nothing)
            @test rbc_ri isa _SD_MEM.Economy
            @test rbc_ri.blocks[1] isa _SD_MEM.InformationDecoratedBlock
            @test isapprox(_SD_MEM.information_capacity_bits(rbc_ri.blocks[1].info), 0.75; atol = 1e-10)
            _, env_ric = _sd_exec_ok("structural.information", Dict{String,Any}("action" => "capacity", "handle" => "rbc_ri.jld2"), ctx)
            @test isapprox(Float64(env_ric["tables"][1]["columns"]["capacity_bits"][1]), 0.75; atol = 1e-10)

            # 3-equation NK model -> structural.policy.news-matrix -> structural.policy.counterfactual-rule
            _sd_exec_ok("structural.build", Dict{String,Any}("code" => _CONTRACT_NK_DSL), ctx; save = "nk_econ.jld2")
            _sd_exec_ok("structural.solve", Dict{String,Any}("handle" => "nk_econ.jld2", "solver" => "gensys", "order" => 1), ctx; save = "nk_sol.jld2")
            _sd_exec_ok("irf", Dict{String,Any}("handle" => "nk_sol.jld2", "horizons" => 10), ctx; save = "nk_irf.jld2")

            _sd_exec_ok(
                "structural.policy.news-matrix",
                Dict{String,Any}(
                    "handle" => "nk_econ.jld2",
                    "policy_shock" => "eps_r",
                    "outcomes" => ["infl => pi_inf", "ygap => y"],
                    "instruments" => ["rate => r"],
                    "horizon" => 10,
                    "solver" => "gensys",
                ),
                ctx;
                save = "nk_ce.jld2",
            )
            nk_ce = Friedman.load_handle("nk_ce.jld2"; ctx = ctx, cache = nothing)
            @test nk_ce isa _SD_MEM.PolicyCausalEffects
            @test nk_ce.H == 10
            @test nk_ce.outcomes == [:infl, :ygap]
            @test nk_ce.instruments == [:rate]

            # Strict inflation targeting counterfactual oracle: counterfactual inflation gap is identically zero
            _sd_exec_ok(
                "structural.policy.counterfactual-rule",
                Dict{String,Any}(
                    "action" => "rule",
                    "causal_effects" => "nk_ce.jld2",
                    "baseline" => "nk_irf.jld2",
                    "shock" => "eps_a",
                    "outcomes" => ["infl => pi_inf", "ygap => y"],
                    "instruments" => ["rate => r"],
                    "rule" => Dict{String,Any}("type" => "inflation_target", "pi_var" => "infl"),
                    "method" => "exact",
                ),
                ctx;
                save = "nk_cf.jld2",
            )
            nk_cf = Friedman.load_handle("nk_cf.jld2"; ctx = ctx, cache = nothing)
            @test nk_cf isa _SD_MEM.PolicyCounterfactual
            @test maximum(abs, nk_cf.x_cf[1]) < 1e-8

            # Empirical VAR causal effects + Barnichon-Mesters OPP closed-form WLS oracle
            pol_var = fixture_var_fit()
            Friedman.save_handle(pol_var, "pol_var.jld2"; ctx = ctx)
            _sd_exec_ok("irf", Dict{String,Any}("handle" => "pol_var.jld2", "horizons" => 8), ctx; save = "pol_var_irf.jld2")
            _sd_exec_ok("forecast.run", Dict{String,Any}("handle" => "pol_var.jld2", "horizons" => 8), ctx; save = "pol_var_fc.jld2")

            _sd_exec_ok(
                "structural.policy.causal-effects",
                Dict{String,Any}(
                    "handle" => "pol_var_irf.jld2",
                    "policy_shocks" => ["3"],
                    "outcomes" => ["y1", "y2"],
                    "instruments" => ["y3"],
                    "horizon" => 8,
                ),
                ctx;
                save = "var_ce.jld2",
            )
            _sd_exec_ok(
                "structural.policy.opp",
                Dict{String,Any}(
                    "action" => "opp",
                    "causal_effects" => "var_ce.jld2",
                    "forecast" => "pol_var_fc.jld2",
                    "targets" => Dict{String,Any}("y1" => 0.0, "y2" => 0.0),
                    "loss" => Dict{String,Any}("outcomes" => ["y1", "y2"], "lambda" => [1.0, 2.0], "beta" => 1.0),
                ),
                ctx;
                save = "var_opp.jld2",
            )
            var_ce = Friedman.load_handle("var_ce.jld2"; ctx = ctx, cache = nothing)
            var_fc = Friedman.load_handle("pol_var_fc.jld2"; ctx = ctx, cache = nothing)
            var_opp = Friedman.load_handle("var_opp.jld2"; ctx = ctx, cache = nothing)
            @test var_opp isa _SD_MEM.OPPResult

            # Exact Barnichon-Mesters OPP formula: delta* = -(R_y' W R_y)^(-1) R_y' W E_t Y^0
            R1, R2 = var_ce.Theta_x[1], var_ce.Theta_x[2]
            y1_gap = Float64.(var_fc.forecast[1:8, 1])
            y2_gap = Float64.(var_fc.forecast[1:8, 2])
            H_opp = R1' * R1 + 2.0 .* (R2' * R2)
            g_opp = R1' * y1_gap + 2.0 .* (R2' * y2_gap)
            delta_oracle = -(H_opp \ g_opp)
            @test maximum(abs.(var_opp.delta .- delta_oracle)) < 1e-10
            @test maximum(abs.(var_opp.gradient .- g_opp)) < 1e-10
            @test var_opp.loss_opp <= var_opp.loss_base + 1e-12
            assert_jld2_roundtrip(var_opp, dir)
            assert_plot_export(var_opp, dir; formats = (:svg,))
        end

        @testset "End-to-End Parallel frdc run 7-Node DAG: arena handoff, artifacts, determinism, and error policies" begin
            dag_spec = _sd_build_7node_dag(;
                seed = 20260,
                persist_var = "dag_var.jld2",
                plot_irf = "dag_irf.svg",
                irf_boot = false,
            )
            dag_ctx = Friedman.ExecutionContext(;
                cwd = dir,
                data_root = dir,
                request_id = "dag-main",
                seed = UInt64(20260),
                rng = Random.Xoshiro(20260),
            )

            waves = Friedman.validate_dag(dag_spec, dag_ctx)
            @test length(waves) == 3
            @test [length(w) for w in waves] == [1, 1, 5]

            env_dag = Friedman.execute_dag(dag_spec, dag_ctx)
            raw_dag = Friedman.render_output(env_dag, dag_ctx)
            parsed_dag = assert_envelope_v2(raw_dag)
            @test parsed_dag["mode"] == "dag"
            @test parsed_dag["status"] == "ok"
            @test Int(parsed_dag["meta"]["waves"]) == 3
            @test Int(parsed_dag["meta"]["nodes_total"]) == 7
            @test Int(parsed_dag["meta"]["nodes_succeeded"]) == 7
            @test Int(parsed_dag["meta"]["nodes_failed"]) == 0
            @test Set(string.(keys(parsed_dag["nodes"]))) == Set(["load_data", "fit_var", "step_irf", "step_fevd", "step_hd", "step_fc", "step_rep"])
            for nid in keys(parsed_dag["nodes"])
                @test parsed_dag["nodes"][nid]["status"] == "ok"
            end

            # Zero-copy arena is completely released after all consumers finish
            @test isempty(Friedman.arena_keys(dag_ctx.arena))

            # Persisted .jld2 checkpoint passes O(1) inspect_handle and SHA-256 verified load_handle
            @test isfile(joinpath(dir, "dag_var.jld2"))
            var_info = Friedman.inspect_handle("dag_var.jld2"; ctx = dag_ctx)
            @test var_info["format_version"] == 2
            @test var_info["type"] == "VARModel"
            dag_var = Friedman.load_handle("dag_var.jld2"; ctx = dag_ctx, verify_integrity = true, cache = nothing)
            @test dag_var isa _SD_MEM.VARModel

            # Plotted .svg artifact exists with non-zero bytes and valid SVG markup
            @test isfile(joinpath(dir, "dag_irf.svg"))
            @test filesize(joinpath(dir, "dag_irf.svg")) > 0
            dag_svg = read(joinpath(dir, "dag_irf.svg"), String)
            @test occursin("<svg", dag_svg) && occursin("</svg>", dag_svg)
            @test any(a -> a["format"] == "jld2" && Int(a["bytes"]) > 0, parsed_dag["artifacts"])
            @test any(a -> a["format"] == "svg" && Int(a["bytes"]) > 0, parsed_dag["artifacts"])

            # Report node inside DAG matches direct MEM.report byte parity
            @test haskey(parsed_dag["reports"], "step_rep:text")
            assert_report_parity(dag_var, String(parsed_dag["reports"]["step_rep:text"]); backend = :text)

            # Dispatch through CLI entry point: frdc run --spec @pipeline.json
            cli_spec = _sd_build_7node_dag(;
                seed = 20260,
                persist_var = "dag_var_cli.jld2",
                plot_irf = "dag_irf_cli.svg",
                irf_boot = false,
            )
            write(joinpath(dir, "pipeline.json"), JSON3.write(cli_spec))
            cli_ctx = Friedman.ExecutionContext(;
                cwd = dir,
                data_root = dir,
                request_id = "dag-cli",
                seed = UInt64(20260),
                rng = Random.Xoshiro(20260),
            )
            rc_cli, out_cli = Friedman.dispatch(["run", "--spec", "@pipeline.json"]; ctx = cli_ctx)
            @test rc_cli == 0
            parsed_cli = assert_envelope_v2(out_cli)
            @test parsed_cli["mode"] == "dag"
            @test parsed_cli["status"] == "ok"
            @test isfile(joinpath(dir, "dag_var_cli.jld2"))
            @test isfile(joinpath(dir, "dag_irf_cli.svg")) && filesize(joinpath(dir, "dag_irf_cli.svg")) > 0

            # Bit-exact determinism across two parallel DAG executions with identical seed (including stochastic bootstrap IRF)
            det_spec = _sd_build_7node_dag(; seed = 20261, irf_boot = true)
            det_ctx1 = Friedman.ExecutionContext(; cwd = dir, data_root = dir, request_id = "det-dag", seed = UInt64(20261), rng = Random.Xoshiro(20261))
            det_ctx2 = Friedman.ExecutionContext(; cwd = dir, data_root = dir, request_id = "det-dag", seed = UInt64(20261), rng = Random.Xoshiro(20261))
            raw_det1 = Friedman.render_output(Friedman.execute_dag(det_spec, det_ctx1), det_ctx1)
            raw_det2 = Friedman.render_output(Friedman.execute_dag(det_spec, det_ctx2), det_ctx2)
            canon_det1 = _sd_canonical_dag_json(raw_det1)
            canon_det2 = _sd_canonical_dag_json(raw_det2)
            @test canon_det1 == canon_det2
            @test SHA.sha256(Vector{UInt8}(codeunits(canon_det1))) == SHA.sha256(Vector{UInt8}(codeunits(canon_det2)))

            # Error policy: continue_independent yields status="partial" (healthy branch succeeds, failing branch reports typed error)
            partial_spec = Dict{String,Any}(
                "schema_version" => 2,
                "seed" => 20262,
                "on_error" => "continue_independent",
                "nodes" => Any[
                    Dict{String,Any}("id" => "good_data", "op" => "data.example", "params" => Dict{String,Any}("dataset" => "denmark")),
                    Dict{String,Any}("id" => "good_var", "op" => "estimate.multivariate.var", "params" => Dict{String,Any}("data" => "\$good_data", "lags" => 1)),
                    Dict{String,Any}("id" => "bad_info", "op" => "handle.info", "params" => Dict{String,Any}("handle" => "nonexistent_missing_handle.jld2")),
                    Dict{String,Any}("id" => "bad_rep", "op" => "report", "params" => Dict{String,Any}("handle" => "\$bad_info")),
                ],
            )
            part_ctx = Friedman.ExecutionContext(; cwd = dir, data_root = dir, seed = UInt64(20262), rng = Random.Xoshiro(20262))
            env_part = Friedman.execute_dag(partial_spec, part_ctx)
            parsed_part = assert_envelope_v2(Friedman.render_output(env_part, part_ctx))
            @test parsed_part["mode"] == "dag"
            @test parsed_part["status"] == "partial"
            @test Int(parsed_part["meta"]["nodes_succeeded"]) == 2
            @test Int(parsed_part["meta"]["nodes_failed"]) == 1
            @test parsed_part["nodes"]["good_data"]["status"] == "ok"
            @test parsed_part["nodes"]["good_var"]["status"] == "ok"
            @test parsed_part["nodes"]["bad_info"]["status"] == "error"
            assert_error_self_healing(parsed_part["nodes"]["bad_info"]["error"]; expected_exit = 3)
            @test parsed_part["nodes"]["bad_rep"]["status"] == "skipped"

            # Error policy: fail_fast halts cleanly with status="error" and skips downstream nodes
            ff_spec = Dict{String,Any}(
                "schema_version" => 2,
                "seed" => 20263,
                "on_error" => "fail_fast",
                "nodes" => Any[
                    Dict{String,Any}("id" => "bad_root", "op" => "handle.info", "params" => Dict{String,Any}("handle" => "nonexistent_root_handle.jld2")),
                    Dict{String,Any}("id" => "after_fail", "op" => "data.example", "depends_on" => ["bad_root"], "params" => Dict{String,Any}("dataset" => "denmark")),
                ],
            )
            ff_ctx = Friedman.ExecutionContext(; cwd = dir, data_root = dir, seed = UInt64(20263), rng = Random.Xoshiro(20263))
            env_ff = Friedman.execute_dag(ff_spec, ff_ctx)
            parsed_ff = assert_envelope_v2(Friedman.render_output(env_ff, ff_ctx))
            @test parsed_ff["mode"] == "dag"
            @test parsed_ff["status"] == "error"
            @test parsed_ff["nodes"]["bad_root"]["status"] == "error"
            @test parsed_ff["nodes"]["after_fail"]["status"] == "skipped"
            assert_error_self_healing(parsed_ff["error"]; expected_exit = 3)

            rc_ff, out_ff = Friedman.dispatch(
                ["run", "--spec", JSON3.write(ff_spec), "--on-error", "fail_fast"];
                ctx = Friedman.ExecutionContext(; cwd = dir, data_root = dir, seed = UInt64(20263), rng = Random.Xoshiro(20263)),
            )
            @test rc_ff == 3
            parsed_ff_cli = assert_envelope_v2(out_ff)
            @test parsed_ff_cli["status"] == "error"

            # Issue #384: zero-copy $step_id arena refs on :path ops (test.adf, test.johansen, math.lrvar)
            # and :array_string handle lists (handle.compare fan-in).
            arena_dag_spec = Dict{String,Any}(
                "schema_version" => 2,
                "seed" => 20264,
                "on_error" => "fail_fast",
                "nodes" => Any[
                    Dict{String,Any}("id" => "d_den", "op" => "data.example", "params" => Dict{String,Any}("dataset" => "denmark"), "emit" => false),
                    Dict{String,Any}("id" => "adf_lrm", "op" => "test.adf", "params" => Dict{String,Any}("data" => "\$d_den", "col" => "LRM")),
                    Dict{String,Any}("id" => "joh", "op" => "test.johansen", "params" => Dict{String,Any}("data" => "\$d_den", "cols" => String["LRM", "LRY", "IBO", "IDE"], "lags" => 2)),
                    Dict{String,Any}("id" => "lrvar", "op" => "math.lrvar", "params" => Dict{String,Any}("data" => "\$d_den", "col" => "LRM")),
                    Dict{String,Any}("id" => "v1", "op" => "estimate.multivariate.var", "params" => Dict{String,Any}("data" => "\$d_den", "lags" => 1), "emit" => false),
                    Dict{String,Any}("id" => "v2", "op" => "estimate.multivariate.var", "params" => Dict{String,Any}("data" => "\$d_den", "lags" => 2), "emit" => false),
                    Dict{String,Any}("id" => "cmp", "op" => "handle.compare", "params" => Dict{String,Any}("handles" => String["\$v1", "\$v2"])),
                ],
            )
            arena_ctx = Friedman.ExecutionContext(; cwd = dir, data_root = dir, seed = UInt64(20264), rng = Random.Xoshiro(20264))
            env_arena = Friedman.execute_dag(arena_dag_spec, arena_ctx)
            parsed_arena = assert_envelope_v2(Friedman.render_output(env_arena, arena_ctx))
            @test parsed_arena["mode"] == "dag" && parsed_arena["status"] == "ok"
            @test Int(parsed_arena["meta"]["nodes_succeeded"]) == 7
            for nid in ("d_den", "adf_lrm", "joh", "lrvar", "v1", "v2", "cmp")
                @test parsed_arena["nodes"][nid]["status"] == "ok"
            end
            @test !isempty(parsed_arena["nodes"]["cmp"]["tables"])
            @test haskey(parsed_arena["nodes"]["cmp"]["tables"][1]["columns"], "delta_2_1")
        end
    end
end
