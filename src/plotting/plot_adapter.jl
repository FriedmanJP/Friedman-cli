# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

const _PLOT_KWARG_CACHE = Base.Lockable(Dict{DataType,Tuple{Bool,Vector{Symbol}}}(), ReentrantLock())
const _SUPPORTED_PLOT_EXTS = (".svg", ".png", ".pdf", ".html", ".htm")

function _plot_kwargs_for(::Type{T})::Tuple{Bool,Vector{Symbol}} where {T}
    cached = lock(_PLOT_KWARG_CACHE) do tbl
        get(tbl, T, nothing)
    end
    cached !== nothing && return cached

    has_plot = hasmethod(MEM.plot_result, Tuple{T})
    kws = Symbol[]
    if has_plot
        try
            m = which(MEM.plot_result, Tuple{T})
            for k in Base.kwarg_decl(m)
                push!(kws, k)
            end
        catch
            # Fallback to empty kwarg list if method lookup fails
        end
    end
    entry = (has_plot, kws)
    lock(_PLOT_KWARG_CACHE) do tbl
        tbl[T] = entry
    end
    return entry
end

function _plot_mime_type(ext::String)::String
    ext == ".svg" && return "image/svg+xml"
    ext == ".png" && return "image/png"
    ext == ".pdf" && return "application/pdf"
    (ext == ".html" || ext == ".htm") && return "text/html"
    return "application/octet-stream"
end

function _parse_index_or_name(v)
    v isa Integer && return Int(v)
    if v isa AbstractString
        s = strip(String(v))
        if !isempty(s) && all(isdigit, s)
            p = tryparse(Int, s)
            p !== nothing && return p
        end
        return s
    end
    return v
end

function _normalize_var_labels(v)::Vector{String}
    if v isa AbstractString
        return String[strip(p) for p in split(String(v), ",") if !isempty(strip(p))]
    elseif v isa AbstractVector || v isa Tuple
        return String[string(el) for el in v]
    end
    throw(FrdcError(
        "usage/invalid-type",
        "Plot option 'var_labels' must be a vector of strings.";
        exit_code = 2,
        retryable = true,
        field = "var_labels",
        expected = "Vector{String}",
        got = string(typeof(v)),
    ))
end

function _default_var_labels_for(obj)::Union{Nothing,Vector{String}}
    if obj isa MEM.KalmanSmootherResult
        sm = hasproperty(obj, :smoothed_states) ? getproperty(obj, :smoothed_states) : nothing
        n_states = sm isa AbstractMatrix ? size(sm, 1) : 0
        return String["state_$(i)" for i in 1:n_states]
    end
    return nothing
end

function _extract_png_dimensions(path::String)::Dict{String,Any}
    sz = filesize(path)
    sz < 24 && return Dict{String,Any}()
    hdr = open(path, "r") do io
        read(io, 24)
    end
    length(hdr) < 24 && return Dict{String,Any}()
    if hdr[1] == 0x89 && hdr[2] == 0x50 && hdr[3] == 0x4e && hdr[4] == 0x47 &&
       hdr[13] == UInt8('I') && hdr[14] == UInt8('H') && hdr[15] == UInt8('D') && hdr[16] == UInt8('R')
        w = (UInt32(hdr[17]) << 24) | (UInt32(hdr[18]) << 16) | (UInt32(hdr[19]) << 8) | UInt32(hdr[20])
        h = (UInt32(hdr[21]) << 24) | (UInt32(hdr[22]) << 16) | (UInt32(hdr[23]) << 8) | UInt32(hdr[24])
        return Dict{String,Any}("width" => Int(w), "height" => Int(h))
    end
    return Dict{String,Any}()
end

function _extract_svg_dimensions(path::String)::Dict{String,Any}
    nread = min(Int(filesize(path)), 2048)
    nread <= 0 && return Dict{String,Any}()
    snippet = open(path, "r") do io
        String(read(io, nread))
    end
    mw = match(r"\bwidth\s*=\s*\"([0-9]+(?:\.[0-9]+)?)", snippet)
    mh = match(r"\bheight\s*=\s*\"([0-9]+(?:\.[0-9]+)?)", snippet)
    out = Dict{String,Any}()
    if mw !== nothing
        wv = tryparse(Float64, mw.captures[1])
        wv !== nothing && (out["width"] = isinteger(wv) ? Int(wv) : wv)
    end
    if mh !== nothing
        hv = tryparse(Float64, mh.captures[1])
        hv !== nothing && (out["height"] = isinteger(hv) ? Int(hv) : hv)
    end
    return out
end

function _extract_figure_meta(p)::Dict{String,Any}
    spec = hasproperty(p, :spec) ? getproperty(p, :spec) : nothing
    spec === nothing && return Dict{String,Any}()
    out = Dict{String,Any}()
    hasproperty(spec, :title) && (out["title"] = string(getproperty(spec, :title)))
    hasproperty(spec, :subtitle) && (out["subtitle"] = string(getproperty(spec, :subtitle)))
    hasproperty(spec, :profile) && (out["profile"] = string(getproperty(spec, :profile)))
    hasproperty(spec, :ncols) && (out["ncols"] = Int(getproperty(spec, :ncols)))
    hasproperty(spec, :share_y) && (out["share_y"] = string(getproperty(spec, :share_y)))
    hasproperty(spec, :note) && (out["truncation_note"] = string(getproperty(spec, :note)))
    if hasproperty(spec, :panels)
        panels = getproperty(spec, :panels)
        out["n_panels"] = length(panels)
        out["panels"] = Dict{String,Any}[
            Dict{String,Any}(
                "id" => hasproperty(pan, :id) ? string(getproperty(pan, :id)) : "",
                "title" => hasproperty(pan, :title) ? string(getproperty(pan, :title)) : "",
            ) for pan in panels
        ]
    end
    return out
end

function _known_views_for_type(tname::String)::Vector{String}
    if tname in ("VARModel", "VECMModel", "PVARModel")
        return ["residuals", "fitted", "roots"]
    elseif tname in ("BVARPosterior", "TVPVARPosterior", "MFVARPosterior")
        return ["posterior", "diagnostics"]
    elseif tname in ("RegModel", "IVModel", "PanelRegModel", "PanelIVModel", "QuantileRegModel")
        return ["coefficients", "residuals", "fitted"]
    elseif tname in ("DIDResult", "EventStudyLP", "LPDiDResult")
        return ["event_study", "group_time"]
    elseif tname in ("TimeSeriesData", "PanelData", "CrossSectionData")
        return ["series", "distribution"]
    end
    return String[]
end

"""
    describe_plot_target(obj) -> Dict{String,Any}

Inspect headless plotting capabilities for `obj`: whether `MacroEconometricModels.plot_result`
has a dispatch for `typeof(obj)`, accepted keyword options via `Base.kwarg_decl`,
supported output formats (`svg`, `png`, `pdf`, `html`), themes, and available views.
"""
function describe_plot_target(obj)::Dict{String,Any}
    has_plot, raw_kws = _plot_kwargs_for(typeof(obj))
    clean_kws = sort!(String[
        String(k) for k in raw_kws if
            !startswith(String(k), "_") &&
            !endswith(String(k), "...") &&
            k != :save_path
    ])
    tname = string(nameof(typeof(obj)))
    views = (:view in raw_kws) ? _known_views_for_type(tname) : String[]
    return Dict{String,Any}(
        "type" => tname,
        "plottable" => has_plot,
        "supported_kwargs" => clean_kws,
        "supported_formats" => ["svg", "png", "pdf", "html"],
        "themes" => ["default", "dark"],
        "views" => views,
    )
end

"""
    export_plot(obj, out_path::AbstractString; ctx=current_ctx(), theme=:default, var=nothing, shock=nothing, vars=nothing, var_labels=nothing, view=nothing, width=nothing, height=nothing, dpi=nothing, title=nothing) -> ArtifactPayload

Render a headless visualization via `MacroEconometricModels.plot_result` and atomically
persist it via `MacroEconometricModels.save_plot` to `.svg`, `.png`, `.pdf`, or `.html`.
Returns an `ArtifactPayload` with SHA-256 digest, byte size, MIME type, image dimensions,
and structured figure metadata.
"""
function export_plot(
    obj,
    out_path::AbstractString;
    ctx::ExecutionContext = current_ctx(),
    theme::Symbol = :default,
    var = nothing,
    shock = nothing,
    vars = nothing,
    var_labels = nothing,
    view = nothing,
    width = nothing,
    height = nothing,
    dpi = nothing,
    title = nothing,
)::ArtifactPayload
    if !(theme in (:default, :dark))
        throw(FrdcError(
            "usage/invalid-theme",
            "Unsupported plot theme ':$(theme)'.";
            exit_code = 2,
            retryable = true,
            field = "theme",
            expected = "default, dark",
            got = string(theme),
        ))
    end

    raw_out = strip(String(out_path))
    ext = lowercase(splitext(raw_out)[2])
    if !(ext in _SUPPORTED_PLOT_EXTS)
        got_ext = isempty(ext) ? "(none)" : ext
        throw(FrdcError(
            "usage/unsupported-plot-format",
            "Unsupported plot file extension '$(got_ext)' for '$(raw_out)'.";
            exit_code = 2,
            retryable = true,
            field = "out",
            expected = ".svg, .png, .pdf, .html",
            got = got_ext,
        ))
    end

    has_plot, supported_kws = _plot_kwargs_for(typeof(obj))
    if !has_plot
        throw(FrdcError(
            "spec/not-plottable",
            "Object of type '$(nameof(typeof(obj)))' has no plot_result method.";
            exit_code = 4,
            retryable = false,
            field = "handle",
            got = string(nameof(typeof(obj))),
            fix_hint = "Run `plot --describe` on a handle to inspect plottability.",
        ))
    end

    has_varargs = any(k -> endswith(string(k), "..."), supported_kws)
    eff_var_labels = if var_labels !== nothing
        _normalize_var_labels(var_labels)
    elseif has_varargs || (:var_labels in supported_kws)
        _default_var_labels_for(obj)
    else
        nothing
    end
    if obj isa MEM.KalmanSmootherResult && eff_var_labels !== nothing
        n_states = size(obj.smoothed_states, 1)
        if length(eff_var_labels) != n_states
            throw(FrdcError(
                "usage/invalid-length",
                "Plot option 'var_labels' has length $(length(eff_var_labels)); expected $(n_states) for KalmanSmootherResult.";
                exit_code = 2,
                retryable = true,
                field = "var_labels",
                expected = "$(n_states) labels",
                got = "$(length(eff_var_labels)) labels",
            ))
        end
    end

    pr_kws = Pair{Symbol,Any}[]
    opt_pairs = (
        (:var, var === nothing ? nothing : _parse_index_or_name(var)),
        (:shock, shock === nothing ? nothing : _parse_index_or_name(shock)),
        (:vars, vars === nothing ? nothing : String[string(v) for v in vars]),
        (:var_labels, eff_var_labels),
        (:view, view === nothing ? nothing : Symbol(strip(string(view)))),
        (:title, title === nothing ? nothing : String(title)),
    )
    for (k, v) in opt_pairs
        v === nothing && continue
        if has_varargs || (k in supported_kws)
            push!(pr_kws, k => v)
        else
            valid_list = sort!(String[String(sk) for sk in supported_kws if !startswith(String(sk), "_") && sk != :save_path])
            throw(FrdcError(
                "usage/unsupported-plot-option",
                "Plot option '$(k)' is not supported by $(nameof(typeof(obj))).";
                exit_code = 2,
                retryable = true,
                field = string(k),
                expected = isempty(valid_list) ? "none" : join(valid_list, ", "),
                got = string(k),
                fix_hint = "Inspect supported plot options with `plot --describe`.",
            ))
        end
    end

    plot_out = isempty(pr_kws) ? MEM.plot_result(obj) : MEM.plot_result(obj; pr_kws...)

    dest = resolve_confined_path(raw_out, ctx)
    mkpath(dirname(dest))

    sp_kws = Pair{Symbol,Any}[:theme => theme]
    dpi !== nothing && push!(sp_kws, :dpi => Int(dpi))
    width !== nothing && push!(sp_kws, :width => Int(width))
    height !== nothing && push!(sp_kws, :height => Int(height))

    _with_path_lock(dest) do
        stage = _stage_path(dest; ext = ext)
        try
            MEM.save_plot(plot_out, stage; sp_kws...)
            _atomic_mv_retry(stage, dest)
        finally
            isfile(stage) && try rm(stage; force = true) catch; end
        end
    end

    bytes = Int(filesize(dest))
    sha = _file_sha256(dest)
    dims = if ext == ".png"
        _extract_png_dimensions(dest)
    elseif ext == ".svg"
        _extract_svg_dimensions(dest)
    else
        Dict{String,Any}()
    end

    meta = Dict{String,Any}(
        "source_type" => string(nameof(typeof(obj))),
        "theme" => String(theme),
    )
    dpi !== nothing && (meta["dpi"] = Int(dpi))
    view !== nothing && (meta["view"] = string(view))
    eff_var_labels !== nothing && (meta["var_labels"] = eff_var_labels)
    if !isempty(dims)
        meta["dimensions_px"] = dims
        haskey(dims, "width") && (meta["width"] = dims["width"])
        haskey(dims, "height") && (meta["height"] = dims["height"])
    end
    fig_meta = _extract_figure_meta(plot_out)
    !isempty(fig_meta) && (meta["figure"] = fig_meta)

    fmt_str = ext == ".htm" ? "html" : String(lstrip(ext, '.'))
    return ArtifactPayload(
        "plot",
        fmt_str,
        dest,
        nothing,
        _plot_mime_type(ext),
        bytes,
        sha,
        meta,
    )
end
