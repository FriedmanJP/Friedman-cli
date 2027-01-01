# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

using Test
using Friedman
import MacroEconometricModels as MEM

const _DSL_DIST = Friedman._DIST_MOD

function _w2_apply_rfc6902(params::Dict{String,Any}, patch::AbstractVector)::Dict{String,Any}
    doc = Dict{String,Any}("params" => deepcopy(params))
    for op_d in patch
        op = String(op_d["op"])
        raw_path = String(op_d["path"])
        @test startswith(raw_path, "/params/")
        segs = String[replace(replace(String(s), "~1" => "/"), "~0" => "~") for s in split(raw_path, "/")[2:end]]
        cur = doc
        for seg in segs[1:(end - 1)]
            @test haskey(cur, seg)
            cur = cur[seg]
        end
        leaf = segs[end]
        if op == "remove"
            @test haskey(cur, leaf)
            delete!(cur, leaf)
        elseif op == "add"
            cur[leaf] = deepcopy(op_d["value"])
        elseif op == "replace"
            @test haskey(cur, leaf)
            cur[leaf] = deepcopy(op_d["value"])
        elseif op == "move"
            from_path = String(op_d["from"])
            @test startswith(from_path, "/params/")
            fsegs = String[replace(replace(String(s), "~1" => "/"), "~0" => "~") for s in split(from_path, "/")[2:end]]
            fcur = doc
            for seg in fsegs[1:(end - 1)]
                @test haskey(fcur, seg)
                fcur = fcur[seg]
            end
            fleaf = fsegs[end]
            @test haskey(fcur, fleaf)
            cur[leaf] = pop!(fcur, fleaf)
        end
    end
    return doc["params"]::Dict{String,Any}
end

@testset "Structural DSL Sandbox, Builders, Presets & CompiledCache Contracts" begin
    @testset "DSL Sandbox — declarative features & compiled cache" begin
        # vcat, hcat, typed arrays, NamedTuples, comprehensions, chained comparisons, &&, string interpolation, broadcast
        res = Friedman.eval_dsl_string("""
        a = [1; 2; 3]
        b = [1 2; 3 4]
        c = [1 2]
        d = Float64[1; 2]
        e = Float64[1 2; 3 4]
        f = Float64[1 2]
        x = 10
        nt1 = (p = 1, q = 2)
        nt2 = (; p = 3, x)
        comp = [2 * i for i in 1:4]
        ok_cmp = (0.0 < 0.5 < 1.0) && !(0.0 < 2.0 < 1.0)
        sc_false = false && (1 < 2)
        s = "nk_\$(1 + 2)"
        bv1 = [1.0, 2.0] .+ [3.0, 4.0]
        bv2 = exp.([0.0, 1.0])
        spl = vcat([1.0, 2.0]..., 3.0)
        (a = a, b = b, c = c, d = d, e = e, f = f, nt1 = nt1, nt2 = nt2,
         comp = comp, ok_cmp = ok_cmp, sc_false = sc_false, s = s, bv1 = bv1, bv2 = bv2, spl = spl)
        """)
        @test res.a == [1, 2, 3]
        @test res.b == [1 2; 3 4]
        @test res.c == [1 2]
        @test res.d isa Vector{Float64} && res.d == [1.0, 2.0]
        @test res.e isa Matrix{Float64} && res.e == [1.0 2.0; 3.0 4.0]
        @test res.f isa Matrix{Float64} && res.f == [1.0 2.0]
        @test res.nt1 == (p = 1, q = 2)
        @test res.nt2 == (p = 3, x = 10)
        @test res.comp == [2, 4, 6, 8]
        @test res.ok_cmp === true
        @test res.sc_false === false
        @test res.s == "nk_3"
        @test res.bv1 == [4.0, 6.0]
        @test res.bv2 ≈ [1.0, exp(1.0)]
        @test res.spl == [1.0, 2.0, 3.0]

        # compile(econ), update_params(econ, Dict) and update_params(econ; kw), kw shorthand & kw splat, property access
        econ_res = Friedman.eval_dsl_string("""
        base_kw = (rho = 0.85,)
        e0 = Presets.woodford_2003(; base_kw...)
        sigma = 1.2
        e1 = Presets.woodford_2003(; sigma)
        ce = compile(e0)
        e2 = update_params(e0, Dict(:rho => 0.80))
        e3 = update_params(e0; rho = 0.75)
        nm = e0.name
        (e0 = e0, e1 = e1, ce = ce, e2 = e2, e3 = e3, nm = nm)
        """)
        @test econ_res.ce isa MEM.CompiledEconomy
        @test econ_res.e2 isa MEM.Economy
        @test econ_res.e3 isa MEM.Economy
        @test econ_res.nm == :woodford_2003

        # return_bindings=true and multi-artifact automatic dict return
        binds = Friedman.eval_dsl_string("""
        o = @observe begin
            y_obs[t] ~ y[t]
        end
        p = @priors begin
            beta ~ Beta(20.0, 2.0)
        end
        """; return_bindings = true)
        @test binds isa Dict{Symbol,Any}
        @test binds[:o] isa MEM.ObservationModel
        @test binds[:p] isa MEM.PriorSpec

        auto_binds = Friedman.eval_dsl_string("""
        o = @observe begin
            y_obs[t] ~ y[t]
        end
        p = @priors begin
            beta ~ Beta(20.0, 2.0)
        end
        """)
        @test auto_binds isa Dict{Symbol,Any}
        @test haskey(auto_binds, :o) && haskey(auto_binds, :p)

        # @priors extra allowlist & curly type parameterization
        @test Friedman._dsl_apply_curly(MEM.ObservationModel, Any[Float64]) === MEM.ObservationModel{Float64}
        @test Friedman._dsl_resolve_module_attr(Base, :Float64, false) === Float64
        @test Friedman._dsl_resolve_module_attr(MEM, :Economy, false) === MEM.Economy
        @test Friedman._dsl_resolve_module_attr(_DSL_DIST, :Normal, false) === _DSL_DIST.Normal
        @test Friedman._dsl_is_allowed_type(IO) === false

        # Macro name extraction helper
        @test Friedman._extract_macro_name(GlobalRef(MEM, Symbol("@model"))) == (:MacroEconometricModels, Symbol("@model"))
        @test Friedman._extract_macro_name(Expr(:., :MEM, QuoteNode(Symbol("@model")))) == (:MEM, Symbol("@model"))
        @test Friedman._extract_macro_name(123) == (nothing, nothing)
    end

    @testset "DSL Sandbox — security & DoS rejection contracts" begin
        # Syntax error
        ex = try
            Friedman.eval_dsl_string("x = (1 + 2")
            nothing
        catch e
            e
        end
        @test ex isa Friedman.FrdcError && ex.code == "usage/dsl-syntax-error"

        # Unsupported Stage 1 AST head (lambda ->) and unsupported assignment target (x[1] = 2)
        for bad_code in (
            "f = x -> x + 1",
            "a = [1, 2]; a[1] = 9",
            "s = \"abc\"; s.data",
            "x = 1; x[1]",
            "unknown_forbidden_sym_42",
            "MEM.save_model",
            "Distributions.sample",
            "1 && true",
            "vcat(ones(50_000), ones(50_001))",
            "zeros(400) .+ zeros(1, 400)",
            "collect(1:100_001)",
            "Diagonal(1:100_001)",
            "[i for i in 1:10_001]",
            "nt = (; 1 + 2)",
            "Presets.woodford_2003(; 1 + 2)",
            "IO[1; 2]",
            "IO[1 2]",
        )
            err = try
                Friedman.eval_dsl_string(bad_code)
                nothing
            catch e
                e
            end
            @test err isa Friedman.FrdcError
            @test err.code in ("usage/dsl-sandbox-denied", "usage/dsl-eval-error", "usage/dsl-syntax-error")
        end

        # Direct internal security gates: GlobalRef, forbidden module, forbidden curly, Stage-2 macro error
        @test_throws Friedman.FrdcError Friedman._dsl_resolve_module_attr(Base, :run, false)
        @test_throws Friedman.FrdcError Friedman._dsl_resolve_module_attr(Main, :eval, false)
        @test_throws Friedman.FrdcError Friedman._dsl_apply_curly(MEM.Economy, Any[Float64])
        @test_throws Friedman.FrdcError Friedman._dsl_eval(Main, Friedman._DslScope(Dict{Symbol,Any}(), nothing), Friedman._DslEvalState(0, false))
        @test_throws Friedman.FrdcError Friedman._dsl_eval(Base.run, Friedman._DslScope(Dict{Symbol,Any}(), nothing), Friedman._DslEvalState(0, false))
        @test_throws Friedman.FrdcError Friedman._dsl_eval(Expr(:weird_head), Friedman._DslScope(Dict{Symbol,Any}(), nothing), Friedman._DslEvalState(0, false))
        @test_throws Friedman.FrdcError Friedman._dsl_eval_dot(Expr(:., :x, 123), Friedman._DslScope(Dict{Symbol,Any}(:x => 1), nothing), Friedman._DslEvalState(0, false))
        @test_throws Friedman.FrdcError Friedman._dsl_stage1_parse_and_gate("x = @eval 1", "bad.jl")

        # Stage-2 macro expansion failure mapped cleanly
        err_m2 = try
            Friedman.eval_dsl_string("@model 123 begin end")
            nothing
        catch e
            e
        end
        @test err_m2 isa Friedman.FrdcError
    end

    @testset "JSON Builders — multi-block Economy, vintage expectations, constraints, observations, info" begin
        # Rich single-block Economy JSON exercising derived params, {value,bounds}, string shocks,
        # == equations, {lhs,rhs} equations, E_expect with vintage, constraints, steady_state array,
        # calibrations, information array, shock_correlations array & dict
        econ_rich = Friedman.build_economy_from_json(Dict{String,Any}(
            "name" => "rich_test",
            "linear" => true,
            "compile_now" => false,
            "parameters" => Dict{String,Any}(
                "rho" => Dict{String,Any}("value" => 0.8, "bounds" => Any[0.0, 0.99]),
                "beta" => 0.99,
                "half_rho" => Dict{String,Any}("derived" => "0.5 * rho"),
            ),
            "variables" => Any[
                "y",
                Dict{String,Any}("name" => "a", "scale" => "level", "init" => 0.0),
            ],
            "shocks" => Any[
                "eps_a",
                Dict{String,Any}("name" => "eps_b", "std" => 0.01),
            ],
            "equations" => Any[
                "y[t] == beta * E_expect(y[t+1], -1) + a[t] + 0.1 * eps_b[t]",
                Dict{String,Any}("label" => "ar1", "lhs" => "a[t]", "rhs" => "rho * a[t-1] + eps_a[t]"),
            ],
            "constraints" => Any[
                Dict{String,Any}("label" => "y_lb", "kind" => "inequality", "lhs" => "y[t]", "op" => ">=", "rhs" => -5.0, "target_eq" => "eq_1"),
            ],
            "steady_state" => Any[
                Dict{String,Any}("var" => "y", "expr" => 0.0),
                Dict{String,Any}("var" => "a", "expr" => 0.0),
            ],
            "calibrations" => Any[
                Dict{String,Any}("lhs" => "rho", "rhs" => 0.8, "param" => "rho"),
            ],
            "information" => Any[
                Dict{String,Any}("name" => "my_info", "type" => "cognitive", "m" => 0.85),
            ],
            "shock_correlations" => Any[
                Any["eps_a", "eps_b", 0.2],
                Dict{String,Any}("shock1" => "eps_a", "shock2" => "eps_b", "value" => "0.2"),
            ],
        ))
        @test econ_rich isa MEM.Economy
        @test econ_rich.name == :rich_test
        @test length(econ_rich.ir.shock_correlations) == 2

        # CompiledEconomyCache hashing of constraints + shock_correlations + LRU eviction + mixed-block update
        cc_small = Friedman.CompiledEconomyCache(; max_entries = 1)
        k_rich = Friedman.compiled_cache_key(econ_rich.ir)
        @test startswith(k_rich, "cir:")
        e_w = MEM.Presets.woodford_2003()
        e_b = MEM.Presets.bansal_yaron_2004()
        ce1 = Friedman.compiled_cache_get_or_compile(cc_small, e_w)
        ce2 = Friedman.compiled_cache_get_or_compile(cc_small, e_b)
        @test ce1 isa MEM.CompiledEconomy && ce2 isa MEM.CompiledEconomy
        @test Friedman.compiled_cache_stats(cc_small)["evictions"] >= 1

        # Mixed-block (AgentBlock + EquationBlock) _update_economy_params_cached
        e_hug = MEM.Presets.huggett(; n_a = 10)
        e_hug2 = Friedman._update_economy_params_cached(e_hug, Dict(:r => 0.02))
        @test e_hug2 isa MEM.Economy && length(e_hug2.blocks) == length(e_hug.blocks)

        # Multi-block JSON with preset_block + inline EquationBlock + single-dict info
        econ_mb = Friedman.build_economy_from_json(Dict{String,Any}(
            "name" => "mb_test",
            "compile_now" => false,
            "blocks" => Any[
                Dict{String,Any}("preset_block" => "cobb_douglas_firm_block"),
                Dict{String,Any}(
                    "name" => "aux_blk",
                    "parameters" => Dict{String,Any}("phi" => 0.5),
                    "variables" => Any["z"],
                    "shocks" => Any["eps_z"],
                    "equations" => Any["z[t] = phi * z[t-1] + eps_z[t]"],
                    "information" => Dict{String,Any}("type" => "sticky", "lambda" => 0.25),
                ),
            ],
        ))
        @test econ_mb isa MEM.Economy && length(econ_mb.blocks) == 2

        # Information structures: string shorthand, NoisyChannel with H & Sigma_v, JSON-string decl
        @test Friedman.build_info_structure("sticky") isa MEM.StickyInformation
        @test Friedman.build_info_structure("cognitive") isa MEM.CognitiveDiscounting
        @test Friedman.build_info_structure("noisy") isa MEM.NoisyChannel
        nc = Friedman.build_info_structure(Dict{String,Any}(
            "type" => "noisy",
            "H" => Any[Any[1.0]],
            "Sigma_v" => Any[Any[0.25]],
            "noise" => "common",
        ))
        @test nc isa MEM.NoisyChannel
        idecl = Friedman._build_json_info_decl(:inf1, "{\"type\":\"cognitive\",\"m\":0.9}")
        @test idecl isa MEM.InformationDecl
        idecl_str = Friedman._build_json_info_decl(:inf2, "full")
        @test idecl_str isa MEM.InformationDecl

        # ObservationModel from JSON: string equations + matrix covariance + cov_mode="matrix" with cov_exprs
        obs_str = Friedman.build_observation_from_json(Dict{String,Any}(
            "name" => "obs_str",
            "equations" => Any["y_obs[t] ~ y[t]", "pi_obs = pi[t]"],
            "covariance" => Any[Any[0.01, 0.0], Any[0.0, 0.02]],
        ))
        @test obs_str isa MEM.ObservationModel && obs_str.cov_mode === :matrix
        obs_mat = Friedman.build_observation_from_json(Dict{String,Any}(
            "name" => "obs_mat",
            "equations" => Any[Dict{String,Any}("obs" => "y_obs", "expr" => "y[t]")],
            "cov_mode" => "matrix",
            "cov_exprs" => Any[Any[0.04]],
        ))
        @test obs_mat isa MEM.ObservationModel && obs_mat.cov_mode === :matrix

        # Validation error contracts across builders.jl
        @test_throws Friedman.FrdcError Friedman._validate_json_math_ast(GlobalRef(Base, :run), "f")
        @test_throws Friedman.FrdcError Friedman._parse_json_symexpr("1 + (2"; field = "f")
        @test_throws Friedman.FrdcError Friedman._split_json_eq_string("x = (1 +", "f")
        @test_throws Friedman.FrdcError Friedman.build_info_structure(Dict{String,Any}("type" => "sticky", "lambda" => 5.0))
        @test_throws Friedman.FrdcError Friedman.build_economy_from_json(Dict{String,Any}("parameters" => 42))
        @test_throws Friedman.FrdcError Friedman.build_economy_from_json(Dict{String,Any}("variables" => Any[123]))
        @test_throws Friedman.FrdcError Friedman.build_economy_from_json(Dict{String,Any}("shocks" => Any[123]))
        @test_throws Friedman.FrdcError Friedman.build_economy_from_json(Dict{String,Any}("constraints" => Any["bad"]))
        @test_throws Friedman.FrdcError Friedman.build_economy_from_json(Dict{String,Any}("steady_state" => Any["bad"]))
        @test_throws Friedman.FrdcError Friedman.build_economy_from_json(Dict{String,Any}("calibrations" => Any["bad"]))
        @test_throws Friedman.FrdcError Friedman.build_economy_from_json(Dict{String,Any}("blocks" => "not_array"))
        @test_throws Friedman.FrdcError Friedman.build_economy_from_json(Dict{String,Any}("blocks" => Any["not_dict"]))
        @test_throws Friedman.FrdcError Friedman.build_economy_from_json(Dict{String,Any}("blocks" => Any[Dict{String,Any}("preset_block" => "woodford_2003")]))
        @test_throws Friedman.FrdcError Friedman.build_observation_from_json(Dict{String,Any}("equations" => Any[123]))
        @test_throws Friedman.FrdcError Friedman.build_observation_from_json(Dict{String,Any}("equations" => Any["y_obs[t] ~ y[t]"], "cov_mode" => "matrix"))
    end

    @testset "Presets — scalar coercers, info attachment & kwarg validation" begin
        @test Friedman._jfloat("inf", "x") == Inf
        @test Friedman._jfloat("-inf", "x") == -Inf
        @test Friedman._jfloat("2.5", "x") == 2.5
        @test_throws Friedman.FrdcError Friedman._jfloat("not_num", "x")
        @test Friedman._jint(4.0, "n") == 4
        @test_throws Friedman.FrdcError Friedman._jint(4.5, "n")
        @test Friedman._jbool("true", "b") === true
        @test Friedman._jbool("false", "b") === false
        @test_throws Friedman.FrdcError Friedman._jbool("maybe", "b")
        @test_throws Friedman.FrdcError Friedman._jreq_sym(Dict{String,Any}(), (:name,), "name")
        @test_throws Friedman.FrdcError Friedman._jmatrix_float(123, "M")
        @test_throws Friedman.FrdcError Friedman._jbounds(Any[1.0, 2.0, 3.0], -Inf, Inf, "b")

        @test Friedman._coerce_preset_kwarg(:woodford_2003, :info, MEM.FullInformation()) isa MEM.FullInformation
        @test Friedman._coerce_preset_kwarg(:woodford_2003, :beta, 2) === 2
        @test Friedman._coerce_preset_kwarg(:woodford_2003, :beta, "custom_tag") == "custom_tag"
        @test_throws Friedman.FrdcError Friedman._coerce_preset_kwarg(:woodford_2003, :name, 123)

        # _attach_info_to_object on AbstractBlock, Pair, single-info dict with block, multi-block dict
        blk = Friedman.build_preset("cobb_douglas_firm_block")
        blk_inf = Friedman._attach_info_to_object(blk, MEM.CognitiveDiscounting(0.85))
        @test blk_inf isa MEM.AbstractBlock

        ew = Friedman.build_preset("woodford_2003")
        bname = MEM.block_name(ew.blocks[1])
        ew_pair = Friedman._attach_info_to_object(ew, bname => MEM.CognitiveDiscounting(0.85))
        @test ew_pair isa MEM.Economy
        ew_sblk = Friedman._attach_info_to_object(ew, Dict{String,Any}("type" => "cognitive", "m" => 0.85, "block" => string(bname)))
        @test ew_sblk isa MEM.Economy
        ew_mblk = Friedman._attach_info_to_object(ew, Dict{String,Any}(string(bname) => Dict{String,Any}("type" => "cognitive", "m" => 0.85)))
        @test ew_mblk isa MEM.Economy

        # build_preset with info kwarg natively accepted vs post-attached
        ew_i1 = Friedman.build_preset("woodford_2003"; info = MEM.CognitiveDiscounting(0.85))
        ew_i2 = Friedman.build_preset("woodford_2003"; info = "cognitive")
        ew_i3 = Friedman.build_preset("woodford_2003"; info = Dict{String,Any}("type" => "cognitive", "m" => 0.85))
        @test ew_i1 isa MEM.Economy && ew_i2 isa MEM.Economy && ew_i3 isa MEM.Economy

        # Presets accepting :info directly (e.g., hank_ri or sims_2003 or woodford_2003 with block dict)
        es_i1 = Friedman.build_preset("sims_2003"; info = MEM.Shannon(; capacity = 1.0))
        es_i2 = Friedman.build_preset("sims_2003"; info = "full")
        es_i3 = Friedman.build_preset("sims_2003"; info = Dict{String,Any}("type" => "shannon", "capacity" => 1.5))
        @test es_i1 isa MEM.Economy && es_i2 isa MEM.Economy && es_i3 isa MEM.Economy
    end

    @testset "BUG-A3 — Block-aware Economy & Block IR inspection across families & Unicode" begin
        mktempdir() do dir
            ctx = Friedman.ExecutionContext(; cwd = dir, data_root = dir)

            # Lightweight listing & metadata coverage across all 48 presets + blocks
            env_list = Friedman.execute_op("structural.preset", Dict{String,Any}("list" => true), ctx)
            @test env_list.status == "ok"
            lcols = env_list.tables[1].columns
            @test length(lcols.name) == 48
            @test count(==("model"), lcols.kind) == 33
            @test count(==("block"), lcols.kind) == 15
            @test all(!isempty, lcols.family) && all(!isempty, lcols.summary)

            # 4-view handle.show IR inspection across 3 representative families (RA, HA, standalone block)
            family_cases = (
                ("woodford_2003", Dict{String,Any}(), true),
                ("huggett", Dict{String,Any}("n_a" => 10), false),
                ("cobb_douglas_firm_block", Dict{String,Any}(), true),
            )
            for (pname, ovs, has_eq_block) in family_cases
                fname = "$(pname).jld2"
                p_args = isempty(ovs) ? Dict{String,Any}("name" => pname) : Dict{String,Any}("name" => pname, "overrides" => ovs)
                env_p = Friedman.execute_op("structural.preset", p_args, ctx; save = fname)
                @test env_p.status == "ok"

                env_sum = Friedman.execute_op("handle.show", Dict{String,Any}("handle" => fname, "view" => "summary"), ctx)
                @test env_sum.status == "ok"
                s_cols = env_sum.tables[1].columns
                n_p_idx = findfirst(==("n_parameters"), s_cols.field)
                n_v_idx = findfirst(==("n_variables"), s_cols.field)
                n_e_idx = findfirst(==("n_equations"), s_cols.field)
                @test n_p_idx !== nothing && Int(s_cols.value[n_p_idx]) > 0

                env_par = Friedman.execute_op("handle.show", Dict{String,Any}("handle" => fname, "view" => "parameters"), ctx)
                @test env_par.status == "ok"
                @test length(env_par.tables[1].columns.name) == Int(s_cols.value[n_p_idx])

                if has_eq_block
                    @test Int(s_cols.value[n_v_idx]) > 0
                    @test Int(s_cols.value[n_e_idx]) > 0
                    @test Friedman.execute_op("handle.show", Dict{String,Any}("handle" => fname, "view" => "variables"), ctx).status == "ok"
                    env_eq = Friedman.execute_op("handle.show", Dict{String,Any}("handle" => fname, "view" => "equations"), ctx)
                    @test env_eq.status == "ok" && length(env_eq.tables[1].columns.label) == Int(s_cols.value[n_e_idx])
                end
            end

            # Derived parameter flag and free-parameter filtering on blanchard_olg
            e_bl = Friedman.build_preset("blanchard_olg")
            bl_pars = Friedman.collect_economy_parameters(e_bl)
            @test any(p -> p.name === :lam_olg && p.derived_expr !== nothing, bl_pars)
            bl_free = Friedman.collect_free_economy_param_names(e_bl)
            @test !isempty(bl_free) && !(:lam_olg in bl_free) && (:alpha in bl_free)

            # Block-aware varnames helper on Economy
            e_wf = Friedman.build_preset("woodford_2003")
            @test Friedman._ss_solution_varnames(e_wf, 3) == String["x", "p", "y"]

            # Mode B Unicode @model preserves Unicode parameter names (α, β, ρ)
            unicode_dsl = """
            @model UnicodeIRCheck begin
                @parameters begin
                    α = 0.36
                    β = 0.99
                    ρ = 0.85
                end
                @variables y, a
                @shocks ε
                @equations begin
                    :prod => y[t] = α * a[t] + β * y[t - 1]
                    :ar1  => a[t] = ρ * a[t - 1] + ε[t]
                end
                @steady_state begin
                    y = 0.0
                    a = 0.0
                end
            end
            """
            @test Friedman.execute_op("structural.build", Dict{String,Any}("code" => unicode_dsl), ctx; save = "uni.jld2").status == "ok"
            env_up = Friedman.execute_op("handle.show", Dict{String,Any}("handle" => "uni.jld2", "view" => "parameters"), ctx)
            @test env_up.status == "ok"
            @test Set(env_up.tables[1].columns.name) == Set(["α", "β", "ρ"])
            env_us = Friedman.execute_op("handle.show", Dict{String,Any}("handle" => "uni.jld2", "view" => "summary"), ctx)
            sc = env_us.tables[1].columns
            @test Int(sc.value[findfirst(==("n_parameters"), sc.field)]) == 3
            @test Int(sc.value[findfirst(==("n_variables"), sc.field)]) == 2
            @test Int(sc.value[findfirst(==("n_shocks"), sc.field)]) == 1
            @test Int(sc.value[findfirst(==("n_equations"), sc.field)]) == 2
        end
    end

    @testset "BUG-A4 — Automated RFC 6902 apply-and-retry self-healing across validators" begin
        mktempdir() do dir
            ctx = Friedman.ExecutionContext(; cwd = dir, data_root = dir)
            @test Friedman.execute_op("structural.preset", Dict{String,Any}("name" => "blanchard_olg"), ctx; save = "bl.jld2").status == "ok"

            # 1. Preset name typo -> patch -> retry succeeds
            p_bad_name = Dict{String,Any}("name" => "hugget", "overrides" => Dict{String,Any}("n_a" => 10))
            env_bn = Friedman.execute_op("structural.preset", p_bad_name, ctx)
            @test env_bn.status == "error" && env_bn.error.code == "usage/unknown-preset" && env_bn.error.retryable === false && env_bn.error.fixable_by_args === true
            @test env_bn.error.suggested_patch == Dict{String,Any}[Dict{String,Any}("op" => "replace", "path" => "/params/name", "value" => "huggett")]
            @test Friedman.execute_op("structural.preset", _w2_apply_rfc6902(p_bad_name, env_bn.error.suggested_patch), ctx).status == "ok"

            # 2. Preset override kwarg typo -> RFC 6902 move -> retry succeeds preserving value
            p_bad_ov = Dict{String,Any}("name" => "sims_2003", "overrides" => Dict{String,Any}("capcity" => 0.75))
            env_bo = Friedman.execute_op("structural.preset", p_bad_ov, ctx)
            @test env_bo.status == "error" && env_bo.error.code == "usage/invalid-preset-override" && env_bo.error.retryable === false && env_bo.error.fixable_by_args === true
            @test length(env_bo.error.suggested_patch) == 1 && env_bo.error.suggested_patch[1]["op"] == "move"
            p_fix_ov = _w2_apply_rfc6902(p_bad_ov, env_bo.error.suggested_patch)
            @test p_fix_ov["overrides"] == Dict{String,Any}("capacity" => 0.75)
            @test Friedman.execute_op("structural.preset", p_fix_ov, ctx).status == "ok"

            # 3. Solver name typo -> patch -> retry succeeds
            p_bad_slv = Dict{String,Any}("handle" => "bl.jld2", "solver" => "perturbaton")
            env_bs = Friedman.execute_op("structural.solve", p_bad_slv, ctx)
            @test env_bs.status == "error" && env_bs.error.code == "usage/unknown-solver" && env_bs.error.retryable === false && env_bs.error.fixable_by_args === true
            @test Friedman.execute_op("structural.solve", _w2_apply_rfc6902(p_bad_slv, env_bs.error.suggested_patch), ctx).status == "ok"

            # 4. Solver option typo -> RFC 6902 move -> retry succeeds preserving value
            p_bad_sopt = Dict{String,Any}("handle" => "bl.jld2", "solver" => "perturbation", "solver_opts" => Dict{String,Any}("ordr" => 1))
            env_bso = Friedman.execute_op("structural.solve", p_bad_sopt, ctx)
            @test env_bso.status == "error" && env_bso.error.code == "usage/invalid-solver-option" && env_bso.error.retryable === false && env_bso.error.fixable_by_args === true
            @test length(env_bso.error.suggested_patch) == 1 && env_bso.error.suggested_patch[1]["op"] == "move"
            p_fix_sopt = _w2_apply_rfc6902(p_bad_sopt, env_bso.error.suggested_patch)
            @test p_fix_sopt["solver_opts"] == Dict{String,Any}("order" => 1)
            @test Friedman.execute_op("structural.solve", p_fix_sopt, ctx).status == "ok"

            # 5. Information type typo -> patch -> retry succeeds
            p_bad_inf = Dict{String,Any}("action" => "attach", "handle" => "bl.jld2", "info" => Dict{String,Any}("type" => "shanon", "capacity" => 1.5))
            env_bi = Friedman.execute_op("structural.information", p_bad_inf, ctx)
            @test env_bi.status == "error" && env_bi.error.code == "usage/invalid-info-type" && env_bi.error.retryable === false && env_bi.error.fixable_by_args === true
            @test Friedman.execute_op("structural.information", _w2_apply_rfc6902(p_bad_inf, env_bi.error.suggested_patch), ctx).status == "ok"

            # 6. Estimator option traps & typos (hmc, nuts, smc, dsge_var, smm weighting, unknown estimator)
            est_cases = (
                ("hmc", Dict{String,Any}("n_warmup" => 10, "n_draws" => 20), MEM.HMC),
                ("nuts", Dict{String,Any}("n_warmup" => 12, "n_draws" => 24), MEM.NUTS),
                ("smc", Dict{String,Any}("n_particles" => 64), MEM.SMC),
                ("dsge_var", Dict{String,Any}("p" => 2, "n_smc" => 32), MEM.DSGEVAR),
                ("smm", Dict{String,Any}("weighting" => "optiml"), MEM.SMM),
                ("rwm", Dict{String,Any}("n_draws" => 10, "burnin" => 4), MEM.RWMH),
            )
            for (ename, eopts, expected_T) in est_cases
                raw_p = Dict{String,Any}("estimator" => ename, "estimator_opts" => eopts)
                err = try Friedman.build_estimator(raw_p["estimator"], raw_p["estimator_opts"]); nothing catch e; e end
                @test err isa Friedman.FrdcError && err.retryable === false && err.fixable_by_args === true && err.suggested_patch !== nothing
                fixed = _w2_apply_rfc6902(raw_p, err.suggested_patch)
                @test Friedman.build_estimator(fixed["estimator"], fixed["estimator_opts"]) isa expected_T
            end

            # 7. Filter name typo & filter option typo -> patch -> retry succeeds
            for (fname, fopts, expected_T) in (
                ("inversin", Dict{String,Any}("max_iter" => 20), MEM.InversionFilter),
                ("tpf", Dict{String,Any}("n_particle" => 32), MEM.TemperedParticleFilter),
            )
                raw_p = Dict{String,Any}("filter" => fname, "filter_opts" => fopts)
                err = try Friedman.build_nonlinear_filter(raw_p["filter"], raw_p["filter_opts"]); nothing catch e; e end
                @test err isa Friedman.FrdcError && err.retryable === false && err.fixable_by_args === true && err.suggested_patch !== nothing
                fixed = _w2_apply_rfc6902(raw_p, err.suggested_patch)
                @test Friedman.build_nonlinear_filter(fixed["filter"], fixed["filter_opts"]) isa expected_T
            end

            # 8. ConvergenceError op-aware RFC 6902 patches (#398)
            fe_conv = Friedman.map_exception(MEM.ConvergenceError("no conv"; iters = 50, max_iter = 50, residual = 1e-2, tol = 1e-8); op = "structural.solve")
            @test fe_conv.retryable === false && fe_conv.fixable_by_args === true
            @test fe_conv.suggested_patch == Dict{String,Any}[Dict{String,Any}("op" => "add", "path" => "/params/solver_opts/max_iter", "value" => 2000)]
            fe_conv_logit = Friedman.map_exception(MEM.ConvergenceError("no conv"; iters = 50, max_iter = 50, residual = 1e-2, tol = 1e-8); op = "estimate.regression.logit")
            @test fe_conv_logit.suggested_patch == Dict{String,Any}[Dict{String,Any}("op" => "add", "path" => "/params/max_iter", "value" => 2000)]
            fe_conv_none = Friedman.map_exception(MEM.ConvergenceError("no conv"; iters = 50, max_iter = 50, residual = 1e-2, tol = 1e-8); op = "test.johansen")
            @test fe_conv_none.suggested_patch === nothing
        end
    end

    @testset "DOC-B5 — :handle_or_json coercion & schema for inline dict priors/observe" begin
        for op_id in ("structural.estimate", "structural.likelihood")
            spec = Friedman.get_op(op_id)
            js = Friedman.op_json_schema(spec)
            @test js["properties"]["priors"]["type"] == ["string", "object"]
            @test js["properties"]["observe"]["type"] == ["string", "object"]
        end
        est_spec = Friedman.get_op("structural.estimate")
        c_dict = Friedman.coerce_and_validate_params(est_spec, Dict{String,Any}(
            "economy" => "e.jld2",
            "observe" => Dict{String,Any}("observables" => ["C"]),
            "priors" => Dict{String,Any}("rho_z" => Dict{String,Any}("dist" => "BetaMS", "mean" => 0.9, "std" => 0.05)),
        ))
        @test c_dict[:observe] isa Dict{String,Any} && c_dict[:priors] isa Dict{String,Any}
        c_str = Friedman.coerce_and_validate_params(est_spec, Dict{String,Any}(
            "economy" => "e.jld2", "observe" => "C", "priors" => "p.jld2",
        ))
        @test c_str[:observe] == "C" && c_str[:priors] == "p.jld2"
        @test_throws Friedman.FrdcError Friedman.coerce_and_validate_params(est_spec, Dict{String,Any}(
            "economy" => "e.jld2", "priors" => 42,
        ))
    end
end
