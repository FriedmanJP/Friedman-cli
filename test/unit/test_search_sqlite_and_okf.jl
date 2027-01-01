# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

using Test
using TOML
using JSON3
using Random
using MacroEconometricModels
using Friedman

const _SS_MEM = MacroEconometricModels
const _SS_REPO_ROOT = normpath(joinpath(@__DIR__, "..", ".."))

function _ss_eval_benchmark(queries::Vector)
    tier_hits1 = Dict{String,Int}()
    tier_hits3 = Dict{String,Int}()
    tier_rr = Dict{String,Float64}()
    tier_n = Dict{String,Int}()
    misses = String[]
    total_h1 = 0
    total_h3 = 0
    total_rr = 0.0

    for item in queries
        tier = String(item["tier"])
        q = String(item["query"])
        exp_set = Set{String}(String[String(e) for e in item["expected"]])
        res = Friedman.search_ops(q; limit = 10)
        ops = String[String(m["op"]) for m in res]

        rank = findfirst(o -> o in exp_set, ops)
        h1 = (rank !== nothing && rank == 1) ? 1 : 0
        h3 = (rank !== nothing && rank <= 3) ? 1 : 0
        rr = rank === nothing ? 0.0 : (1.0 / Float64(rank))

        tier_hits1[tier] = get(tier_hits1, tier, 0) + h1
        tier_hits3[tier] = get(tier_hits3, tier, 0) + h3
        tier_rr[tier] = get(tier_rr, tier, 0.0) + rr
        tier_n[tier] = get(tier_n, tier, 0) + 1
        total_h1 += h1
        total_h3 += h3
        total_rr += rr

        if h1 == 0
            got_top3 = isempty(ops) ? "(empty)" : join(ops[1:min(end, 3)], ", ")
            push!(misses, "[$(item["id"])/$(tier)] '$(q)' expected $(sort!(collect(exp_set))) got [$(got_top3)] (rank=$(rank))")
        end
    end

    n = length(queries)
    top1 = n == 0 ? 0.0 : Float64(total_h1) / Float64(n)
    top3 = n == 0 ? 0.0 : Float64(total_h3) / Float64(n)
    mrr10 = n == 0 ? 0.0 : total_rr / Float64(n)

    per_tier = Dict{String,NamedTuple}()
    for t in sort!(collect(keys(tier_n)))
        nt = tier_n[t]
        per_tier[t] = (
            n = nt,
            top1 = Float64(tier_hits1[t]) / Float64(nt),
            top3 = Float64(tier_hits3[t]) / Float64(nt),
            mrr10 = tier_rr[t] / Float64(nt),
        )
    end
    return (n = n, top1 = top1, top3 = top3, mrr10 = mrr10, per_tier = per_tier, misses = misses)
end

function _ss_random_utf8_4k(seed::UInt64)::String
    rng = Random.Xoshiro(seed)
    alphabet = Char[
        'a', 'z', '0', '9', ' ', '-', '.', '"', '\'', '*', '^', '(', ')', '[', ']',
        ':', ';', '/', '\\', '~', '!', '?', '&', '|', '+', '=', '_', ',', '\n', '\t',
        'é', 'ü', 'ñ', 'α', 'β', 'δ', 'λ', '日', '本', '語', '经', '济',
    ]
    io = IOBuffer()
    while position(io) < 4096
        write(io, alphabet[rand(rng, 1:length(alphabet))])
    end
    s = String(take!(io))
    return replace(s, '\0' => ' ')
end

function _ss_run_c99_search(exe::AbstractString, query::String; log_path::Union{Nothing,String} = nothing)
    cmd = Cmd(String[String(exe), "schema", "--search", query])
    pairs = Pair{String,String}["FRDC_NO_AUTOSTART" => "1", "FRDC_DAEMON" => "0"]
    if log_path !== nothing
        push!(pairs, "FRDC_SEARCH_LOG" => log_path)
    end
    out_buf = IOBuffer()
    err_buf = IOBuffer()
    proc = run(pipeline(ignorestatus(addenv(cmd, pairs...)); stdin = devnull, stdout = out_buf, stderr = err_buf))
    return (
        exit_code = Int(proc.exitcode),
        termsignal = Int(proc.termsignal),
        stdout = String(take!(out_buf)),
        stderr = String(take!(err_buf)),
    )
end

function _ss_find_python311()::Union{Nothing,String}
    candidates = Sys.iswindows() ? ("python", "python3") : ("python3", "python")
    for p in candidates
        found = Sys.which(p)
        found === nothing && continue
        ok = try
            success(pipeline(`$found -c "import tomllib, sys; sys.exit(0)"`; stdout = devnull, stderr = devnull))
        catch err
            err isa Base.IOError ? false : rethrow()
        end
        ok && return found
    end
    return nothing
end

function _ss_write_synth_okf(
    root::AbstractString;
    frdc_ver::String = "2.1.2",
    mems_compat::String = "=2.2.3",
    index_ver::String = "2.1.2",
    overview_frdc_ver::String = "2.1.2",
    overview_mems_ver::String = "2.2.3",
    feature_gen_at::String = "2026-12-27T18:05:00Z",
    feature_ver_at::String = "2026-12-27T18:45:00Z",
)
    proj_path = joinpath(root, "Project.toml")
    okf_dir = joinpath(root, "okf")
    mkpath(joinpath(okf_dir, "io"))

    write(
        proj_path,
        """
        name = "Friedman"
        version = "$(frdc_ver)"

        [compat]
        MacroEconometricModels = "$(mems_compat)"
        """,
    )

    write(
        joinpath(okf_dir, "index.md"),
        """
        ---
        okf_version: "0.3"
        title: Friedman-cli
        description: "Knowledge bundle for Friedman-cli (frdc) v$(index_ver)."
        license: Apache-2.0
        ---

        # Domains

        * [Input-Output Economics](io/index.md) - Classical IO.
        """,
    )

    write(
        joinpath(okf_dir, "overview.md"),
        """
        ---
        type: Package
        title: "Friedman-cli (frdc)"
        description: "Agent-first econometric and structural-macro CLI/MCP runtime (frdc v$(overview_frdc_ver)) over MacroEconometricModels.jl v$(overview_mems_ver)."
        resource: https://github.com/FriedmanJP/Friedman-cli/tree/62618d9d
        generated: { by: "antigravity/gemini-helium-xhigh", at: "2026-12-27T18:05:00Z" }
        verified:
          - { by: "antigravity/gemini-helium-xhigh", at: "2026-12-27T18:45:00Z" }
        ---

        Synthetic overview body.
        """,
    )

    write(
        joinpath(okf_dir, "io", "classical.md"),
        """
        ---
        type: Feature
        title: "Leontief and Ghosh Models"
        description: "Classical demand-driven Leontief and supply-driven Ghosh models."
        resource: https://github.com/FriedmanJP/Friedman-cli/blob/62618d9d/src/pillars/io.jl
        generated: { by: "antigravity/gemini-helium-xhigh", at: "$(feature_gen_at)" }
        verified:
          - { by: "antigravity/gemini-helium-xhigh", at: "$(feature_ver_at)" }
        ---

        Synthetic feature body.
        """,
    )

    return (proj_path = proj_path, okf_dir = okf_dir)
end

function _ss_run_okf_parity(
    py::AbstractString,
    script::AbstractString,
    proj_path::AbstractString,
    okf_dir::AbstractString;
    expected_version::Union{Nothing,String} = nothing,
    min_features::Int = 1,
    strict::Bool = true,
)
    args = String[String(py), String(script), "--project-toml", String(proj_path), "--okf-dir", String(okf_dir), "--min-features", string(min_features)]
    if expected_version !== nothing
        push!(args, "--expected-version", expected_version)
    end
    strict && push!(args, "--strict")
    out_buf = IOBuffer()
    err_buf = IOBuffer()
    proc = run(pipeline(ignorestatus(Cmd(args)); stdin = devnull, stdout = out_buf, stderr = err_buf))
    return (
        exit_code = Int(proc.exitcode),
        stdout = String(take!(out_buf)),
        stderr = String(take!(err_buf)),
    )
end

@testset "SQLite+FTS5 Search Benchmarks, Zero-Orphan Catalog, Self-Healing & Citation Purity (#422)" begin
    all_ops = Friedman.list_ops()
    all_op_ids = Set{String}(String[s.id for s in all_ops])
    dev_path = joinpath(_SS_REPO_ROOT, "test", "fixtures", "search_benchmark_dev.toml")
    test_path = joinpath(_SS_REPO_ROOT, "test", "fixtures", "search_benchmark_test.toml")
    catalog_path = joinpath(_SS_REPO_ROOT, "schema", "search_catalog.toml")

    @testset "1. Benchmark TOML ground-truth lint & split disjointness" begin
        @test isfile(dev_path)
        @test isfile(test_path)
        dev_toml = TOML.parsefile(dev_path)
        test_toml = TOML.parsefile(test_path)
        dev_qs = dev_toml["queries"]
        test_qs = test_toml["queries"]

        @test length(dev_qs) == 80
        @test length(test_qs) >= 64
        @test get(test_toml, "frozen", false) === true

        missing_ops = String[]
        seen_ids = Set{String}()
        seen_queries = Set{String}()
        dups = String[]

        for (label, qs) in (("dev", dev_qs), ("test", test_qs))
            for item in qs
                qid = String(item["id"])
                qk = lowercase(strip(String(item["query"])))
                (qid in seen_ids) && push!(dups, "dup id $(label):$(qid)")
                (qk in seen_queries) && push!(dups, "dup query $(label):$(qk)")
                push!(seen_ids, qid)
                push!(seen_queries, qk)
                exps = item["expected"]
                @test !isempty(exps)
                for e in exps
                    es = String(e)
                    (es in all_op_ids) || push!(missing_ops, "$(label):$(qid) -> $(es)")
                end
            end
        end
        @test isempty(missing_ops)
        @test isempty(dups)
    end

    @testset "2. Held-out release gates (Top-1 >= 0.85, Top-3 >= 0.95, MRR@10 >= 0.88)" begin
        test_qs = TOML.parsefile(test_path)["queries"]
        metrics = _ss_eval_benchmark(test_qs)
        println("[search_benchmark_test] overall (n=$(metrics.n)): Top-1=$(round(metrics.top1; digits=4)) Top-3=$(round(metrics.top3; digits=4)) MRR@10=$(round(metrics.mrr10; digits=4))")
        for t in sort!(collect(keys(metrics.per_tier)))
            tm = metrics.per_tier[t]
            println("[search_benchmark_test]   tier $(t) (n=$(tm.n)): Top-1=$(round(tm.top1; digits=4)) Top-3=$(round(tm.top3; digits=4)) MRR@10=$(round(tm.mrr10; digits=4))")
        end
        if !isempty(metrics.misses)
            println("[search_benchmark_test] non-Top-1 entries ($(length(metrics.misses))):")
            for msg in metrics.misses
                println("  ", msg)
            end
        end
        @test metrics.top1 >= 0.85
        @test metrics.top3 >= 0.95
        @test metrics.mrr10 >= 0.88
    end

    @testset "3. Dev regression suite (80 queries + targeted fixes)" begin
        dev_qs = TOML.parsefile(dev_path)["queries"]
        metrics = _ss_eval_benchmark(dev_qs)
        println("[search_benchmark_dev] overall (n=$(metrics.n)): Top-1=$(round(metrics.top1; digits=4)) Top-3=$(round(metrics.top3; digits=4)) MRR@10=$(round(metrics.mrr10; digits=4))")
        for t in sort!(collect(keys(metrics.per_tier)))
            tm = metrics.per_tier[t]
            println("[search_benchmark_dev]   tier $(t) (n=$(tm.n)): Top-1=$(round(tm.top1; digits=4)) Top-3=$(round(tm.top3; digits=4)) MRR@10=$(round(tm.mrr10; digits=4))")
        end

        r_did = Friedman.search_ops("did"; limit = 5)
        @test !isempty(r_did) && r_did[1]["op"] == "estimate.regression.did"

        r_lp = Friedman.search_ops("lp"; limit = 5)
        @test !isempty(r_lp) && r_lp[1]["op"] == "estimate.multivariate.lp"

        r_fe = Friedman.search_ops("fe"; limit = 5)
        @test !isempty(r_fe) && r_fe[1]["op"] == "estimate.regression.panel-reg"
        @test r_fe[1]["implied_params"] isa AbstractDict && r_fe[1]["implied_params"]["model"] == "fe"

        r_reg = Friedman.search_ops("regression"; limit = 5)
        @test !isempty(r_reg) && r_reg[1]["op"] == "estimate.regression.reg"

        r_gap = Friedman.search_ops("output gap"; limit = 5)
        @test !isempty(r_gap) && r_gap[1]["op"] in ("filter.hp", "filter.hamilton", "filter.beveridge-nelson", "filter.boosted-hp", "filter.baxter-king")

        r_lag = Friedman.search_ops("select optimal lag length for var"; limit = 5)
        @test !isempty(r_lag) && r_lag[1]["op"] == "select.lag-order"

        r_tex = Friedman.search_ops("export latex publication regression table"; limit = 5)
        @test !isempty(r_tex) && r_tex[1]["op"] == "report"
    end

    @testset "4. Negative, short-token & adversarial FTS5 fuzz inputs" begin
        false_strict = String[]
        for neg_q in ("thanks", "controls", "ol", "er", "ip", "aria", "vars")
            res = Friedman.search_ops(neg_q; limit = 10)
            for m in res
                if get(m, "match_tier", "") == "strict_alias"
                    push!(false_strict, "$(neg_q) -> $(m["op"])")
                end
            end
        end
        @test isempty(false_strict)

        # fe vs fevd separation (no prefix collision)
        r_fe = Friedman.search_ops("fe"; limit = 5)
        r_fevd = Friedman.search_ops("fevd"; limit = 5)
        @test !isempty(r_fe) && r_fe[1]["op"] == "estimate.regression.panel-reg"
        @test !isempty(r_fevd) && r_fevd[1]["op"] == "fevd"
        @test r_fe[1]["op"] != r_fevd[1]["op"]

        # FTS5 syntax injection & 4 KiB random UTF-8 fuzz: zero FTS5 errors, zero strict boosts
        fuzz_str = _ss_random_utf8_4k(UInt64(20260422))
        @test ncodeunits(fuzz_str) >= 4096
        @test !occursin('\0', fuzz_str)

        adv_inputs = String[
            "'\"NEAR/3 *",
            "\"unclosed",
            "NEAR(a b, 2)",
            "AND OR NOT ^ *",
            "!!!",
            "***",
            fuzz_str,
        ]
        for aq in adv_inputs
            res = Friedman.search_ops(aq; limit = 10)
            @test res isa Vector{Dict{String,Any}}
            for m in res
                @test get(m, "match_tier", "") != "strict_alias"
            end
        end
    end

    @testset "5. 461/461 zero-orphan check on schema/search_catalog.toml" begin
        @test isfile(catalog_path)
        cat = TOML.parsefile(catalog_path)
        cat_ops = get(cat, "ops", Dict{String,Any}())
        cat_concepts = get(cat, "concepts", Dict{String,Any}())

        @test length(all_op_ids) >= 461
        orphans = String[]
        bad_concepts = String[]
        stale = String[]

        for oid in sort!(collect(all_op_ids))
            if !haskey(cat_ops, oid)
                push!(orphans, oid)
            else
                cid = strip(string(get(cat_ops[oid], "concept", "")))
                if isempty(cid) || !haskey(cat_concepts, cid)
                    push!(bad_concepts, "$(oid) -> '$(cid)'")
                end
            end
        end
        for oid in sort!(collect(keys(cat_ops)))
            (oid in all_op_ids) || push!(stale, oid)
        end
        @test isempty(orphans)
        @test isempty(bad_concepts)
        @test isempty(stale)
    end

    @testset "6. Virtual-ID alias self-healing & opt-in FRDC_SEARCH_LOG capture" begin
        s_ols = Friedman.suggest_unknown_op_error("estimate.regression.ols")
        @test s_ols.retryable === false && s_ols.fixable_by_args === true
        @test s_ols.suggested_patch !== nothing
        @test any(p -> get(p, "op", "") == "replace" && get(p, "path", "") == "/op" && get(p, "value", "") == "estimate.regression.reg", s_ols.suggested_patch)

        s_dm = Friedman.suggest_unknown_op_error("test.dm")
        @test s_dm.retryable === false && s_dm.fixable_by_args === true
        @test s_dm.suggested_patch !== nothing
        @test any(p -> get(p, "op", "") == "replace" && get(p, "path", "") == "/op" && get(p, "value", "") == "test.diebold-mariano", s_dm.suggested_patch)

        s_fe = Friedman.suggest_unknown_op_error("estimate.panel.fe")
        @test s_fe.retryable === false && s_fe.fixable_by_args === true
        @test s_fe.suggested_patch !== nothing
        @test any(p -> get(p, "op", "") == "replace" && get(p, "path", "") == "/op" && get(p, "value", "") == "estimate.regression.panel-reg", s_fe.suggested_patch)
        @test any(p -> get(p, "op", "") == "add" && get(p, "path", "") == "/params/model" && get(p, "value", "") == "fe", s_fe.suggested_patch)

        built = fixture_c99_thin_wrapper()
        if built === nothing
            @test built === nothing
        else
            @test built.exit_code == 0 && built.termsignal == 0
            mktempdir() do log_dir
                log_file = joinpath(log_dir, "search_events.ndjson")
                r_off = _ss_run_c99_search(built.wrapper, "bvar")
                @test r_off.exit_code == 0 && r_off.termsignal == 0
                @test !isfile(log_file)

                r_empty = _ss_run_c99_search(built.wrapper, "bvar"; log_path = "")
                @test r_empty.exit_code == 0 && r_empty.termsignal == 0
                @test !isfile(log_file)

                r_on = _ss_run_c99_search(built.wrapper, "bvar"; log_path = log_file)
                @test r_on.exit_code == 0 && r_on.termsignal == 0
                @test isfile(log_file)
                lines = filter(!isempty, split(read(log_file, String), '\n'))
                @test length(lines) == 1
                ev = JSON3.read(lines[1])
                @test String(ev["event"]) == "search"
                @test String(ev["query"]) == "bvar"
                @test Int(ev["count"]) >= 1
                @test String(ev["top_op"]) == "estimate.multivariate.bvar"
            end
        end
    end

    @testset "7. Citation purity via assert_refs_catalog_parity" begin
        ts = fixture_ts_data()
        y = ts.data[:, 1]
        X = hcat(ones(size(ts.data, 1)), ts.data[:, 2:3])
        reg = _SS_MEM.estimate_reg(y, X; varnames = ["const", "y2", "y3"], depvar = "y1")

        wt = _SS_MEM.test_white(reg)
        rt = _SS_MEM.test_reset(reg)
        w_keys = assert_refs_catalog_parity("test.white", wt; catalog_path = catalog_path)
        r_keys = assert_refs_catalog_parity("test.reset", rt; catalog_path = catalog_path)
        @test w_keys isa Vector{String} && !isempty(w_keys)
        @test r_keys isa Vector{String} && !isempty(r_keys)
        @test Set(w_keys) != Set(r_keys)

        Xp = ts.data[:, 2:3]
        lm = _SS_MEM.estimate_lasso(y, Xp; varnames = ["y2", "y3"], depvar = "y1")
        rm = _SS_MEM.estimate_ridge(y, Xp; varnames = ["y2", "y3"], depvar = "y1")
        l_keys = assert_refs_catalog_parity("estimate.regression.lasso", lm; catalog_path = catalog_path)
        rd_keys = assert_refs_catalog_parity("estimate.regression.ridge", rm; catalog_path = catalog_path)
        @test l_keys isa Vector{String} && !isempty(l_keys)
        @test rd_keys isa Vector{String} && !isempty(rd_keys)
        @test Set(l_keys) != Set(rd_keys)
    end

    @testset "8. Release OKF parity preflight verifier (tools/verify_okf_release_parity.py)" begin
        verifier = joinpath(_SS_REPO_ROOT, "tools", "verify_okf_release_parity.py")
        @test isfile(verifier)
        py = _ss_find_python311()
        @test py !== nothing

        if py !== nothing
            mktempdir() do tmp
                # (a) Valid matching synthetic OKF v0.3 bundle
                valid = _ss_write_synth_okf(joinpath(tmp, "valid"))
                r_ok = _ss_run_okf_parity(
                    py,
                    verifier,
                    valid.proj_path,
                    valid.okf_dir;
                    expected_version = "2.1.2",
                    min_features = 1,
                    strict = true,
                )
                @test r_ok.exit_code == 0
                parsed = JSON3.read(strip(r_ok.stdout))
                @test String(parsed["status"]) == "ok"
                @test String(parsed["frdc_version"]) == "2.1.2"
                @test String(parsed["mems_version"]) == "2.2.3"
                @test Int(parsed["feature_count"]) == 1

                # (b) Mismatched --expected-version
                r_exp = _ss_run_okf_parity(
                    py,
                    verifier,
                    valid.proj_path,
                    valid.okf_dir;
                    expected_version = "2.1.3",
                    min_features = 1,
                    strict = true,
                )
                @test r_exp.exit_code != 0
                @test !isempty(strip(r_exp.stderr))

                # (c) Stale OKF index.md (frdc v2.1.0 while Project.toml is 2.1.2)
                stale_idx = _ss_write_synth_okf(joinpath(tmp, "stale_idx"); index_ver = "2.1.0")
                r_idx = _ss_run_okf_parity(
                    py,
                    verifier,
                    stale_idx.proj_path,
                    stale_idx.okf_dir;
                    expected_version = "2.1.2",
                    min_features = 1,
                    strict = true,
                )
                @test r_idx.exit_code != 0
                @test !isempty(strip(r_idx.stderr))

                # (d) Stale MacroEconometricModels.jl v2.2.0 in overview.md
                stale_mem = _ss_write_synth_okf(joinpath(tmp, "stale_mem"); overview_mems_ver = "2.2.0")
                r_mem = _ss_run_okf_parity(
                    py,
                    verifier,
                    stale_mem.proj_path,
                    stale_mem.okf_dir;
                    expected_version = "2.1.2",
                    min_features = 1,
                    strict = true,
                )
                @test r_mem.exit_code != 0
                @test !isempty(strip(r_mem.stderr))

                # (e) Unverified I204 type: Feature concept (verified.at < generated.at)
                unverified = _ss_write_synth_okf(
                    joinpath(tmp, "unverified");
                    feature_gen_at = "2026-12-27T19:00:00Z",
                    feature_ver_at = "2026-12-27T18:45:00Z",
                )
                r_unv_strict = _ss_run_okf_parity(
                    py,
                    verifier,
                    unverified.proj_path,
                    unverified.okf_dir;
                    expected_version = "2.1.2",
                    min_features = 1,
                    strict = true,
                )
                @test r_unv_strict.exit_code != 0
                @test !isempty(strip(r_unv_strict.stderr))

                r_unv_loose = _ss_run_okf_parity(
                    py,
                    verifier,
                    unverified.proj_path,
                    unverified.okf_dir;
                    expected_version = "2.1.2",
                    min_features = 1,
                    strict = false,
                )
                @test r_unv_loose.exit_code == 0
                parsed_loose = JSON3.read(strip(r_unv_loose.stdout))
                @test String(parsed_loose["status"]) == "ok"
                @test Int(parsed_loose["feature_count"]) == 1
            end
        end
    end
end
