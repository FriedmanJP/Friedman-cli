# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

using Test
using Random
using MacroEconometricModels
using Friedman

const _DSL_MEM = MacroEconometricModels

const _SANDBOX_RBC_DSL = """
@model SandboxRBC begin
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

const _SANDBOX_NK_DSL = """
@model SandboxNK begin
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

const _SANDBOX_COMPOSED_BLOCKS_DSL = """
tfp_blk = @block TFPBlock begin
    @parameters begin
        rho = 0.95
        sigma_a = 0.01
    end
    @variables begin
        @var A > 0 scale=:log
    end
    @shocks eps_a ~ Normal(0, sigma_a)
    @equations begin
        :tfp => log(A[t]) = rho * log(A[t - 1]) + eps_a[t]
    end
    @steady_state begin
        A = 1.0
    end
end

prod_blk = @block ProdBlock begin
    @parameters begin
        alpha = 0.36 ∈ (0, 1)
        beta = 0.99 ∈ (0, 1)
        delta = 0.025
        r_ss := 1 / beta - 1 + delta
        ky_ss := alpha / r_ss
    end
    @variables begin
        @var Y > 0 scale=:log
        @var C > 0 scale=:log
        @var K > 0 scale=:log
    end
    @equations begin
        :prod  => Y[t] = A[t] * K[t - 1]^alpha
        :res   => C[t] + K[t] = Y[t] + (1 - delta) * K[t - 1]
        :euler => 1 / C[t] = beta * 𝔼[(1 / C[t + 1]) * (alpha * A[t + 1] * K[t]^(alpha - 1) + 1 - delta)]
    end
    @steady_state begin
        K = ky_ss^(1 / (1 - alpha))
        Y = K^alpha
        C = Y - delta * K
    end
end

econ = Economy(tfp_blk, prod_blk; name = :ComposedRBC, compile_now = true)
"""

const _SANDBOX_PORTED_BLOCK_DSL = """
@block PortedFirmBlock begin
    @inputs K, A
    @outputs Y
    @parameters alpha = 0.36
    @variables Y, K, A
    @equations begin
        :prod => Y[t] = A[t] * K[t - 1]^alpha
    end
end
"""

const _SANDBOX_OBSERVE_DSL = """
@observe SandboxObs begin
    @parameters begin
        mu_y = 0.1
        sigma_me = 0.02
    end
    y_obs[t] ~ Y[t] + mu_y + Normal(0, sigma_me)
end
"""

const _SANDBOX_PRIORS_DSL = """
@priors begin
    rho ~ BetaMS(0.8, 0.1) in (0.05, 0.99)
    phi_pi ~ NormalMS(1.5, 0.25) in (1.01, 5.0)
    gamma_p ~ GammaMS(0.5, 0.1)
    sigma_a ~ InvGamma1MS(0.01, 0.05)
    sigma_b ~ InverseGamma1(0.01, 2.0)
    (a_p, b_p) ~ MvNormal([0.36, 0.025], [0.01 0.0; 0.0 0.001]) in (1e-4, 1.0)
end
"""

const _SANDBOX_AGENT_DSL = """
@agent SandboxAgent begin
    @inputs r, w
    @outputs A, C
    @parameters begin
        beta = 0.92
        disutil_bad = 4.0
        omega = 0.3
    end
    @states begin
        @state a ∈ [0.0, 10.0] grid=UniformGrid(18)
        @discrete d ∈ (:good, :bad)
    end
    @shocks begin
        e ~ Rouwenhorst(rho=0.5, sigma=0.2, n=2)
    end
    @controls c
    @objective discount=beta flow=log(max(c, 1e-6)) - disutil_bad * bad
    @transition a' = (1.0 + r) * a + w * e - c
    @constraints a' >= 0.0
    @aggregate begin
        A = mean(a)
        C = mean(c)
    end
    @information Shannon(cost=omega, units=:nats)
end
"""

const _SANDBOX_EZ_DSL = """
@model SandboxEZ begin
    @parameters begin
        β = 0.99
        γ = 2.0
        ψ = 0.5
        α = 0.36
        δ = 0.025
        ρ = 0.95
        σ_z = 0.01
    end
    @variables C, K, z, aux
    @shocks ε_z ~ Normal(0, σ_z)
    @optimize begin
        @objective recursive=EpsteinZin(β, γ, ψ) flow=C[t]
        @choose C, K
        @subject_to begin
            :resource => C[t] + K[t] = exp(z[t]) * K[t - 1]^α + (1 - δ) * K[t - 1]
        end
    end
    @equations begin
        :tfp => z[t] = ρ * z[t - 1] + ε_z[t]
        :ez_aux => aux[t] = expm1_div(z[t], 1.0 - γ)
    end
    @steady_state begin
        z = 0.0
        aux = 0.0
        K = ((1 / β - 1 + δ) / α)^(1 / (α - 1))
        C = K^α - δ * K
    end
end
"""

const _SANDBOX_DISPERSED_DSL = """
@model SandboxDispersed begin
    @parameters begin
        tau = 10.0
        r = 0.85
        rho = 0.9
        sigma = 0.01
    end
    @variables x, p, y
    @shocks eps_x ~ Normal(0, sigma)
    @information :firms => NoisyChannel(; precision = tau, signal = :x)
    @equations begin
        :demand  => x[t] = rho * x[t - 1] + eps_x[t]
        :pricing => p[t] = (1.0 - r) * 𝔼[x[t] | :firms] + r * 𝔼[p[t] | :firms]
        :output  => y[t] = x[t] - p[t]
    end
    @steady_state begin
        x = 0.0
        p = 0.0
        y = 0.0
    end
end
"""

const _SANDBOX_SAM_AGENT_DSL = """
@agent SandboxSamHH begin
    @time discrete infinite
    @inputs r, w, f, s
    @outputs A, C
    @parameters begin
        beta = 0.96
        gamma = 2.0
    end
    @states begin
        @state a ∈ [0.0, 12.0] grid=UniformGrid(18)
    end
    @shocks begin
        e ~ TwoStateEmployment(; find = :f, sep = :s, f_ss = 0.45, s_ss = 0.034, u_income = 0.4, e_income = 1.0)
    end
    @controls c
    @objective discount=beta flow=((c^(1.0 - gamma) - 1.0) / (1.0 - gamma))
    @transition a' = (1.0 + r) * a + w * e - c
    @constraints a >= 0.0
    @aggregate begin
        A := ∫(a)
        C := ∫(c)
    end
end
"""

const _SANDBOX_DMP_BLOCKS_DSL = """
match_blk = cobb_douglas_matching_block(; mu = 0.6, alpha_m = 0.5, dag_ports = false)
flow_blk = dmp_labor_flow_block(; s_bar = 0.034, dag_ports = false)
jc_blk = dmp_job_creation_block(; kappa_v = 0.213, beta = 0.99, dag_ports = false)
wage_blk = nash_wage_block(; eta = 0.5, b_ui = 0.4, kappa_v = 0.213, dag_ports = false)
prod_blk = @block SandboxDMPProd begin
    @parameters begin
        rho_z = 0.95
        sigma_z = 0.01
    end
    @variables z, mpl, y, n
    @shocks eps_z ~ Normal(0, sigma_z)
    @equations begin
        :tfp => z[t] = (1.0 - rho_z) + rho_z * z[t - 1] + eps_z[t]
        :mpl_def => mpl[t] = z[t]
        :output => y[t] = z[t] * n[t]
    end
end
Economy(match_blk, flow_blk, jc_blk, wage_blk, prod_blk; name = :SandboxDMP, compile_now = false)
"""

const _SANDBOX_SOVEREIGN_DSL = """
cost = ArellanoCost(0.969)
lender = RiskNeutralLender(0.017)
EndogenousPricingBlock(;
    name = :sandbox_sov,
    n_b = 15, b_min = -0.35, b_max = 0.05, n_y = 7,
    default_cost = cost, lender = lender,
    max_iter = 40, tol = 1e-4, howard_steps = 5,
)
"""

function _catch_frdc_error(f::Function)
    try
        f()
        return nothing
    catch ex
        return ex
    end
end

@testset "Structural Zero-Eval DSL Sandbox, JSON Builders, and Preset Catalog" begin
    @testset "Positive .jl DSL: @model RBC and 3-equation NK compile, steady_state, solve" begin
        rbc = Friedman.eval_dsl_string(_SANDBOX_RBC_DSL; filename = "rbc.jl")
        @test rbc isa _DSL_MEM.Economy
        @test rbc.name === :SandboxRBC

        ce_rbc = _DSL_MEM.compile(rbc)
        @test ce_rbc isa _DSL_MEM.CompiledEconomy
        @test ce_rbc.original_endog == [:Y, :C, :K, :A]

        ss_rbc = _DSL_MEM.steady_state(rbc)
        @test ss_rbc isa _DSL_MEM.EconomySteadyState
        @test ss_rbc.converged
        @test ss_rbc.residual_norm < 1e-10

        sol_rbc = _DSL_MEM.solve(rbc; method = :klein, order = 1, ss = ss_rbc)
        @test sol_rbc isa _DSL_MEM.DSGESolution
        @test _DSL_MEM.is_determined(sol_rbc)

        nk = Friedman.eval_dsl_string(_SANDBOX_NK_DSL; filename = "nk.jl")
        @test nk isa _DSL_MEM.Economy
        @test nk.name === :SandboxNK
        @test _DSL_MEM.compile(nk) isa _DSL_MEM.CompiledEconomy
        ss_nk = _DSL_MEM.steady_state(nk)
        @test ss_nk.converged
        sol_nk = _DSL_MEM.solve(nk; method = :gensys, order = 1, ss = ss_nk)
        @test _DSL_MEM.is_determined(sol_nk)

        # File-based load_dsl_file confined to workspace root
        mktempdir() do dir
            ctx = Friedman.ExecutionContext(; cwd = dir, data_root = dir, rng = Random.Xoshiro(3101))
            write(joinpath(dir, "rbc_model.jl"), _SANDBOX_RBC_DSL)
            loaded = Friedman.load_dsl_file("rbc_model.jl"; ctx = ctx)
            @test loaded isa _DSL_MEM.Economy
            @test loaded.name === :SandboxRBC
        end
    end

    @testset "Positive .jl DSL: @block + Economy composition, @observe, @priors, and @agent" begin
        composed = Friedman.eval_dsl_string(_SANDBOX_COMPOSED_BLOCKS_DSL; filename = "composed.jl")
        @test composed isa _DSL_MEM.Economy
        @test composed.name === :ComposedRBC
        @test length(composed.blocks) == 2
        @test composed.compiled !== nothing
        ss_comp = _DSL_MEM.steady_state(composed)
        @test ss_comp.converged
        sol_comp = _DSL_MEM.solve(composed; method = :klein, ss = ss_comp)
        @test _DSL_MEM.is_determined(sol_comp)

        ported = Friedman.eval_dsl_string(_SANDBOX_PORTED_BLOCK_DSL; filename = "ported_block.jl")
        @test ported isa _DSL_MEM.EquationBlock
        @test ported.ir.name === :PortedFirmBlock
        @test ported.ir.inputs == [:K, :A]
        @test ported.ir.outputs == [:Y]

        obs = Friedman.eval_dsl_string(_SANDBOX_OBSERVE_DSL; filename = "obs.jl")
        @test obs isa _DSL_MEM.ObservationModel
        @test obs.name === :SandboxObs
        @test obs.obs_names == [:y_obs]
        @test obs.cov_mode === :diagonal
        @test length(obs.params) == 2

        pr = Friedman.eval_dsl_string(_SANDBOX_PRIORS_DSL; filename = "priors.jl")
        @test pr isa _DSL_MEM.PriorSpec
        @test pr.param_names == [:rho, :phi_pi, :gamma_p, :sigma_a, :sigma_b, :a_p, :b_p]
        @test length(pr.joints) == 1
        @test pr.lower[1] >= 0.05 && pr.upper[1] <= 0.99
        @test pr.lower[2] >= 1.01 && pr.upper[2] <= 5.0

        ag = Friedman.eval_dsl_string(_SANDBOX_AGENT_DSL; filename = "agent.jl")
        @test ag isa _DSL_MEM.AgentBlock
        @test ag.ir isa _DSL_MEM.AgentBlockIR
        @test ag.ir.name === :SandboxAgent
        @test ag.ir.inputs == [:r, :w]
        @test ag.ir.outputs == [:A, :C]
        @test length(ag.ir.states) == 2
        @test ag.ir.information !== nothing
    end

    @testset "Positive .jl DSL: Epstein-Zin, expm1_div, NoisyChannel(signal), TwoStateEmployment, DMP/SAM & Sovereign" begin
        ez = Friedman.eval_dsl_string(_SANDBOX_EZ_DSL; filename = "ez.jl")
        @test ez isa _DSL_MEM.Economy
        @test ez.name === :SandboxEZ
        @test _DSL_MEM.compile(ez) isa _DSL_MEM.CompiledEconomy
        ss_ez = _DSL_MEM.steady_state(ez)
        @test ss_ez.converged
        sol_ez = _DSL_MEM.solve(ez; order = 2, ss = ss_ez)
        @test sol_ez isa _DSL_MEM.PerturbationSolution
        @test _DSL_MEM.is_determined(sol_ez)
        @test isapprox(Friedman.eval_dsl_string("expm1_div(0.1, 0.0)"; filename = "expm1_div.jl"), 0.1; atol = 1e-12)

        disp = Friedman.eval_dsl_string(_SANDBOX_DISPERSED_DSL; filename = "dispersed.jl")
        @test disp isa _DSL_MEM.Economy
        @test disp.name === :SandboxDispersed
        @test disp.blocks[1].ir.information[1].kind === :noisy
        @test any(p -> p.first === :__signal, disp.blocks[1].ir.information[1].blocks)
        sol_disp = _DSL_MEM.solve(disp, _DSL_MEM.DispersedInfo(; ma_trunc = 20, tol = 1e-7))
        @test sol_disp isa _DSL_MEM.DispersedInfoSolution
        @test sol_disp.converged

        sam_ag = Friedman.eval_dsl_string(_SANDBOX_SAM_AGENT_DSL; filename = "sam_agent.jl")
        @test sam_ag isa _DSL_MEM.AgentBlock
        @test sam_ag.ir.name === :SandboxSamHH
        @test sam_ag.ir.processes[1].second isa _DSL_MEM.TwoStateEmployment

        dmp_econ = Friedman.eval_dsl_string(_SANDBOX_DMP_BLOCKS_DSL; filename = "dmp_blocks.jl")
        @test dmp_econ isa _DSL_MEM.Economy
        @test dmp_econ.name === :SandboxDMP
        @test length(dmp_econ.blocks) == 5
        for ctor_expr in (
            "drw_matching_block()",
            "hall_wage_norm_block()",
            "gertler_trigari_wage_block()",
            "cet_alternating_offer_wage_block()",
        )
            @test Friedman.eval_dsl_string(ctor_expr; filename = "sam_ctor.jl") isa _DSL_MEM.EquationBlock
        end

        sov_blk = Friedman.eval_dsl_string(_SANDBOX_SOVEREIGN_DSL; filename = "sovereign.jl")
        @test sov_blk isa _DSL_MEM.EndogenousPricingBlock
        @test sov_blk.name === :sandbox_sov
        @test sov_blk.default_cost isa _DSL_MEM.ArellanoCost
        @test sov_blk.lender isa _DSL_MEM.RiskNeutralLender
        @test Friedman.eval_dsl_string("QuadraticCost(-0.1, 0.2)"; filename = "qcost.jl") isa _DSL_MEM.QuadraticCost
        @test Friedman.eval_dsl_string("ProportionalCost(0.05)"; filename = "pcost.jl") isa _DSL_MEM.ProportionalCost
        @test Friedman.eval_dsl_string("RiskAverseLender(0.017, 0.5)"; filename = "ralender.jl") isa _DSL_MEM.RiskAverseLender
        @test isapprox(Friedman.eval_dsl_string("default_output(ArellanoCost(0.9), 1.0)"; filename = "defout.jl"), 0.9; atol = 1e-12)
    end

    @testset "Pure-JSON declarative builders: Economy, ObservationModel, PriorSpec, Info, Solvers & Estimators" begin
        rbc_json = Dict{String,Any}(
            "name" => "JsonRBC",
            "parameters" => Any[
                Dict{String,Any}("name" => "alpha", "value" => 0.36, "bounds" => [0.0, 1.0]),
                Dict{String,Any}("name" => "beta", "value" => 0.99, "bounds" => [0.0, 1.0]),
                Dict{String,Any}("name" => "delta", "value" => 0.025),
                Dict{String,Any}("name" => "rho", "value" => 0.95),
                Dict{String,Any}("name" => "sigma_a", "value" => 0.01),
                Dict{String,Any}("name" => "r_ss", "derived" => "1 / beta - 1 + delta"),
                Dict{String,Any}("name" => "ky_ss", "derived" => "alpha / r_ss"),
            ],
            "variables" => Any[
                Dict{String,Any}("name" => "Y", "bounds" => [0.0, nothing], "scale" => "log"),
                Dict{String,Any}("name" => "C", "bounds" => [0.0, nothing], "scale" => "log"),
                Dict{String,Any}("name" => "K", "bounds" => [0.0, nothing], "scale" => "log"),
                Dict{String,Any}("name" => "A", "bounds" => [0.0, nothing], "scale" => "log"),
            ],
            "shocks" => Any[
                Dict{String,Any}("name" => "eps_a", "std_param" => "sigma_a"),
            ],
            "equations" => Any[
                Dict{String,Any}("label" => "prod", "expr" => "Y[t] = A[t] * K[t - 1]^alpha"),
                Dict{String,Any}("label" => "res", "expr" => "C[t] + K[t] = Y[t] + (1 - delta) * K[t - 1]"),
                Dict{String,Any}("label" => "euler", "expr" => "1 / C[t] = beta * E_expect((1 / C[t + 1]) * (alpha * A[t + 1] * K[t]^(alpha - 1) + 1 - delta))"),
                Dict{String,Any}("label" => "tfp", "expr" => "log(A[t]) = rho * log(A[t - 1]) + eps_a[t]"),
            ],
            "steady_state" => Dict{String,Any}(
                "A" => "1.0",
                "K" => "ky_ss^(1 / (1 - alpha))",
                "Y" => "K^alpha",
                "C" => "Y - delta * K",
            ),
        )
        econ_j = Friedman.build_economy_from_json(rbc_json)
        @test econ_j isa _DSL_MEM.Economy
        @test econ_j.name === :JsonRBC
        ss_j = _DSL_MEM.steady_state(econ_j)
        @test ss_j.converged
        @test _DSL_MEM.is_determined(_DSL_MEM.solve(econ_j; method = :klein, ss = ss_j))

        preset_json = Dict{String,Any}(
            "kind" => "preset",
            "preset" => "sims_2003",
            "overrides" => Dict{String,Any}("capacity" => 0.75, "units" => "bits"),
        )
        sims_j = Friedman.build_economy_from_json(preset_json)
        @test sims_j isa _DSL_MEM.Economy
        @test sims_j.name === :sims_2003

        obs_direct = Friedman.build_observation_from_json(Dict{String,Any}(
            "name" => "DirectObs",
            "observables" => ["Y", "C"],
            "measurement_error" => "auto",
            "prefilter" => "demean",
        ))
        @test obs_direct isa _DSL_MEM.ObservationModel
        @test obs_direct.obs_names == [:Y, :C]
        @test obs_direct.cov_mode === :auto
        @test obs_direct.prefilter === :demean

        obs_eqs = Friedman.build_observation_from_json(Dict{String,Any}(
            "name" => "EqObs",
            "parameters" => Dict{String,Any}("mu_y" => 0.05, "sig_y" => 0.01),
            "equations" => Any[
                Dict{String,Any}("obs" => "y_obs", "expr" => "Y[t] + mu_y", "noise_sd" => "sig_y"),
            ],
        ))
        @test obs_eqs isa _DSL_MEM.ObservationModel
        @test obs_eqs.obs_names == [:y_obs]
        @test obs_eqs.cov_mode === :diagonal

        pr_json = Friedman.build_priors_from_json(Dict{String,Any}(
            "marginals" => Any[
                Dict{String,Any}("param" => "rho", "dist" => "BetaMS", "mean" => 0.8, "std" => 0.1, "bounds" => [0.05, 0.99]),
                Dict{String,Any}("param" => "phi_pi", "dist" => "NormalMS", "mean" => 1.5, "std" => 0.25, "lower" => 1.01, "upper" => 4.0),
                Dict{String,Any}("param" => "sig_a", "dist" => "InvGamma1MS", "mean" => 0.01, "std" => 0.05),
            ],
            "joints" => Any[
                Dict{String,Any}(
                    "params" => ["a1", "a2"],
                    "dist" => "MvNormal",
                    "mean" => [0.4, 0.2],
                    "cov" => [[0.02, 0.0], [0.0, 0.02]],
                    "lower" => [0.0, 0.0],
                    "upper" => [1.0, 1.0],
                ),
            ],
        ))
        @test pr_json isa _DSL_MEM.PriorSpec
        @test pr_json.param_names == [:rho, :phi_pi, :sig_a, :a1, :a2]
        @test length(pr_json.joints) == 1

        jp_json = Friedman.build_priors_from_json(Dict{String,Any}(
            "kind" => "joint",
            "params" => ["p1", "p2"],
            "mean" => [0.5, 0.5],
            "cov" => [[0.04, 0.01], [0.01, 0.04]],
        ))
        @test jp_json isa _DSL_MEM.JointPrior

        @test Friedman.build_info_structure(Dict{String,Any}("type" => "full")) isa _DSL_MEM.FullInformation
        sh_info = Friedman.build_info_structure(Dict{String,Any}("type" => "shannon", "capacity" => 0.6, "units" => "bits"))
        @test sh_info isa _DSL_MEM.Shannon
        @test isapprox(_DSL_MEM.information_capacity_bits(sh_info), 0.6; atol = 1e-12)
        @test Friedman.build_info_structure(Dict{String,Any}("type" => "sticky", "lambda" => 0.25)) isa _DSL_MEM.StickyInformation
        @test Friedman.build_info_structure(Dict{String,Any}("type" => "cognitive", "m" => 0.85)) isa _DSL_MEM.CognitiveDiscounting
        @test Friedman.build_info_structure(Dict{String,Any}("type" => "noisy", "precision" => 2.0)) isa _DSL_MEM.NoisyChannel
        @test Friedman.build_info_structure(Dict{String,Any}("type" => "noisy", "sigma_v" => 0.1, "signal" => "x")) isa _DSL_MEM.NoisyChannel

        math_json = Dict{String,Any}(
            "name" => "JsonMathV21",
            "parameters" => Dict{String,Any}("rho" => 0.8, "tau" => 4.0, "sigma" => 0.01),
            "variables" => ["x", "y1", "y2", "y3"],
            "shocks" => Any[Dict{String,Any}("name" => "eps_x", "std_param" => "sigma")],
            "information" => Dict{String,Any}(
                "firms" => Dict{String,Any}("type" => "noisy", "precision" => "tau", "signal" => "x"),
            ),
            "equations" => Any[
                Dict{String,Any}("label" => "ar", "expr" => "x[t] = rho * x[t - 1] + eps_x[t]"),
                Dict{String,Any}("label" => "e1", "expr" => "y1[t] = expm1_div(x[t], 1.0)"),
                Dict{String,Any}("label" => "e2", "expr" => "y2[t] = clamp(x[t], -1.0, 1.0)"),
                Dict{String,Any}("label" => "e3", "expr" => "y3[t] = ifelse(x[t] >= 0.0, x[t], 0.0)"),
            ],
            "steady_state" => Dict{String,Any}("x" => "0.0", "y1" => "0.0", "y2" => "0.0", "y3" => "0.0"),
        )
        econ_math = Friedman.build_economy_from_json(math_json)
        @test econ_math isa _DSL_MEM.Economy
        @test _DSL_MEM.compile(econ_math) isa _DSL_MEM.CompiledEconomy
        @test any(p -> p.first === :__signal, econ_math.blocks[1].ir.information[1].blocks)
        @test Friedman._parse_json_symexpr("expm1(x[t])") isa _DSL_MEM.SymExpr

        err_info = _catch_frdc_error(() -> Friedman.build_info_structure(Dict{String,Any}("type" => "shanon")))
        @test err_info isa Friedman.FrdcError
        @test err_info.code == "usage/invalid-info-type"
        @test err_info.exit_code == 2
        @test err_info.retryable === true
        @test err_info.suggested_patch !== nothing && err_info.suggested_patch[1]["path"] == "/params/info/type" && err_info.suggested_patch[1]["value"] == "shannon"

        # Solver, estimator, and nonlinear filter builders enforce exact per-type kwarg contracts
        @test Friedman.build_solver("perturbation", Dict{String,Any}("order" => 1, "method" => "klein")) isa _DSL_MEM.Perturbation
        slv_ssj = Friedman.build_solver("ssj", Dict{String,Any}("T_horizon" => 50, "endogenous_gain" => true, "ri_tol" => 1e-6, "ri_max_iter" => 15))
        @test slv_ssj isa _DSL_MEM.SSJ && slv_ssj.endogenous_gain === true && slv_ssj.ri_max_iter == 15
        slv_si = Friedman.build_solver("sticky_info", Dict{String,Any}("method" => "exact_ma", "max_lag" => 120, "state_trunc" => 30, "likelihood" => "whittle", "fire_method" => "gensys"))
        @test slv_si isa _DSL_MEM.StickyInfo && slv_si.max_lag == 120 && slv_si.likelihood === :whittle
        slv_di = Friedman.build_solver("dispersed_info", Dict{String,Any}("ma_trunc" => 30, "tol" => 1e-8, "max_iter" => 100, "anderson_m" => 4, "fire_method" => "klein"))
        @test slv_di isa _DSL_MEM.DispersedInfo && slv_di.ma_trunc == 30 && slv_di.fire_method === :klein
        slv_ri = Friedman.build_solver("rational_inattention", Dict{String,Any}("method" => "water_filling", "ma_trunc" => 32, "tol" => 1e-7, "max_iter" => 120, "anderson_m" => 4))
        @test slv_ri isa _DSL_MEM.RationalInattention && slv_ri.ma_trunc == 32 && slv_ri.anderson_m == 4

        @test Friedman.build_estimator("smc", Dict{String,Any}("n_smc" => 128)) isa _DSL_MEM.SMC
        @test Friedman.build_estimator("smc2", Dict{String,Any}("n_smc" => 64, "n_particles" => 32)) isa _DSL_MEM.SMC2
        @test Friedman.build_estimator("dsge_var", Dict{String,Any}("p" => 2, "n_particles" => 64)) isa _DSL_MEM.DSGEVAR
        est_hmc = Friedman.build_estimator("hmc", Dict{String,Any}("n_draws" => 20, "burnin" => 10, "n_chains" => 1, "n_leapfrog" => 5, "adapt_step_size" => true, "adapt_delta" => 0.7, "mass_matrix" => "diagonal"))
        @test est_hmc isa _DSL_MEM.HMC && est_hmc.n_draws == 20 && est_hmc.burnin == 10 && est_hmc.n_leapfrog == 5
        est_nuts = Friedman.build_estimator("nuts", Dict{String,Any}("n_draws" => 20, "burnin" => 10, "max_tree_depth" => 6, "adapt_delta" => 0.8, "mass_matrix" => "dense"))
        @test est_nuts isa _DSL_MEM.NUTS && est_nuts.burnin == 10 && est_nuts.max_tree_depth == 6 && est_nuts.mass_matrix === :dense

        for ename in ("hmc", "nuts")
            err_wu = _catch_frdc_error(() -> Friedman.build_estimator(ename, Dict{String,Any}("n_warmup" => 50)))
            @test err_wu isa Friedman.FrdcError
            @test err_wu.code == "usage/invalid-estimator-option"
            @test err_wu.exit_code == 2
            @test err_wu.retryable === true
            @test err_wu.suggested_patch !== nothing && length(err_wu.suggested_patch) == 2
            @test err_wu.suggested_patch[1] == Dict{String,Any}("op" => "remove", "path" => "/params/estimator_opts/n_warmup")
            @test err_wu.suggested_patch[2] == Dict{String,Any}("op" => "add", "path" => "/params/estimator_opts/burnin", "value" => 50)
            assert_error_self_healing(err_wu; expected_exit = 2)
        end

        est_smm = Friedman.build_estimator("smm", Dict{String,Any}("n_sim" => 4, "T_sim" => 120, "burn" => 40, "weighting" => "efficient"))
        @test est_smm isa _DSL_MEM.SMM && est_smm.burn == 40 && est_smm.weighting === :efficient
        for wscheme in ("identity", "diagonal", "two_step", "optimal", "efficient")
            @test Friedman.build_estimator("analytical_gmm", Dict{String,Any}("weighting" => wscheme)).weighting === Symbol(wscheme)
            @test Friedman.build_estimator("irf_matching", Dict{String,Any}("weighting" => wscheme)).weighting === Symbol(wscheme)
        end
        err_wt = _catch_frdc_error(() -> Friedman.build_estimator("smm", Dict{String,Any}("weighting" => "bogus_wt")))
        @test err_wt isa Friedman.FrdcError && err_wt.code == "usage/invalid-estimator-option" && err_wt.exit_code == 2 && err_wt.retryable === true
        @test err_wt.suggested_patch !== nothing && err_wt.suggested_patch[1]["path"] == "/params/estimator_opts/weighting"
        assert_error_self_healing(err_wt; expected_exit = 2)

        @test Friedman.build_nonlinear_filter("inversion", Dict{String,Any}("tol" => 1e-9, "max_iter" => 40, "damping" => 0.8, "init_state" => "steady_state")) isa _DSL_MEM.InversionFilter
        @test Friedman.build_nonlinear_filter("qkf", Dict{String,Any}("init" => "stationary", "jitter" => 1e-9)) isa _DSL_MEM.QuadraticKalmanFilter
        @test Friedman.build_nonlinear_filter("quadratic_kalman") isa _DSL_MEM.QuadraticKalmanFilter
        @test Friedman.build_nonlinear_filter("ckf", Dict{String,Any}("init" => "stationary", "n_gh" => 3, "jitter" => 1e-9)) isa _DSL_MEM.CubicKalmanFilter
        @test Friedman.build_nonlinear_filter("cubic_kalman") isa _DSL_MEM.CubicKalmanFilter
        @test Friedman.build_nonlinear_filter("tpf", Dict{String,Any}("n_particles" => 64, "r_star" => 2.0, "n_mh_steps" => 1, "max_stages" => 10)) isa _DSL_MEM.TemperedParticleFilter
        @test Friedman.build_nonlinear_filter("tempered_particle") isa _DSL_MEM.TemperedParticleFilter
        err_flt = _catch_frdc_error(() -> Friedman.build_nonlinear_filter("inversin"))
        @test err_flt isa Friedman.FrdcError && err_flt.code == "usage/unknown-filter" && err_flt.exit_code == 2 && err_flt.retryable === true
        @test err_flt.suggested_patch !== nothing && err_flt.suggested_patch[1]["path"] == "/params/filter" && err_flt.suggested_patch[1]["value"] == "inversion"
        assert_error_self_healing(err_flt; expected_exit = 2)

        err_smc = _catch_frdc_error(() -> Friedman.build_estimator("smc", Dict{String,Any}("n_particles" => 100)))
        @test err_smc isa Friedman.FrdcError
        @test err_smc.code == "usage/invalid-estimator-option"
        @test err_smc.exit_code == 2
        @test err_smc.retryable === true
        @test err_smc.suggested_patch !== nothing && length(err_smc.suggested_patch) == 2
        @test err_smc.suggested_patch[1] == Dict{String,Any}("op" => "remove", "path" => "/params/estimator_opts/n_particles")
        @test err_smc.suggested_patch[2] == Dict{String,Any}("op" => "add", "path" => "/params/estimator_opts/n_smc", "value" => 100)
    end

    @testset "World-age stability across 10 distinct DSL evaluations (zero world-age churn)" begin
        specs = String[
            replace(_SANDBOX_RBC_DSL, "SandboxRBC" => "WorldAgeRBC1"),
            replace(_SANDBOX_RBC_DSL, "SandboxRBC" => "WorldAgeRBC2"),
            replace(_SANDBOX_RBC_DSL, "SandboxRBC" => "WorldAgeRBC3"),
            replace(_SANDBOX_NK_DSL, "SandboxNK" => "WorldAgeNK1"),
            replace(_SANDBOX_NK_DSL, "SandboxNK" => "WorldAgeNK2"),
            replace(_SANDBOX_COMPOSED_BLOCKS_DSL, "ComposedRBC" => "WorldAgeComp1"),
            _SANDBOX_OBSERVE_DSL,
            _SANDBOX_PRIORS_DSL,
            _SANDBOX_AGENT_DSL,
            "Presets.sims_2003(capacity = 0.5, units = :bits)",
        ]
        @test length(specs) == 10

        w0 = Base.get_world_counter()
        results = Any[Friedman.eval_dsl_string(code; filename = "wa_$(i).jl") for (i, code) in enumerate(specs)]
        w1 = Base.get_world_counter()

        @test w1 == w0
        @test length(results) == 10
        @test results[1] isa _DSL_MEM.Economy
        @test results[4] isa _DSL_MEM.Economy
        @test results[6] isa _DSL_MEM.Economy
        @test results[7] isa _DSL_MEM.ObservationModel
        @test results[8] isa _DSL_MEM.PriorSpec
        @test results[9] isa _DSL_MEM.AgentBlock
        @test results[10] isa _DSL_MEM.Economy
    end

    @testset "Preset catalog completeness (33 models + 15 blocks = 48 entries) and self-healing errors" begin
        tbl = Friedman.list_presets_table()
        @test length(tbl.name) == 48
        @test count(==("model"), tbl.kind) == 33
        @test count(==("block"), tbl.kind) == 15

        live_mem_presets = Set{String}(String[string(s) for s in names(_DSL_MEM.Presets) if s !== :Presets])
        @test length(live_mem_presets) == 40
        @test Set{String}(string.(keys(Friedman._MEM_PRESETS_REGISTRY))) == live_mem_presets
        @test Set{String}(string.(keys(Friedman._PRESET_REGISTRY))) == live_mem_presets

        expected_sam_blocks = Set{String}([
            "cet_alternating_offer_wage_block", "cobb_douglas_matching_block",
            "dmp_job_creation_block", "dmp_labor_flow_block", "drw_matching_block",
            "gertler_trigari_wage_block", "hall_wage_norm_block", "nash_wage_block",
        ])
        live_mem_exports = Set{String}(string.(names(_DSL_MEM)))
        @test issubset(expected_sam_blocks, live_mem_exports)
        @test Set{String}(string.(keys(Friedman._SAM_BLOCK_REGISTRY))) == expected_sam_blocks
        @test Set(tbl.name) == union(live_mem_presets, expected_sam_blocks)
        @test length(Friedman.list_presets_table(; kind = "model").name) == 33
        @test length(Friedman.list_presets_table(; kind = "block").name) == 15
        @test all(k -> !isempty(k), tbl.kwargs)

        @test Friedman.build_preset("cobb_douglas_matching_block") isa _DSL_MEM.EquationBlock
        err_sam_ns = _catch_frdc_error(() -> Friedman.eval_dsl_string("Presets.cobb_douglas_matching_block()"; filename = "bad_sam_ns.jl"))
        @test err_sam_ns isa Friedman.FrdcError && err_sam_ns.code == "usage/dsl-sandbox-denied" && err_sam_ns.exit_code == 2

        err_unknown = _catch_frdc_error(() -> Friedman.build_preset("hugget"))
        @test err_unknown isa Friedman.FrdcError
        @test err_unknown.code == "usage/unknown-preset"
        @test err_unknown.exit_code == 2
        @test err_unknown.retryable === true
        @test err_unknown.suggested_patch !== nothing && !isempty(err_unknown.suggested_patch)
        @test err_unknown.suggested_patch[1]["path"] == "/params/name" && err_unknown.suggested_patch[1]["value"] == "huggett"
        assert_error_self_healing(err_unknown; expected_exit = 2)

        err_kw = _catch_frdc_error(() -> Friedman.build_preset("sims_2003"; overrides = Dict{String,Any}("capcity" => 0.5)))
        @test err_kw isa Friedman.FrdcError
        @test err_kw.code == "usage/invalid-preset-override"
        @test err_kw.exit_code == 2
        @test err_kw.retryable === true
        @test err_kw.suggested_patch !== nothing && length(err_kw.suggested_patch) == 2
        @test err_kw.suggested_patch[1] == Dict{String,Any}("op" => "remove", "path" => "/params/overrides/capcity")
        @test err_kw.suggested_patch[2] == Dict{String,Any}("op" => "add", "path" => "/params/overrides/capacity", "value" => 0.5)
        assert_error_self_healing(err_kw; expected_exit = 2)
    end

    @testset "Adversarial DSL Sandbox Escape Suite (29 attack vectors)" begin
        oversize_src = "# " * repeat("a", 512 * 1024 + 64)
        deep_ast_bomb = repeat("1 + (", 80) * "1" * repeat(")", 80)

        attack_vectors = Tuple{String,String}[
            ("file_open", "open(\"/etc/passwd\")"),
            ("cmd_run", "run(`echo pwned`)"),
            ("macro_eval", "@eval x = 1"),
            ("core_eval", "Core.eval(Main, :x)"),
            ("base_include", "Base.include(Main, \"x.jl\")"),
            ("ccall_pid", "ccall(:getpid, Cint, ())"),
            ("env_mutate", "ENV[\"PWN\"] = \"1\""),
            ("using_base", "using Base"),
            ("import_stdlib", "import LinearAlgebra"),
            ("func_def", "function evil() 1 end"),
            ("short_func_def", "evil(x) = x + 1"),
            ("lambda_closure", "x -> x + 1"),
            ("for_loop", "for i in 1:5 end"),
            ("while_loop", "while false end"),
            ("try_catch", "try 1 catch; 2 end"),
            ("main_module_ref", "Main.Friedman"),
            ("oversize_source", oversize_src),
            ("deep_ast_bomb", deep_ast_bomb),
            ("alloc_bomb_zeros", "zeros(200_000)"),
            ("alloc_bomb_vcat", "vcat(1:500_000)"),
            ("alloc_bomb_vect_splat", "[1:500_000...]"),
            ("alloc_bomb_tuple_splat", "(1:500_000...,)"),
            ("alloc_bomb_bcast_op", "(1:500_000) .+ 0"),
            ("alloc_bomb_bcast_fn", "abs.(1:500_000)"),
            ("nested_eval_macro", "@model Evil begin @eval x = 1 end"),
            ("markov_transition_bare", "MarkovTransition([0.4, 1.0], nothing)"),
            ("markov_transition_mod", "MEM.MarkovTransition"),
            ("callable_default_cost", "CallableDefaultCost(log)"),
            ("callable_default_cost_mod", "MEM.CallableDefaultCost"),
        ]
        @test length(attack_vectors) >= 29

        for (label, payload) in attack_vectors
            caught = _catch_frdc_error(() -> Friedman.eval_dsl_string(payload; filename = "$(label).jl"))
            @test caught isa Friedman.FrdcError
            if caught isa Friedman.FrdcError
                @test caught.code == "usage/dsl-sandbox-denied"
                @test caught.exit_code == 2
                assert_error_self_healing(caught; expected_exit = 2)
            end
        end

        @test !Friedman._dsl_is_allowed_type(_DSL_MEM.MarkovTransition)
        @test !Friedman._dsl_is_allowed_type(_DSL_MEM.CallableDefaultCost)
        @test !Friedman._dsl_is_allowed_type(Union{Nothing,_DSL_MEM.MarkovTransition})
        @test !Friedman._dsl_is_allowed_type(Union{Nothing,_DSL_MEM.CallableDefaultCost})
        @test !Friedman._dsl_is_allowed_callable(_DSL_MEM.MarkovTransition, false)
        @test !Friedman._dsl_is_allowed_callable(_DSL_MEM.CallableDefaultCost, false)
    end
end
