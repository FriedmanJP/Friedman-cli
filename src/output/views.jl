# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

const _TableView = NamedTuple{(:name, :columns),Tuple{String,NamedTuple}}

function _to_scalar_cell(val)
    if val === nothing || val isa Missing
        return nothing
    elseif val isa Bool || val isa Integer || val isa AbstractFloat || val isa AbstractString
        return val
    elseif val isa Symbol
        return String(val)
    elseif val isa Dates.AbstractTime || val isa VersionNumber || val isa Enum
        return string(val)
    elseif val isa AbstractArray
        return string(nameof(typeof(val)), "{", eltype(val), "}(", join(size(val), "x"), ")")
    elseif val isa AbstractDict
        return string("Dict(", length(val), " entries)")
    elseif val isa Tuple
        return join([string(_to_scalar_cell(x)) for x in val], ", ")
    else
        s = try string(val) catch; string(nameof(typeof(val))) end
        return ncodeunits(s) > 160 ? (first(s, 157) * "...") : s
    end
end

function _sanitize_column_vec(vec::AbstractVector)
    T = Base.nonmissingtype(eltype(vec))
    if T <: Union{Bool,Integer,AbstractFloat,AbstractString,Dates.AbstractTime}
        return collect(vec)
    elseif T <: Symbol
        return Union{Missing,String}[(v === missing ? missing : String(v)) for v in vec]
    else
        return Any[_to_scalar_cell(v) for v in vec]
    end
end

function _sanitize_namedtuple_columns(nt::NamedTuple)::NamedTuple
    cnames = keys(nt)
    isempty(cnames) && return (;)
    vecs = Tuple(_sanitize_column_vec(getfield(nt, k)) for k in cnames)
    return NamedTuple{cnames}(vecs)
end

function _safe_getprop(obj, sym::Symbol, default = nothing)
    hasproperty(obj, sym) || return default
    return try
        getproperty(obj, sym)
    catch
        default
    end
end

function _matrix_to_long_table(
    M::AbstractMatrix,
    row_labels::Vector{String},
    col_labels::Vector{String};
    row_col::Symbol = :row,
    col_col::Symbol = :col,
    val_col::Symbol = :value,
)::NamedTuple
    nr, nc = size(M)
    r_out = Vector{String}(undef, nr * nc)
    c_out = Vector{String}(undef, nr * nc)
    v_out = Vector{Float64}(undef, nr * nc)
    idx = 0
    for j in 1:nc
        cl = j <= length(col_labels) ? col_labels[j] : "c$(j)"
        for i in 1:nr
            idx += 1
            r_out[idx] = i <= length(row_labels) ? row_labels[i] : "r$(i)"
            c_out[idx] = cl
            v_out[idx] = Float64(M[i, j])
        end
    end
    return NamedTuple{(row_col, col_col, val_col)}((r_out, c_out, v_out))
end

function _summary_kv_table(obj)::NamedTuple
    T = typeof(obj)
    fnames = fieldnames(T)
    f_col = String[]
    t_col = String[]
    v_col = Any[]
    for fn in fnames
        val = try
            getfield(obj, fn)
        catch
            nothing
        end
        push!(f_col, String(fn))
        push!(t_col, string(nameof(typeof(val))))
        push!(v_col, _to_scalar_cell(val))
    end
    return (field = f_col, type = t_col, value = v_col)
end

function _views_for_economy(obj)::Vector{_TableView}
    views = _TableView[]
    ir = _safe_getprop(obj, :ir, obj)
    blocks = _safe_getprop(obj, :blocks, ())
    ename = string(_safe_getprop(obj, :name, _safe_getprop(ir, :name, nameof(typeof(obj)))))
    compiled_flag = _safe_getprop(obj, :compiled, nothing) !== nothing || (obj isa MEM.CompiledEconomy)

    params_list = _safe_getprop(ir, :parameters, ())
    vars_list = _safe_getprop(ir, :variables, ())
    shocks_list = _safe_getprop(ir, :shocks, ())
    eqs_list = _safe_getprop(ir, :equations, ())

    push!(views, (
        name = "summary",
        columns = (
            field = ["name", "type", "compiled", "n_blocks", "n_parameters", "n_variables", "n_shocks", "n_equations"],
            value = Any[
                ename,
                string(nameof(typeof(obj))),
                compiled_flag,
                blocks isa Tuple || blocks isa AbstractVector ? length(blocks) : 0,
                params_list isa AbstractVector || params_list isa Tuple ? length(params_list) : 0,
                vars_list isa AbstractVector || vars_list isa Tuple ? length(vars_list) : 0,
                shocks_list isa AbstractVector || shocks_list isa Tuple ? length(shocks_list) : 0,
                eqs_list isa AbstractVector || eqs_list isa Tuple ? length(eqs_list) : 0,
            ],
        ),
    ))

    if (params_list isa AbstractVector || params_list isa Tuple) && !isempty(params_list)
        p_names = String[string(_safe_getprop(p, :name, p)) for p in params_list]
        p_vals = Any[_to_scalar_cell(_safe_getprop(p, :value, nothing)) for p in params_list]
        p_derived = Bool[_safe_getprop(p, :derived_expr, nothing) !== nothing for p in params_list]
        push!(views, (
            name = "parameters",
            columns = (name = p_names, value = p_vals, derived = p_derived),
        ))
    end

    if (vars_list isa AbstractVector || vars_list isa Tuple) && !isempty(vars_list)
        v_names = String[string(_safe_getprop(v, :name, v)) for v in vars_list]
        v_scale = String[string(_safe_getprop(v, :scale, :level)) for v in vars_list]
        push!(views, (
            name = "variables",
            columns = (name = v_names, scale = v_scale),
        ))
    end

    if (shocks_list isa AbstractVector || shocks_list isa Tuple) && !isempty(shocks_list)
        s_names = String[string(_safe_getprop(s, :name, s)) for s in shocks_list]
        push!(views, (
            name = "shocks",
            columns = (name = s_names,),
        ))
    end

    if (blocks isa Tuple || blocks isa AbstractVector) && !isempty(blocks)
        b_names = String[string(_safe_getprop(b, :name, _safe_getprop(_safe_getprop(b, :ir, nothing), :name, "block_$(i)"))) for (i, b) in enumerate(blocks)]
        b_types = String[string(nameof(typeof(b))) for b in blocks]
        push!(views, (
            name = "blocks",
            columns = (block = b_names, type = b_types),
        ))
    end

    return views
end

function _views_for_steady_state(obj)::Vector{_TableView}
    views = _TableView[]
    agg = _safe_getprop(obj, :aggregates, nothing)
    if agg isa AbstractDict && !isempty(agg)
        k_orig = sort!(collect(keys(agg)); by = string)
        ks = String[string(k) for k in k_orig]
        vs = Any[_to_scalar_cell(agg[k]) for k in k_orig]
        push!(views, (name = "aggregates", columns = (variable = ks, value = vs)))
    elseif agg isa NamedTuple && !isempty(agg)
        ks = String[String(k) for k in keys(agg)]
        vs = Any[_to_scalar_cell(getfield(agg, k)) for k in keys(agg)]
        push!(views, (name = "aggregates", columns = (variable = ks, value = vs)))
    end
    prices = _safe_getprop(obj, :prices, nothing)
    if prices isa AbstractDict && !isempty(prices)
        k_orig = sort!(collect(keys(prices)); by = string)
        ks = String[string(k) for k in k_orig]
        vs = Any[_to_scalar_cell(prices[k]) for k in k_orig]
        push!(views, (name = "prices", columns = (price = ks, value = vs)))
    end
    push!(views, (name = "summary", columns = _summary_kv_table(obj)))
    return views
end

function _views_for_svar_id(obj)::Vector{_TableView}
    views = _TableView[]
    vnames_raw = _safe_getprop(obj, :varnames, nothing)
    snames_raw = _safe_getprop(obj, :shock_names, nothing)
    B0 = _safe_getprop(obj, :B0, _safe_getprop(obj, :B, _safe_getprop(obj, :Q, nothing)))
    if B0 isa AbstractMatrix
        nr, nc = size(B0)
        rl = vnames_raw isa AbstractVector ? String[string(x) for x in vnames_raw] : String["v$(i)" for i in 1:nr]
        cl = snames_raw isa AbstractVector ? String[string(x) for x in snames_raw] : String["s$(j)" for j in 1:nc]
        push!(views, (
            name = "impact_matrix",
            columns = _matrix_to_long_table(B0, rl, cl; row_col = :variable, col_col = :shock, val_col = :value),
        ))
    end
    irf_arr = _safe_getprop(obj, :irf, nothing)
    if irf_arr isa AbstractArray && ndims(irf_arr) == 3
        nh, nv, ns = size(irf_arr)
        rl = vnames_raw isa AbstractVector ? String[string(x) for x in vnames_raw] : String["v$(i)" for i in 1:nv]
        cl = snames_raw isa AbstractVector ? String[string(x) for x in snames_raw] : String["s$(j)" for j in 1:ns]
        h_col = Int[]
        v_col = String[]
        s_col = String[]
        val_col = Float64[]
        for s in 1:ns, v in 1:nv, h in 1:nh
            push!(h_col, h - 1)
            push!(v_col, v <= length(rl) ? rl[v] : "v$(v)")
            push!(s_col, s <= length(cl) ? cl[s] : "s$(s)")
            push!(val_col, Float64(irf_arr[h, v, s]))
        end
        push!(views, (
            name = "irf",
            columns = (horizon = h_col, variable = v_col, shock = s_col, value = val_col),
        ))
    end
    push!(views, (name = "summary", columns = _summary_kv_table(obj)))
    return views
end

function _views_for_io_result(obj)::Vector{_TableView}
    views = _TableView[]
    sectors_raw = _safe_getprop(obj, :sectors, nothing)
    sectors = sectors_raw isa AbstractVector ? String[string(s) for s in sectors_raw] : nothing

    if sectors !== nothing && !isempty(sectors)
        n = length(sectors)
        syms = Symbol[:sector]
        vecs = Any[sectors]
        for fn in fieldnames(typeof(obj))
            fn == :sectors && continue
            val = try getfield(obj, fn) catch; nothing end
            if val isa AbstractVector && length(val) == n
                push!(syms, fn)
                push!(vecs, _sanitize_column_vec(val))
            end
        end
        if length(syms) > 1
            push!(views, (name = "sectors", columns = NamedTuple{Tuple(syms)}(Tuple(vecs))))
        end
    end

    shocks_vec = _safe_getprop(obj, :shocks, nothing)
    exact_vec = _safe_getprop(obj, :exact, nothing)
    if shocks_vec isa AbstractVector && exact_vec isa AbstractVector && length(shocks_vec) == length(exact_vec)
        hulten = _safe_getprop(obj, :hulten, fill(NaN, length(shocks_vec)))
        sec_ord = _safe_getprop(obj, :second_order, fill(NaN, length(shocks_vec)))
        push!(views, (
            name = "shock_curve",
            columns = (
                shock = Float64[Float64(x) for x in shocks_vec],
                exact = Float64[Float64(x) for x in exact_vec],
                hulten = Float64[Float64(x) for x in hulten],
                second_order = Float64[Float64(x) for x in sec_ord],
            ),
        ))
    end

    push!(views, (name = "summary", columns = _summary_kv_table(obj)))
    return views
end

function _views_for_counterfactual(obj)::Vector{_TableView}
    views = _TableView[]
    outcomes = _safe_getprop(obj, :outcomes, nothing)
    instruments = _safe_getprop(obj, :instruments, nothing)
    deltas = _safe_getprop(obj, :deltas, _safe_getprop(obj, :delta, nothing))
    if deltas isa AbstractVector
        push!(views, (
            name = "deltas",
            columns = (horizon = collect(0:(length(deltas) - 1)), delta = Float64[Float64(x) for x in deltas]),
        ))
    end
    if outcomes isa AbstractVector && !isempty(outcomes)
        out_names = String[string(x) for x in outcomes]
        inst_names = instruments isa AbstractVector ? String[string(x) for x in instruments] : String[]
        push!(views, (
            name = "targets",
            columns = (
                role = vcat(fill("outcome", length(out_names)), fill("instrument", length(inst_names))),
                name = vcat(out_names, inst_names),
            ),
        ))
    end
    push!(views, (name = "summary", columns = _summary_kv_table(obj)))
    return views
end

function _kv_view(name::String, kvs::AbstractVector{<:Pair})::_TableView
    return (name = name, columns = (field = String[string(p.first) for p in kvs], value = Any[_to_scalar_cell(p.second) for p in kvs]))
end
_kv_view(name::String, kvs::Pair...)::_TableView = _kv_view(name, Pair[kvs...])

function _metrics_view(name::String, obj, syms::Tuple{Vararg{Symbol}})::_TableView
    return (name = name, columns = (metric = String[String(s) for s in syms], value = Float64[Float64(_safe_getprop(obj, s, NaN)) for s in syms]))
end

_float_col(v, n::Int)::Vector{Float64} = Float64[(v isa AbstractVector && i <= length(v)) ? Float64(v[i]) : NaN for i in 1:n]
_arr_stat(f, x, default = NaN) = (x isa AbstractArray && !isempty(x)) ? Float64(f(x)) : default
_subrows_or_all(M::AbstractMatrix, idx) = (idx isa AbstractVector && !isempty(idx) && all(i -> 1 <= i <= size(M, 1), idx)) ? M[idx, :] : M

function _safe_str_labels(raw, n::Int, prefix::String)::Vector{String}
    base = raw isa AbstractVector ? String[string(x) for x in raw] : String[]
    return String[i <= length(base) ? base[i] : "$(prefix)$(i)" for i in 1:n]
end

function _wide_series_matrix(M::AbstractMatrix, prefix::String)::NamedTuple
    n_series, n_t = size(M)
    syms = vcat([:t], Symbol[Symbol("$(prefix)_$(i)") for i in 1:n_series])
    vecs = Any[collect(1:n_t)]
    for i in 1:n_series
        push!(vecs, Float64[Float64(M[i, t]) for t in 1:n_t])
    end
    return NamedTuple{Tuple(syms)}(Tuple(vecs))
end

function _impact_matrix_view(M::AbstractMatrix, vnames_raw, snames_raw)::_TableView
    rl = _safe_str_labels(vnames_raw, size(M, 1), "v")
    cl = _safe_str_labels(snames_raw, size(M, 2), "s")
    return (name = "impact", columns = _matrix_to_long_table(M, rl, cl; row_col = :variable, col_col = :shock, val_col = :value))
end

function _views_for_stochastic_ss(obj)::Vector{_TableView}
    vals = _safe_getprop(obj, :values, Float64[])
    det_ss, devs = _safe_getprop(obj, :deterministic_ss, Float64[]), _safe_getprop(obj, :deviations, Float64[])
    n_vars = vals isa AbstractVector ? length(vals) : 0
    views = _TableView[_kv_view("summary",
        "order" => Int(_safe_getprop(obj, :order, 0)), "method" => string(_safe_getprop(obj, :method, :unknown)),
        "converged" => Bool(_safe_getprop(obj, :converged, false)), "residual_norm" => Float64(_safe_getprop(obj, :residual_norm, NaN)),
        "n_vars" => n_vars, "max_abs_deviation" => (devs isa AbstractArray && !isempty(devs)) ? Float64(maximum(abs, devs)) : 0.0,
    )]
    if n_vars > 0
        det_col, sss_col = _float_col(det_ss, n_vars), _float_col(vals, n_vars)
        dev_col = Float64[(devs isa AbstractVector && i <= length(devs)) ? Float64(devs[i]) : (sss_col[i] - det_col[i]) for i in 1:n_vars]
        push!(views, (name = "variables", columns = (
            variable = _safe_str_labels(_safe_getprop(obj, :varnames, nothing), n_vars, "v"),
            deterministic_ss = det_col, stochastic_ss = sss_col, deviations = dev_col,
        )))
    end
    return views
end

function _views_for_asset_pricing_moments(obj)::Vector{_TableView}
    m_syms = (:rf_mean, :rf_std, :equity_return_mean, :equity_premium, :equity_std,
              :sharpe_ratio, :sdf_mean, :sdf_std, :hansen_jagannathan_bound)
    views = _TableView[_metrics_view("moments", obj, m_syms)]
    mats = _safe_getprop(obj, :maturities, Int[])
    ny, ntp = _safe_getprop(obj, :nominal_yield_curve, nothing), _safe_getprop(obj, :nominal_term_premia, nothing)
    has_ny = ny isa AbstractVector && !isempty(ny)
    if mats isa AbstractVector && !isempty(mats)
        n = length(mats)
        syms = Symbol[:maturity, :real_yield, :term_premium]
        vecs = Any[Int[Int(m) for m in mats], _float_col(_safe_getprop(obj, :real_yield_curve, Float64[]), n), _float_col(_safe_getprop(obj, :term_premia, Float64[]), n)]
        if has_ny && length(ny) == n
            push!(syms, :nominal_yield); push!(vecs, Float64[Float64(x) for x in ny])
        end
        if ntp isa AbstractVector && length(ntp) == n
            push!(syms, :nominal_term_premium); push!(vecs, Float64[Float64(x) for x in ntp])
        end
        push!(views, (name = "yield_curve", columns = NamedTuple{Tuple(syms)}(Tuple(vecs))))
    end
    push!(views, _kv_view("summary",
        "order" => Int(_safe_getprop(obj, :order, 0)), "method" => string(_safe_getprop(obj, :method, :unknown)),
        "annualization" => Int(_safe_getprop(obj, :annualization, 4)), "n_maturities" => mats isa AbstractVector ? length(mats) : 0,
        "has_nominal_curve" => has_ny,
    ))
    return views
end

function _views_for_sticky_info(obj)::Vector{_TableView}
    orig_idx, vnames_raw, snames_raw = _safe_getprop(obj, :orig_indices, Int[]), _safe_getprop(obj, :varnames, String[]), _safe_getprop(obj, :shock_names, String[])
    lams, thetas, eu = _safe_getprop(obj, :lambdas, nothing), _safe_getprop(obj, :thetas, nothing), _safe_getprop(obj, :eu, Int[])
    n_vars = (orig_idx isa AbstractVector && !isempty(orig_idx)) ? length(orig_idx) : (vnames_raw isa AbstractVector ? length(vnames_raw) : 0)
    views = _TableView[_kv_view("summary",
        "n_vars" => n_vars, "n_shocks" => snames_raw isa AbstractVector ? length(snames_raw) : 0,
        "max_lag" => Int(_safe_getprop(obj, :max_lag, 0)), "state_trunc" => Int(_safe_getprop(obj, :state_trunc, 0)),
        "n_cohorts" => lams isa AbstractDict ? length(lams) : 0,
        "determined" => eu isa AbstractVector && length(eu) >= 2 && eu[1] == 1 && eu[2] == 1,
        "eu_existence" => (eu isa AbstractVector && length(eu) >= 1) ? Int(eu[1]) : 0,
        "eu_uniqueness" => (eu isa AbstractVector && length(eu) >= 2) ? Int(eu[2]) : 0,
        "n_thetas" => thetas isa AbstractVector ? length(thetas) : 0,
    )]
    if thetas isa AbstractVector && !isempty(thetas) && thetas[1] isa AbstractMatrix
        M_imp = _subrows_or_all(thetas[1], orig_idx)
        !isempty(M_imp) && push!(views, _impact_matrix_view(M_imp, vnames_raw, snames_raw))
    end
    if lams isa AbstractDict && !isempty(lams)
        ks = sort!(collect(keys(lams)); by = string)
        l_col = Float64[Float64(lams[k]) for k in ks]
        push!(views, (name = "cohorts", columns = (
            cohort = String[string(k) for k in ks], lambda = l_col,
            mean_duration = Float64[v > 0.0 ? (1.0 / v) : Inf for v in l_col],
            implied_cg_slope = Float64[v > 0.0 ? ((1.0 - v) / v) : Inf for v in l_col],
        )))
    end
    return views
end

function _views_for_ge_info(obj)::Vector{_TableView}
    orig_idx, vnames_raw, snames_raw = _safe_getprop(obj, :orig_indices, Int[]), _safe_getprop(obj, :varnames, String[]), _safe_getprop(obj, :shock_names, String[])
    T_j, R_j, C_o, D_o = _safe_getprop(obj, :T_joint, nothing), _safe_getprop(obj, :R_joint, nothing), _safe_getprop(obj, :C_obs, nothing), _safe_getprop(obj, :D_obs, nothing)
    thetas, eu = _safe_getprop(obj, :thetas, nothing), _safe_getprop(obj, :eu, Int[])
    n_vars = (orig_idx isa AbstractVector && !isempty(orig_idx)) ? length(orig_idx) : (vnames_raw isa AbstractVector ? length(vnames_raw) : 0)
    cg_val = try Float64(MEM.implied_cg_slope(obj)) catch; NaN end
    summ = Pair{String,Any}[
        "converged" => Bool(_safe_getprop(obj, :converged, false)), "iterations" => Int(_safe_getprop(obj, :iterations, 0)),
        "residual_norm" => Float64(_safe_getprop(obj, :residual_norm, NaN)),
        "determined" => eu isa AbstractVector && length(eu) >= 2 && eu[1] == 1 && eu[2] == 1,
        "n_vars" => n_vars, "n_states" => T_j isa AbstractMatrix ? size(T_j, 1) : 0,
        "n_shocks" => snames_raw isa AbstractVector ? length(snames_raw) : (R_j isa AbstractMatrix ? size(R_j, 2) : 0),
        "n_ma_lags" => thetas isa AbstractVector ? length(thetas) : 0,
    ]
    if obj isa MEM.GERISolution
        ch_sols, blk_cap = _safe_getprop(obj, :channel_solutions, nothing), _safe_getprop(obj, :block_capacities, nothing)
        append!(summ, Pair{String,Any}[
            "total_capacity_bits" => Float64(_safe_getprop(obj, :total_capacity_bits, NaN)),
            "total_capacity_nats" => Float64(_safe_getprop(obj, :total_capacity_nats, NaN)),
            "omega_per_nat" => Float64(_safe_getprop(obj, :omega_per_nat, NaN)),
            "n_channels" => ch_sols isa AbstractDict ? length(ch_sols) : 0,
            "n_blocks" => blk_cap isa AbstractDict ? length(blk_cap) : 0, "implied_cg_slope" => cg_val,
        ])
    else
        kgains = _safe_getprop(obj, :kalman_gains, nothing)
        append!(summ, Pair{String,Any}["n_channels" => kgains isa AbstractDict ? length(kgains) : 0, "implied_cg_slope" => cg_val])
    end
    views = _TableView[_kv_view("summary", summ)]
    Y0 = if C_o isa AbstractMatrix && R_j isa AbstractMatrix && !isempty(C_o) && !isempty(R_j) && size(C_o, 2) == size(R_j, 1)
        y = _subrows_or_all(C_o, orig_idx) * R_j
        if D_o isa AbstractMatrix
            d = _subrows_or_all(D_o, orig_idx)
            size(d) == size(y) && (y = y + d)
        end
        y
    elseif thetas isa AbstractVector && !isempty(thetas) && thetas[1] isa AbstractMatrix
        _subrows_or_all(thetas[1], orig_idx)
    else
        nothing
    end
    Y0 isa AbstractMatrix && !isempty(Y0) && push!(views, _impact_matrix_view(Y0, vnames_raw, snames_raw))
    ss_entries = [(mn, mat) for (mn, mat) in (("T_joint", T_j), ("R_joint", R_j), ("C_obs", C_o), ("D_obs", D_o)) if mat isa AbstractMatrix]
    if !isempty(ss_entries)
        push!(views, (name = "state_space", columns = (
            matrix = String[p[1] for p in ss_entries], rows = Int[size(p[2], 1) for p in ss_entries], cols = Int[size(p[2], 2) for p in ss_entries],
            frobenius_norm = Float64[isempty(p[2]) ? 0.0 : Float64(norm(p[2])) for p in ss_entries],
            max_abs = Float64[isempty(p[2]) ? 0.0 : Float64(maximum(abs, p[2])) for p in ss_entries],
        )))
    end
    if obj isa MEM.GERISolution
        blk_cap = _safe_getprop(obj, :block_capacities, nothing)
        if blk_cap isa AbstractDict && !isempty(blk_cap)
            ks = sort!(collect(keys(blk_cap)); by = string)
            caps = Float64[Float64(blk_cap[k]) for k in ks]
            tot = Float64(_safe_getprop(obj, :total_capacity_bits, 0.0))
            denom = tot > 0.0 ? tot : sum(caps)
            push!(views, (name = "capacities", columns = (block = String[string(k) for k in ks], capacity_bits = caps, share = Float64[denom > 0.0 ? (c / denom) : 0.0 for c in caps])))
        end
    else
        kgains = _safe_getprop(obj, :kalman_gains, nothing)
        if kgains isa AbstractDict && !isempty(kgains)
            ks = sort!(collect(keys(kgains)); by = string)
            push!(views, (name = "channels", columns = (
                channel = String[string(k) for k in ks],
                rows = Int[kgains[k] isa AbstractMatrix ? size(kgains[k], 1) : 0 for k in ks],
                cols = Int[kgains[k] isa AbstractMatrix ? size(kgains[k], 2) : 0 for k in ks],
                gain_11 = Float64[(kgains[k] isa AbstractMatrix && !isempty(kgains[k])) ? Float64(kgains[k][1, 1]) : NaN for k in ks],
                frobenius_norm = Float64[(kgains[k] isa AbstractMatrix && !isempty(kgains[k])) ? Float64(norm(kgains[k])) : 0.0 for k in ks],
            )))
        end
    end
    return views
end

function _views_for_sovereign_default(obj)::Vector{_TableView}
    blk = _safe_getprop(obj, :block, nothing)
    b_grid, y_grid = _safe_getprop(blk, :b_grid, nothing), _safe_getprop(_safe_getprop(blk, :income, nothing), :states, nothing)
    q, dp = _safe_getprop(obj, :q, nothing), _safe_getprop(obj, :default_policy, nothing)
    dprob, sp = _safe_getprop(obj, :default_prob, nothing), _safe_getprop(obj, :spread, nothing)
    fin_sp = sp isa AbstractArray ? Float64[Float64(x) for x in sp if isfinite(x)] : Float64[]
    views = _TableView[_kv_view("summary",
        "block" => string(_safe_getprop(blk, :name, :sovereign)), "mode" => string(_safe_getprop(blk, :mode, :unknown)),
        "converged" => Bool(_safe_getprop(obj, :converged, false)), "iterations" => Int(_safe_getprop(obj, :iterations, 0)),
        "residual" => Float64(_safe_getprop(obj, :residual, NaN)),
        "n_b" => b_grid isa AbstractVector ? length(b_grid) : (q isa AbstractMatrix ? size(q, 1) : 0),
        "n_y" => y_grid isa AbstractVector ? length(y_grid) : (q isa AbstractMatrix ? size(q, 2) : 0),
        "b_min" => _arr_stat(minimum, b_grid), "b_max" => _arr_stat(maximum, b_grid),
        "y_min" => _arr_stat(minimum, y_grid), "y_max" => _arr_stat(maximum, y_grid),
        "default_fraction" => (dp isa AbstractArray && !isempty(dp)) ? Float64(count(dp)) / length(dp) : NaN,
        "mean_default_prob" => _arr_stat(mean, dprob), "q_min" => _arr_stat(minimum, q), "q_max" => _arr_stat(maximum, q),
        "mean_spread" => isempty(fin_sp) ? NaN : Float64(mean(fin_sp)),
    )]
    v_def = _safe_getprop(obj, :V_default, nothing)
    if y_grid isa AbstractVector && !isempty(y_grid) && v_def isa AbstractVector && length(v_def) == length(y_grid)
        ny = length(y_grid)
        has_dp = dp isa AbstractMatrix && size(dp, 2) == ny && size(dp, 1) > 0
        has_q = q isa AbstractMatrix && size(q, 2) == ny && size(q, 1) > 0
        push!(views, (name = "income_states", columns = (
            y_idx = collect(1:ny), income = Float64[Float64(x) for x in y_grid], V_default = Float64[Float64(x) for x in v_def],
            default_fraction = Float64[has_dp ? Float64(count(@view(dp[:, j]))) / size(dp, 1) : NaN for j in 1:ny],
            mean_q = Float64[has_q ? Float64(mean(@view(q[:, j]))) : NaN for j in 1:ny],
        )))
    end
    return views
end

function _views_for_sovereign_moments(obj)::Vector{_TableView}
    m_syms = (:default_rate_ann, :mean_spread_bps, :std_spread_bps, :mean_debt_to_gdp,
              :mean_debt_to_annual_gdp, :corr_spread_y, :corr_tby_y, :rel_std_c_y, :exclusion_share)
    return _TableView[
        _metrics_view("moments", obj, m_syms),
        _kv_view("summary", "T_sim" => Int(_safe_getprop(obj, :T_sim, 0)), "n_paths" => Int(_safe_getprop(obj, :n_paths, 0))),
    ]
end

function _views_for_debt_laffer_curve(obj)::Vector{_TableView}
    views = _TableView[]
    bg, lr = _safe_getprop(obj, :b_grid, Float64[]), _safe_getprop(obj, :laffer_region, Bool[])
    if bg isa AbstractVector && !isempty(bg)
        n = length(bg)
        push!(views, (name = "curve", columns = (
            b_grid = Float64[Float64(x) for x in bg], q_schedule = _float_col(_safe_getprop(obj, :q_schedule, Float64[]), n),
            revenue = _float_col(_safe_getprop(obj, :revenue, Float64[]), n),
            laffer_region = Bool[(lr isa AbstractVector && i <= length(lr)) ? Bool(lr[i]) : false for i in 1:n],
        )))
    end
    push!(views, _kv_view("summary",
        "y_idx" => Int(_safe_getprop(obj, :y_idx, 0)), "y_val" => Float64(_safe_getprop(obj, :y_val, NaN)),
        "peak_b" => Float64(_safe_getprop(obj, :peak_b, NaN)), "peak_revenue" => Float64(_safe_getprop(obj, :peak_revenue, NaN)),
        "n_points" => bg isa AbstractVector ? length(bg) : 0, "n_laffer_region" => lr isa AbstractVector ? count(lr) : 0,
    ))
    return views
end

function _views_for_sovereign_event_study(obj)::Vector{_TableView}
    views = _TableView[]
    hs = _safe_getprop(obj, :horizons, Int[])
    if hs isa AbstractVector && !isempty(hs)
        n = length(hs)
        push!(views, (name = "event_study", columns = (
            horizon = Int[Int(h) for h in hs], output = _float_col(_safe_getprop(obj, :output, Float64[]), n),
            consumption = _float_col(_safe_getprop(obj, :consumption, Float64[]), n),
            debt_to_gdp = _float_col(_safe_getprop(obj, :debt_to_gdp, Float64[]), n),
            spread_bps = _float_col(_safe_getprop(obj, :spread_bps, Float64[]), n),
            trade_balance_gdp = _float_col(_safe_getprop(obj, :trade_balance_gdp, Float64[]), n),
        )))
    end
    push!(views, _kv_view("summary",
        "n_events" => Int(_safe_getprop(obj, :n_events, 0)), "n_horizons" => hs isa AbstractVector ? length(hs) : 0,
        "min_horizon" => (hs isa AbstractVector && !isempty(hs)) ? Int(minimum(hs)) : nothing,
        "max_horizon" => (hs isa AbstractVector && !isempty(hs)) ? Int(maximum(hs)) : nothing,
    ))
    return views
end

function _views_for_kalman_smoother(obj)::Vector{_TableView}
    views = _TableView[]
    sm, fs, sh = _safe_getprop(obj, :smoothed_states, nothing), _safe_getprop(obj, :filtered_states, nothing), _safe_getprop(obj, :smoothed_shocks, nothing)
    (sm isa AbstractMatrix && size(sm, 1) > 0 && size(sm, 2) > 0) && push!(views, (name = "smoothed_states", columns = _wide_series_matrix(sm, "state")))
    (fs isa AbstractMatrix && size(fs, 1) > 0 && size(fs, 2) > 0) && push!(views, (name = "filtered_states", columns = _wide_series_matrix(fs, "state")))
    (sh isa AbstractMatrix && size(sh, 1) > 0 && size(sh, 2) > 0) && push!(views, (name = "smoothed_shocks", columns = _wide_series_matrix(sh, "shock")))
    push!(views, _kv_view("summary",
        "n_states" => sm isa AbstractMatrix ? size(sm, 1) : 0, "n_shocks" => sh isa AbstractMatrix ? size(sh, 1) : 0,
        "n_periods" => sm isa AbstractMatrix ? size(sm, 2) : 0, "log_likelihood" => Float64(_safe_getprop(obj, :log_likelihood, NaN)),
    ))
    return views
end

function _views_for_generic_struct(obj)::Vector{_TableView}
    views = _TableView[]
    # 1-row hypothesis test table if statistic & pvalue are present
    if hasproperty(obj, :statistic) && hasproperty(obj, :pvalue)
        stat_v = _safe_getprop(obj, :statistic, nothing)
        pval_v = _safe_getprop(obj, :pvalue, nothing)
        if stat_v isa Real && pval_v isa Real
            syms = Symbol[:test, :statistic, :pvalue]
            vals = Any[[string(nameof(typeof(obj)))], [Float64(stat_v)], [Float64(pval_v)]]
            for fn in fieldnames(typeof(obj))
                (fn == :statistic || fn == :pvalue) && continue
                fv = try getfield(obj, fn) catch; nothing end
                if fv isa Union{Real,Bool,AbstractString,Symbol}
                    push!(syms, fn)
                    push!(vals, [_to_scalar_cell(fv)])
                end
            end
            push!(views, (name = "test", columns = NamedTuple{Tuple(syms)}(Tuple(vals))))
        end
    end

    # Collect matching-length 1D numeric vectors into a "series" view if at least 2 exist
    vec_fields = Tuple{Symbol,AbstractVector}[]
    for fn in fieldnames(typeof(obj))
        fv = try getfield(obj, fn) catch; nothing end
        if fv isa AbstractVector && !isempty(fv)
            et = Base.nonmissingtype(eltype(fv))
            if et <: Union{Real,AbstractString,Symbol,Dates.AbstractTime}
                push!(vec_fields, (fn, fv))
            end
        end
    end
    if !isempty(vec_fields)
        n0 = length(vec_fields[1][2])
        matching = filter(p -> length(p[2]) == n0, vec_fields)
        if length(matching) >= 2
            syms = Symbol[p[1] for p in matching]
            cols = Tuple(_sanitize_column_vec(p[2]) for p in matching)
            push!(views, (name = "series", columns = NamedTuple{Tuple(syms)}(cols)))
        end
    end

    push!(views, (name = "summary", columns = _summary_kv_table(obj)))
    return views
end

function _is_extracted_table_vector(obj)::Bool
    obj isa AbstractVector || return false
    isempty(obj) && return false
    for el in obj
        el isa NamedTuple || return false
        ks = keys(el)
        length(ks) == 2 && :name in ks && :columns in ks || return false
        el.name isa AbstractString && el.columns isa NamedTuple || return false
    end
    return true
end

function _all_tables_for(obj)::Vector{_TableView}
    obj === nothing && return _TableView[]

    if _is_extracted_table_vector(obj)
        return _TableView[
            (name = String(el.name), columns = _sanitize_namedtuple_columns(el.columns))
            for el in obj
        ]
    end

    if obj isa NamedTuple
        isempty(obj) && return _TableView[]
        vals = values(obj)
        if all(v -> v isa AbstractVector, vals)
            n0 = length(first(vals))
            if all(v -> length(v) == n0, vals)
                return _TableView[(name = "result", columns = _sanitize_namedtuple_columns(obj))]
            end
        end
        if all(v -> v === nothing || v isa Missing || v isa Union{Number,Bool,AbstractString,Symbol,Dates.AbstractTime}, vals)
            cnames = keys(obj)
            cols = NamedTuple{cnames}(Tuple([_to_scalar_cell(getfield(obj, k))] for k in cnames))
            return _TableView[(name = "result", columns = cols)]
        end
        ks = String[String(k) for k in keys(obj)]
        vs = Any[_to_scalar_cell(getfield(obj, k)) for k in keys(obj)]
        return _TableView[(name = "result", columns = (field = ks, value = vs))]
    end

    if obj isa AbstractVector{<:NamedTuple}
        isempty(obj) && return _TableView[]
        ct = Tables.columntable(obj)
        return _TableView[(name = "result", columns = _sanitize_namedtuple_columns(ct))]
    end

    if obj isa AbstractDict
        isempty(obj) && return _TableView[]
        ks = sort!(String[string(k) for k in keys(obj)])
        # Build lookup by stringified key for deterministic ordering
        str_map = Dict{String,Any}(string(k) => v for (k, v) in pairs(obj))
        if all(k -> str_map[k] isa AbstractVector, ks)
            n0 = length(str_map[ks[1]])
            if all(k -> length(str_map[k]) == n0, ks) &&
               all(k -> all(el -> el === nothing || el isa Missing || el isa Union{Number,Bool,AbstractString,Symbol}, str_map[k]), ks)
                syms = Symbol[Symbol(k) for k in ks]
                vecs = Tuple(_sanitize_column_vec(str_map[k]) for k in ks)
                return _TableView[(name = "result", columns = NamedTuple{Tuple(syms)}(vecs))]
            end
        end
        vs = Any[_to_scalar_cell(str_map[k]) for k in ks]
        return _TableView[(name = "result", columns = (key = ks, value = vs))]
    end

    if obj isa AbstractMatrix
        nr, nc = size(obj)
        syms = vcat([:row], Symbol[Symbol("col_$(j)") for j in 1:nc])
        vecs = Any[collect(1:nr)]
        for j in 1:nc
            push!(vecs, _sanitize_column_vec(vec(obj[:, j])))
        end
        return _TableView[(name = "result", columns = NamedTuple{Tuple(syms)}(Tuple(vecs)))]
    end

    if obj isa AbstractVector{<:MEM.LPModel}
        sh_col, h_col, v_col, b_col, se_col = Int[], Int[], String[], Float64[], Float64[]
        for (si, m) in enumerate(obj)
            B_arr, se_arr, vns = _safe_getprop(m, :B, nothing), _safe_getprop(m, :se, nothing), _safe_getprop(m, :varnames, String[])
            B_arr isa AbstractMatrix || continue
            nv_b, nh_b = size(B_arr)
            has_se = se_arr isa AbstractMatrix && size(se_arr) == (nv_b, nh_b)
            for h in 1:nh_b, v in 1:nv_b
                push!(sh_col, si); push!(h_col, h - 1); push!(v_col, v <= length(vns) ? String(vns[v]) : "var_$(v)")
                push!(b_col, Float64(B_arr[v, h])); push!(se_col, has_se ? Float64(se_arr[v, h]) : NaN)
            end
        end
        isempty(sh_col) || return _TableView[(name = "lp_cholesky", columns = (shock = sh_col, horizon = h_col, variable = v_col, response = b_col, std_error = se_col))]
    end

    if obj isa AbstractVector
        return _TableView[(
            name = "result",
            columns = (index = collect(1:length(obj)), value = _sanitize_column_vec(obj)),
        )]
    end

    if obj isa Union{Number,AbstractString,Bool,Symbol,Dates.AbstractTime}
        return _TableView[(name = "result", columns = (value = [_to_scalar_cell(obj)],))]
    end

    if Tables.istable(obj)
        ct = Tables.columntable(obj)
        return _TableView[(name = "result", columns = _sanitize_namedtuple_columns(ct))]
    end

    if obj isa MEM.Economy || obj isa MEM.CompiledEconomy || obj isa MEM.EconomyIR ||
       obj isa MEM.BlockIR || obj isa MEM.AgentBlockIR
        return _views_for_economy(obj)
    elseif obj isa MEM.AbstractSteadyState
        return _views_for_steady_state(obj)
    elseif obj isa Union{MEM.AbstractNonGaussianSVAR,MEM.AriasSVARResult,MEM.UhligSVARResult,MEM.BayesianSetIdentifiedSVAR,MEM.SignIdentifiedSet,MEM.RobustBayesResult,MEM.MaxShareResult,MEM.SVECResult}
        return _views_for_svar_id(obj)
    elseif obj isa MEM.AbstractIOResult || obj isa MEM.ProductionNetwork; return _views_for_io_result(obj)
    elseif obj isa MEM.AbstractCounterfactual; return _views_for_counterfactual(obj)
    elseif obj isa MEM.StochasticSteadyState; return _views_for_stochastic_ss(obj)
    elseif obj isa MEM.AssetPricingMoments; return _views_for_asset_pricing_moments(obj)
    elseif obj isa MEM.StickyInfoSolution; return _views_for_sticky_info(obj)
    elseif obj isa MEM.GERISolution || obj isa MEM.DispersedInfoSolution; return _views_for_ge_info(obj)
    elseif obj isa MEM.SovereignDefaultSolution; return _views_for_sovereign_default(obj)
    elseif obj isa MEM.SovereignMoments; return _views_for_sovereign_moments(obj)
    elseif obj isa MEM.DebtLafferCurve; return _views_for_debt_laffer_curve(obj)
    elseif obj isa MEM.SovereignEventStudy; return _views_for_sovereign_event_study(obj)
    elseif obj isa MEM.KalmanSmootherResult; return _views_for_kalman_smoother(obj)
    end
    return _views_for_generic_struct(obj)
end

"""
    extract_tables(obj; view::Union{Nothing,String}=nothing) -> Vector{NamedTuple{(:name,:columns),Tuple{String,NamedTuple}}}

Extract one or more named columnar `NamedTuple` tables from any `MacroEconometricModels`
object, `Tables.jl` table, dictionary, matrix, vector, or scalar directly into columnar vectors. When `view` is specified, returns only the matching view or throws
`FrdcError("usage/unknown-view", ...; exit_code=2)`.
"""
function extract_tables(obj; view::Union{Nothing,AbstractString} = nothing)::Vector{_TableView}
    all_views = _all_tables_for(obj)
    view === nothing && return all_views
    v_str = strip(String(view))
    isempty(v_str) && return all_views
    matched = _TableView[v for v in all_views if v.name == v_str]
    isempty(matched) || return matched
    avail = String[v.name for v in all_views]
    throw(FrdcError("usage/unknown-view", "Unknown view '$(v_str)' for $(nameof(typeof(obj))).";
        exit_code = 2, retryable = true, field = "view",
        expected = isempty(avail) ? "none" : join(avail, ", "), got = v_str,
        fix_hint = isempty(avail) ? "This object exposes no named views." : ("Available views: " * join(avail, ", "))))
end

"""
    list_views(obj) -> Vector{String}

Return the ordered list of tabular view names available for `obj`.
"""
list_views(obj)::Vector{String} = String[v.name for v in _all_tables_for(obj)]
