# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

const _UPSTREAM_HINT_CLAUSE_VERBS = r"\b(?:pass|raise\s+with|select\s+with|use|set|specify|via)\b"
const _UPSTREAM_KW_EQ_BARE_RE = r"(?<![A-Za-z0-9_])([a-z_][a-z0-9_]*)=(?=[\s),.;:!?\]]|$)"
const _UPSTREAM_KW_EQ_SYM_RE = r"(?<![A-Za-z0-9_])([a-z_][a-z0-9_]*)=:([a-zA-Z_][a-zA-Z0-9_]*)"
const _UPSTREAM_KW_EQ_BRACKET_RE = r"(?<![A-Za-z0-9_])([a-z_][a-z0-9_]*)=(\[[^\]]*\])"
const _UPSTREAM_PAREN_RE = r"\s*\(([^()]*)\)"

function _levenshtein(a::AbstractString, b::AbstractString)::Int
    sa = collect(a)
    sb = collect(b)
    m = length(sa)
    n = length(sb)
    m == 0 && return n
    n == 0 && return m
    prev = collect(0:n)
    curr = Vector{Int}(undef, n + 1)
    for i in 1:m
        curr[1] = i
        for j in 1:n
            cost = sa[i] == sb[j] ? 0 : 1
            curr[j + 1] = min(curr[j] + 1, prev[j + 1] + 1, prev[j] + cost)
        end
        prev, curr = curr, prev
    end
    return prev[n + 1]
end

function _nearest_candidate(target::AbstractString, candidates)::Union{Nothing,String}
    isempty(candidates) && return nothing
    t = lowercase(String(target))
    best_cand = nothing
    best_dist = typemax(Int)
    for c in candidates
        d = _levenshtein(t, lowercase(c))
        if d < best_dist || (d == best_dist && best_cand !== nothing && c < best_cand)
            best_dist = d
            best_cand = c
        end
    end
    max_allowed = max(3, cld(length(t), 2))
    return best_dist <= max_allowed ? best_cand : nothing
end

"""
    schema_uri(spec_or_id) -> String

Return the canonical MCP/CLI schema resource URI `frdc://schema/<op_id>`.
"""
schema_uri(spec::OpSpec)::String = "frdc://schema/" * spec.id

function schema_uri(op_id::Union{AbstractString,Symbol})::String
    s = strip(String(op_id))
    isempty(s) && return ""
    if startswith(s, "frdc://schema/")
        return s
    end
    return "frdc://schema/" * s
end

function _cli_placeholder(p::ParamSpec)::String
    p.type == :handle && return "<path.jld2>"
    p.type == :path && return "<path>"
    p.type == :handle_or_json && return "<handle|json>"
    p.type == :int && return "<int>"
    p.type == :float && return "<num>"
    p.type == :json && return "<json>"
    p.type == :array_string && return "<csv>"
    p.type == :array_float && return "<nums>"
    p.type == :array_int && return "<ints>"
    return "<value>"
end

function _normalize_hint_flag(spec::Union{Nothing,OpSpec}, raw_flag)::String
    if raw_flag isa Symbol && spec !== nothing
        for p in spec.params
            p.name === raw_flag && return p.cli_flag
        end
        return "--" * replace(string(raw_flag), "_" => "-")
    elseif raw_flag isa Symbol
        return "--" * replace(string(raw_flag), "_" => "-")
    end
    s = strip(String(raw_flag))
    startswith(s, "--") && return s
    return "--" * replace(s, "_" => "-")
end

"""
    cli_invocation_hint(op_id::AbstractString; include_required=true, flags=Pair{String,String}[]) -> String

Synthesize an executable `frdc <path tokens> ...` invocation example directly from
the registered `OpSpec` for `op_id`.
"""
function cli_invocation_hint(
    op_id::AbstractString;
    include_required::Bool = true,
    flags::AbstractVector{<:Pair} = Pair{String,String}[],
)::String
    spec = get_op(op_id)
    tokens = spec !== nothing ?
        spec.path :
        String[String(t) for t in split(strip(String(op_id)), ".") if !isempty(t)]
    parts = String["frdc"]
    append!(parts, tokens)

    normalized_flags = Pair{String,String}[
        _normalize_hint_flag(spec, first(fl)) => String(last(fl)) for fl in flags
    ]
    explicit_flags = Set{String}(first.(normalized_flags))

    if include_required && spec !== nothing
        for p in spec.params
            if p.required && !(p.cli_flag in explicit_flags)
                push!(parts, p.cli_flag)
                if p.type != :bool
                    push!(parts, _cli_placeholder(p))
                end
            end
        end
    end

    for (flag_str, val_str) in normalized_flags
        push!(parts, flag_str)
        !isempty(val_str) && push!(parts, val_str)
    end
    return join(parts, " ")
end

"""
    human_param_type(p::ParamSpec) -> String

Format a `ParamSpec` type as user-facing CLI/JSON prose without leaking internal Julia types.
"""
function human_param_type(p::ParamSpec)::String
    t = p.type
    (t == :string || t == :symbol) && return "string"
    t == :handle && return "handle reference"
    t == :path && return "file path"
    t == :handle_or_json && return "handle reference or JSON object"
    t == :int && return "integer"
    t == :float && return "number"
    t == :bool && return "boolean"
    t == :json && return "JSON value"
    t == :array_string && return "comma-separated string or JSON array of strings"
    t == :array_float && return "comma-separated string or JSON array of numbers"
    t == :array_int && return "comma-separated string or JSON array of integers"
    return "string"
end

"""
    human_json_type(val) -> String

Format a runtime Julia/JSON3 value's type using JSON/CLI vocabulary (`null`, `boolean`,
`integer`, `number`, `string`, `JSON object`, `JSON array`).
"""
function human_json_type(@nospecialize(val))::String
    val === nothing && return "null"
    val isa Bool && return "boolean"
    val isa Integer && return "integer"
    val isa Real && return "number"
    (val isa AbstractString || val isa Symbol) && return "string"
    (val isa AbstractDict || val isa NamedTuple) && return "JSON object"
    (val isa AbstractVector || val isa Tuple) && return "JSON array"
    return "value"
end

"""
    project_cli_capabilities(spec::OpSpec, upstream_kws::AbstractVector{Symbol})

Intersect upstream Julia keyword arguments against `spec.params` (`p.upstream_kwarg`),
returning `(supported_kwargs, supported_flags, bag_param, bag_keys)` so unexposed
upstream Julia keywords never leak into CLI help, `--describe`, or `error.expected`.
"""
function project_cli_capabilities(
    spec::OpSpec,
    upstream_kws::AbstractVector{Symbol},
)::NamedTuple{
    (:supported_kwargs, :supported_flags, :bag_param, :bag_keys),
    Tuple{Vector{String},Vector{String},Union{Nothing,ParamSpec},Vector{String}},
}
    by_uk = Dict{Symbol,ParamSpec}()
    bag_p = nothing
    for p in spec.params
        if p.upstream_kwarg !== nothing && !haskey(by_uk, p.upstream_kwarg)
            by_uk[p.upstream_kwarg] = p
        end
        if p.upstream_bag && bag_p === nothing
            bag_p = p
        end
    end

    kwargs_set = Set{String}()
    flags_set = Set{String}()
    bag_set = Set{String}()
    for kw in upstream_kws
        ks = String(kw)
        (startswith(ks, "_") || endswith(ks, "...") || kw == :save_path) && continue
        p = get(by_uk, kw, nothing)
        if p !== nothing
            push!(kwargs_set, string(p.name))
            push!(flags_set, p.cli_flag)
        elseif bag_p !== nothing
            push!(bag_set, ks)
        end
    end

    return (
        supported_kwargs = sort!(collect(kwargs_set)),
        supported_flags = sort!(collect(flags_set)),
        bag_param = bag_p,
        bag_keys = sort!(collect(bag_set)),
    )
end

function _rewrite_kw_tokens(seg::AbstractString, kw_to_flag::Dict{String,String})::Tuple{String,Bool}
    has_unexposed = false
    s = String(seg)
    s = replace(s, _UPSTREAM_KW_EQ_SYM_RE => function (m)
        mt = match(_UPSTREAM_KW_EQ_SYM_RE, m)
        mt === nothing && return m
        kw = String(mt.captures[1])
        sym = String(mt.captures[2])
        flag = get(kw_to_flag, kw, nothing)
        if flag === nothing
            has_unexposed = true
            return m
        end
        return flag * " " * sym
    end)
    s = replace(s, _UPSTREAM_KW_EQ_BRACKET_RE => function (m)
        mt = match(_UPSTREAM_KW_EQ_BRACKET_RE, m)
        mt === nothing && return m
        kw = String(mt.captures[1])
        br = String(mt.captures[2])
        flag = get(kw_to_flag, kw, nothing)
        if flag === nothing
            has_unexposed = true
            return m
        end
        return flag * " " * br
    end)
    s = replace(s, _UPSTREAM_KW_EQ_BARE_RE => function (m)
        mt = match(_UPSTREAM_KW_EQ_BARE_RE, m)
        mt === nothing && return m
        kw = String(mt.captures[1])
        flag = get(kw_to_flag, kw, nothing)
        if flag === nothing
            has_unexposed = true
            return m
        end
        return flag
    end)
    return (s, has_unexposed)
end

function _rewrite_parenthetical_group(inner::AbstractString, kw_to_flag::Dict{String,String})::String
    semi_parts = split(String(inner), ';')
    kept_semi = String[]
    for sp in semi_parts
        sp_trim = strip(String(sp))
        isempty(sp_trim) && continue
        or_parts = split(sp_trim, r"\s+or\s+")
        kept_or = String[]
        for op in or_parts
            op_trim = strip(String(op))
            isempty(op_trim) && continue
            rewritten, had_unexposed = _rewrite_kw_tokens(op_trim, kw_to_flag)
            if had_unexposed && occursin(_UPSTREAM_HINT_CLAUSE_VERBS, lowercase(op_trim))
                continue
            elseif had_unexposed
                continue
            end
            push!(kept_or, rewritten)
        end
        !isempty(kept_or) && push!(kept_semi, join(kept_or, " or "))
    end
    isempty(kept_semi) && return ""
    return " (" * join(kept_semi, "; ") * ")"
end

function _cleanup_translated_prose(s::AbstractString)::String
    out = replace(String(s), r"\s{2,}" => " ")
    out = replace(out, r"\s+([.,;:!?])" => s"\1")
    out = replace(out, r";\s*\." => ".")
    out = replace(out, r"\(\s*\)" => "")
    out = replace(out, r"\s{2,}" => " ")
    out = replace(out, r"\s+([.,;:!?])" => s"\1")
    return strip(out)
end

"""
    translate_upstream_prose(text::AbstractString, spec::OpSpec) -> String

Rewrite exposed upstream Julia `kw=` / `kw=:sym` references into `spec`'s matching
`--cli-flag` syntax and strip unexposed Julia-only parenthetical or clause hints
without leaving dangling punctuation or whitespace.
"""
function translate_upstream_prose(text::AbstractString, spec::OpSpec)::String
    isempty(text) && return ""
    kw_to_flag = Dict{String,String}()
    for p in spec.params
        if p.upstream_kwarg !== nothing
            kw_to_flag[string(p.upstream_kwarg)] = p.cli_flag
        end
    end

    # 1. Process parentheticals first so unexposed Julia-only clauses drop cleanly.
    s = replace(String(text), _UPSTREAM_PAREN_RE => function (m)
        mt = match(_UPSTREAM_PAREN_RE, m)
        mt === nothing && return m
        inner = String(mt.captures[1])
        has_kw_hint = occursin(_UPSTREAM_KW_EQ_SYM_RE, inner) ||
                      occursin(_UPSTREAM_KW_EQ_BRACKET_RE, inner) ||
                      occursin(_UPSTREAM_KW_EQ_BARE_RE, inner)
        has_kw_hint || return m
        return _rewrite_parenthetical_group(inner, kw_to_flag)
    end)

    # 2. Strip trailing standalone unexposed `; pass/use/raise/select ... kw=` clauses.
    s = replace(s, r";\s*([^.;]*)" => function (m)
        mt = match(r";\s*([^.;]*)", m)
        mt === nothing && return m
        clause = strip(String(mt.captures[1]))
        has_kw_hint = occursin(_UPSTREAM_KW_EQ_SYM_RE, clause) ||
                      occursin(_UPSTREAM_KW_EQ_BRACKET_RE, clause) ||
                      occursin(_UPSTREAM_KW_EQ_BARE_RE, clause)
        has_kw_hint || return m
        rewritten, had_unexposed = _rewrite_kw_tokens(clause, kw_to_flag)
        return had_unexposed ? "" : ("; " * rewritten)
    end)

    # 3. Rewrite remaining inline exposed kw= / kw=:sym tokens.
    s, _ = _rewrite_kw_tokens(s, kw_to_flag)
    return _cleanup_translated_prose(s)
end

function _first_bag_param(spec::OpSpec)::Union{Nothing,ParamSpec}
    for p in spec.params
        p.upstream_bag && return p
    end
    return nothing
end

function _known_upstream_kwargs_for_spec(spec::OpSpec)::Set{Symbol}
    out = Set{Symbol}(spec.upstream_kwargs)
    if spec.upstream_fn !== nothing && isdefined(MEM, spec.upstream_fn)
        fn = getfield(MEM, spec.upstream_fn)
        if fn isa Function
            try
                for m in methods(fn)
                    for k in Base.kwarg_decl(m)
                        ks = String(k)
                        (startswith(ks, "_") || endswith(ks, "...")) && continue
                        push!(out, k)
                    end
                end
            catch
                # Ignore method-table introspection errors on exotic callables
            end
        end
    end
    return out
end

function _try_throw_bag_param_error(
    spec::OpSpec,
    normalized::Dict{Symbol,Any},
    k_str::String,
    raw_v,
)::Nothing
    bag_p = _first_bag_param(spec)
    bag_p === nothing && return nothing

    norm_k = replace(k_str, "-" => "_")
    esc_k = json_pointer_escape(k_str)
    bag_key = string(bag_p.name)
    esc_bag = json_pointer_escape(bag_key)
    sref = schema_uri(spec)

    if norm_k == "kwargs" && raw_v isa AbstractDict
        patch = if !haskey(normalized, bag_p.name)
            Dict{String,Any}[
                Dict{String,Any}(
                    "op" => "move",
                    "from" => "/params/$(esc_k)",
                    "path" => "/params/$(esc_bag)",
                ),
            ]
        else
            Dict{String,Any}[Dict{String,Any}("op" => "remove", "path" => "/params/$(esc_k)")]
        end
        throw(FrdcError(
            "usage/unknown-param",
            "Unknown parameter '$(k_str)' for operation '$(spec.id)'.";
            exit_code = 2,
            retryable = true,
            field = k_str,
            expected = bag_p.cli_flag,
            got = k_str,
            fix_hint = "Use '$(bag_p.cli_flag)' instead of '--kwargs'.",
            suggested_patch = patch,
            schema_ref = sref,
        ))
    end

    norm_sym = Symbol(norm_k)
    upstream_kws = _known_upstream_kwargs_for_spec(spec)
    if norm_sym in upstream_kws
        mat_v = _materialize_json(raw_v)
        existing_bag = get(normalized, bag_p.name, nothing)
        patch = if existing_bag isa AbstractDict
            Dict{String,Any}[
                Dict{String,Any}(
                    "op" => "move",
                    "from" => "/params/$(esc_k)",
                    "path" => "/params/$(esc_bag)/$(json_pointer_escape(norm_k))",
                ),
            ]
        elseif existing_bag === nothing
            Dict{String,Any}[
                Dict{String,Any}("op" => "remove", "path" => "/params/$(esc_k)"),
                Dict{String,Any}(
                    "op" => "add",
                    "path" => "/params/$(esc_bag)",
                    "value" => Dict{String,Any}(norm_k => mat_v),
                ),
            ]
        else
            Dict{String,Any}[Dict{String,Any}("op" => "remove", "path" => "/params/$(esc_k)")]
        end
        throw(FrdcError(
            "usage/unknown-param",
            "Parameter '$(k_str)' is not a top-level flag on '$(spec.id)'; nest it inside '$(bag_p.cli_flag)'.";
            exit_code = 2,
            retryable = true,
            field = k_str,
            expected = "$(bag_p.cli_flag) containing '$(norm_k)'",
            got = k_str,
            fix_hint = "Nest '$(norm_k)' inside $(bag_p.cli_flag) (e.g. $(bag_p.cli_flag) '{\"$(norm_k)\": ...}').",
            suggested_patch = patch,
            schema_ref = sref,
        ))
    end
    return nothing
end
