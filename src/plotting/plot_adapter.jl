# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

struct _PlotCapEntry
    has_plot::Bool
    raw_kws::Vector{Symbol}
    supported_kwargs::Vector{String}
    supported_flags::Vector{String}
    views::Vector{String}
    default_view::Union{Nothing,Symbol}
end

const _PLOT_CAP_CACHE = Base.Lockable(Dict{Any,_PlotCapEntry}(), ReentrantLock())
const _SUPPORTED_PLOT_EXTS = (".svg", ".png", ".pdf", ".html", ".htm")
const _MAX_VIEW_AST_DEPTH = 3

function _unwrap_ast_type(t)
    cur = t
    for _ in 1:8
        cur isa UnionAll ? (cur = cur.body) : break
    end
    return cur
end

function _deref_ssa(node, ssa_defs::Union{Nothing,Dict{Int,Any}}, depth::Int = 0)
    (ssa_defs === nothing || depth > 8) && return node
    cur = node
    for _ in 1:8
        if cur isa Core.SSAValue
            nxt = get(ssa_defs, cur.id, nothing)
            nxt === nothing && return cur
            cur = nxt
        else
            return cur
        end
    end
    return cur
end

function _ast_callee(expr, ssa_defs::Union{Nothing,Dict{Int,Any}} = nothing)
    e = _deref_ssa(expr, ssa_defs)
    e isa GlobalRef && return (isdefined(e.mod, e.name) ? getfield(e.mod, e.name) : nothing)
    e isa QuoteNode && return e.value
    (e isa Function || e isa Core.Builtin) && return e
    return nothing
end

function _build_ssa_defs(ci)::Dict{Int,Any}
    defs = Dict{Int,Any}()
    for (i, st) in enumerate(ci.code)
        if st isa Expr && st.head === :(=) && st.args[1] isa Core.SSAValue
            defs[st.args[1].id] = st.args[2]
        else
            defs[i] = st
        end
    end
    return defs
end

@inline _valid_view_sym(s)::Bool = s isa Symbol && s !== :nothing && !isempty(string(s))

function _extract_symbols_from_value(val, out::Set{Symbol})::Nothing
    if _valid_view_sym(val)
        push!(out, val)
    elseif val isa Tuple || val isa AbstractVector || val isa AbstractSet
        for el in val
            _valid_view_sym(el) && push!(out, el)
        end
    elseif val isa AbstractDict
        for k in keys(val)
            _valid_view_sym(k) && push!(out, k)
        end
    end
    return nothing
end

function _extract_symbols_from_ast_node(node, ssa_defs::Dict{Int,Any}, out::Set{Symbol}, depth::Int = 0)::Bool
    depth > 6 && return false
    cur = _deref_ssa(node, ssa_defs)
    if cur isa Tuple
        n0 = length(out); _extract_symbols_from_value(cur, out); return length(out) > n0
    elseif cur isa QuoteNode
        n0 = length(out); _extract_symbols_from_value(cur.value, out); return length(out) > n0
    elseif cur isa GlobalRef && isdefined(cur.mod, cur.name)
        n0 = length(out); _extract_symbols_from_value(getfield(cur.mod, cur.name), out); return length(out) > n0
    elseif cur isa Expr
        args = if cur.head === :call && !isempty(cur.args) &&
                  (_ast_callee(cur.args[1], ssa_defs) in (Core.tuple, tuple, Base.vect, Set))
            cur.args[2:end]
        elseif cur.head === :vect || cur.head === :tuple
            cur.args
        else
            return false
        end
        found = false
        for a in args
            found |= _extract_symbols_from_ast_node(a, ssa_defs, out, depth + 1)
        end
        return found
    end
    return false
end

function _resolve_nt_kw_expr(nt_node, ssa_defs::Dict{Int,Any}, kw::Symbol)
    def = _deref_ssa(nt_node, ssa_defs)
    (def isa Expr && def.head === :call && length(def.args) == 2) || return nothing
    ty_def = _deref_ssa(def.args[1], ssa_defs)
    names_tuple = nothing
    if ty_def isa Expr && ty_def.head === :call && length(ty_def.args) >= 3 &&
       _ast_callee(ty_def.args[1], ssa_defs) === Core.apply_type &&
       (_ast_callee(ty_def.args[2], ssa_defs) in (NamedTuple, Core.NamedTuple))
        n_def = _deref_ssa(ty_def.args[3], ssa_defs)
        if n_def isa Tuple
            names_tuple = n_def
        elseif n_def isa QuoteNode && n_def.value isa Tuple
            names_tuple = n_def.value
        elseif n_def isa Expr && n_def.head === :call && !isempty(n_def.args) &&
               (_ast_callee(n_def.args[1], ssa_defs) in (Core.tuple, tuple))
            names_tuple = Tuple(
                (ad isa QuoteNode ? ad.value : (ad isa Symbol ? ad : nothing))
                for ad in (_deref_ssa(a, ssa_defs) for a in n_def.args[2:end])
            )
        end
    elseif ty_def isa QuoteNode && ty_def.value isa DataType && ty_def.value <: NamedTuple
        names_tuple = ty_def.value.parameters[1]
    elseif ty_def isa DataType && ty_def <: NamedTuple
        names_tuple = ty_def.parameters[1]
    end
    names_tuple === nothing && return nothing
    idx = findfirst(==(kw), names_tuple)
    idx === nothing && return nothing
    v_def = _deref_ssa(def.args[2], ssa_defs)
    if v_def isa Expr && v_def.head === :call && !isempty(v_def.args) &&
       (_ast_callee(v_def.args[1], ssa_defs) in (Core.tuple, tuple)) && (idx + 1 <= length(v_def.args))
        return v_def.args[idx + 1]
    elseif v_def isa Tuple && idx <= length(v_def)
        return v_def[idx]
    elseif v_def isa QuoteNode && v_def.value isa Tuple && idx <= length(v_def.value)
        return QuoteNode(v_def.value[idx])
    end
    return nothing
end

function _find_body_method(m::Method, bf)
    ms = methods(bf)
    isempty(ms) && return nothing
    for bm in ms
        bm.module === m.module && bm.file == m.file && bm.line == m.line && return bm
    end
    for bm in ms
        bm.module === m.module && return bm
    end
    return first(ms)
end

function _type_matches_param(t, pt)::Bool
    tu = _unwrap_ast_type(t)
    pu = _unwrap_ast_type(pt)
    tu === pu && return true
    if tu isa DataType && pu isa DataType && tu.name === pu.name
        return true
    end
    return try t <: pt catch; false end
end

function _find_method_for_type(fn, t)
    t === nothing && return nothing
    try
        if t isa DataType && isconcretetype(t) && hasmethod(fn, Tuple{t})
            return which(fn, Tuple{t})
        end
    catch
    end
    best = nothing
    for m in methods(fn)
        sig = _unwrap_ast_type(m.sig)
        if sig isa DataType && length(sig.parameters) == 2
            pt = sig.parameters[2]
            if _type_matches_param(t, pt)
                if best === nothing
                    best = m
                else
                    bp = _unwrap_ast_type(best.sig).parameters[2]
                    sub = try _unwrap_ast_type(pt) <: _unwrap_ast_type(bp) && !(_unwrap_ast_type(bp) <: _unwrap_ast_type(pt)) catch; false end
                    sub && (best = m)
                end
            end
        end
    end
    return best
end

function _resolve_delegated_field_type(arg_node, target_type, self_slot::Int, ssa_defs::Dict{Int,Any})
    target_type === nothing && return nothing
    def = _deref_ssa(arg_node, ssa_defs)
    (def isa Expr && def.head === :call && length(def.args) == 3) || return nothing
    (_ast_callee(def.args[1], ssa_defs) in (Base.getproperty, Core.getfield)) || return nothing
    (def.args[2] isa Core.SlotNumber && def.args[2].id == self_slot) || return nothing
    fld = _deref_ssa(def.args[3], ssa_defs)
    (fld isa QuoteNode && fld.value isa Symbol) || return nothing
    tu = _unwrap_ast_type(target_type)
    (tu isa DataType && hasfield(tu, fld.value)) || return nothing
    return fieldtype(tu, fld.value)
end

function _extract_default_kw_sym(m::Method, kw::Symbol)::Union{Nothing,Symbol}
    kws = try Base.kwarg_decl(m) catch; return nothing end
    kw_idx = findfirst(==(kw), kws)
    kw_idx === nothing && return nothing
    ci = try Base.uncompressed_ast(m) catch; return nothing end
    (ci !== nothing && hasproperty(ci, :code)) || return nothing
    bf = try Base.bodyfunction(m) catch; return nothing end
    ssa_defs = _build_ssa_defs(ci)
    for st in ci.code
        rhs = (st isa Expr && st.head === :(=)) ? st.args[2] : st
        if rhs isa Expr && rhs.head === :call && length(rhs.args) >= kw_idx + 1 &&
           _ast_callee(rhs.args[1], ssa_defs) === bf
            node = _deref_ssa(rhs.args[kw_idx + 1], ssa_defs)
            node isa QuoteNode && _valid_view_sym(node.value) && return node.value
        end
    end
    return nothing
end

@inline _slot_is_tracked(node, tslots::Set{Int}, tssas::Set{Int})::Bool =
    (node isa Core.SlotNumber && node.id in tslots) || (node isa Core.SSAValue && node.id in tssas)

function _trace_method_keyword_syms!(
    fn, m::Method, target_type, kw::Symbol, entry_slot::Union{Nothing,Int}, self_slot::Int,
    out::Set{Symbol}, visited::Set{Tuple{Method,Int}}, depth::Int,
)::Nothing
    depth > _MAX_VIEW_AST_DEPTH && return nothing
    kws = try Base.kwarg_decl(m) catch; Symbol[] end
    bm, ci, init_slot = m, nothing, entry_slot
    if init_slot === nothing && !isempty(kws)
        bf = try Base.bodyfunction(m) catch; nothing end
        bf_m = bf === nothing ? nothing : _find_body_method(m, bf)
        if bf_m !== nothing
            bm = bf_m
            ci = try Base.uncompressed_ast(bm) catch; nothing end
            kw_pos = findfirst(==(kw), kws)
            if ci !== nothing && kw_pos !== nothing
                sidx = findfirst(==(kw), ci.slotnames)
                init_slot = sidx !== nothing ? sidx : (1 + kw_pos)
            end
        end
    else
        ci = try Base.uncompressed_ast(bm) catch; nothing end
    end
    (ci === nothing || !hasproperty(ci, :code) || init_slot === nothing) && return nothing
    (1 <= init_slot <= length(ci.slotnames)) || return nothing
    (bm, init_slot) in visited && return nothing
    push!(visited, (bm, init_slot))

    outer_fn_slot = (entry_slot === nothing && !isempty(kws)) ? (2 + length(kws)) : 0
    eff_self_slot = outer_fn_slot > 0 ? (outer_fn_slot + 1) : self_slot
    ssa_defs = _build_ssa_defs(ci)

    tslots, tssas = Set{Int}([init_slot]), Set{Int}()
    for _ in 1:6
        changed = false
        for (i, st) in enumerate(ci.code)
            if st isa Expr && st.head === :(=) && st.args[1] isa Core.SlotNumber &&
               !(st.args[1].id in tslots) && _slot_is_tracked(st.args[2], tslots, tssas)
                push!(tslots, st.args[1].id); changed = true
            elseif st isa Expr && st.head === :call && !isempty(st.args) &&
                   (_ast_callee(st.args[1], ssa_defs) in (Base.convert, Symbol, Core.typeassert)) &&
                   any(a -> _slot_is_tracked(a, tslots, tssas), st.args[2:end]) && !(i in tssas)
                push!(tssas, i); changed = true
            end
        end
        changed || break
    end

    for st in ci.code
        rhs = (st isa Expr && st.head === :(=)) ? st.args[2] : st
        (rhs isa Expr && rhs.head === :call && !isempty(rhs.args)) || continue
        callee = _ast_callee(rhs.args[1], ssa_defs)
        if callee in ((===), (==), (!==), (!=), isequal) && length(rhs.args) == 3
            a, b = rhs.args[2], rhs.args[3]
            da, db = _deref_ssa(a, ssa_defs), _deref_ssa(b, ssa_defs)
            if _slot_is_tracked(a, tslots, tssas) && db isa QuoteNode && _valid_view_sym(db.value)
                push!(out, db.value)
            elseif _slot_is_tracked(b, tslots, tssas) && da isa QuoteNode && _valid_view_sym(da.value)
                push!(out, da.value)
            end
        elseif callee in (Base.in, in, haskey) && length(rhs.args) >= 3
            if callee === haskey && _slot_is_tracked(rhs.args[3], tslots, tssas)
                _extract_symbols_from_ast_node(rhs.args[2], ssa_defs, out)
            elseif callee !== haskey && _slot_is_tracked(rhs.args[2], tslots, tssas)
                _extract_symbols_from_ast_node(rhs.args[3], ssa_defs, out)
            end
        elseif callee === Core.kwcall && length(rhs.args) >= 4
            target_fn = (outer_fn_slot > 0 && rhs.args[3] isa Core.SlotNumber && rhs.args[3].id == outer_fn_slot) ?
                fn : _ast_callee(rhs.args[3], ssa_defs)
            (target_fn isa Function && (target_fn === fn || parentmodule(target_fn) === MEM)) || continue
            pos_args = rhs.args[4:end]
            kw_node = _resolve_nt_kw_expr(rhs.args[2], ssa_defs, kw)
            if kw_node !== nothing && _slot_is_tracked(kw_node, tslots, tssas) && !isempty(pos_args)
                deleg_t = _resolve_delegated_field_type(pos_args[1], target_type, eff_self_slot, ssa_defs)
                if deleg_t !== nothing
                    dm = _find_method_for_type(target_fn, deleg_t)
                    if dm !== nothing
                        ds = _extract_default_kw_sym(dm, kw)
                        ds !== nothing && push!(out, ds)
                        _trace_method_keyword_syms!(target_fn, dm, deleg_t, kw, nothing, 2, out, visited, depth + 1)
                    end
                elseif target_fn !== fn
                    for gm in methods(target_fn)
                        gm.module === MEM && (gm.nargs == 1 + length(pos_args) || (gm.isva && gm.nargs - 1 <= length(pos_args))) &&
                            _trace_method_keyword_syms!(target_fn, gm, nothing, kw, nothing, 2, out, visited, depth + 1)
                    end
                end
            end
            for (j, pa) in enumerate(pos_args)
                _slot_is_tracked(pa, tslots, tssas) || continue
                for gm in methods(target_fn)
                    gm.module === MEM || continue
                    (gm.nargs == 1 + length(pos_args) || (gm.isva && gm.nargs - 1 <= length(pos_args))) || continue
                    gkws = try Base.kwarg_decl(gm) catch; Symbol[] end
                    gbf = isempty(gkws) ? nothing : (try Base.bodyfunction(gm) catch; nothing end)
                    gbm = gbf === nothing ? gm : _find_body_method(gm, gbf)
                    gbm === nothing && continue
                    _trace_method_keyword_syms!(target_fn, gbm, nothing, kw, isempty(gkws) ? (1 + j) : (2 + length(gkws) + j), 2, out, visited, depth + 1)
                end
            end
        elseif callee isa Function && parentmodule(callee) === MEM && callee !== fn
            pos_args = rhs.args[2:end]
            for (j, pa) in enumerate(pos_args)
                _slot_is_tracked(pa, tslots, tssas) || continue
                for gm in methods(callee)
                    gm.module === MEM && (gm.nargs == 1 + length(pos_args) || (gm.isva && gm.nargs - 1 <= length(pos_args))) &&
                        _trace_method_keyword_syms!(callee, gm, nothing, kw, 1 + j, 2, out, visited, depth + 1)
                end
            end
        end
    end
    return nothing
end

function _extract_kw_default_and_views(fn, t, kw::Symbol = :view)::Tuple{Union{Nothing,Symbol},Vector{Symbol}}
    m = _find_method_for_type(fn, t)
    m === nothing && return (nothing, Symbol[])
    kws = try Base.kwarg_decl(m) catch; Symbol[] end
    kw in kws || return (nothing, Symbol[])
    def_sym = _extract_default_kw_sym(m, kw)
    out = Set{Symbol}()
    def_sym !== nothing && push!(out, def_sym)
    _trace_method_keyword_syms!(fn, m, t, kw, nothing, 2, out, Set{Tuple{Method,Int}}(), 0)
    return (def_sym, sort!(collect(out); by = string))
end

"""
    extract_keyword_enum_symbols(fn, T::Type, kw::Symbol=:view) -> Vector{Symbol}

Extract valid keyword symbol literals for `fn(::T; kw=...)` from lowered Julia AST
(`Core.kwcall` default + `Base.bodyfunction` slot/SSA tracing + up to 3 intra-`MEM` hops).
"""
extract_keyword_enum_symbols(fn, @nospecialize(T::Type), kw::Symbol = :view) =
    _extract_kw_default_and_views(fn, T, kw)[2]

function _plot_capabilities_for(@nospecialize(T::Type))::_PlotCapEntry
    cached = lock(_PLOT_CAP_CACHE) do tbl
        get(tbl, T, nothing)
    end
    cached !== nothing && return cached
    m = _find_method_for_type(MEM.plot_result, T)
    has_plot = m !== nothing
    raw_kws = Symbol[]
    if has_plot
        try
            for k in Base.kwarg_decl(m)
                push!(raw_kws, k)
            end
        catch
        end
    end
    plot_spec = get_op("plot")
    cli_kws, cli_flags = if has_plot && plot_spec !== nothing
        proj = project_cli_capabilities(plot_spec, raw_kws)
        (proj.supported_kwargs, proj.supported_flags)
    else
        (String[], String[])
    end
    ov = _plot_view_override(T)
    def_view, view_syms = ov !== nothing ? ov :
        ((has_plot && (:view in raw_kws)) ? _extract_kw_default_and_views(MEM.plot_result, T, :view) : (nothing, Symbol[]))
    has_plot && _register_var_labels_cap!(T, cli_kws, cli_flags)
    entry = _PlotCapEntry(has_plot, raw_kws, cli_kws, cli_flags, String[string(s) for s in view_syms], def_view)
    lock(_PLOT_CAP_CACHE) do tbl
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
        return String(s)
    end
    return v
end

function _normalize_var_labels(v)::Vector{String}
    v isa AbstractString && return String[strip(p) for p in split(String(v), ",") if !isempty(strip(p))]
    (v isa AbstractVector || v isa Tuple) && return String[string(el) for el in v]
    throw(FrdcError(
        "usage/invalid-type",
        "Plot option 'var_labels' must be a comma-separated string or JSON array of strings.";
        exit_code = 2, retryable = true, field = "var_labels",
        expected = "comma-separated string or JSON array of strings",
        got = human_json_type(v),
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
    filesize(path) < 24 && return Dict{String,Any}()
    hdr = open(io -> read(io, 24), path, "r")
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
    snippet = open(io -> String(read(io, nread)), path, "r")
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

_escape_html_text(s::AbstractString)::String =
    replace(String(s), "&" => "&amp;", "<" => "&lt;", ">" => "&gt;", "\"" => "&quot;", "'" => "&#39;")

function _replace_prose_variants(text::String, old_s::String, new_s::String)::String
    (isempty(old_s) || old_s == new_s) && return text
    return replace(replace(text, _escape_html_text(old_s) => _escape_html_text(new_s)), old_s => new_s)
end

function _sanitize_plot_output(plot_out, plot_spec::Union{Nothing,OpSpec})
    plot_spec === nothing && return plot_out
    spec = hasproperty(plot_out, :spec) ? getproperty(plot_out, :spec) : nothing
    spec === nothing && return plot_out
    all(f -> hasproperty(spec, f), (:panels, :title, :subtitle, :ncols, :source, :note, :profile, :share_y)) || return plot_out
    old_t, old_s, old_n = string(spec.title), string(spec.subtitle), string(spec.note)
    new_t = translate_upstream_prose(old_t, plot_spec)
    new_s = translate_upstream_prose(old_s, plot_spec)
    new_n = translate_upstream_prose(old_n, plot_spec)
    pairs_rep = Tuple{String,String}[]
    new_t != old_t && push!(pairs_rep, (old_t, new_t))
    new_s != old_s && push!(pairs_rep, (old_s, new_s))
    new_n != old_n && push!(pairs_rep, (old_n, new_n))
    orig_panels = spec.panels
    new_panels = similar(orig_panels)
    for i in eachindex(orig_panels)
        pan = orig_panels[i]
        if all(f -> hasproperty(pan, f), (:id, :title, :js, :spec))
            old_pt = string(pan.title)
            new_pt = translate_upstream_prose(old_pt, plot_spec)
            if new_pt != old_pt
                push!(pairs_rep, (old_pt, new_pt))
                new_panels[i] = typeof(pan)(pan.id, new_pt, pan.js, pan.spec)
            else
                new_panels[i] = pan
            end
        else
            new_panels[i] = pan
        end
    end
    isempty(pairs_rep) && return plot_out
    (hasproperty(plot_out, :html) && hasproperty(plot_out, :fragment)) || return plot_out
    new_html, new_frag = string(plot_out.html), string(plot_out.fragment)
    for (o, n) in pairs_rep
        new_html = _replace_prose_variants(new_html, o, n)
        new_frag = _replace_prose_variants(new_frag, o, n)
    end
    new_fig = typeof(spec)(new_panels, new_t, new_s, spec.ncols, spec.source, new_n, spec.profile, spec.share_y)
    return typeof(plot_out)(new_html, new_frag, new_fig)
end

function _extract_figure_meta(p, plot_spec::Union{Nothing,OpSpec} = get_op("plot"))::Dict{String,Any}
    spec = hasproperty(p, :spec) ? getproperty(p, :spec) : nothing
    spec === nothing && return Dict{String,Any}()
    clean(s) = plot_spec === nothing ? s : translate_upstream_prose(s, plot_spec)
    out = Dict{String,Any}()
    hasproperty(spec, :title) && (out["title"] = clean(string(getproperty(spec, :title))))
    hasproperty(spec, :subtitle) && (out["subtitle"] = clean(string(getproperty(spec, :subtitle))))
    hasproperty(spec, :profile) && (out["profile"] = string(getproperty(spec, :profile)))
    hasproperty(spec, :ncols) && (out["ncols"] = Int(getproperty(spec, :ncols)))
    hasproperty(spec, :share_y) && (out["share_y"] = string(getproperty(spec, :share_y)))
    hasproperty(spec, :note) && (out["truncation_note"] = clean(string(getproperty(spec, :note))))
    if hasproperty(spec, :panels)
        panels = getproperty(spec, :panels)
        out["n_panels"] = length(panels)
        out["panels"] = Dict{String,Any}[
            Dict{String,Any}(
                "id" => hasproperty(pan, :id) ? string(getproperty(pan, :id)) : "",
                "title" => hasproperty(pan, :title) ? clean(string(getproperty(pan, :title))) : "",
            ) for pan in panels
        ]
    end
    return out
end

"""
    describe_plot_target_for_type(T::Type) -> Dict{String,Any}

Inspect headless plotting capabilities for type `T` using `OpSpec("plot")` intersection
and AST-extracted `views`.
"""
function describe_plot_target_for_type(@nospecialize(T::Type))::Dict{String,Any}
    cap = _plot_capabilities_for(T)
    tu = _unwrap_ast_type(T)
    tname = tu isa DataType ? string(nameof(tu)) : string(T)
    return Dict{String,Any}(
        "type" => tname,
        "plottable" => cap.has_plot,
        "supported_kwargs" => copy(cap.supported_kwargs),
        "supported_flags" => copy(cap.supported_flags),
        "supported_formats" => ["svg", "png", "pdf", "html"],
        "themes" => ["default", "dark"],
        "views" => copy(cap.views),
    )
end

"""
    describe_plot_target(obj) -> Dict{String,Any}

Inspect headless plotting capabilities for `obj` (CLI-exposed `supported_kwargs`,
`supported_flags`, formats, themes, and AST-extracted `views`).
"""
describe_plot_target(obj)::Dict{String,Any} = describe_plot_target_for_type(typeof(obj))

"""
    export_plot(obj, out_path::AbstractString; ...) -> ArtifactPayload

Render a headless visualization via `MacroEconometricModels.plot_result` and atomically
persist it via `MacroEconometricModels.save_plot` to `.svg`, `.png`, `.pdf`, `.html`, or `.htm`.
"""
function export_plot(
    obj, out_path::AbstractString;
    ctx::ExecutionContext = current_ctx(), theme::Symbol = :default,
    var = nothing, shock = nothing, x = nothing, y = nothing, vars = nothing, var_labels = nothing,
    view = nothing, kind = nothing, group = nothing, dates = nothing,
    max_rows = nothing, max_vars = nothing, ncols = nothing, conf_level = nothing, alpha = nothing,
    width = nothing, height = nothing, dpi = nothing, title = nothing,
)::ArtifactPayload
    _validate_plot_alpha_conf_level(alpha, conf_level)
    if !(theme in (:default, :dark))
        throw(FrdcError(
            "usage/invalid-theme", "Unsupported plot theme ':$(theme)'.";
            exit_code = 2, retryable = true, field = "theme",
            expected = "default, dark", got = string(theme),
        ))
    end
    raw_out = strip(String(out_path))
    ext = lowercase(splitext(raw_out)[2])
    if !(ext in _SUPPORTED_PLOT_EXTS)
        got_ext = isempty(ext) ? "(none)" : ext
        throw(FrdcError(
            "usage/unsupported-plot-format", "Unsupported plot file extension '$(got_ext)' for '$(raw_out)'.";
            exit_code = 2, retryable = true, field = "out",
            expected = ".svg, .png, .pdf, .html, .htm", got = got_ext,
        ))
    end

    plot_spec = get_op("plot")
    describe_hint = cli_invocation_hint("plot"; flags = ["--handle" => "<path.jld2>", "--describe" => ""])
    cap = _plot_capabilities_for(typeof(obj))
    if !cap.has_plot
        throw(FrdcError(
            "spec/not-plottable", "Object of type '$(nameof(typeof(obj)))' has no plot_result method.";
            exit_code = 4, retryable = false, field = "handle", got = string(nameof(typeof(obj))),
            fix_hint = "Run '$(describe_hint)' on a handle to inspect plottability.",
            schema_ref = schema_uri("plot"),
        ))
    end

    supported_kws = cap.raw_kws
    has_varargs = any(k -> endswith(string(k), "..."), supported_kws)
    plot_obj, eff_var_labels, meta_var_labels, var_name_map, shock_name_map =
        _prepare_plot_target_and_labels(obj, supported_kws, has_varargs, var_labels)

    view_sym = view === nothing ? nothing : Symbol(strip(string(view)))
    if view_sym !== nothing && (has_varargs || (:view in supported_kws)) && !isempty(cap.views)
        view_str = string(view_sym)
        if !(view_str in cap.views)
            nearest = _nearest_candidate(view_str, cap.views)
            patch_val = nearest === nothing ? cap.views[1] : nearest
            valid_views = join(cap.views, ", ")
            throw(FrdcError(
                "usage/invalid-choice", "Invalid plot view '$(view_str)' for $(nameof(typeof(obj))).";
                exit_code = 2, retryable = true, field = "view",
                expected = valid_views, got = view_str,
                fix_hint = nearest === nothing ? "Valid views: $(valid_views)." :
                    "Did you mean '$(nearest)'? Valid views: $(valid_views).",
                suggested_patch = Dict{String,Any}[Dict{String,Any}("op" => "replace", "path" => "/params/view", "value" => patch_val)],
                schema_ref = schema_uri("plot"),
            ))
        end
    end

    pr_kws = Pair{Symbol,Any}[]
    eff_var_arg = var === nothing ? nothing : _remap_plot_selector(_parse_index_or_name(var), var_name_map)
    eff_shock_arg = shock === nothing ? nothing : _remap_plot_selector(_parse_index_or_name(shock), shock_name_map)
    eff_vars_arg = vars === nothing ? nothing : _remap_plot_vars(String[string(v) for v in vars], var_name_map)
    opt_pairs = (
        (:var, eff_var_arg),
        (:shock, eff_shock_arg),
        (:x, x === nothing ? nothing : _parse_index_or_name(x)),
        (:y, y === nothing ? nothing : _parse_index_or_name(y)),
        (:vars, eff_vars_arg),
        (:var_labels, eff_var_labels),
        (:view, view_sym),
        (:kind, kind === nothing ? nothing : Symbol(strip(string(kind)))),
        (:group, group === nothing ? nothing : _parse_index_or_name(group)),
        (:dates, dates === nothing ? nothing : String[string(d) for d in dates]),
        (:max_rows, max_rows === nothing ? nothing : Int(max_rows)),
        (:max_vars, max_vars === nothing ? nothing : Int(max_vars)),
        (:ncols, ncols === nothing ? nothing : Int(ncols)),
        (:conf_level, conf_level === nothing ? nothing : Float64(conf_level)),
        (:alpha, alpha === nothing ? nothing : Float64(alpha)),
        (:title, title === nothing ? nothing : String(title)),
    )
    for (k, v) in opt_pairs
        v === nothing && continue
        if has_varargs || (k in supported_kws)
            push!(pr_kws, k => v)
        else
            cli_name = string(k)
            if plot_spec !== nothing
                for p in plot_spec.params
                    if p.upstream_kwarg === k
                        cli_name = string(p.name)
                        break
                    end
                end
            end
            throw(FrdcError(
                "usage/unsupported-plot-option", "Plot option '$(cli_name)' is not supported by $(nameof(typeof(obj))).";
                exit_code = 2, retryable = true, field = cli_name,
                expected = isempty(cap.supported_kwargs) ? "none" : join(cap.supported_kwargs, ", "),
                got = cli_name, fix_hint = "Inspect supported plot options with '$(describe_hint)'.",
                schema_ref = schema_uri("plot"),
            ))
        end
    end

    if obj isa MEM.HamiltonFilterResult && (has_varargs || (:original in supported_kws)) &&
       obj.valid_range.start >= 1 && length(obj.trend) == length(obj.cycle)
        push!(pr_kws, :original => vcat(fill(NaN, obj.valid_range.start - 1), obj.trend .+ obj.cycle))
    end

    raw_plot_out = isempty(pr_kws) ? MEM.plot_result(plot_obj) : MEM.plot_result(plot_obj; pr_kws...)
    titled_plot_out = _apply_default_title_transforms(plot_obj, raw_plot_out, title !== nothing && !isempty(strip(String(title))))
    plot_out = _sanitize_plot_output(titled_plot_out, plot_spec)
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

    bytes, sha = Int(filesize(dest)), _file_sha256(dest)
    dims = ext == ".png" ? _extract_png_dimensions(dest) : (ext == ".svg" ? _extract_svg_dimensions(dest) : Dict{String,Any}())
    meta = Dict{String,Any}("source_type" => string(nameof(typeof(obj))), "theme" => String(theme))
    dpi !== nothing && (meta["dpi"] = Int(dpi))
    alpha !== nothing && (meta["alpha"] = Float64(alpha))
    view_sym !== nothing && (meta["view"] = String(view_sym))
    meta_var_labels !== nothing && (meta["var_labels"] = meta_var_labels)
    if !isempty(dims)
        meta["dimensions_px"] = dims
        haskey(dims, "width") && (meta["width"] = dims["width"])
        haskey(dims, "height") && (meta["height"] = dims["height"])
    end
    fig_meta = _extract_figure_meta(plot_out, plot_spec)
    !isempty(fig_meta) && (meta["figure"] = fig_meta)
    fmt_str = ext == ".htm" ? "html" : String(lstrip(ext, '.'))
    return ArtifactPayload("plot", fmt_str, dest, nothing, _plot_mime_type(ext), bytes, sha, meta)
end
