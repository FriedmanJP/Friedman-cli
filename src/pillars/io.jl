# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

function _io_load_data(ref::String, ctx::ExecutionContext)
    obj = _load_source_object(ref, ctx)
    obj isa MEM.IOData && return obj
    throw(FrdcError(
        "data/wrong-kind",
        "Expected an IOData handle, got $(nameof(typeof(obj))).";
        exit_code = 3,
        field = "handle",
        expected = "IOData",
        got = string(nameof(typeof(obj))),
        fix_hint = "Build an IOData handle via io.build or load :wiot via data.example --dataset wiot.",
    ))
end

function _io_load_network(ref::String, ctx::ExecutionContext)
    obj = _load_source_object(ref, ctx)
    obj isa MEM.ProductionNetwork && return obj
    obj isa MEM.IOData && return MEM.production_network(obj)
    throw(FrdcError(
        "data/wrong-kind",
        "Expected a ProductionNetwork or IOData handle, got $(nameof(typeof(obj))).";
        exit_code = 3,
        field = "handle",
        expected = "ProductionNetwork or IOData",
        got = string(nameof(typeof(obj))),
    ))
end

function _io_matrix_table(M::AbstractMatrix, labels::Vector{String})::NamedTuple
    nr, nc = size(M)
    rnames = length(labels) == nr ? copy(labels) : String["s$(i)" for i in 1:nr]
    cnames = length(labels) == nc ? copy(labels) : String["s$(j)" for j in 1:nc]
    used = Set{String}(["sector"])
    syms = Symbol[:sector]
    vecs = Any[rnames]
    for j in 1:nc
        base = isempty(strip(cnames[j])) ? "col_$(j)" : String(strip(cnames[j]))
        nm = base in used ? "col_$(j)_$(base)" : base
        while nm in used
            nm = nm * "_"
        end
        push!(used, nm)
        push!(syms, Symbol(nm))
        push!(vecs, Float64[Float64(M[i, j]) for i in 1:nr])
    end
    return NamedTuple{Tuple(syms)}(Tuple(vecs))
end

function _io_coerce_2d(raw, field::String; row_vec::Bool = false)::Matrix{Float64}
    (raw isa AbstractVector && !isempty(raw)) || throw(FrdcError("usage/invalid-type", "Field '$(field)' must be a non-empty 1D or 2D numeric JSON array."; exit_code = 2, retryable = true, field = field))
    if !(raw[1] isa AbstractVector)
        v = Float64[_coerce_json_float(x) for x in raw]
        return row_vec ? reshape(v, 1, length(v)) : reshape(v, length(v), 1)
    end
    nr, nc = length(raw), length(raw[1])
    M = Matrix{Float64}(undef, nr, nc)
    for i in 1:nr
        length(raw[i]) == nc || throw(FrdcError("usage/invalid-type", "Ragged 2D array for '$(field)' at row $(i)."; exit_code = 2, retryable = true, field = field))
        for j in 1:nc
            M[i, j] = _coerce_json_float(raw[i][j])
        end
    end
    return M
end

function _io_load_mat_param(spec_val, path_val, ctx::ExecutionContext, field::String; row_vec::Bool = false)
    if path_val !== nothing
        trimmed = strip(String(path_val))
        if startswith(trimmed, "[")
            return _io_coerce_2d(_materialize_json(JSON3.read(trimmed)), field; row_vec = row_vec)
        end
        M, _ = load_matrix_input(trimmed; ctx = ctx)
        return M
    elseif spec_val !== nothing
        return _io_coerce_2d(spec_val, field; row_vec = row_vec)
    end
    return nothing
end

function _io_coerce_shock(raw, field::String)
    raw === nothing && return nothing
    if raw isa AbstractDict
        out = Dict{Any,Float64}()
        for (k, v) in pairs(raw)
            ks = string(k)
            ki = tryparse(Int, ks)
            out[ki === nothing ? ks : ki] = Float64(_coerce_json_float(v))
        end
        return out
    elseif raw isa AbstractVector
        return Float64[_coerce_json_float(x) for x in raw]
    end
    throw(FrdcError("usage/invalid-type", "Shock parameter '$(field)' must be a JSON array or {sector: delta} object."; exit_code = 2, retryable = true, field = field))
end

function _io_coerce_str_map(raw, field::String)::Union{Nothing,Dict{String,String}}
    raw === nothing && return nothing
    raw isa AbstractDict || throw(FrdcError("usage/invalid-type", "Mapping parameter '$(field)' must be a JSON object."; exit_code = 2, retryable = true, field = field))
    return Dict{String,String}(string(k) => string(v) for (k, v) in pairs(raw))
end

function _bf_scalar_or_vec(val, field::String)
    (val isa Real && !(val isa Bool)) && return Float64(val)
    val isa AbstractVector && return Float64[_coerce_json_float(x) for x in val]
    throw(FrdcError("usage/invalid-type", "Parameter '$(field)' must be a number or numeric JSON array."; exit_code = 2, retryable = true, field = field))
end

function _handle_io_build(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    sp = if params[:spec] === nothing
        Dict{String,Any}()
    elseif params[:spec] isa AbstractDict
        Dict{String,Any}(string(k) => v for (k, v) in pairs(params[:spec]))
    else
        throw(FrdcError("usage/invalid-type", "Parameter '--spec' must be a JSON object."; exit_code = 2, retryable = true, field = "spec"))
    end

    Z = _io_load_mat_param(get(sp, "Z", get(sp, "z", nothing)), params[:flows], ctx, "flows")
    Y = _io_load_mat_param(get(sp, "Y", get(sp, "f", get(sp, "final_demand", nothing))), params[:final_demand], ctx, "final_demand")
    (Z === nothing || Y === nothing) && throw(FrdcError("usage/missing-required", "io.build requires flows Z and final demand Y/f."; exit_code = 2, retryable = true, field = Z === nothing ? "flows" : "final_demand", schema_ref = "frdc://schema/io.build"))

    va = _io_load_mat_param(get(sp, "va", get(sp, "value_added", nothing)), params[:value_added], ctx, "value_added"; row_vec = true)
    x_raw = params[:gross_output] !== nothing ? params[:gross_output] : get(sp, "x", get(sp, "gross_output", nothing))
    xv = x_raw === nothing ? nothing : Float64[_coerce_json_float(v) for v in x_raw]

    sectors = params[:sectors] !== nothing ? params[:sectors] : (haskey(sp, "sectors") ? String[string(s) for s in sp["sectors"]] : String[])
    regions = params[:regions] !== nothing ? params[:regions] : (haskey(sp, "regions") ? String[string(r) for r in sp["regions"]] : String["total"])
    fd_cats = params[:fd_cats] !== nothing ? params[:fd_cats] : (haskey(sp, "fd_cats") ? String[string(s) for s in sp["fd_cats"]] : String[])
    va_cats = params[:va_cats] !== nothing ? params[:va_cats] : (haskey(sp, "va_cats") ? String[string(s) for s in sp["va_cats"]] : String[])
    unit = !isempty(params[:unit]) ? params[:unit] : string(get(sp, "unit", ""))
    year_v = params[:year] !== nothing ? params[:year] : (get(sp, "year", nothing) === nothing ? nothing : Int(sp["year"]))
    source = !isempty(params[:source]) ? params[:source] : string(get(sp, "source", ""))
    chk = haskey(sp, "check") ? Bool(sp["check"]) : params[:check]

    if xv !== nothing
        return MEM.IOData(Z, Y, xv; va = va, sectors = sectors, regions = regions, fd_cats = fd_cats, va_cats = va_cats, unit = unit, year = year_v, source = source, check = chk)
    elseif va !== nothing
        return MEM.IOData(Z, Y, va; sectors = sectors, regions = regions, fd_cats = fd_cats, va_cats = va_cats, unit = unit, year = year_v, source = source, check = chk)
    end
    x_auto = vec(sum(Z, dims = 2)) .+ vec(sum(Y, dims = 2))
    return MEM.IOData(Z, Y, x_auto; sectors = sectors, regions = regions, fd_cats = fd_cats, va_cats = va_cats, unit = unit, year = year_v, source = source, check = chk)
end

_handle_io_leontief(params::Dict{Symbol,Any}, ctx::ExecutionContext) = MEM.leontief(_io_load_data(params[:handle], ctx); check_productive = params[:check_productive])
_handle_io_ghosh(params::Dict{Symbol,Any}, ctx::ExecutionContext) = MEM.ghosh(_io_load_data(params[:handle], ctx); check_productive = params[:check_productive])
_handle_io_network_stats(params::Dict{Symbol,Any}, ctx::ExecutionContext) = MEM.io_network_stats(_io_load_data(params[:handle], ctx))

function _handle_io_direct_coefficients(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    io = _io_load_data(params[:handle], ctx)
    M = params[:side] === :allocation ? MEM.allocation_coefficients(io) : MEM.technical_coefficients(io)
    return _io_matrix_table(M, io.sectors)
end

function _handle_io_multipliers(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    return MEM.io_multipliers(_io_load_data(params[:handle], ctx); kind = params[:kind], closed = params[:closed])
end

function _handle_io_linkages(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    return MEM.io_linkages(_io_load_data(params[:handle], ctx); forward = params[:forward])
end

function _handle_io_key_sectors(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    io = _io_load_data(params[:handle], ctx)
    cls = MEM.key_sectors(io; forward = params[:forward])
    return (sector = copy(io.sectors), classification = String[string(c) for c in cls], is_key = Bool[c === :key for c in cls])
end

function _handle_io_hypothetical_extraction(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    io = _io_load_data(params[:handle], ctx)
    secs, reg = params[:sectors], params[:region]
    ((secs === nothing || isempty(secs)) && reg === nothing) && throw(FrdcError("usage/missing-required", "Specify --sectors or --region for io.hypothetical-extraction."; exit_code = 2, retryable = true, field = "sectors", schema_ref = "frdc://schema/io.hypothetical-extraction"))
    sec_arg = if secs === nothing || isempty(secs)
        Int[]
    else
        parsed = Union{Nothing,Int}[tryparse(Int, strip(s)) for s in secs]
        all(x -> x !== nothing, parsed) ? Int[something(x) for x in parsed] : secs
    end
    return MEM.hypothetical_extraction(io, sec_arg; mode = params[:mode], share = params[:share], region = reg, check_productive = params[:check_productive])
end

function _handle_io_sda(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    io0 = _io_load_data(params[:base], ctx)
    io1 = _io_load_data(params[:compare], ctx)
    facs = params[:factors] === nothing ? nothing : Symbol[Symbol(strip(f)) for f in params[:factors]]
    on_str = String(strip(params[:on]))
    return MEM.sda(io0, io1; method = params[:method], factors = facs, on = on_str == "output" ? :output : on_str)
end

function _handle_io_impact(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    io = _io_load_data(params[:handle], ctx)
    dy = _io_coerce_shock(params[:shock], "shock")
    fix_raw = params[:fix]
    fix_dict = if fix_raw === nothing
        Dict{Any,Float64}()
    elseif fix_raw isa AbstractDict
        _io_coerce_shock(fix_raw, "fix")
    else
        throw(FrdcError("usage/invalid-type", "Parameter '--fix' must be a JSON object mapping sector to exogenous output."; exit_code = 2, retryable = true, field = "fix"))
    end
    kstr = String(strip(params[:kind]))
    karg = kstr in ("output", "va", "income", "employment") ? Symbol(kstr) : kstr
    return MEM.io_impact(io, dy; kind = karg, closed = params[:closed], fix = fix_dict, check_productive = params[:check_productive])
end

function _handle_io_price_model(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    io = _io_load_data(params[:handle], ctx)
    return MEM.io_price_model(io; dva = _io_coerce_shock(params[:dva], "dva"), dtax = _io_coerce_shock(params[:dtax], "dtax"), mode = params[:mode], check_productive = params[:check_productive])
end

function _handle_io_footprint(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    return MEM.io_footprint(_io_load_data(params[:handle], ctx), String(strip(params[:extension])); by = params[:by])
end

function _handle_io_balance(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    return MEM.io_balance(_io_load_data(params[:handle], ctx); method = params[:method], tol = params[:tol], max_iter = params[:max_iter])
end

function _handle_io_aggregate(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    io = _io_load_data(params[:handle], ctx)
    return MEM.io_aggregate(io; region_map = _io_coerce_str_map(params[:region_map], "region_map"), sector_map = _io_coerce_str_map(params[:sector_map], "sector_map"))
end

function _handle_io_export_decomp(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    io = _io_load_data(params[:handle], ctx)
    return params[:region] === nothing ? MEM.export_decomposition(io) : MEM.export_decomposition(io, params[:region])
end

function _handle_io_vertical_spec(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    io = _io_load_data(params[:handle], ctx)
    return params[:region] === nothing ? MEM.vertical_specialization(io) : MEM.vertical_specialization(io, params[:region])
end

function _handle_io_bf_network(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    return MEM.production_network(
        _io_load_data(params[:handle], ctx);
        theta = _bf_scalar_or_vec(params[:theta], "theta"),
        sigma = params[:sigma],
        epsilon = _bf_scalar_or_vec(params[:epsilon], "epsilon"),
        eta = _bf_scalar_or_vec(params[:eta], "eta"),
        nests = params[:nests],
        factors = Symbol(params[:factors]),
        mu = _bf_scalar_or_vec(params[:mu], "mu"),
        check = params[:check],
    )
end

function _handle_io_bf_domar(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    obj = _load_source_object(params[:handle], ctx)
    if obj isa MEM.IOData
        return (sector = copy(obj.sectors), domar = Float64[Float64(x) for x in MEM.domar_weights(obj)])
    elseif obj isa MEM.ProductionNetwork
        return (
            sector = copy(obj.io.sectors),
            cost_domar = Float64[Float64(x) for x in MEM.cost_based_domar(obj)],
            revenue_domar = Float64[Float64(x) for x in MEM.revenue_based_domar(obj)],
        )
    end
    throw(FrdcError("data/wrong-kind", "io.bf.domar requires an IOData or ProductionNetwork handle, got $(nameof(typeof(obj)))."; exit_code = 3, field = "handle", expected = "IOData or ProductionNetwork", got = string(nameof(typeof(obj)))))
end

function _handle_io_bf_equilibrium(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    return MEM.bf_equilibrium(
        _io_load_network(params[:handle], ctx);
        dlogA = params[:dlog_a],
        dlogL = params[:dlog_l],
        dlogmu = params[:dlog_mu],
        method = params[:method],
        tol = params[:tol],
        max_iter = params[:max_iter],
        damping = params[:damping],
    )
end

function _handle_io_bf_shock(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    pn = _io_load_network(params[:handle], ctx)
    s_raw = String(strip(params[:sector]))
    si = tryparse(Int, s_raw)
    rb = params[:range]
    (length(rb) == 2 && rb[1] < rb[2]) || throw(FrdcError("usage/invalid-choice", "Parameter '--range' must have two increasing endpoints [lo, hi]."; exit_code = 2, retryable = true, field = "range", got = string(rb)))
    return MEM.bf_shock_curve(pn, si === nothing ? s_raw : si; range = (rb[1], rb[2]), n_points = params[:n_points])
end

function _handle_io_bf_hulten(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    return MEM.baqaee_farhi(_io_load_network(params[:handle], ctx); hessian = params[:hessian], elasticities = params[:elasticities])
end

function _handle_io_bf_misallocation(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    return MEM.bf_misallocation(_io_load_network(params[:handle], ctx); point = params[:point], hessian = params[:hessian])
end

function _handle_io_bf_wedge_decomp(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    return MEM.bf_wedge_decomp(_io_load_network(params[:handle], ctx); dlogA = params[:dlog_a], dlogL = params[:dlog_l], dlogmu = params[:dlog_mu])
end

"""
    register_io_ops!()

Register classical Input-Output, MRIO, environmental footprint, and Baqaee-Farhi
production-network operations under the `:io` pillar.
"""
function register_io_ops!()::Nothing
    io_h = ParamSpec(:handle; type = :handle, required = true, description = "IOData handle or :wiot.")
    pn_h = ParamSpec(:handle; type = :handle, required = true, description = "ProductionNetwork (or IOData) handle.")
    chk_prod = ParamSpec(:check_productive; type = :bool, default = true, description = "Validate Hawkins-Simon productivity (spectral radius < 1) before inverting.", upstream_kwarg = :check_productive)

    register_op!(OpSpec(
        "io.build", _handle_io_build;
        pillar = :io,
        summary = "Construct a balanced IOData handle from intermediate flows Z, final demand Y, and value added or gross output.",
        params = [
            ParamSpec(:flows; type = :path, default = nothing, description = "n x n intermediate-flow matrix Z (inline JSON, file, or handle)."),
            ParamSpec(:final_demand; type = :path, default = nothing, description = "n x n_fd final-demand matrix Y or length-n vector f."),
            ParamSpec(:value_added; type = :path, default = nothing, description = "n_va x n value-added matrix or length-n vector.", upstream_kwarg = :va),
            ParamSpec(:gross_output; type = :array_float, default = nothing, description = "Optional length-n gross-output vector x."),
            ParamSpec(:spec; type = :json, default = nothing, description = "Optional JSON object carrying Z, Y/f, va/x, sectors, regions, unit, year, source."),
            ParamSpec(:sectors; type = :array_string, default = nothing, description = "Sector names.", upstream_kwarg = :sectors),
            ParamSpec(:regions; type = :array_string, default = nothing, description = "Region names for single-region or MRIO tables.", upstream_kwarg = :regions),
            ParamSpec(:fd_cats; type = :array_string, default = nothing, description = "Final-demand category labels.", upstream_kwarg = :fd_cats),
            ParamSpec(:va_cats; type = :array_string, default = nothing, description = "Value-added category labels.", upstream_kwarg = :va_cats),
            ParamSpec(:unit; type = :string, default = "", description = "Monetary or physical unit label.", upstream_kwarg = :unit),
            ParamSpec(:year; type = :int, default = nothing, description = "Reference calendar year.", upstream_kwarg = :year),
            ParamSpec(:source; type = :string, default = "", description = "Source identifier.", upstream_kwarg = :source),
            ParamSpec(:check; type = :bool, default = true, description = "Validate row and column accounting balance identities.", upstream_kwarg = :check),
        ],
        upstream_fn = :IOData, upstream_kwargs = [:va, :sectors, :regions, :fd_cats, :va_cats, :unit, :year, :source, :check],
        produces_handle = true, supports_plot = true, tags = ["io", "build", "iodata", "input-output"],
    ))

    register_op!(OpSpec(
        "io.leontief", _handle_io_leontief;
        pillar = :io, summary = "Compute demand-driven Leontief technical coefficients A and inverse L = (I - A)^(-1).",
        params = [io_h, chk_prod], upstream_fn = :leontief, upstream_kwargs = [:check_productive],
        accepts_handle = true, produces_handle = true, supports_plot = true, tags = ["io", "leontief", "inverse", "demand"],
    ))

    register_op!(OpSpec(
        "io.ghosh", _handle_io_ghosh;
        pillar = :io, summary = "Compute supply-driven Ghosh allocation coefficients B and inverse G = (I - B)^(-1).",
        params = [io_h, chk_prod], upstream_fn = :ghosh, upstream_kwargs = [:check_productive],
        accepts_handle = true, produces_handle = true, supports_plot = true, tags = ["io", "ghosh", "inverse", "supply"],
    ))

    register_op!(OpSpec(
        "io.direct-coefficients", _handle_io_direct_coefficients;
        pillar = :io, summary = "Extract direct technical coefficients A = Z x_hat^(-1) or allocation coefficients B = x_hat^(-1) Z.",
        params = [
            io_h,
            ParamSpec(:side; type = :symbol, default = :technical, choices = ["technical", "allocation"], description = "Coefficient matrix orientation."),
        ],
        upstream_fn = :technical_coefficients, upstream_kwargs = Symbol[],
        accepts_handle = true, tags = ["io", "coefficients", "technical", "allocation"],
    ))

    register_op!(OpSpec(
        "io.multipliers", _handle_io_multipliers;
        pillar = :io, summary = "Compute Type I (open) or Type II (household-closed) output, income, or employment multipliers.",
        params = [
            io_h,
            ParamSpec(:kind; type = :symbol, default = :output, choices = ["output", "income", "employment"], description = "Multiplier quantity.", upstream_kwarg = :kind),
            ParamSpec(:closed; type = :bool, default = false, description = "Close model with respect to households (Type II).", upstream_kwarg = :closed),
        ],
        upstream_fn = :io_multipliers, upstream_kwargs = [:kind, :closed],
        accepts_handle = true, produces_handle = true, supports_plot = true, tags = ["io", "multipliers", "output", "income", "employment"],
    ))

    register_op!(OpSpec(
        "io.linkages", _handle_io_linkages;
        pillar = :io, summary = "Compute backward/forward linkages, Rasmussen dispersion indices (Ui, Uj), and sector classifications.",
        params = [
            io_h,
            ParamSpec(:forward; type = :symbol, default = :ghosh, choices = ["ghosh", "leontief"], description = "Forward linkage definition.", upstream_kwarg = :forward),
        ],
        upstream_fn = :io_linkages, upstream_kwargs = [:forward],
        accepts_handle = true, produces_handle = true, supports_plot = true, tags = ["io", "linkages", "rasmussen", "backward", "forward"],
    ))

    register_op!(OpSpec(
        "io.key-sectors", _handle_io_key_sectors;
        pillar = :io, summary = "Classify sectors into Rasmussen linkage quadrants (key, backward, forward, weak).",
        params = [
            io_h,
            ParamSpec(:forward; type = :symbol, default = :ghosh, choices = ["ghosh", "leontief"], description = "Forward linkage basis: ghosh or leontief.", upstream_kwarg = :forward),
        ], upstream_fn = :key_sectors, upstream_kwargs = [:forward],
        accepts_handle = true, tags = ["io", "key-sectors", "linkages", "classification"],
    ))

    register_op!(OpSpec(
        "io.hypothetical-extraction", _handle_io_hypothetical_extraction;
        pillar = :io, summary = "Measure output loss from complete, backward, forward, or partial hypothetical sector/region extraction.",
        params = [
            io_h,
            ParamSpec(:sectors; type = :array_string, default = nothing, description = "Sector names or 1-based indices to extract."),
            ParamSpec(:mode; type = :symbol, default = :complete, choices = ["complete", "backward", "forward", "partial"], description = "Dietzenbacher-Lahr extraction mode.", upstream_kwarg = :mode),
            ParamSpec(:share; type = :float, default = 1.0, description = "Extraction intensity in (0, 1].", upstream_kwarg = :share),
            ParamSpec(:region; type = :string, default = nothing, description = "Optional MRIO region name to extract as a whole block.", upstream_kwarg = :region),
            chk_prod,
        ],
        upstream_fn = :hypothetical_extraction, upstream_kwargs = [:mode, :share, :region, :check_productive],
        accepts_handle = true, produces_handle = true, supports_plot = true, tags = ["io", "hypothetical-extraction", "extraction", "loss"],
    ))

    register_op!(OpSpec(
        "io.sda", _handle_io_sda;
        pillar = :io, summary = "Perform two-polar additive or multiplicative Structural Decomposition Analysis between two IOData periods.",
        params = [
            ParamSpec(:base; type = :handle, required = true, description = "Base-period IOData handle."),
            ParamSpec(:compare; type = :handle, required = true, description = "Comparison-period IOData handle."),
            ParamSpec(:method; type = :symbol, default = :additive, choices = ["additive", "multiplicative"], description = "Decomposition method.", upstream_kwarg = :method),
            ParamSpec(:factors; type = :array_string, default = nothing, description = "Ordered determinant list (technology, final_demand, fd_level, fd_mix, fd_destination, intensity).", upstream_kwarg = :factors),
            ParamSpec(:on; type = :string, default = "output", description = "Target indicator ('output' or satellite extension name).", upstream_kwarg = :on),
        ],
        upstream_fn = :sda, upstream_kwargs = [:method, :factors, :on],
        accepts_handle = true, produces_handle = true, supports_plot = true, tags = ["io", "sda", "decomposition", "structural"],
    ))

    register_op!(OpSpec(
        "io.impact", _handle_io_impact;
        pillar = :io, summary = "Compute open, household-closed, or mixed-model production/VA/employment impacts of a final-demand shock.",
        params = [
            io_h,
            ParamSpec(:shock; type = :json, required = true, description = "Final-demand change dy as length-n JSON array or {sector: delta} object."),
            ParamSpec(:kind; type = :string, default = "output", description = "Impacted quantity (output, va, income, employment, or extension name).", upstream_kwarg = :kind),
            ParamSpec(:closed; type = :bool, default = false, description = "Use household-closed inverse.", upstream_kwarg = :closed),
            ParamSpec(:fix; type = :json, default = nothing, description = "Optional {sector: x_bar} map of exogenous outputs for mixed model.", upstream_kwarg = :fix),
            chk_prod,
        ],
        upstream_fn = :io_impact, upstream_kwargs = [:kind, :closed, :fix, :check_productive],
        accepts_handle = true, produces_handle = true, supports_plot = true, tags = ["io", "impact", "scenario", "demand"],
    ))

    register_op!(OpSpec(
        "io.price-model", _handle_io_price_model;
        pillar = :io, summary = "Compute sectoral price pass-through from primary value-added or production-tax cost shocks.",
        params = [
            io_h,
            ParamSpec(:dva; type = :json, default = nothing, description = "Value-added coefficient shock (JSON array or {sector: delta}).", upstream_kwarg = :dva),
            ParamSpec(:dtax; type = :json, default = nothing, description = "Production-tax wedge shock (JSON array or {sector: delta}).", upstream_kwarg = :dtax),
            ParamSpec(:mode; type = :symbol, default = :leontief, choices = ["leontief", "ghosh"], description = "Cost-push dual model.", upstream_kwarg = :mode),
            chk_prod,
        ],
        upstream_fn = :io_price_model, upstream_kwargs = [:dva, :dtax, :mode, :check_productive],
        accepts_handle = true, produces_handle = true, supports_plot = true, tags = ["io", "price", "cost-push", "dual"],
    ))

    register_op!(OpSpec(
        "io.footprint", _handle_io_footprint;
        pillar = :io, summary = "Compute consumption-based environmental or satellite footprints by sector or by MRIO region.",
        params = [
            io_h,
            ParamSpec(:extension; type = :string, required = true, description = "Attached satellite extension name (e.g. CO2, employment)."),
            ParamSpec(:by; type = :symbol, default = :sector, choices = ["sector", "region"], description = "Aggregation dimension.", upstream_kwarg = :by),
        ],
        upstream_fn = :io_footprint, upstream_kwargs = [:by],
        accepts_handle = true, produces_handle = true, supports_plot = true, tags = ["io", "footprint", "environmental", "satellite", "mrio"],
    ))

    register_op!(OpSpec(
        "io.balance", _handle_io_balance;
        pillar = :io, summary = "Rebalance intermediate flows in an IOData table via RAS or sign-preserving GRAS.",
        params = [
            io_h,
            ParamSpec(:method; type = :symbol, default = :ras, choices = ["ras", "gras"], description = "Biproportional balancing method.", upstream_kwarg = :method),
            ParamSpec(:tol; type = :float, default = 1.0e-10, description = "Convergence tolerance.", upstream_kwarg = :tol),
            ParamSpec(:max_iter; type = :int, default = 1000, description = "Maximum iterations.", upstream_kwarg = :max_iter),
        ],
        upstream_fn = :io_balance, upstream_kwargs = [:method, :tol, :max_iter],
        accepts_handle = true, produces_handle = true, supports_plot = true, tags = ["io", "balance", "ras", "gras"],
    ))

    register_op!(OpSpec(
        "io.aggregate", _handle_io_aggregate;
        pillar = :io, summary = "Aggregate an IOData or MRIO table across regions and/or sector types.",
        params = [
            io_h,
            ParamSpec(:region_map; type = :json, default = nothing, description = "JSON object mapping old region names to new region names.", upstream_kwarg = :region_map),
            ParamSpec(:sector_map; type = :json, default = nothing, description = "JSON object mapping old sector names to new sector names.", upstream_kwarg = :sector_map),
        ],
        upstream_fn = :io_aggregate, upstream_kwargs = [:region_map, :sector_map],
        accepts_handle = true, produces_handle = true, supports_plot = true, tags = ["io", "aggregate", "mrio"],
    ))

    register_op!(OpSpec(
        "io.network-stats", _handle_io_network_stats;
        pillar = :io, summary = "Compute Domar weights, Herfindahl concentration, APL, degree structure, and upstreamness/downstreamness.",
        params = [io_h], upstream_fn = :io_network_stats, upstream_kwargs = Symbol[],
        accepts_handle = true, produces_handle = true, supports_plot = true, tags = ["io", "network", "domar", "upstreamness", "apl"],
    ))

    register_op!(OpSpec(
        "io.export-decomp", _handle_io_export_decomp;
        pillar = :io, summary = "Compute Koopman-Wang-Wei (2014) value-added export decomposition (DVA, RDV, FVA, PDC, VAX) for an MRIO region.",
        params = [io_h, ParamSpec(:region; type = :string, default = nothing, description = "Target region name (optional for single-region tables).")],
        upstream_fn = :export_decomposition, upstream_kwargs = Symbol[],
        accepts_handle = true, produces_handle = true, supports_plot = true, tags = ["io", "mrio", "kww", "trade", "export-decomposition"],
    ))

    register_op!(OpSpec(
        "io.vertical-spec", _handle_io_vertical_spec;
        pillar = :io, summary = "Compute Hummels-Ishii-Yi / KWW vertical specialization (VS, VS1, domestic content) for an MRIO region.",
        params = [io_h, ParamSpec(:region; type = :string, default = nothing, description = "Target region name (optional for single-region tables).")],
        upstream_fn = :vertical_specialization, upstream_kwargs = Symbol[],
        accepts_handle = true, produces_handle = true, supports_plot = true, tags = ["io", "mrio", "trade", "vertical-specialization"],
    ))

    register_op!(OpSpec(
        "io.bf.network", _handle_io_bf_network;
        pillar = :io, summary = "Calibrate a Baqaee-Farhi nested-CES ProductionNetwork from an IOData table.",
        params = [
            io_h,
            ParamSpec(:theta; type = :json, default = 1.0, description = "Intermediate-input elasticity (scalar or length-n array).", upstream_kwarg = :theta),
            ParamSpec(:sigma; type = :float, default = 1.0, description = "Household consumption elasticity across goods.", upstream_kwarg = :sigma),
            ParamSpec(:epsilon; type = :json, default = 1.0, description = "Outer VA-vs-intermediate elasticity (nests=two).", upstream_kwarg = :epsilon),
            ParamSpec(:eta; type = :json, default = 1.0, description = "Across-factor elasticity inside VA bundle (nests=two).", upstream_kwarg = :eta),
            ParamSpec(:nests; type = :symbol, default = :single, choices = ["single", "two"], description = "CES nesting structure.", upstream_kwarg = :nests),
            ParamSpec(:factors; type = :string, default = "single", choices = ["single", "va_cats"], description = "Primary factor aggregation.", upstream_kwarg = :factors),
            ParamSpec(:mu; type = :json, default = 1.0, description = "Sectoral markups/wedges >= 1 (scalar or length-n array).", upstream_kwarg = :mu),
            ParamSpec(:check; type = :bool, default = true, description = "Validate nonnegative cost-share clipping tolerance.", upstream_kwarg = :check),
        ],
        upstream_fn = :production_network, upstream_kwargs = [:theta, :sigma, :epsilon, :eta, :nests, :factors, :mu, :check],
        accepts_handle = true, produces_handle = true, supports_plot = true, tags = ["io", "baqaee-farhi", "network", "ces", "production-network"],
    ))

    register_op!(OpSpec(
        "io.bf.domar", _handle_io_bf_domar;
        pillar = :io, summary = "Compute Hulten/Domar weights on IOData or cost-based and revenue-based Domar weights on a ProductionNetwork.",
        params = [ParamSpec(:handle; type = :handle, required = true, description = "IOData or ProductionNetwork handle.")],
        upstream_fn = :domar_weights, upstream_kwargs = Symbol[],
        accepts_handle = true, tags = ["io", "baqaee-farhi", "domar", "hulten"],
    ))

    register_op!(OpSpec(
        "io.bf.equilibrium", _handle_io_bf_equilibrium;
        pillar = :io, summary = "Solve exact nonlinear nested-CES Baqaee-Farhi general equilibrium under productivity, factor, or markup shocks.",
        params = [
            pn_h,
            ParamSpec(:dlog_a; type = :array_float, default = nothing, description = "Length-n log productivity shocks dlogA.", upstream_kwarg = :dlogA),
            ParamSpec(:dlog_l; type = :array_float, default = nothing, description = "Length-F log factor-supply shocks dlogL.", upstream_kwarg = :dlogL),
            ParamSpec(:dlog_mu; type = :array_float, default = nothing, description = "Length-n log markup/wedge shocks dlogmu.", upstream_kwarg = :dlogmu),
            ParamSpec(:method; type = :symbol, default = :newton, choices = ["newton", "fixedpoint"], description = "Inner unit-cost fixed-point solver.", upstream_kwarg = :method),
            ParamSpec(:tol; type = :float, default = 1.0e-10, description = "Equilibrium residual convergence tolerance.", upstream_kwarg = :tol),
            ParamSpec(:max_iter; type = :int, default = 500, description = "Maximum equilibrium solver iterations.", upstream_kwarg = :max_iter),
            ParamSpec(:damping; type = :float, default = 0.5, description = "Step damping factor in (0, 1].", upstream_kwarg = :damping),
        ],
        upstream_fn = :bf_equilibrium, upstream_kwargs = [:dlogA, :dlogL, :dlogmu, :method, :tol, :max_iter, :damping],
        accepts_handle = true, produces_handle = true, supports_plot = true, tags = ["io", "baqaee-farhi", "equilibrium", "nonlinear", "ces"],
    ))

    register_op!(OpSpec(
        "io.bf.shock", _handle_io_bf_shock;
        pillar = :io, summary = "Sweep a sectoral productivity shock grid comparing exact nonlinear dlogY, Hulten first-order, and second-order Taylor.",
        params = [
            pn_h,
            ParamSpec(:sector; type = :string, required = true, description = "Target sector name or 1-based index."),
            ParamSpec(:range; type = :array_float, default = [-0.5, 0.5], description = "Two-element shock interval [lo, hi].", upstream_kwarg = :range),
            ParamSpec(:n_points; type = :int, default = 41, description = "Number of grid points (>= 2).", upstream_kwarg = :n_points),
        ],
        upstream_fn = :bf_shock_curve, upstream_kwargs = [:range, :n_points],
        accepts_handle = true, produces_handle = true, supports_plot = true, tags = ["io", "baqaee-farhi", "shock", "hulten", "nonlinear"],
    ))

    register_op!(OpSpec(
        "io.bf.hulten", _handle_io_bf_hulten;
        pillar = :io, summary = "Compute Baqaee-Farhi (2019) Hulten first-order weights, second-order macro Hessian, and price/Domar elasticities.",
        params = [
            pn_h,
            ParamSpec(:hessian; type = :symbol, default = :auto, choices = ["auto", "full", "none"], description = "Second-order Hessian assembly policy.", upstream_kwarg = :hessian),
            ParamSpec(:elasticities; type = :bool, default = true, description = "Attach factor-price, goods-price, and Domar incidence elasticities.", upstream_kwarg = :elasticities),
        ],
        upstream_fn = :baqaee_farhi, upstream_kwargs = [:hessian, :elasticities],
        accepts_handle = true, produces_handle = true, supports_plot = true, tags = ["io", "baqaee-farhi", "hulten", "hessian", "elasticities"],
    ))

    register_op!(OpSpec(
        "io.bf.misallocation", _handle_io_bf_misallocation;
        pillar = :io, summary = "Compute Baqaee-Farhi (2020) Proposition 5 Harberger distance to frontier and markup Hessian.",
        params = [
            pn_h,
            ParamSpec(:point; type = :symbol, default = :efficient, choices = ["efficient", "observed"], description = "Evaluation point for markup curvature.", upstream_kwarg = :point),
            ParamSpec(:hessian; type = :symbol, default = :auto, choices = ["auto", "full", "none"], description = "Markup Hessian assembly policy.", upstream_kwarg = :hessian),
        ],
        upstream_fn = :bf_misallocation, upstream_kwargs = [:point, :hessian],
        accepts_handle = true, produces_handle = true, supports_plot = true, tags = ["io", "baqaee-farhi", "misallocation", "harberger", "wedges"],
    ))

    register_op!(OpSpec(
        "io.bf.wedge-decomp", _handle_io_bf_wedge_decomp;
        pillar = :io, summary = "Compute Baqaee-Farhi (2020) Theorem 1 technology vs allocative efficiency decomposition under wedges.",
        params = [
            pn_h,
            ParamSpec(:dlog_a; type = :array_float, default = nothing, description = "Length-n log productivity shocks dlogA.", upstream_kwarg = :dlogA),
            ParamSpec(:dlog_l; type = :array_float, default = nothing, description = "Length-F log factor-supply shocks dlogL.", upstream_kwarg = :dlogL),
            ParamSpec(:dlog_mu; type = :array_float, default = nothing, description = "Length-n log markup/wedge shocks dlogmu.", upstream_kwarg = :dlogmu),
        ],
        upstream_fn = :bf_wedge_decomp, upstream_kwargs = [:dlogA, :dlogL, :dlogmu],
        accepts_handle = true, produces_handle = true, supports_plot = true, tags = ["io", "baqaee-farhi", "wedges", "allocative", "decomposition"],
    ))

    return nothing
end
