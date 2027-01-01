# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

function _repro_sanitize(val)
    val === nothing && return nothing
    val isa Missing && return nothing
    if val isa Union{Bool,Integer,AbstractFloat,AbstractString}
        return val
    elseif val isa Symbol
        return String(val)
    elseif val isa VersionNumber
        return string(val)
    elseif val isa Dates.AbstractTime
        return string(val)
    elseif val isa AbstractDict
        out = Dict{String,Any}()
        for (k, v) in val
            out[string(k)] = _repro_sanitize(v)
        end
        return out
    elseif val isa AbstractVector || val isa Tuple
        return Any[_repro_sanitize(v) for v in val]
    else
        return string(val)
    end
end

function _resolve_live_blas_config()::String
    for fn in (LinearAlgebra.BLAS.lbt_get_config, LinearAlgebra.BLAS.get_config)
        try
            cfg = replace(strip(string(fn())), r"\s+" => " ")
            !isempty(cfg) && return cfg
        catch
        end
    end
    return "unknown"
end

function _normalize_repro_pkg_version(raw)::String
    s = strip(string(raw === nothing ? "" : raw))
    return (isempty(s) || lowercase(s) == "unknown") ? MEMS_VERSION : s
end

function _normalize_repro_julia_version(raw)::String
    s = strip(string(raw === nothing ? "" : raw))
    return (isempty(s) || lowercase(s) == "unknown") ? frdc_build_info().julia_version : s
end

function _normalize_repro_blas_config(raw)::String
    s = strip(string(raw === nothing ? "" : raw))
    return (isempty(s) || lowercase(s) == "unknown") ? _resolve_live_blas_config() : s
end

function _normalize_manifest_dict!(out::Dict{String,Any})::Dict{String,Any}
    haskey(out, "package_version") && (out["package_version"] = _normalize_repro_pkg_version(out["package_version"]))
    haskey(out, "julia_version") && (out["julia_version"] = _normalize_repro_julia_version(out["julia_version"]))
    haskey(out, "blas_config") && (out["blas_config"] = _normalize_repro_blas_config(out["blas_config"]))
    return out
end

function _raw_manifest_dict(m)::Dict{String,Any}
    m === nothing && return Dict{String,Any}()
    if m isa AbstractDict
        out = Dict{String,Any}()
        for (k, v) in m
            out[string(k)] = _repro_sanitize(v)
        end
        return out
    end
    target = m
    if !(m isa MEM.ReproManifest)
        if hasmethod(MEM.manifest, Tuple{typeof(m)})
            extracted = MEM.manifest(m)
            extracted === nothing && return Dict{String,Any}()
            target = extracted
        end
    end
    out = Dict{String,Any}()
    for prop in propertynames(target)
        val = try
            getproperty(target, prop)
        catch
            nothing
        end
        out[String(prop)] = _repro_sanitize(val)
    end
    return out
end

function _stamp_jld2_header!(hdr::AbstractDict)::Dict{String,Any}
    bi = frdc_build_info()
    out = Dict{String,Any}(String(k) => v for (k, v) in hdr)
    out["package_version"] = _normalize_repro_pkg_version(get(out, "package_version", bi.mems_version))
    raw_jv = strip(string(get(out, "julia_version", "")))
    out["julia_version"] = _bi_is_known(raw_jv) ? raw_jv : bi.julia_version
    out["cli_version"] = bi.cli_version
    out["cli_git_sha"] = bi.cli_git_sha
    out["mems_version"] = bi.mems_version
    out["mems_tree_sha1"] = bi.mems_tree_sha1
    if haskey(out, "manifest") && out["manifest"] isa AbstractDict
        man = Dict{String,Any}(String(k) => v for (k, v) in out["manifest"])
        out["manifest"] = _normalize_manifest_dict!(man)
    end
    return out
end

function _encode_stamped_single(obj, fallback_tmp::String, note::String, compress::Bool)::Tuple{Dict{String,Any},Any}
    if isdefined(MEM, :_build_container) && isdefined(MEM, :_split_header_payload)
        eh, ep = MEM._split_header_payload(MEM._build_container(obj; note = note))
        return (_stamp_jld2_header!(eh), ep)
    end
    MEM.save_model(obj, fallback_tmp; note = note, compress = compress)
    return _jldopen_read(fallback_tmp) do sf
        (_stamp_jld2_header!(sf["header"]), sf["payload"])
    end
end

function _write_stamped_single_jld2(obj, dest::String, note::String, compress::Bool)::Nothing
    tmp_raw = _stage_path(dest; ext = ".raw.jld2")
    try
        _with_jld2_io() do
            eh, ep = _encode_stamped_single(obj, tmp_raw, note, compress)
            _jldopen_write(dest; compress = compress) do dst_f
                dst_f["header"] = eh
                dst_f["payload"] = ep
            end
        end
    finally
        isfile(tmp_raw) && try rm(tmp_raw; force = true) catch; end
    end
    return nothing
end

function _normalize_provenance_dict!(d::Dict{String,Any}, bi)::Dict{String,Any}
    d["package_version"] = _normalize_repro_pkg_version(get(d, "package_version", bi.mems_version))
    d["julia_version"] = haskey(d, "julia_version") ? _normalize_repro_julia_version(d["julia_version"]) : bi.julia_version
    d["cli_version"] = _bi_clean_field(get(d, "cli_version", nothing), bi.cli_version)
    d["cli_git_sha"] = _bi_clean_field(get(d, "cli_git_sha", nothing), bi.cli_git_sha)
    d["mems_version"] = _bi_clean_field(get(d, "mems_version", nothing), bi.mems_version)
    raw_tree = get(d, "mems_tree_sha1", nothing)
    tree_str = raw_tree === nothing ? "" : strip(string(raw_tree))
    d["mems_tree_sha1"] = _bi_is_known(tree_str) ? tree_str : bi.mems_tree_sha1
    if haskey(d, "manifest") && d["manifest"] isa AbstractDict
        man = d["manifest"] isa Dict{String,Any} ? d["manifest"] : Dict{String,Any}(string(k) => v for (k, v) in d["manifest"])
        d["manifest"] = _normalize_manifest_dict!(man)
    end
    return d
end

function _normalize_handle_info!(d::Dict{String,Any})::Dict{String,Any}
    bi = frdc_build_info()
    _normalize_provenance_dict!(d, bi)
    entries = get(d, "entries", nothing)
    if entries isa AbstractDict
        for (ek, ev) in entries
            if ev isa AbstractDict
                em = ev isa Dict{String,Any} ? ev : Dict{String,Any}(string(k) => v for (k, v) in ev)
                entries[ek] = _normalize_provenance_dict!(em, bi)
            end
        end
    end
    return d
end

"""
    manifest_to_dict(m) -> Dict{String,Any}

Extract a JSON-safe dictionary from a `MacroEconometricModels.ReproManifest`, a
manifest-bearing result object, or a serialized manifest dictionary. Inspects
properties defensively via `propertynames`/`getproperty` for forward compatibility.
"""
function manifest_to_dict(m)::Dict{String,Any}
    return _normalize_manifest_dict!(_raw_manifest_dict(m))
end

function _diff_dict_recursive!(
    diffs::Dict{String,Any},
    d1::AbstractDict,
    d2::AbstractDict,
    prefix::String,
    include_timestamp::Bool,
)::Nothing
    all_keys = sort!(collect(union(Set(String[string(k) for k in keys(d1)]),
                                   Set(String[string(k) for k in keys(d2)]))))
    for k in all_keys
        path = isempty(prefix) ? k : (prefix * "." * k)
        if !include_timestamp && path == "timestamp"
            continue
        end
        has1 = haskey(d1, k)
        has2 = haskey(d2, k)
        v1 = has1 ? d1[k] : nothing
        v2 = has2 ? d2[k] : nothing
        if v1 isa AbstractDict && v2 isa AbstractDict
            _diff_dict_recursive!(diffs, v1, v2, path, include_timestamp)
        elseif !isequal(v1, v2) || (has1 != has2)
            diffs[path] = Dict{String,Any}("left" => v1, "right" => v2)
        end
    end
    return nothing
end

"""
    diff_manifests(m1::AbstractDict, m2::AbstractDict; include_timestamp::Bool=false) -> Dict{String,Any}

Compare two manifest dictionaries recursively and return a structured summary
containing `matched`, `n_diffs`, and field-level `diffs`.
"""
const _PROVENANCE_DIFF_KEYS = ("package_version", "cli_version", "cli_git_sha")

function _has_ambiguous_provenance(n1::AbstractDict, n2::AbstractDict)::Bool
    for k in _PROVENANCE_DIFF_KEYS
        for d in (n1, n2)
            if haskey(d, k)
                v = d[k]
                if v === nothing || !_bi_is_known(string(v))
                    return true
                end
            end
        end
    end
    return false
end

function diff_manifests(
    m1::AbstractDict,
    m2::AbstractDict;
    include_timestamp::Bool = false,
)::Dict{String,Any}
    n1 = _raw_manifest_dict(m1)
    n2 = _raw_manifest_dict(m2)
    diffs = Dict{String,Any}()
    _diff_dict_recursive!(diffs, n1, n2, "", include_timestamp)
    res = Dict{String,Any}(
        "matched" => isempty(diffs),
        "n_diffs" => length(diffs),
        "diffs" => diffs,
    )
    _has_ambiguous_provenance(n1, n2) && (res["provenance_ambiguous"] = true)
    return res
end

function diff_manifests(m1, m2; include_timestamp::Bool = false)::Dict{String,Any}
    return diff_manifests(_raw_manifest_dict(m1), _raw_manifest_dict(m2); include_timestamp = include_timestamp)
end

function _repro_call_lines(tname::String, m::AbstractDict)::Vector{String}
    tname == "ImpulseResponse" && return String[
        "model = load_model(\"source_model.jld2\")  # source VARModel or PVARModel",
        "rep = reproduce(obj, model)",
    ]
    tname == "DIDResult" && return String[
        "pd = load_model(\"source_panel.jld2\")  # source PanelData",
        "rep = reproduce(obj, pd)",
    ]
    tname == "MSForecast" && return String[
        "model = load_model(\"source_ms_model.jld2\")  # source MSModel",
        "rep = reproduce(obj, model)",
    ]
    tname == "STARForecast" && return String[
        "model = load_model(\"source_star_model.jld2\")  # source STARModel",
        "rep = reproduce(obj, model)",
    ]
    tname == "ThresholdForecast" && return String[
        "model = load_model(\"source_threshold_model.jld2\")  # source ThresholdModel",
        "rep = reproduce(obj, model)",
    ]
    tname == "HansenLinearityTest" && return String[
        "y, X, q = load_model(\"source_linearity_inputs.jld2\")  # original (y, X, q) data",
        "rep = reproduce(obj, y, X, q)",
    ]
    tname == "OPPResult" && return String[
        "fc, ce, loss = load_model(\"source_opp_inputs.jld2\")  # (PolicyForecast, PolicyCausalEffects, PolicyLoss)",
        "rep = reproduce(obj, fc, ce, loss)",
    ]
    tname == "ConstrainedOPPResult" && return String[
        "fc, ce, loss = load_model(\"source_opp_inputs.jld2\")  # (PolicyForecast, PolicyCausalEffects, PolicyLoss)",
        "constraints = nothing  # optional Vector{OPPConstraint}; inferred from manifest for PathFloorConstraint",
        "rep = reproduce(obj, fc, ce, loss, constraints)",
    ]
    tname == "PolicyCausalEffects" && return String[
        "source = load_model(\"source_causal_model.jld2\")  # source model (VAR/LP/SVAR/DSGE/HANK) or (members, probs)",
        "rep = reproduce(obj, source)",
    ]
    tname == "MultipleImputationData" && return String[
        "rep = reproduce(obj)  # rebuilds from obj.original_data; or pass original container: reproduce(obj, data)",
    ]
    tname == "BayesianDSGESimulation" && return String[
        "post = load_model(\"source_bayesian_dsge.jld2\")  # source BayesianDSGE",
        "rep = reproduce(obj, post)",
    ]
    tname == "GrowthAtRiskResult" && return String[
        "source = load_model(\"source_gar.jld2\")  # original data matrix X or QuantileFactorGrid",
        "rep = reproduce(obj, source)",
    ]
    (tname == "SovereignMoments" || tname == "SovereignEventStudy") && return String[
        "sol = load_model(\"source_sovereign_solution.jld2\")  # source SovereignDefaultSolution",
        "rep = reproduce(obj, sol)",
    ]
    tname == "QFMICResult" && return String[
        "X = load_model(\"source_panel_matrix.jld2\")  # original panel matrix X",
        "rep = reproduce(obj, X)",
    ]
    tname == "GMMMomentSelectionResult" && return String[
        "model = load_model(\"source_var_model.jld2\")  # source VARModel",
        "rep = reproduce(obj, model)",
    ]
    if tname == "FHLZModel"
        st = get(m, "settings", nothing)
        if st isa AbstractDict && get(st, "has_missing", false) === true
            return String[
                "X_raw = load_model(\"source_raw_panel.jld2\")  # raw pre-imputation panel X_raw (allow_missing=true)",
                "rep = reproduce(obj, X_raw)",
            ]
        end
    end
    return String["rep = reproduce(obj)"]
end

"""
    export_julia_script(meta::AbstractDict) -> String

Generate a clean standalone Julia reproduction script for a saved `.jld2` handle
from its inspected metadata or manifest dictionary, emitting multi-argument
`reproduce(obj, source)` templates for source-dependent result types.
"""
function export_julia_script(meta::AbstractDict)::String
    bi = frdc_build_info()
    m_raw = get(meta, "manifest", nothing)
    m = m_raw isa AbstractDict ? manifest_to_dict(m_raw) : manifest_to_dict(meta)
    path_str = string(get(meta, "path", "model.jld2"))
    key_val = get(meta, "key", nothing)
    tname = string(get(meta, "type", "Handle"))
    pkg_ver = _normalize_repro_pkg_version(get(m, "package_version", get(meta, "mems_version", get(meta, "package_version", bi.mems_version))))
    jl_ver = _normalize_repro_julia_version(get(m, "julia_version", get(meta, "julia_version", bi.julia_version)))
    cli_ver = _bi_clean_field(get(meta, "cli_version", nothing), bi.cli_version)
    cli_git = _bi_clean_field(get(meta, "cli_git_sha", nothing), bi.cli_git_sha)
    mems_ver = _bi_clean_field(get(meta, "mems_version", nothing), pkg_ver)
    raw_tree = get(meta, "mems_tree_sha1", nothing)
    mems_tree = (raw_tree !== nothing && _bi_is_known(string(raw_tree))) ? strip(string(raw_tree)) : bi.mems_tree_sha1
    n_threads = get(m, "n_threads", Threads.nthreads())
    blas_threads = get(m, "blas_threads", 1)
    blas_cfg = _normalize_repro_blas_config(get(m, "blas_config", "unknown"))
    rng_type = string(get(m, "rng_type", "Xoshiro"))
    seed_val = get(m, "seed", nothing)
    ts = string(get(m, "timestamp", get(meta, "created", "")))
    raw_mems_sha = strip(string(get(m, "git_sha", "")))
    mems_prov = if _bi_is_known(raw_mems_sha)
        raw_mems_sha
    elseif _bi_is_known(mems_tree)
        "registry tree " * first(mems_tree, min(12, ncodeunits(mems_tree)))
    else
        "registry release"
    end
    payload_sha = get(meta, "payload_sha256", nothing)
    data_sha = get(m, "data_sha256", nothing)
    spec_sha = get(m, "spec_sha256", nothing)

    io = IOBuffer()
    println(io, "# Standalone reproduction script generated by Friedman-cli")
    println(io, "# Handle type: ", tname)
    !isempty(ts) && println(io, "# Captured: ", ts)
    println(io, "# CLI Build: frdc v", cli_ver, _bi_is_known(cli_git) ? " (" * cli_git * ")" : "")
    println(io, "# MEMs Version: MacroEconometricModels v", mems_ver, " (", mems_prov, ")")
    println(io, "# Environment: MacroEconometricModels v", pkg_ver, " | Julia ", jl_ver,
            " | Threads=", n_threads, " | BLAS=", blas_threads, " (", blas_cfg, ")")
    println(io, "# RNG: ", rng_type, " | seed=", seed_val === nothing ? "none (deterministic)" : string(seed_val))
    payload_sha !== nothing && println(io, "# payload_sha256: ", payload_sha)
    data_sha !== nothing && println(io, "# data_sha256: ", data_sha)
    spec_sha !== nothing && println(io, "# spec_sha256: ", spec_sha)
    println(io, "# Run: JULIA_NUM_THREADS=", n_threads, " julia --project=. reproduce.jl")
    println(io)
    println(io, "using MacroEconometricModels")
    println(io)
    if key_val !== nothing && !isempty(string(key_val))
        println(io, "obj = load_model(", repr(path_str), ", ", repr(string(key_val)), "; verify_integrity=true)")
    else
        println(io, "obj = load_model(", repr(path_str), "; verify_integrity=true)")
    end
    println(io, "if has_manifest(obj)")
    for line in _repro_call_lines(tname, m)
        println(io, "    ", line)
    end
    println(io, "    report(rep)")
    println(io, "    if !(hasproperty(rep, :matched) && rep.matched === true)")
    println(io, "        println(stderr, \"Reproduction mismatch\")")
    println(io, "        exit(1)")
    println(io, "    end")
    println(io, "else")
    println(io, "    report(obj)")
    println(io, "end")
    return String(take!(io))
end
