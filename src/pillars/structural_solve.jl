# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

const _SS_BUILD_KINDS = ["auto", "economy", "observe", "priors"]
const _SS_ABCD_ACTIONS = ["abcd", "invertibility", "recoverability", "sufficiency"]
const _SS_INFO_ACTIONS = ["attach", "capacity", "cg-slope", "implied-cg-slope", "cg-test"]
const _SS_OCCBIN_MODES = ["solve", "irf"]
const _SS_HA_ACTIONS = ["grid", "euler", "htm", "dist-irf", "ineq-irf", "den-haan", "winberry-atom", "matching-probs"]
const _SS_LINEAR_SOLVERS = ("auto", "gensys", "klein", "blanchard_kahn")
const _SS_RA_SS_SOLVERS = ("native", "madnlp", "optim", "nlopt", "ipopt", "path", "nonlinearsolve")
const _SS_WARM_STARTS = ["auto", "linear", "flat"]
const _SS_Z_CHANNELS = ["tfp", "effective_capital"]
const _SS_CONSTRAINT_RE = r"^\s*([A-Za-z_][A-Za-z0-9_]*)\s*(?:\[\s*t\s*\])?\s*(>=|<=)\s*([-+]?(?:[0-9]*\.?[0-9]+(?:[eE][-+]?[0-9]+)?|[A-Za-z_][A-Za-z0-9_]*))\s*$"

_ss_p(name::Symbol, type::Symbol = :string; required::Bool = false, default = nothing, choices = nothing, desc::String = "", uk::Union{Nothing,Symbol} = nothing)::ParamSpec =
    ParamSpec(name; type = type, required = required, default = default, choices = choices, description = desc, upstream_kwarg = uk)

_ss_err(code::String, msg::String, field::String; exit_code::Int = exit_code_for(code), expected = nothing, got = nothing, fix_hint = nothing) =
    throw(FrdcError(code, msg; exit_code = exit_code, retryable = exit_code == 2, field = field, expected = expected, got = got, fix_hint = fix_hint))

_ss_reg!(id::String, handler::Function, summary::String, params::Vector{ParamSpec}, ufn::Union{Nothing,Symbol}, ukws::Vector{Symbol}, tags::Vector{String}; accepts::Bool = true, produces::Bool = true, plot::Bool = false) =
    (register_op!(OpSpec(id, handler; pillar = :structural, summary = summary, params = params, upstream_fn = ufn, upstream_kwargs = ukws, accepts_handle = accepts, produces_handle = produces, supports_plot = plot, tags = tags)); nothing)

function _ss_json_dict(raw, field::String)::Dict{String,Any}
    raw === nothing && return Dict{String,Any}()
    raw isa AbstractDict || _ss_err("usage/invalid-type", "Parameter '--$(replace(field, "_" => "-"))' must be a JSON object.", field; expected = "JSON object")
    return Dict{String,Any}(string(k) => v for (k, v) in pairs(raw))
end

function _ss_load_json_dict(spec_val, spec_file, ctx::ExecutionContext, field::String)::Dict{String,Any}
    (spec_file === nothing || isempty(strip(String(spec_file)))) && return _ss_json_dict(spec_val, field)
    fpath = resolve_confined_path(String(spec_file), ctx)
    isfile(fpath) || _ss_err("data/io-error", "JSON spec file not found: '$(spec_file)'.", field; exit_code = 3, got = String(spec_file))
    parsed = try _materialize_json(JSON3.read(read(fpath, String))) catch ex; _ss_err("usage/invalid-json", "Invalid JSON in '$(spec_file)': $(sprint(showerror, ex))", field) end
    return _ss_json_dict(parsed, field)
end

function _ss_load_economy(ref::String, ctx::ExecutionContext, op_id::String)
    obj = load_handle(ref; ctx = ctx)
    obj isa MEM.Economy && return obj
    (obj isa MEM.EconomySteadyState || obj isa MEM.MultiBlockSteadyState) && return obj.economy
    _ss_err("spec/wrong-handle-type", "Operation '$(op_id)' requires an Economy handle, got $(nameof(typeof(obj))).", "handle"; exit_code = 4, expected = "Economy", got = string(nameof(typeof(obj))), fix_hint = "Build an Economy with structural.preset or structural.build.")
end

function _ss_unwrap_dsl(res, target::Union{Nothing,String})
    res isa AbstractDict || return res
    if target !== nothing && !isempty(strip(target))
        t = strip(target)
        haskey(res, Symbol(t)) && return res[Symbol(t)]
        haskey(res, t) && return res[t]
        _ss_err("usage/unknown-target", "Target binding '$(target)' not found in DSL output.", "target"; expected = join(sort!(String[string(k) for k in keys(res)]), ", "), got = target)
    end
    for T in (MEM.Economy, MEM.ObservationModel, MEM.PriorSpec, MEM.AbstractBlock), v in values(res); v isa T && return v; end
    isempty(res) && _ss_err("spec/empty-dsl", "DSL source produced no structural object.", "dsl"; exit_code = 4)
    return first(values(res))
end

function _ss_float_dict(raw, field::String)::Dict{Symbol,Float64}
    out = Dict{Symbol,Float64}()
    for (k, v) in pairs(_ss_json_dict(raw, field))
        (v isa Real && !(v isa Bool) && isfinite(Float64(v))) || _ss_err("usage/invalid-type", "Entry '$(k)' in '$(field)' must be a finite number.", field; got = string(v))
        out[Symbol(k)] = Float64(v)
    end
    return out
end

_ss_parse_shock_id(raw::String) = (s = strip(raw); p = tryparse(Int, s); p === nothing ? Symbol(s) : p)

function _ss_parse_num_arr(raw, field::String; matrix_only::Bool = false)
    raw isa AbstractVector && !isempty(raw) || _ss_err("usage/invalid-type", "Parameter '--$(replace(field, "_" => "-"))' must be a non-empty numeric JSON array.", field)
    raw[1] isa AbstractVector && return Float64[Float64(raw[i][j]) for i in 1:length(raw), j in 1:length(raw[1])]
    matrix_only && _ss_err("usage/invalid-type", "Parameter '--$(replace(field, "_" => "-"))' must be a non-empty 2D numeric array.", field)
    return Float64[Float64(x) for x in raw]
end

function _ss_parse_shock_path(raw, econ, shock_raw, shock_size::Float64, n_per::Int)
    if raw !== nothing
        raw isa AbstractDict && return Dict{Symbol,Vector{Float64}}(Symbol(k) => Float64[Float64(x) for x in v] for (k, v) in pairs(raw))
        raw isa AbstractVector && !isempty(raw) && return _ss_parse_num_arr(raw, "shock_path")
        _ss_err("usage/invalid-type", "Parameter '--shock-path' must be a 1D/2D array or {shock: [...]} object.", "shock_path")
    end
    snames = (isempty(econ.ir.agents) && all(b -> b isa MEM.EquationBlock, econ.blocks)) ? Symbol[s for s in MEM.compile(econ).exog] : Symbol[s.name for s in collect_economy_shocks(econ)]
    n_shk, col = max(length(snames), 1), 1
    if shock_raw !== nothing && !isempty(strip(shock_raw))
        s = strip(shock_raw); idx = tryparse(Int, s)
        if idx !== nothing
            (1 <= idx <= n_shk) || _ss_err("usage/invalid-choice", "Shock index $(idx) out of range 1..$(n_shk).", "shock"; got = s)
            col = idx
        else
            pos = findfirst(==(Symbol(s)), snames)
            pos === nothing && _ss_err("usage/invalid-choice", "Unknown shock '$(s)' for economy '$(econ.name)'.", "shock"; expected = join(string.(snames), ", "), got = s)
            col = pos
        end
    end
    M = zeros(Float64, n_per, n_shk); M[1, col] = shock_size; return M
end

function _ss_solution_varnames(obj, n_cols::Int)::Vector{String}
    for prop in (:varnames, :obs_names)
        if hasproperty(obj, prop)
            ns = getproperty(obj, prop)
            ns isa AbstractVector && length(ns) == n_cols && return String[string(x) for x in ns]
        end
    end
    if hasproperty(obj, :spec)
        sp = getproperty(obj, :spec)
        hasproperty(sp, :augmented) && getproperty(sp, :augmented) && hasproperty(sp, :original_endog) && length(getproperty(sp, :original_endog)) == n_cols && return String[string(x) for x in getproperty(sp, :original_endog)]
        hasproperty(sp, :endog) && length(getproperty(sp, :endog)) == n_cols && return String[string(x) for x in getproperty(sp, :endog)]
    end
    if obj isa MEM.Economy
        evars = collect_economy_variables(obj)
        length(evars) == n_cols && return String[string(v.name) for v in evars]
    end
    return String["v$(i)" for i in 1:n_cols]
end

_ss_is_sovereign_econ(obj) = obj isa MEM.Economy && any(b -> b isa MEM.EndogenousPricingBlock, obj.blocks)

function _ss_parse_initial_path(raw::String, ctx::ExecutionContext)::Matrix{Float64}
    s = strip(raw)
    if startswith(s, "[")
        arr = try _materialize_json(JSON3.read(s)) catch ex; _ss_err("usage/invalid-json", "Invalid JSON for '--initial-path': $(sprint(showerror, ex))", "initial_path") end
        return _ss_parse_num_arr(arr, "initial_path"; matrix_only = true)
    end
    obj = load_handle(s; ctx = ctx)
    obj isa MEM.PerfectForesightPath && return Matrix{Float64}(obj.path)
    obj isa MEM.TimeSeriesData && return Matrix{Float64}(obj.data)
    obj isa AbstractMatrix && return Matrix{Float64}(obj)
    _ss_err("spec/wrong-handle-type", "Handle '--initial-path' must be PerfectForesightPath, TimeSeriesData, or Matrix, got $(nameof(typeof(obj))).", "initial_path"; exit_code = 4)
end

function _ss_sov_sim_table(res::NamedTuple)
    nr, np = res.y isa AbstractVector ? (length(res.y), 1) : size(res.y)
    return (t = repeat(collect(1:nr), np), path = repeat(collect(1:np); inner = nr),
            y = Float64.(vec(res.y)), c = Float64.(vec(res.c)), b = Float64.(vec(res.b)),
            q = Float64.(vec(res.q)), spread = Float64.(vec(res.spread)), tb_y = Float64.(vec(res.tb_y)),
            default_event = Bool.(vec(res.default_event)), in_autarky = Bool.(vec(res.in_autarky)))
end

function _ss_info_to_abcd(obj, st::Union{Nothing,Int})
    obj isa MEM.StickyInfoSolution || return MEM.to_abcd(obj)
    st !== nothing && st < 1 && _ss_err("usage/invalid-type", "Parameter '--state-trunc' must be >= 1.", "state_trunc"; got = string(st))
    return st === nothing ? MEM.to_abcd(obj) : MEM.to_abcd(obj; state_trunc = st)
end

function _ss_extract_fq(params::Dict{Symbol,Any}, ctx::ExecutionContext)::Tuple{Vector{Float64},Vector{Float64}}
    fp, qp, thp = params[:f_path], params[:q_path], params[:theta_path]
    fp !== nothing && qp !== nothing && return (fp, qp)
    fp !== nothing && thp !== nothing && return (fp, fp ./ thp)
    qp !== nothing && thp !== nothing && return (thp .* qp, qp)
    params[:handle] === nothing && _ss_err("usage/missing-required", "Action 'matching-probs' requires --f-path and --q-path, or a DMP/SAM --handle.", "f_path")
    obj = load_handle(params[:handle]; ctx = ctx)
    mat, vnames = if obj isa MEM.TimeSeriesData
        (Matrix{Float64}(obj.data), String[string(v) for v in obj.varnames])
    elseif obj isa MEM.PerfectForesightPath
        (Matrix{Float64}(obj.path), String[string(v) for v in obj.spec.varnames])
    elseif obj isa MEM.DSGESolution || obj isa MEM.PerturbationSolution
        raw = Matrix{Float64}(MEM.simulate(obj, max(params[:periods], 1); rng = ctx.rng))
        (raw, _ss_solution_varnames(obj, size(raw, 2)))
    elseif obj isa MEM.EconomySteadyState || obj isa MEM.Economy
        ss = obj isa MEM.Economy ? MEM.steady_state(obj) : obj
        (reshape(Float64.(ss.original), 1, :), String[string(v) for v in MEM.compile(ss.economy).original_endog])
    else
        _ss_err("spec/wrong-handle-type", "Action 'matching-probs' cannot extract f/q paths from $(nameof(typeof(obj))).", "handle"; exit_code = 4)
    end
    i_f, i_q = findfirst(==("f"), vnames), findfirst(==("q"), vnames)
    (i_f === nothing || i_q === nothing) && _ss_err("spec/missing-variables", "Handle does not expose both 'f' and 'q' variables.", "handle"; exit_code = 4)
    return (Float64.(vec(mat[:, i_f])), Float64.(vec(mat[:, i_q])))
end

function _ss_ri_sim_to_ts(nt::NamedTuple)
    mats, vnames = Matrix{Float64}[], String[]
    for (fld, prefix) in ((:states, "state"), (:beliefs, "belief"), (:actions, "action"))
        hasproperty(nt, fld) || continue
        M = getproperty(nt, fld)
        if M isa AbstractMatrix && size(M, 2) > 0
            push!(mats, Matrix{Float64}(M)); append!(vnames, String["$(prefix)_$(j)" for j in 1:size(M, 2)])
        end
    end
    return isempty(mats) ? nt : MEM.TimeSeriesData(hcat(mats...); varnames = vnames)
end

function _ss_parse_constraint(item, econ, ss_obj)
    expr = if item isa AbstractString
        m = match(_SS_CONSTRAINT_RE, String(item))
        m === nothing && _ss_err("usage/invalid-type", "Constraint '$(item)' must match '<var>[t] >= <bound>' or '<var>[t] <= <bound>'.", "constraint"; got = String(item))
        Expr(:call, m.captures[2] == ">=" ? :(>=) : :(<=), Expr(:ref, Symbol(m.captures[1]), :t), _parse_occbin_bound_rhs(m.captures[3]))
    elseif item isa AbstractDict
        v_raw, b_raw = get(item, "variable", get(item, "var", nothing)), get(item, "bound", nothing)
        op_raw = lowercase(strip(string(get(item, "op", get(item, "direction", ">=")))))
        (v_raw === nothing || b_raw === nothing) && _ss_err("usage/missing-required", "Constraint object requires 'variable' and 'bound'.", "constraint")
        op_s = op_raw in (">=", "geq", "ge", "floor") ? :(>=) : op_raw in ("<=", "leq", "le", "ceiling") ? :(<=) :
               _ss_err("usage/invalid-choice", "Invalid constraint operator '$(op_raw)'.", "constraint"; expected = ">=, <=, geq, leq", got = op_raw)
        Expr(:call, op_s, Expr(:ref, Symbol(v_raw), :t), _parse_occbin_bound_rhs(b_raw))
    else
        _ss_err("usage/invalid-type", "Constraint entry must be a JSON object or '<var>[t] >= <bound>' string.", "constraint")
    end
    return ss_obj === nothing ? MEM.parse_constraint(expr, econ) : MEM.parse_constraint(expr, econ; ss = ss_obj)
end

function _ss_collect_shannon(econ::MEM.Economy)
    names_c, units_c, bits_c, cost_c, noise_c = String[], String[], Any[], Any[], String[]
    seen = Set{Tuple{String,Symbol}}()
    function _add(lbl::String, info_obj)
        (info_obj isa MEM.Shannon && !((lbl, info_obj.units) in seen)) || return
        push!(seen, (lbl, info_obj.units)); push!(names_c, lbl); push!(units_c, string(info_obj.units))
        push!(bits_c, MEM.information_capacity_bits(info_obj)); push!(cost_c, info_obj.cost); push!(noise_c, string(info_obj.noise))
    end
    for d in econ.ir.information; _add(string(d.name), d.structure); end
    for b in econ.ir.blocks, d in b.information; _add(string(b.name, ".", d.name), d.structure); end
    for blk in econ.blocks
        bname = string(MEM.block_name(blk))
        hasproperty(blk, :info) && _add(bname, getproperty(blk, :info))
        hasproperty(blk, :information) && _add(bname, getproperty(blk, :information))
        if hasproperty(blk, :block)
            inner = getproperty(blk, :block)
            hasproperty(inner, :info) && _add(bname, getproperty(inner, :info))
            hasproperty(inner, :information) && _add(bname, getproperty(inner, :information))
        end
    end
    return (name = names_c, units = units_c, capacity_bits = bits_c, cost = cost_c, noise = noise_c)
end

function _ss_extract_ha_ss(obj)
    obj isa MEM.HASteadyState && return obj
    obj isa MEM.HADSGESolution && return obj.steady_state
    if obj isa MEM.MultiBlockSteadyState; for v in values(obj.block_states); v isa MEM.HASteadyState && return v; end; end
    return nothing
end

function _ss_append_opts!(kws::Vector{Pair{Symbol,Any}}, opts::Dict{String,Any}; skip::Tuple = ())
    for (k, v) in pairs(opts)
        ks = Symbol(replace(k, "-" => "_")); ks in skip && continue
        val = if ks in (:unknowns, :targets, :shocks, :observables) && v isa AbstractVector
            Symbol[Symbol(x) for x in v]
        elseif ks in (:exogenous, :params) && v isa AbstractDict
            Dict{Symbol,Float64}(Symbol(ek) => Float64(ev) for (ek, ev) in pairs(v))
        elseif ks === :mode && v isa AbstractString; Symbol(lowercase(strip(startswith(v, ":") ? v[2:end] : v)))
        else; (v isa AbstractString && startswith(v, ":") ? Symbol(v[2:end]) : v)
        end
        push!(kws, ks => val)
    end
    return kws
end

# --- Handlers ---

function _handle_structural_preset(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    params[:list] && return list_presets_table()
    nm = params[:name]
    (nm === nothing || isempty(strip(nm))) && _ss_err("usage/missing-required", "Specify --name <preset> or pass --list.", "name";
        fix_hint = "Run 'frdc structural preset --list' to enumerate all 48 presets and blocks.")
    return build_preset(strip(nm); overrides = _ss_json_dict(params[:overrides], "overrides"), info = params[:info])
end

function _handle_structural_build(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    has_dsl, has_code = params[:dsl] !== nothing && !isempty(strip(params[:dsl])), params[:code] !== nothing && !isempty(strip(params[:code]))
    has_spec, has_file = params[:spec] !== nothing, params[:spec_file] !== nothing && !isempty(strip(params[:spec_file]))
    n_src = Int(has_dsl) + Int(has_code) + Int(has_spec) + Int(has_file)
    n_src == 0 && _ss_err("usage/missing-required", "Specify one of --dsl, --code, --spec, or --spec-file.", "dsl")
    n_src > 1 && _ss_err("usage/conflicting-options", "Specify only one input source among --dsl, --code, --spec, and --spec-file.", "dsl")
    want_map = params[:target] !== nothing && !isempty(strip(params[:target]))
    has_dsl && return _ss_unwrap_dsl(load_dsl_file(params[:dsl]; ctx = ctx, return_bindings = want_map), params[:target])
    has_code && return _ss_unwrap_dsl(eval_dsl_string(params[:code]; filename = "inline.jl", return_bindings = want_map), params[:target])
    d, kind = _ss_load_json_dict(params[:spec], params[:spec_file], ctx, "spec"), params[:kind]
    kind === :observe && return build_observation_from_json(d)
    kind === :priors && return build_priors_from_json(d)
    kind === :economy && return build_economy_from_json(d)
    !haskey(d, "blocks") && !haskey(d, "variables") && (haskey(d, "obs_names") || haskey(d, "observables") || haskey(d, "cov_mode") || haskey(d, "measurement_error")) && return build_observation_from_json(d)
    !haskey(d, "equations") && !haskey(d, "blocks") && (haskey(d, "priors") || haskey(d, "marginals")) && return build_priors_from_json(d)
    return build_economy_from_json(d)
end

function _handle_structural_compile(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    econ = _ss_load_economy(params[:handle], ctx, "structural.compile"); ce = MEM.compile(econ)
    return (name = String[string(econ.name)], n_vars = Int[length(ce.original_endog)], n_endog = Int[length(ce.endog)],
            n_shocks = Int[length(ce.exog)], n_eqs = Int[sum(length(b.equations) for b in ce.lowered_ir.blocks; init = 0)],
            n_blocks = Int[length(econ.blocks)], n_params = Int[length(ce.param_values)], compiled = Bool[true])
end

function _handle_structural_steady_state(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    econ = _ss_load_economy(params[:handle], ctx, "structural.steady-state")
    if params[:overrides] !== nothing; ov = _ss_float_dict(params[:overrides], "overrides"); !isempty(ov) && (econ = MEM.update_params(econ, ov)); end
    opts = _ss_json_dict(params[:solver_opts], "solver_opts")
    kws = Pair{Symbol,Any}[:tol => params[:tol], :validate => params[:validate]]
    for k in (:algorithm, :initial_guess); params[k] !== nothing && push!(kws, k => params[k]); end
    if params[:solver] !== nothing && !isempty(strip(params[:solver]))
        slv_low = lowercase(strip(params[:solver]))
        if slv_low in _SS_RA_SS_SOLVERS; push!(kws, :solver => Symbol(slv_low))
        else; push!(kws, :solver => build_solver(slv_low, opts)); opts = Dict{String,Any}(); end
    end
    return MEM.steady_state(econ; _ss_append_opts!(kws, opts; skip = (:tol, :validate, :algorithm, :initial_guess))...)
end

function _handle_structural_solve(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    obj = load_handle(params[:handle]; ctx = ctx)
    ss_obj = params[:steady_state] === nothing ? nothing : load_handle(params[:steady_state]; ctx = ctx)
    opts = _ss_json_dict(params[:solver_opts], "solver_opts")
    slv_raw = params[:solver] === nothing ? "auto" : lowercase(replace(strip(params[:solver]), "-" => "_"))
    warns = (params[:pruning] === false && params[:order] > 1) ?
        String["MacroEconometricModels applies pruned state-space evaluation by default for higher-order perturbation solutions."] : String[]
    res = if obj isa MEM.EndogenousPricingBlock || (_ss_is_sovereign_econ(obj) && slv_raw == "auto") || !(obj isa MEM.Economy)
        kws = _ss_append_opts!(Pair{Symbol,Any}[], opts)
        isempty(kws) ? MEM.solve(obj) : MEM.solve(obj; kws...)
    elseif slv_raw == "auto" && ss_obj === nothing && params[:strategic_complementarity] === nothing && params[:horizon] === nothing && isempty(opts) && params[:order] == 1
        MEM.solve(obj)
    elseif slv_raw in _SS_LINEAR_SOLVERS || (slv_raw in ("sticky_info", "stickyinfo") && params[:order] > 1)
        kws = Pair{Symbol,Any}[:method => Symbol(slv_raw == "stickyinfo" ? "sticky_info" : slv_raw), :order => params[:order]]
        ss_obj !== nothing && push!(kws, :ss => ss_obj)
        for k in (:strategic_complementarity, :horizon); params[k] !== nothing && push!(kws, k => params[k]); end
        MEM.solve(obj; _ss_append_opts!(kws, opts)...)
    else
        slv_opts, extra = copy(opts), Dict{String,Any}()
        slv_raw == "perturbation" && !haskey(slv_opts, "order") && (slv_opts["order"] = params[:order])
        if slv_raw in ("rational_inattention", "ri")
            params[:strategic_complementarity] !== nothing && !haskey(slv_opts, "strategic_complementarity") && (slv_opts["strategic_complementarity"] = params[:strategic_complementarity])
            params[:horizon] !== nothing && !haskey(slv_opts, "horizon") && (slv_opts["horizon"] = params[:horizon])
        elseif slv_raw == "ssj"
            params[:horizon] !== nothing && !haskey(slv_opts, "T_horizon") && (slv_opts["T_horizon"] = params[:horizon])
            for k in ("observables", "exogenous", "params", "rho", "sigma"); haskey(slv_opts, k) && (extra[k] = pop!(slv_opts, k)); end
        elseif _ss_is_sovereign_econ(obj) && slv_raw == "howard_vfi"
            for k in ("mode", "damping", "init_horizon", "threaded"); haskey(slv_opts, k) && (extra[k] = pop!(slv_opts, k)); end
        end
        kws = ss_obj === nothing ? Pair{Symbol,Any}[] : Pair{Symbol,Any}[:ss => ss_obj]
        !isempty(extra) && _ss_append_opts!(kws, extra)
        MEM.solve(obj, build_solver(slv_raw, slv_opts); kws...)
    end
    return isempty(warns) ? res : HandlerResult(res; warnings = warns)
end

function _handle_structural_transition(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    obj = load_handle(params[:handle]; ctx = ctx)
    ss_obj = params[:steady_state] === nothing ? nothing : load_handle(params[:steady_state]; ctx = ctx)
    opts, n_per = _ss_json_dict(params[:solver_opts], "solver_opts"), params[:periods]
    n_per >= 1 || _ss_err("usage/invalid-type", "Parameter '--periods' must be >= 1.", "periods"; got = string(n_per))
    econ_ref = obj isa MEM.Economy ? obj : (obj isa MEM.EconomySteadyState ? obj.economy : nothing)
    has_bndry = params[:initial_state] !== nothing || params[:terminal_state] !== nothing
    sp = if econ_ref !== nothing
        (params[:shock_path] === nothing && params[:shock] === nothing && has_bndry && params[:shock_size] == 1.0) ?
            zeros(Float64, n_per, max(length(collect_economy_shocks(econ_ref)), 1)) :
            _ss_parse_shock_path(params[:shock_path], econ_ref, params[:shock], params[:shock_size], n_per)
    elseif params[:shock_path] !== nothing
        _ss_parse_shock_path(params[:shock_path], nothing, nothing, params[:shock_size], n_per)
    else
        _ss_err("usage/missing-required", "Specify --shock-path for $(nameof(typeof(obj))) transition.", "shock_path")
    end
    kws = Pair{Symbol,Any}[]
    if (obj isa MEM.Economy || obj isa MEM.EconomySteadyState) && !(sp isa AbstractDict)
        push!(kws, :n_periods => n_per)
        obj isa MEM.Economy && ss_obj !== nothing && push!(kws, :ss => ss_obj)
        for k in (:solver, :initial_state, :terminal_state, :warm_start, :homotopy); params[k] !== nothing && push!(kws, k => params[k]); end
        params[:initial_path] !== nothing && !isempty(strip(params[:initial_path])) && push!(kws, :initial_path => _ss_parse_initial_path(params[:initial_path], ctx))
    elseif obj isa MEM.Economy && ss_obj !== nothing
        push!(kws, :ss => ss_obj)
    elseif obj isa MEM.RationalInattentionProblem
        push!(kws, :n_periods => n_per)
    end
    _ss_append_opts!(kws, opts)
    return isempty(kws) ? MEM.transition(obj, sp) : MEM.transition(obj, sp; kws...)
end

function _handle_structural_simulate(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    obj = load_handle(params[:handle]; ctx = ctx)
    n_per, burn, n_paths = params[:periods], params[:burn], params[:n_paths]
    n_per >= 1 || _ss_err("usage/invalid-type", "Parameter '--periods' must be >= 1.", "periods"; got = string(n_per))
    burn >= 0 || _ss_err("usage/invalid-type", "Parameter '--burn' must be >= 0.", "burn"; got = string(burn))
    n_paths >= 1 || _ss_err("usage/invalid-type", "Parameter '--n-paths' must be >= 1.", "n_paths"; got = string(n_paths))
    is_single_path = obj isa Union{MEM.SimsKalmanSolution,MEM.MultiBlockRISolution,MEM.DynamicRISolution,MEM.BayesianDSGE,
        MEM.StickyInfoSolution,MEM.DispersedInfoSolution,MEM.GERISolution,MEM.PerturbationSolution,MEM.DSGESolution,
        MEM.ProjectionSolution,MEM.HADSGESolution,MEM.SSJEconomySolution,MEM.Economy}
    n_paths > 1 && is_single_path && _ss_err("usage/conflicting-options",
        "--n-paths > 1 is only supported for sovereign/discrete-choice Monte Carlo simulation (got $(nameof(typeof(obj)))); omit --n-paths or pass --n-paths 1.",
        "n_paths"; exit_code = 2, got = string(n_paths))
    (obj isa MEM.SimsKalmanSolution || obj isa MEM.MultiBlockRISolution) && return _ss_ri_sim_to_ts(MEM.simulate(obj, n_per; burn = burn, rng = ctx.rng))
    obj isa MEM.DynamicRISolution && return _ss_ri_sim_to_ts(MEM.simulate(obj; rng = ctx.rng))
    obj isa MEM.BayesianDSGE && return MEM.simulate(obj, n_per; rng = ctx.rng)
    if obj isa MEM.StickyInfoSolution || obj isa MEM.DispersedInfoSolution || obj isa MEM.GERISolution
        mat = Matrix{Float64}(MEM.simulate(obj, n_per; burnin = burn, levels = params[:levels], rng = ctx.rng))
        return MEM.TimeSeriesData(mat; varnames = _ss_solution_varnames(obj, size(mat, 2)))
    elseif obj isa MEM.SovereignDefaultSolution
        return _ss_sov_sim_table(MEM.simulate(obj; T_sim = n_per, burnin = burn, n_paths = n_paths, rng = ctx.rng))
    elseif obj isa MEM.PerturbationSolution || obj isa MEM.DSGESolution || obj isa MEM.ProjectionSolution || obj isa MEM.HADSGESolution || obj isa MEM.SSJEconomySolution || obj isa MEM.Economy
        raw = obj isa MEM.PerturbationSolution ? MEM.simulate(obj, n_per + burn; rng = ctx.rng, antithetic = params[:antithetic]) : MEM.simulate(obj, n_per + burn; rng = ctx.rng)
        mat = burn > 0 ? Matrix{Float64}(raw[(burn + 1):end, :]) : Matrix{Float64}(raw)
        return MEM.TimeSeriesData(mat; varnames = _ss_solution_varnames(obj, size(mat, 2)))
    end
    _ss_err("spec/unsupported-model", "structural.simulate does not support '$(nameof(typeof(obj)))'.", "handle"; exit_code = 4, got = string(nameof(typeof(obj))))
end

function _handle_structural_abcd(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    obj = load_handle(params[:handle]; ctx = ctx)
    obs_raw, act = params[:observables], params[:action]
    obs_syms = (obs_raw === nothing || isempty(obs_raw)) ? nothing : Symbol[Symbol(strip(s)) for s in obs_raw]
    is_info_sol = obj isa MEM.StickyInfoSolution || obj isa MEM.DispersedInfoSolution || obj isa MEM.GERISolution
    kws = Pair{Symbol,Any}[]
    if act === :abcd
        is_info_sol && return _ss_info_to_abcd(obj, params[:state_trunc])
        (obj isa MEM.SimsKalmanSolution || obj isa MEM.MultiBlockRISolution) && return (obs_syms === nothing ? MEM.to_abcd(obj) : MEM.to_abcd(obj; observables = obs_syms))
        obj isa MEM.EstimationProblem && return MEM.to_abcd(obj)
        for k in (:reduction, :tol); params[k] !== nothing && push!(kws, k => params[k]); end
        return obs_syms === nothing ? MEM.to_abcd(obj; kws...) : MEM.to_abcd(obj, obs_syms; kws...)
    elseif act === :invertibility
        params[:tol] !== nothing && push!(kws, :tol => params[:tol])
        is_info_sol && return MEM.check_invertibility(_ss_info_to_abcd(obj, params[:state_trunc]); kws...)
        (obj isa MEM.ABCDSystem || obj isa MEM.EstimationProblem) && return MEM.check_invertibility(obj; kws...)
        params[:reduction] !== nothing && push!(kws, :reduction => params[:reduction])
        return obs_syms === nothing ? MEM.check_invertibility(obj; kws...) : MEM.check_invertibility(obj, obs_syms; kws...)
    elseif act === :recoverability
        params[:max_lead] !== nothing && push!(kws, :max_lead => params[:max_lead])
        if obj isa MEM.ABCDSystem || is_info_sol
            obs_syms !== nothing && push!(kws, :observables => obs_syms)
            return MEM.shock_recoverability(is_info_sol ? _ss_info_to_abcd(obj, params[:state_trunc]) : obj; kws...)
        end
        obj isa MEM.Economy && return MEM.shock_recoverability(obj; kws...)
        params[:reduction] !== nothing && push!(kws, :reduction => params[:reduction])
        return obs_syms === nothing ? MEM.shock_recoverability(obj; kws...) : MEM.shock_recoverability(obj, obs_syms; kws...)
    end
    sol = obj isa MEM.Economy ? MEM.solve(obj) : obj
    sol isa MEM.DSGESolution || _ss_err("spec/wrong-handle-type", "Action 'sufficiency' requires DSGESolution or Economy, got $(nameof(typeof(sol))).", "handle"; exit_code = 4)
    return MEM.forecast_sufficiency(sol, obs_syms === nothing ? Symbol[Symbol(s) for s in _ss_solution_varnames(sol, MEM.nvars(sol))] : obs_syms; H = params[:horizon])
end

function _handle_structural_determinacy(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    obj = load_handle(params[:handle]; ctx = ctx); sol = obj isa MEM.Economy ? MEM.solve(obj) : obj
    hasmethod(MEM.is_determined, Tuple{typeof(sol)}) || _ss_err("spec/unsupported-model", "Determinacy check unsupported for '$(nameof(typeof(sol)))'.", "handle"; exit_code = 4)
    det = Bool(MEM.is_determined(sol))
    lsol = hasproperty(sol, :linear_solution) ? getproperty(sol, :linear_solution) : sol
    eu, eigs = hasproperty(lsol, :eu) ? getproperty(lsol, :eu) : nothing, hasproperty(lsol, :eigenvalues) ? getproperty(lsol, :eigenvalues) : nothing
    code = (eu isa AbstractVector && length(eu) >= 2) ? (eu[1] == 1 && eu[2] == 1 ? 1 : (eu[1] == 1 && eu[2] == 0 ? 0 : (eu[1] == 0 ? -1 : -2))) : (det ? 1 : 0)
    return (determined = Bool[det], code = Int[code], label = String[MEM.determinacy_label(code)],
        exists = Bool[eu isa AbstractVector && length(eu) >= 1 ? (eu[1] == 1) : det], unique = Bool[eu isa AbstractVector && length(eu) >= 2 ? (eu[2] == 1) : det],
        n_eigenvalues = Int[eigs isa AbstractVector ? length(eigs) : 0], max_modulus = Float64[(eigs isa AbstractVector && !isempty(eigs)) ? Float64(maximum(abs, eigs)) : NaN])
end

function _handle_structural_update_params(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    econ, pdict = _ss_load_economy(params[:handle], ctx, "structural.update-params"), _ss_float_dict(params[:overrides], "overrides")
    isempty(pdict) && _ss_err("usage/missing-required", "Parameter '--overrides' must contain at least one parameter override.", "overrides")
    return MEM.update_params(econ, pdict)
end

function _handle_structural_information(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    act = params[:action]
    if act === :attach
        (params[:handle] === nothing || params[:info] === nothing) && _ss_err("usage/missing-required", "Action 'attach' requires --handle and --info.", params[:handle] === nothing ? "handle" : "info")
        obj, info_d = load_handle(params[:handle]; ctx = ctx), _ss_json_dict(params[:info], "info")
        if obj isa MEM.Economy
            params[:block] !== nothing && !isempty(strip(params[:block])) && return MEM.with_information(obj, Symbol(strip(params[:block])) => build_info_structure(info_d))
            if !haskey(info_d, "type") && !haskey(info_d, "kind") && !isempty(info_d) && all(v -> v isa AbstractDict, values(info_d))
                return MEM.with_information(obj, Pair{Symbol,MEM.AbstractInformationStructure}[Symbol(k) => build_info_structure(_ss_json_dict(v, "info.$(k)"); pointer_prefix = "/params/info/" * _escape_json_pointer_token(string(k))) for (k, v) in pairs(info_d)]...)
            end
            info_s = build_info_structure(info_d)
            return MEM.with_information(obj, Pair{Symbol,MEM.AbstractInformationStructure}[MEM.block_name(b) => info_s for b in obj.blocks]...)
        elseif obj isa MEM.AbstractBlock || obj isa MEM.AbstractSSJBlock
            return MEM.with_information(obj, build_info_structure(info_d))
        end
        _ss_err("spec/wrong-handle-type", "Cannot attach information structure to $(nameof(typeof(obj))).", "handle"; exit_code = 4)
    elseif act === :capacity
        if params[:handle] === nothing
            params[:info] === nothing && _ss_err("usage/missing-required", "Action 'capacity' requires --handle or --info.", "handle")
            sh = build_info_structure(_ss_json_dict(params[:info], "info"))
            sh isa MEM.Shannon || _ss_err("usage/invalid-type", "Information structure must be Shannon to compute capacity bits.", "info")
            return (units = String[string(sh.units)], capacity_bits = Any[MEM.information_capacity_bits(sh)], cost = Any[sh.cost])
        end
        obj = load_handle(params[:handle]; ctx = ctx)
        obj isa MEM.Shannon && return (units = String[string(obj.units)], capacity_bits = Any[MEM.information_capacity_bits(obj)], cost = Any[obj.cost])
        if obj isa MEM.AbstractBlock
            sh_b = hasproperty(obj, :info) ? getproperty(obj, :info) : (hasproperty(obj, :information) ? getproperty(obj, :information) : nothing)
            sh_b isa MEM.Shannon && return (name = String[string(MEM.block_name(obj))], units = String[string(sh_b.units)], capacity_bits = Any[MEM.information_capacity_bits(sh_b)], cost = Any[sh_b.cost], noise = String[string(sh_b.noise)])
            _ss_err("spec/no-ri-channel", "Block '$(MEM.block_name(obj))' has no Shannon information channel.", "handle"; exit_code = 4)
        end
        obj isa MEM.SimsKalmanSolution && return (model = String["SimsKalmanSolution"], capacity_bits = Float64[Float64(obj.capacity_bits)], capacity_nats = Float64[Float64(obj.capacity_nats)], omega = Float64[Float64(obj.omega)], signal_rank = Int[Int(obj.signal_rank)])
        obj isa MEM.MultiBlockRISolution && return (block = String[string(b) for b in obj.block_names], capacity = Float64[Float64(c) for c in obj.block_capacities], total_kappa = fill(Float64(obj.total_kappa), length(obj.block_names)), units = fill(string(obj.units), length(obj.block_names)))
        if obj isa MEM.GERISolution
            ks = sort!(collect(keys(obj.block_capacities)); by = string)
            return (block = String[string(k) for k in ks], capacity_bits = Float64[Float64(obj.block_capacities[k]) for k in ks], total_capacity_bits = fill(Float64(obj.total_capacity_bits), length(ks)), total_capacity_nats = fill(Float64(obj.total_capacity_nats), length(ks)))
        end
        if obj isa MEM.Economy
            tbl = _ss_collect_shannon(obj)
            isempty(tbl.name) && _ss_err("spec/no-ri-channel", "Economy '$(obj.name)' has no Shannon information channel.", "handle"; exit_code = 4)
            return tbl
        end
        _ss_err("spec/wrong-handle-type", "Action 'capacity' does not support $(nameof(typeof(obj))).", "handle"; exit_code = 4)
    elseif act === Symbol("cg-slope") || act === Symbol("implied-cg-slope")
        params[:handle] === nothing && _ss_err("usage/missing-required", "Action '$(act)' requires --handle.", "handle")
        obj = load_handle(params[:handle]; ctx = ctx); sol = obj isa MEM.Economy ? MEM.solve(obj) : obj; blk_raw = params[:block]
        slope = if sol isa MEM.GERISolution
            MEM.implied_cg_slope(sol; channel = params[:channel], block = (blk_raw === nothing || isempty(strip(blk_raw))) ? nothing : Symbol(strip(blk_raw)), horizon = params[:horizon])
        elseif sol isa MEM.DispersedInfoSolution; MEM.implied_cg_slope(sol; channel = params[:channel])
        elseif sol isa MEM.SimsKalmanSolution; MEM.implied_cg_slope(sol; horizon = params[:horizon], weights = params[:weights])
        elseif sol isa MEM.MultiBlockRISolution; MEM.implied_cg_slope(sol; block = (blk_raw === nothing || isempty(strip(blk_raw))) ? 1 : _ss_parse_shock_id(blk_raw), horizon = params[:horizon], weights = params[:weights])
        else; params[:info] === nothing ? MEM.implied_cg_slope(sol) : MEM.implied_cg_slope(sol; info = build_info_structure(_ss_json_dict(params[:info], "info"))); end
        return (model = String[string(nameof(typeof(sol)))], horizon = Int[params[:horizon]], implied_cg_slope = Float64[Float64(slope)])
    end
    (params[:realized] === nothing || params[:forecast] === nothing) && _ss_err("usage/missing-required", "Action 'cg-test' requires --realized and --forecast.", params[:realized] === nothing ? "realized" : "forecast")
    y_vec, _ = load_vector_input(params[:realized]; ctx = ctx)
    f_now_raw, _ = load_vector_input(params[:forecast]; ctx = ctx)
    y_use, f_now, f_lag = (params[:forecast_lag] !== nothing && !isempty(strip(params[:forecast_lag]))) ?
        (y_vec, f_now_raw, first(load_vector_input(params[:forecast_lag]; ctx = ctx))) :
        (length(f_now_raw) >= 5 ? (y_vec[2:end], f_now_raw[2:end], f_now_raw[1:(end - 1)]) : _ss_err("data/insufficient-obs", "Need >= 5 observations to infer lagged forecasts.", "forecast"; exit_code = 3))
    hac_raw = lowercase(strip(params[:hac_lags]))
    hac_val = hac_raw == "auto" ? :auto : begin
        p = tryparse(Int, hac_raw)
        (p === nothing || p < 0) && _ss_err("usage/invalid-type", "Parameter '--hac-lags' must be 'auto' or integer >= 0.", "hac_lags"; got = params[:hac_lags]); p
    end
    return MEM.test_coibion_gorodnichenko(y_use, f_now, f_lag; hac_lags = hac_val)
end

function _handle_structural_ssj_jacobian(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    econ = _ss_load_economy(params[:handle], ctx, "structural.ssj-jacobian")
    unk, tgt, shk = Symbol[Symbol(strip(s)) for s in params[:unknowns]], Symbol[Symbol(strip(s)) for s in params[:targets]], Symbol[Symbol(strip(s)) for s in params[:shock_ports]]
    n_per = params[:periods]
    res = MEM.economy_ssj_jacobian(econ, n_per; unknowns = unk, targets = tgt, shocks = shk,
        exogenous = _ss_float_dict(params[:exogenous], "exogenous"), params = _ss_float_dict(params[:overrides], "overrides"), eps = params[:eps])
    ss_keys = sort!(String[string(k) for k in keys(res.steady_state)])
    u_col, s_col, imp_col = String[], String[], Float64[]
    for (ui, u) in enumerate(unk), (si, s) in enumerate(shk)
        push!(u_col, string(u)); push!(s_col, string(s)); push!(imp_col, Float64(res.G_U[(ui - 1) * n_per + 1, (si - 1) * n_per + 1]))
    end
    return [
        (name = "summary", columns = (economy = String[string(econ.name)], periods = Int[n_per], n_unknowns = Int[length(unk)], n_targets = Int[length(tgt)], n_shocks = Int[length(shk)], H_U_norm = Float64[Float64(norm(res.H_U))], G_U_norm = Float64[Float64(norm(res.G_U))])),
        (name = "steady_state", columns = (variable = ss_keys, value = Float64[Float64(res.steady_state[Symbol(k)]) for k in ss_keys])),
        (name = "impact", columns = (unknown = u_col, shock = s_col, impact = imp_col)),
    ]
end

function _handle_structural_occbin(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    econ = _ss_load_economy(params[:handle], ctx, "structural.occbin")
    ss_obj = params[:steady_state] === nothing ? nothing : load_handle(params[:steady_state]; ctx = ctx)
    alt_obj = params[:alt_handle] === nothing ? nothing : _ss_load_economy(params[:alt_handle], ctx, "structural.occbin")
    n_per, cons = params[:periods], Any[]
    if params[:constraint] !== nothing
        items = params[:constraint] isa AbstractVector ? params[:constraint] : Any[params[:constraint]]
        length(items) > 2 && _ss_err("usage/invalid-type", "OccBin supports at most 2 constraints.", "constraint")
        for it in items; push!(cons, _ss_parse_constraint(it, econ, ss_obj)); end
    end
    if params[:mode] === :irf
        isempty(cons) && _ss_err("usage/missing-required", "OccBin IRF mode requires --constraint.", "constraint")
        shk = params[:shock] === nothing ? 1 : _ss_parse_shock_id(params[:shock])
        kws = Pair{Symbol,Any}[:shock_size => params[:shock_size], :max_iter => params[:max_iter], :curb_retrench => params[:curb_retrench], :anticipated => params[:anticipated]]
        ss_obj !== nothing && push!(kws, :ss => ss_obj)
        return length(cons) == 1 ? MEM.occbin_irf(econ, cons[1], shk, n_per; kws...) : MEM.occbin_irf(econ, cons[1], cons[2], shk, n_per; kws...)
    end
    sp = _ss_parse_shock_path(params[:shock_path], econ, params[:shock], params[:shock_size], n_per)
    kws = Pair{Symbol,Any}[:n_periods => n_per, :max_iter => params[:max_iter], :curb_retrench => params[:curb_retrench], :anticipated => params[:anticipated]]
    ss_obj !== nothing && push!(kws, :ss => ss_obj)
    isempty(cons) && return MEM.occbin_solve(econ, sp; kws...)
    push!(kws, :shock_path => sp)
    length(cons) == 1 && return (alt_obj === nothing ? MEM.occbin_solve(econ, cons[1]; kws...) : MEM.occbin_solve(econ, cons[1], alt_obj; kws...))
    return MEM.occbin_solve(econ, cons[1], cons[2]; kws...)
end

function _handle_structural_ha_diagnostics(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    act = params[:action]
    if act === Symbol("matching-probs")
        f_vec, q_vec = _ss_extract_fq(params, ctx)
        res = MEM.check_matching_probabilities(f_vec, q_vec; warn = false)
        tbl = (valid = Bool[res.valid], n_f_violations = Int[res.n_f_violations], n_q_violations = Int[res.n_q_violations],
               f_min = Float64[Float64(res.f_range[1])], f_max = Float64[Float64(res.f_range[2])],
               q_min = Float64[Float64(res.q_range[1])], q_max = Float64[Float64(res.q_range[2])])
        return res.valid ? tbl : HandlerResult(tbl; warnings = String["Matching probabilities breached [0, 1] ($(res.n_f_violations) f-violations, $(res.n_q_violations) q-violations)."])
    elseif act === Symbol("winberry-atom")
        n_mom = params[:n_moments]
        n_mom >= 2 || _ss_err("usage/invalid-type", "Parameter '--n-moments' must be >= 2.", "n_moments"; got = string(n_mom))
        dist_arr, ha_grid = if params[:dist] !== nothing && params[:grid] !== nothing
            a_vec = Float64[Float64(x) for x in params[:grid]]; n_a = length(a_vec)
            n_a >= 2 || _ss_err("usage/invalid-type", "Parameter '--grid' must have >= 2 asset points.", "grid")
            dv = _ss_parse_num_arr(params[:dist], "dist")
            length(dv) % n_a == 0 || _ss_err("usage/invalid-type", "Length of '--dist' ($(length(dv))) must be divisible by '--grid' ($(n_a)).", "dist")
            (dv, MEM.HAGrid{Float64}([a_vec], [n_a], 1, length(dv) ÷ n_a, [(first(a_vec), last(a_vec))], [:assets]))
        else
            params[:handle] === nothing && _ss_err("usage/missing-required", "Action 'winberry-atom' requires --handle or both --dist and --grid.", "handle")
            obj = load_handle(params[:handle]; ctx = ctx); ha_ss = _ss_extract_ha_ss(obj)
            if ha_ss !== nothing; (ha_ss.distribution, ha_ss.grid)
            elseif hasproperty(obj, :grid) && getproperty(obj, :grid) isa MEM.HAGrid && params[:dist] !== nothing; (_ss_parse_num_arr(params[:dist], "dist"), getproperty(obj, :grid))
            else; _ss_err("spec/wrong-handle-type", "Action 'winberry-atom' requires HASteadyState/HADSGESolution/MultiBlockSteadyState handle or --dist and --grid.", "handle"; exit_code = 4); end
        end
        M_int, mass, atom = MEM.winberry_moments_with_atom(dist_arr, ha_grid; n_moments = n_mom)
        syms = vcat([:income_state, :mass, :atom], Symbol[Symbol("m$(k)") for k in 1:n_mom])
        return NamedTuple{Tuple(syms)}(Tuple(vcat(Any[collect(1:length(mass)), Float64.(mass), Float64.(atom)], Any[Float64.(M_int[:, k]) for k in 1:n_mom])))
    end
    params[:handle] === nothing && _ss_err("usage/missing-required", "Action '$(act)' requires --handle.", "handle")
    obj = load_handle(params[:handle]; ctx = ctx)
    if act === :grid
        ha_ss = _ss_extract_ha_ss(obj)
        ha_ss === nothing && _ss_err("spec/wrong-handle-type", "Action 'grid' requires HASteadyState, HADSGESolution, or MultiBlockSteadyState.", "handle"; exit_code = 4)
        return MEM.ha_grid_diagnostics(ha_ss)
    elseif act === :euler
        obj isa MEM.ProjectionSolution && return (model = String["ProjectionSolution"], n_test = Int[params[:n_test]], max_euler_error = Float64[Float64(MEM.max_euler_error(obj; n_test = params[:n_test], rng = ctx.rng))])
        ha_ss = _ss_extract_ha_ss(obj)
        ha_ss === nothing && _ss_err("spec/wrong-handle-type", "Action 'euler' requires ProjectionSolution or HASteadyState.", "handle"; exit_code = 4)
        return (model = String["HASteadyState"], max_euler_error = Float64[Float64(ha_ss.euler_error)])
    elseif act === :htm
        obj isa MEM.CTTwoAssetSolution || _ss_err("spec/wrong-handle-type", "Action 'htm' requires CTTwoAssetSolution.", "handle"; exit_code = 4)
        return MEM.hand_to_mouth(obj; b_threshold = params[:b_threshold], a_threshold = params[:a_threshold])
    elseif act === Symbol("dist-irf")
        obj isa MEM.HADSGESolution || _ss_err("spec/wrong-handle-type", "Action 'dist-irf' requires HADSGESolution.", "handle"; exit_code = 4)
        arr = MEM.distribution_irf(obj, params[:periods]; shock = _ss_parse_shock_id(params[:shock]), shock_size = params[:shock_size]); nh = size(arr, 3)
        return (horizon = collect(1:nh), l1_shift = Float64[Float64(sum(abs, @view(arr[:, :, h]))) for h in 1:nh], max_abs_shift = Float64[Float64(maximum(abs, @view(arr[:, :, h]))) for h in 1:nh])
    elseif act === Symbol("den-haan")
        t_sim = max(params[:periods], 50); burn = min(200, max(10, t_sim ÷ 10))
        obj isa MEM.KrusellSmithSolution && return MEM.test_den_haan(obj; T_sim = t_sim, burnin = burn, z_channel = params[:z_channel], rng = ctx.rng)
        obj isa MEM.HADSGESolution && return MEM.test_den_haan(obj; T_sim = t_sim, burnin = burn, rng = ctx.rng)
        _ss_err("spec/wrong-handle-type", "Action 'den-haan' requires KrusellSmithSolution or HADSGESolution.", "handle"; exit_code = 4)
    end
    d = obj isa MEM.HADSGESolution ? MEM.inequality_irf(obj, params[:periods]; shock = _ss_parse_shock_id(params[:shock]), shock_size = params[:shock_size]) : begin
        ha_ss = _ss_extract_ha_ss(obj)
        ha_ss === nothing && _ss_err("spec/wrong-handle-type", "Action 'ineq-irf' requires HADSGESolution or HASteadyState.", "handle"; exit_code = 4)
        MEM.inequality_irf(ha_ss; n_periods = params[:periods])
    end
    return (horizon = collect(1:length(d[:gini])), gini = d[:gini], p10 = d[:p10], p25 = d[:p25], p50 = d[:p50], p75 = d[:p75], p90 = d[:p90])
end

# --- Registration ---

function register_structural_solve_ops!()::Nothing
    _ss_reg!("structural.preset", _handle_structural_preset,
        "Instantiate any of the 48 structural presets and blocks (33 full models + 15 composable blocks: 40 MEM.Presets + 8 DMP/SAM blocks), or list all 48.",
        ParamSpec[
            _ss_p(:name, :string; desc = "Preset model or block name (required unless --list is passed)."),
            _ss_p(:overrides, :json; desc = "Optional JSON object of preset keyword overrides."),
            _ss_p(:info, :json; desc = "Optional JSON object specifying an information structure to attach."),
            _ss_p(:list, :bool; default = false, desc = "List all 48 structural presets and blocks (33 full models + 15 composable blocks: 40 MEM.Presets + 8 DMP/SAM blocks) with accepted kwargs."),
        ], nothing, Symbol[], ["structural", "preset", "dsge", "hank", "ri"]; accepts = false)

    _ss_reg!("structural.build", _handle_structural_build,
        "Build a structural Economy, ObservationModel, or PriorSpec from zero-eval .jl DSL or declarative JSON.",
        ParamSpec[
            _ss_p(:dsl, :path; desc = "Path to a .jl structural DSL file (@model, @block, @agent, @observe, @priors)."),
            _ss_p(:code, :string; desc = "Inline .jl structural DSL code string."),
            _ss_p(:spec, :json; desc = "Inline declarative JSON structural specification."),
            _ss_p(:spec_file, :path; desc = "Path to a JSON structural specification file."),
            _ss_p(:kind, :symbol; default = :auto, choices = _SS_BUILD_KINDS, desc = "Explicit target builder for JSON specs."),
            _ss_p(:target, :string; desc = "Optional binding name when a DSL script defines multiple objects."),
        ], nothing, Symbol[], ["structural", "dsl", "build", "economy"]; accepts = false)

    _ss_reg!("structural.compile", _handle_structural_compile,
        "Compile an Economy handle through the IR pass pipeline and return a structural summary table.",
        ParamSpec[_ss_p(:handle, :handle; required = true, desc = "Economy handle to compile.")],
        :compile, Symbol[], ["structural", "compile", "ir"]; produces = false)

    _ss_reg!("structural.steady-state", _handle_structural_steady_state,
        "Compute the deterministic or stationary steady state of a structural Economy handle.",
        ParamSpec[
            _ss_p(:handle, :handle; required = true, desc = "Economy handle."),
            _ss_p(:solver, :string; desc = "Steady-state solver symbol (native, optim, nlopt, nonlinearsolve) or HA solver name.", uk = :solver),
            _ss_p(:solver_opts, :json; desc = "Optional JSON object of solver or multi-block GE options."),
            _ss_p(:overrides, :json; desc = "Optional JSON object of parameter overrides applied prior to solving."),
            _ss_p(:tol, :float; default = 1e-10, desc = "Steady-state residual tolerance.", uk = :tol),
            _ss_p(:validate, :bool; default = true, desc = "Validate analytical steady-state residuals.", uk = :validate),
            _ss_p(:algorithm, :symbol; desc = "Optional root-finding algorithm symbol.", uk = :algorithm),
            _ss_p(:initial_guess, :array_float; desc = "Optional initial steady-state guess vector.", uk = :initial_guess),
        ], :steady_state, [:solver, :tol, :validate, :algorithm, :initial_guess], ["structural", "steady-state"])

    _ss_reg!("structural.solve", _handle_structural_solve,
        "Solve a structural Economy using perturbation (1-3), Klein, Gensys, SSJ, Reiter, KS, projection, VFI, sticky/dispersed info, GE-RI, or sovereign default.",
        ParamSpec[
            _ss_p(:handle, :handle; required = true, desc = "Economy, EconomySteadyState, EndogenousPricingBlock, or RI/OLG/CT problem handle."),
            _ss_p(:solver, :string; default = "auto", desc = "Solver name (auto, gensys, klein, blanchard_kahn, perturbation, sticky_info, dispersed_info, rational_inattention, ssj, reiter, krusell_smith, projection, vfi, howard_vfi, pfi, ri)."),
            _ss_p(:order, :int; default = 1, desc = "Perturbation order (1, 2, or 3).", uk = :order),
            _ss_p(:pruning, :bool; default = true, desc = "Pruned state-space evaluation for higher-order perturbation."),
            _ss_p(:solver_opts, :json; desc = "Optional JSON object of solver or sovereign-default options (damping, howard_steps, init_horizon, mode, threaded)."),
            _ss_p(:steady_state, :handle; desc = "Optional precomputed steady-state handle.", uk = :ss),
            _ss_p(:strategic_complementarity, :float; desc = "Optional RI strategic complementarity weight.", uk = :strategic_complementarity),
            _ss_p(:horizon, :int; desc = "Optional horizon for RI or SSJ solvers.", uk = :horizon),
        ], :solve, [:method, :order, :ss, :strategic_complementarity, :horizon], ["structural", "solve", "perturbation", "ssj"])

    _ss_reg!("structural.transition", _handle_structural_transition,
        "Compute a deterministic perfect-foresight, MIT-shock, or SSJ transition path for a structural model.",
        ParamSpec[
            _ss_p(:handle, :handle; required = true, desc = "Economy, EconomySteadyState, or RationalInattentionProblem handle."),
            _ss_p(:shock, :string; desc = "Exogenous shock name or 1-based index for a period-1 impulse."),
            _ss_p(:shock_size, :float; default = 1.0, desc = "Shock impulse size at period 1."),
            _ss_p(:shock_path, :json; desc = "Explicit JSON shock path (1D/2D array or {shock: [...]} object)."),
            _ss_p(:periods, :int; default = 40, desc = "Number of transition periods.", uk = :n_periods),
            _ss_p(:solver, :symbol; desc = "Optional nonlinear transition solver symbol.", uk = :solver),
            _ss_p(:solver_opts, :json; desc = "Optional JSON object of solver/GE options."),
            _ss_p(:steady_state, :handle; desc = "Optional precomputed steady-state handle.", uk = :ss),
            _ss_p(:initial_state, :array_float; desc = "Optional initial boundary state vector y_0.", uk = :initial_state),
            _ss_p(:terminal_state, :array_float; desc = "Optional terminal boundary state vector y_{T+1}.", uk = :terminal_state),
            _ss_p(:initial_path, :handle; desc = "Optional initial trajectory (PerfectForesightPath handle or 2D JSON array string)."),
            _ss_p(:warm_start, :symbol; choices = _SS_WARM_STARTS, desc = "Initial trajectory warm-start strategy (auto, linear, flat)."),
            _ss_p(:homotopy, :bool; desc = "Enable adaptive homotopy continuation for nonlinear perfect foresight."),
        ], :transition, [:n_periods, :solver, :ss, :initial_state, :terminal_state], ["structural", "transition", "perfect-foresight"]; plot = true)

    _ss_reg!("structural.simulate", _handle_structural_simulate,
        "Simulate stochastic time series from a solved structural model with deterministic RNG seeding.",
        ParamSpec[
            _ss_p(:handle, :handle; required = true, desc = "Solved structural model (DSGE, perturbation, sticky/dispersed/GE-RI, sovereign default) or Economy handle."),
            _ss_p(:periods, :int; default = 100, desc = "Number of simulated periods to return."),
            _ss_p(:burn, :int; default = 0, desc = "Number of initial burn-in periods to discard.", uk = :burn),
            _ss_p(:antithetic, :bool; default = false, desc = "Use antithetic shock variates on PerturbationSolution.", uk = :antithetic),
            _ss_p(:levels, :bool; default = false, desc = "Return levels rather than SS deviations on Sticky/Dispersed/GE-RI solutions.", uk = :levels),
            _ss_p(:n_paths, :int; default = 1, desc = "Number of independent simulation paths on SovereignDefaultSolution.", uk = :n_paths),
        ], :simulate, [:burn, :antithetic, :levels, :n_paths, :rng], ["structural", "simulate", "stochastic"]; plot = true)

    _ss_reg!("structural.abcd", _handle_structural_abcd,
        "Extract ABCD state-space representation and test invertibility, shock recoverability, or forecast sufficiency.",
        ParamSpec[
            _ss_p(:handle, :handle; required = true, desc = "Solved structural model (including Sticky/Dispersed/GE-RI), ABCDSystem, StateSpaceModel, Economy, or EstimationProblem handle."),
            _ss_p(:action, :symbol; default = :abcd, choices = _SS_ABCD_ACTIONS, desc = "ABCD diagnostic action."),
            _ss_p(:observables, :array_string; desc = "Observed variable names.", uk = :observables),
            _ss_p(:reduction, :symbol; desc = "Optional state-space reduction method.", uk = :reduction),
            _ss_p(:tol, :float; desc = "Optional numerical tolerance.", uk = :tol),
            _ss_p(:state_trunc, :int; desc = "Optional state-space lag truncation for StickyInfoSolution.", uk = :state_trunc),
            _ss_p(:max_lead, :int; desc = "Optional maximum lead for shock recoverability."),
            _ss_p(:horizon, :int; default = 40, desc = "Forecast horizon H for forecast sufficiency."),
        ], :to_abcd, [:observables, :reduction, :tol, :state_trunc], ["structural", "abcd", "invertibility"]; plot = true)

    _ss_reg!("structural.determinacy", _handle_structural_determinacy,
        "Check Blanchard-Kahn / Sims determinacy status and human-readable verdict label on a solved model.",
        ParamSpec[_ss_p(:handle, :handle; required = true, desc = "Solved structural model or Economy handle.")],
        :is_determined, Symbol[], ["structural", "determinacy", "blanchard-kahn"]; produces = false)

    _ss_reg!("structural.update-params", _handle_structural_update_params,
        "Update parameter values on a structural Economy handle cleanly without mutating the source handle.",
        ParamSpec[
            _ss_p(:handle, :handle; required = true, desc = "Economy handle."),
            _ss_p(:overrides, :json; required = true, desc = "JSON object mapping parameter names to new numeric values."),
        ], :update_params, Symbol[], ["structural", "parameters"])

    _ss_reg!("structural.information", _handle_structural_information,
        "Attach rational-inattention/dispersed-information structures, inspect Shannon capacity bits, or run CG tests.",
        ParamSpec[
            _ss_p(:action, :symbol; default = :attach, choices = _SS_INFO_ACTIONS, desc = "Information action (attach, capacity, cg-slope, implied-cg-slope, cg-test)."),
            _ss_p(:handle, :handle; desc = "Economy, AbstractBlock, or solved RI/Dispersed/GE-RI/DSGE handle."),
            _ss_p(:info, :json; desc = "JSON object describing an information structure (or block-keyed map)."),
            _ss_p(:block, :string; desc = "Optional block name or index for multi-block economies/solutions."),
            _ss_p(:channel, :symbol; desc = "Optional information channel symbol for GERISolution/DispersedInfoSolution CG slope."),
            _ss_p(:horizon, :int; default = 1, desc = "Forecast horizon h >= 1 for implied CG slope."),
            _ss_p(:weights, :array_float; desc = "Optional state projection weights for implied CG slope."),
            _ss_p(:realized, :handle; desc = "Realized outcome series for Coibion-Gorodnichenko regression."),
            _ss_p(:forecast, :handle; desc = "Forecast series F_t y_{t+h} for Coibion-Gorodnichenko regression."),
            _ss_p(:forecast_lag, :handle; desc = "Optional lagged forecast series F_{t-1} y_{t+h}."),
            _ss_p(:hac_lags, :string; default = "auto", desc = "Bartlett HAC bandwidth ('auto' or integer >= 0) for cg-test."),
        ], :with_information, Symbol[], ["structural", "information", "ri", "coibion-gorodnichenko"]; plot = true)

    _ss_reg!("structural.ssj-jacobian", _handle_structural_ssj_jacobian,
        "Compute sequence-space Jacobians (H_U, H_Z) and linear GE impulse operator G_U for a multi-block Economy.",
        ParamSpec[
            _ss_p(:handle, :handle; required = true, desc = "Multi-block Economy handle."),
            _ss_p(:periods, :int; default = 50, desc = "Sequence-space truncation horizon T_horizon."),
            _ss_p(:unknowns, :array_string; required = true, desc = "GE unknown input port names.", uk = :unknowns),
            _ss_p(:targets, :array_string; required = true, desc = "Market-clearing target output port names.", uk = :targets),
            _ss_p(:shock_ports, :array_string; required = true, desc = "Aggregate exogenous shock port names.", uk = :shocks),
            _ss_p(:exogenous, :json; desc = "Optional JSON dict of steady-state exogenous root values.", uk = :exogenous),
            _ss_p(:overrides, :json; desc = "Optional JSON dict of parameter overrides.", uk = :params),
            _ss_p(:eps, :float; default = 1e-5, desc = "Finite-difference step size.", uk = :eps),
        ], :economy_ssj_jacobian, [:unknowns, :targets, :shocks, :exogenous, :params, :eps], ["structural", "ssj", "jacobian", "hank"]; produces = false)

    _ss_reg!("structural.occbin", _handle_structural_occbin,
        "Solve piecewise-linear occasionally binding constraint (OccBin) transitions or IRFs.",
        ParamSpec[
            _ss_p(:handle, :handle; required = true, desc = "Baseline Economy or EconomySteadyState handle."),
            _ss_p(:mode, :symbol; default = :solve, choices = _SS_OCCBIN_MODES, desc = "OccBin mode (solve or irf)."),
            _ss_p(:constraint, :json; desc = "Constraint JSON object, expression string ('i[t] >= 0.0'), or array of up to 2 constraints."),
            _ss_p(:alt_handle, :handle; desc = "Optional alternative-regime Economy handle."),
            _ss_p(:shock, :string; desc = "Shock name or 1-based index."),
            _ss_p(:shock_size, :float; default = 1.0, desc = "Shock magnitude in standard deviations."),
            _ss_p(:shock_path, :json; desc = "Optional explicit JSON shock path (1D or 2D array)."),
            _ss_p(:periods, :int; default = 40, desc = "Simulation or IRF horizon.", uk = :n_periods),
            _ss_p(:max_iter, :int; default = 100, desc = "Maximum OccBin regime iterations.", uk = :max_iter),
            _ss_p(:anticipated, :bool; default = false, desc = "Treat multi-period shocks as anticipated at t=1 (false = GI-2015 sequential unanticipated shocks).", uk = :anticipated),
            _ss_p(:curb_retrench, :bool; default = false, desc = "Slow regime retrenchment by one period per iteration to prevent cycling.", uk = :curb_retrench),
            _ss_p(:steady_state, :handle; desc = "Optional precomputed EconomySteadyState handle.", uk = :ss),
        ], :occbin_solve, [:n_periods, :max_iter, :anticipated, :curb_retrench, :ss], ["structural", "occbin", "constraints"]; plot = true)

    _ss_reg!("structural.ha-diagnostics", _handle_structural_ha_diagnostics,
        "Run heterogeneous-agent and SAM diagnostics (grid, euler, htm, dist-irf, ineq-irf, den-haan, winberry-atom, matching-probs).",
        ParamSpec[
            _ss_p(:handle, :handle; desc = "HASteadyState, HADSGESolution, KrusellSmithSolution, MultiBlockSteadyState, ProjectionSolution, CTTwoAssetSolution, or DMP/SAM handle."),
            _ss_p(:action, :symbol; default = :grid, choices = _SS_HA_ACTIONS, desc = "HA/SAM diagnostic action."),
            _ss_p(:periods, :int; default = 20, desc = "IRF, simulation, or Den Haan horizon.", uk = :n_periods),
            _ss_p(:shock, :string; default = "1", desc = "Aggregate shock index or name.", uk = :shock),
            _ss_p(:shock_size, :float; default = 1.0, desc = "Shock size in standard deviations.", uk = :shock_size),
            _ss_p(:n_test, :int; default = 1000, desc = "Number of test points for max_euler_error."),
            _ss_p(:b_threshold, :float; desc = "Optional liquid-asset threshold for hand_to_mouth."),
            _ss_p(:a_threshold, :float; desc = "Optional illiquid-asset threshold for hand_to_mouth."),
            _ss_p(:z_channel, :symbol; choices = _SS_Z_CHANNELS, desc = "Optional aggregate shock channel for test_den_haan (tfp or effective_capital)."),
            _ss_p(:n_moments, :int; default = 3, desc = "Number of interior moments (>= 2) for winberry-atom."),
            _ss_p(:dist, :json; desc = "Optional 1D/2D JSON distribution array for winberry-atom."),
            _ss_p(:grid, :array_float; desc = "Optional 1D asset grid vector for winberry-atom."),
            _ss_p(:f_path, :array_float; desc = "Job-finding probability vector f_t for matching-probs."),
            _ss_p(:q_path, :array_float; desc = "Vacancy-filling probability vector q_t for matching-probs."),
            _ss_p(:theta_path, :array_float; desc = "Optional labor-market tightness vector theta_t = f_t / q_t for matching-probs."),
        ], :inequality_irf, [:n_periods, :shock, :shock_size], ["structural", "ha", "diagnostics", "inequality", "sam"]; produces = false, plot = true)

    return nothing
end
