# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

const _STEM_PROTECTED = Dict{String,Bool}(
    "ols" => true, "wls" => true, "gls" => true, "fgls" => true,
    "2sls" => true, "3sls" => true, "iv" => true, "lp" => true,
    "var" => true, "bvar" => true, "svar" => true, "pvar" => true, "qvar" => true,
    "irf" => true, "fevd" => true, "hd" => true, "ms" => true, "sv" => true,
    "hp" => true, "bk" => true, "pp" => true, "za" => true, "fe" => true, "re" => true,
    "ar" => true, "ma" => true, "df" => true, "kpss" => true, "ers" => true,
    "ips" => true, "cips" => true, "llc" => true, "gmm" => true, "smm" => true,
    "sur" => true, "did" => true, "rdd" => true, "kde" => true, "gph" => true,
    "hsic" => true, "aic" => true, "bic" => true, "hqic" => true, "dfm" => true,
    "gdfm" => true, "qfm" => true, "pca" => true, "favar" => true, "qfavar" => true,
    "dsge" => true, "hank" => true, "rbc" => true, "nk" => true, "olg" => true,
    "dmp" => true, "sam" => true, "ssj" => true, "hjb" => true, "kfe" => true,
    "opp" => true, "ri" => true, "arfima" => true, "arima" => true, "arma" => true,
    "sarima" => true, "ardl" => true, "nardl" => true, "midas" => true,
    "arch" => true, "garch" => true, "egarch" => true, "igarch" => true,
    "aparch" => true, "figarch" => true, "cgarch" => true, "dcc" => true,
    "ccc" => true, "bekk" => true, "setar" => true, "star" => true,
    "vecm" => true, "svec" => true, "acf" => true, "pacf" => true, "ccf" => true,
    "gar" => true, "vif" => true, "irr" => true, "ame" => true,
    "cusum" => true, "cusumsq" => true, "sadf" => true, "gsadf" => true,
    "dfgls" => true, "hegy" => true, "panic" => true, "nw" => true, "hac" => true,
    "varhac" => true, "lowess" => true, "lasso" => true, "tobit" => true,
    "logit" => true, "probit" => true, "ologit" => true, "oprobit" => true,
    "mlogit" => true, "poisson" => true, "negbin" => true, "qreg" => true,
    "truncreg" => true, "cointreg" => true, "pmg" => true,
    "sims" => true, "arias" => true, "smets" => true, "wouters" => true,
    "lewis" => true, "andrews" => true, "phillips" => true, "ouliaris" => true,
    "series" => true, "news" => true, "cross" => true, "bias" => true,
    "loss" => true, "gauss" => true, "status" => true, "focus" => true,
    "basis" => true, "analysis" => true, "hypothesis" => true,
)

function _stem_search_token(tok::AbstractString)::String
    s = lowercase(String(tok))
    (length(s) < 4 || haskey(_STEM_PROTECTED, s)) && return s
    if endswith(s, "ies") && length(s) > 4
        return s[1:(end - 3)] * "y"
    elseif endswith(s, "sses")
        return s[1:(end - 2)]
    elseif endswith(s, "ches") || endswith(s, "shes") || endswith(s, "xes")
        return s[1:(end - 2)]
    elseif endswith(s, "s") && !endswith(s, "ss") && !endswith(s, "us") && !endswith(s, "is")
        return s[1:(end - 1)]
    end
    return s
end

function _tokenize_search(text::AbstractString)::Vector{String}
    return String[
        String(t) for t in split(lowercase(String(text)), r"[^a-z0-9]+") if !isempty(t)
    ]
end

function _tokenize_stemmed(text::AbstractString)::Vector{String}
    return String[_stem_search_token(t) for t in _tokenize_search(text)]
end

const _OP_SEARCH_KEYWORDS = Dict{String,String}(
    "estimate.regression.reg" => "ols ordinary least squares linear regression wls weighted least squares gls hc0 hc1 hc2 hc3 hac newey west cluster conley",
    "estimate.regression.iv" => "2sls tsls two stage least squares instrumental variables iv liml fuller kclass endogeneity",
    "estimate.regression.3sls" => "3sls three stage least squares system iv",
    "estimate.regression.sur" => "sur seemingly unrelated regressions zellner",
    "estimate.regression.panel-reg" => "fixed effects random effects within between pooled fe re twoway panel regression fgls hdfe",
    "estimate.regression.panel-iv" => "arellano bond blundell bond system gmm difference gmm dynamic panel iv",
    "estimate.regression.did" => "difference in differences did diff in diff callaway santanna sant anna staggered treatment twfe",
    "estimate.regression.did-event-study" => "event study dynamic did pre trends leads lags",
    "estimate.regression.did-lp" => "local projection did lpdid dube",
    "estimate.regression.gmm" => "generalized method of moments gmm hansen",
    "estimate.regression.qreg" => "quantile regression median regression lad koenker",
    "estimate.regression.logit" => "logistic regression binary logit",
    "estimate.regression.probit" => "probit binary choice regression",
    "estimate.regression.rdd" => "regression discontinuity design rdd sharp fuzzy",
    "estimate.regression.heckman" => "heckman selection bias two step",
    "estimate.multivariate.var" => "vector autoregression var sims multivariate time series",
    "estimate.multivariate.bvar" => "bayesian var bvar minnesota prior litterman gibbs posterior",
    "estimate.multivariate.vecm" => "vector error correction model vecm cointegration error correction",
    "estimate.multivariate.svar" => "structural var svar structural vector autoregression",
    "estimate.multivariate.pvar" => "panel var pvar panel vector autoregression arellano bond",
    "estimate.multivariate.lp" => "local projections lp jorda impulse response",
    "estimate.multivariate.lp-iv" => "local projections iv lpiv instrumental variable",
    "estimate.multivariate.factors" => "principal components pca static factor model bai ng",
    "estimate.multivariate.dynamic-factors" => "dynamic factor model dfm kalman state space stock watson",
    "estimate.multivariate.favar" => "factor augmented var favar bernanke boivin eliasz",
    "estimate.timeseries.arima" => "arima arma autoregressive integrated moving average box jenkins",
    "estimate.timeseries.auto-arima" => "auto arima automatic order selection",
    "estimate.timeseries.garch" => "garch volatility conditional heteroskedasticity bollerslev",
    "estimate.timeseries.ms" => "markov switching regime switching hamilton",
    "estimate.timeseries.ms-ar" => "markov switching autoregression msar regime switching",
    "estimate.timeseries.sv" => "stochastic volatility sv kim shephard chib",
    "filter.hp" => "hodrick prescott hp filter trend cycle",
    "filter.baxter-king" => "baxter king bk bandpass filter business cycle",
    "filter.hamilton" => "hamilton filter regression detrending",
    "filter.bandpass" => "christiano fitzgerald cf bandpass filter",
    "forecast.run" => "forecasts forecast prediction out of sample h step ahead",
    "irf" => "impulse response function irf shock response",
    "fevd" => "forecast error variance decomposition fevd",
    "hd" => "historical decomposition hd shock contribution",
    "test.johansen" => "johansen cointegration trace max eigenvalue rank test",
    "test.engle-granger" => "engle granger residual cointegration test",
    "test.adf" => "augmented dickey fuller adf unit root test",
    "test.pp" => "phillips perron pp unit root test",
    "test.kpss" => "kpss stationarity test kwiatkowski",
    "test.dfgls" => "dfgls ers elliott rothenberg stock unit root",
    "test.za" => "zivot andrews za unit root structural break",
    "test.bai-perron" => "bai perron structural break multiple breaks changepoint",
    "test.andrews" => "sup wald quandt andrews structural break single break",
    "test.granger" => "granger causality non causality wald",
    "test.breusch-godfrey" => "breusch godfrey serial correlation autocorrelation lm test",
    "test.ljung-box" => "ljung box portmanteau serial correlation autocorrelation",
    "test.durbin-watson" => "durbin watson autocorrelation serial correlation",
    "test.white" => "white heteroskedasticity heteroscedasticity test",
    "test.breusch-pagan" => "breusch pagan koenker heteroskedasticity heteroscedasticity test",
    "test.arch-lm" => "arch lm engle conditional heteroskedasticity",
    "test.ips" => "im pesaran shin ips panel unit root",
    "test.pesaran-cips" => "pesaran cips cross sectionally augmented panel unit root",
    "structural.preset" => "dsge preset smets wouters aiyagari hank krusell smith huggett rbc new keynesian nk arellano bansal yaron basu bundick blanchard olg caldara cet chatterjee eyigungor dmp shimer hagedorn manovskii hatchondo martinez khan thomas kmv kaplan moll violante luo mackowiak wiederholt mankiw reis rudebusch swanson sims trabandt woodford sam blocks",
    "structural.sovereign-moments" => "sovereign default debt spread moments arellano chatterjee",
    "structural.solve" => "dsge solve perturbation projection occbin hjb ssj rational expectations",
    "structural.estimate" => "dsge bayesian estimation smc smc2 hmc nuts rwmh kalman particle filter",
    "structural.policy.opp" => "optimal policy projections opp mckay wolf ramsey",
    "io.leontief" => "input output io leontief inverse technical coefficients production network",
    "io.ghosh" => "input output ghosh supply driven allocation",
    "io.multipliers" => "input output multipliers output employment income",
)

"""
    op_search_keywords(spec::OpSpec) -> String
    op_search_keywords(op_id::AbstractString) -> String

Return curated econometric synonyms, acronyms, and preset-author keywords for
operation `spec` (embedded into both Julia BM25 search and C99 `FRDCACHE`).
"""
op_search_keywords(op_id::AbstractString)::String = get(_OP_SEARCH_KEYWORDS, String(op_id), "")
op_search_keywords(spec::OpSpec)::String = op_search_keywords(spec.id)

const _CANONICAL_QUERY_BOOSTS = Dict{String,Tuple{Vararg{Tuple{String,Float64}}}}(
    "ols" => (("estimate.regression.reg", 32.0),),
    "ordinary least square" => (("estimate.regression.reg", 32.0),),
    "linear regression" => (("estimate.regression.reg", 32.0),),
    "weighted least square" => (("estimate.regression.reg", 32.0),),
    "wls" => (("estimate.regression.reg", 32.0),),
    "2sls" => (("estimate.regression.iv", 32.0),),
    "two stage least square" => (("estimate.regression.iv", 32.0),),
    "instrumental variable" => (("estimate.regression.iv", 32.0),),
    "iv" => (("estimate.regression.iv", 32.0),),
    "3sls" => (("estimate.regression.3sls", 32.0),),
    "fixed effect" => (("estimate.regression.panel-reg", 32.0),),
    "random effect" => (("estimate.regression.panel-reg", 32.0),),
    "panel regression" => (("estimate.regression.panel-reg", 32.0),),
    "arellano bond" => (("estimate.regression.panel-iv", 32.0), ("estimate.multivariate.pvar", 20.0)),
    "blundell bond" => (("estimate.regression.panel-iv", 32.0), ("estimate.multivariate.pvar", 20.0)),
    "difference in difference" => (("estimate.regression.did", 32.0),),
    "diff in diff" => (("estimate.regression.did", 32.0),),
    "callaway santanna" => (("estimate.regression.did", 32.0),),
    "callaway sant anna" => (("estimate.regression.did", 32.0),),
    "did" => (("estimate.regression.did", 32.0),),
    "event study" => (("estimate.regression.did-event-study", 32.0),),
    "local projection" => (("estimate.multivariate.lp", 32.0),),
    "jorda" => (("estimate.multivariate.lp", 32.0),),
    "lp" => (("estimate.multivariate.lp", 32.0),),
    "vector autoregression" => (("estimate.multivariate.var", 32.0),),
    "var" => (("estimate.multivariate.var", 32.0),),
    "bayesian var" => (("estimate.multivariate.bvar", 32.0),),
    "minnesota prior" => (("estimate.multivariate.bvar", 32.0),),
    "bvar" => (("estimate.multivariate.bvar", 32.0),),
    "svar" => (("estimate.multivariate.svar", 32.0),),
    "structural var" => (("estimate.multivariate.svar", 32.0),),
    "pvar" => (("estimate.multivariate.pvar", 32.0),),
    "panel var" => (("estimate.multivariate.pvar", 32.0),),
    "favar" => (("estimate.multivariate.favar", 32.0),),
    "error correction" => (("estimate.multivariate.vecm", 32.0),),
    "vector error correction" => (("estimate.multivariate.vecm", 32.0),),
    "vecm" => (("estimate.multivariate.vecm", 32.0),),
    "cointegration" => (("test.johansen", 32.0), ("estimate.multivariate.vecm", 14.0)),
    "johansen" => (("test.johansen", 32.0),),
    "forecast" => (("forecast.run", 32.0),),
    "impulse response" => (("irf", 32.0),),
    "impulse response function" => (("irf", 32.0),),
    "variance decomposition" => (("fevd", 32.0),),
    "historical decomposition" => (("hd", 32.0),),
    "phillips perron" => (("test.pp", 32.0),),
    "pp" => (("test.pp", 32.0),),
    "stationarity" => (("test.kpss", 32.0),),
    "kpss" => (("test.kpss", 32.0),),
    "unit root" => (("test.adf", 32.0), ("test.kpss", 14.0)),
    "dickey fuller" => (("test.adf", 32.0),),
    "adf" => (("test.adf", 32.0),),
    "structural break" => (("test.bai-perron", 32.0),),
    "bai perron" => (("test.bai-perron", 32.0),),
    "granger causality" => (("test.granger", 32.0),),
    "granger" => (("test.granger", 32.0),),
    "serial correlation" => (("test.breusch-godfrey", 32.0),),
    "autocorrelation" => (("test.breusch-godfrey", 32.0),),
    "breusch godfrey" => (("test.breusch-godfrey", 32.0),),
    "heteroskedasticity" => (("test.white", 32.0), ("test.breusch-pagan", 24.0)),
    "heteroscedasticity" => (("test.white", 32.0), ("test.breusch-pagan", 24.0)),
    "white" => (("test.white", 32.0),),
    "breusch pagan" => (("test.breusch-pagan", 32.0),),
    "baxter king" => (("filter.baxter-king", 32.0),),
    "bk" => (("filter.baxter-king", 32.0),),
    "hodrick prescott" => (("filter.hp", 32.0),),
    "hp filter" => (("filter.hp", 32.0),),
    "hamilton filter" => (("filter.hamilton", 32.0),),
    "principal component" => (("estimate.multivariate.factors", 32.0),),
    "pca" => (("estimate.multivariate.factors", 32.0),),
    "dynamic factor model" => (("estimate.multivariate.dynamic-factors", 32.0),),
    "dynamic factor" => (("estimate.multivariate.dynamic-factors", 32.0),),
    "dfm" => (("estimate.multivariate.dynamic-factors", 32.0),),
    "markov switching" => (("estimate.timeseries.ms", 32.0),),
    "regime switching" => (("estimate.timeseries.ms", 32.0),),
    "stochastic volatility" => (("estimate.timeseries.sv", 32.0),),
    "sv" => (("estimate.timeseries.sv", 32.0),),
    "arima" => (("estimate.timeseries.arima", 32.0),),
    "garch" => (("estimate.timeseries.garch", 32.0),),
    "quantile regression" => (("estimate.regression.qreg", 32.0),),
    "gmm" => (("estimate.regression.gmm", 32.0),),
    "logit" => (("estimate.regression.logit", 32.0),),
    "probit" => (("estimate.regression.probit", 32.0),),
    "rdd" => (("estimate.regression.rdd", 32.0),),
    "regression discontinuity" => (("estimate.regression.rdd", 32.0),),
    "smets wouters" => (("structural.preset", 32.0),),
    "smet wouter" => (("structural.preset", 32.0),),
    "aiyagari" => (("structural.preset", 32.0),),
    "hank" => (("structural.preset", 32.0),),
    "krusell smith" => (("structural.preset", 32.0),),
    "huggett" => (("structural.preset", 32.0),),
    "rbc" => (("structural.preset", 32.0),),
    "new keynesian" => (("structural.preset", 32.0),),
    "bansal yaron" => (("structural.preset", 32.0),),
    "mankiw reis" => (("structural.preset", 32.0),),
    "woodford" => (("structural.preset", 32.0),),
    "sovereign default" => (("structural.sovereign-moments", 32.0), ("structural.preset", 22.0)),
    "input output" => (("io.leontief", 32.0),),
    "leontief inverse" => (("io.leontief", 32.0),),
    "leontief" => (("io.leontief", 32.0),),
)

function _canonical_boost_map(q_stem::String)::Dict{String,Float64}
    boosts = Dict{String,Float64}()
    isempty(q_stem) && return boosts
    exact = get(_CANONICAL_QUERY_BOOSTS, q_stem, nothing)
    if exact !== nothing
        for (oid, w) in exact
            boosts[oid] = max(get(boosts, oid, 0.0), w)
        end
        return boosts
    end
    padded = " " * q_stem * " "
    for (phrase, pairs_vec) in _CANONICAL_QUERY_BOOSTS
        contains(phrase, ' ') || continue
        if contains(padded, " " * phrase * " ")
            for (oid, w) in pairs_vec
                boosts[oid] = max(get(boosts, oid, 0.0), 0.5 * w)
            end
        end
    end
    return boosts
end

"""
    search_ops(query::AbstractString; pillar_mask::UInt16=PILLAR_ALL_MASK, limit::Int=15) -> Vector{Dict{String,Any}}

Rank operations visible under `pillar_mask` using deterministic stemmed BM25,
curated econometric synonym/phrase boosts, and field-weight scoring across
operation IDs, path tokens, tags, parameters, and summaries.
"""
function search_ops(
    query::AbstractString;
    pillar_mask::UInt16 = PILLAR_ALL_MASK,
    limit::Int = 15,
)::Vector{Dict{String,Any}}
    candidates = list_ops(; pillar_mask = pillar_mask)
    limit <= 0 && return Dict{String,Any}[]
    q_trimmed = lowercase(strip(String(query)))
    q_raw_tokens = _tokenize_search(q_trimmed)
    q_stem_seq = String[_stem_search_token(t) for t in q_raw_tokens]
    q_tokens = unique(q_stem_seq)
    q_stem = join(q_stem_seq, " ")

    if isempty(q_tokens)
        top_n = min(limit, length(candidates))
        return Dict{String,Any}[
            Dict{String,Any}(
                "op" => s.id,
                "path" => s.path,
                "pillar" => string(s.pillar),
                "summary" => s.summary,
                "tags" => s.tags,
                "score" => 1.0,
            )
            for s in candidates[1:top_n]
        ]
    end

    n_docs = length(candidates)
    n_docs == 0 && return Dict{String,Any}[]

    doc_tokens = Vector{Vector{String}}(undef, n_docs)
    kw_tokens_all = Vector{Vector{String}}(undef, n_docs)
    df = Dict{String,Int}()
    total_len = 0
    for (i, s) in enumerate(candidates)
        kw_str = op_search_keywords(s)
        kw_toks = isempty(kw_str) ? String[] : _tokenize_stemmed(kw_str)
        kw_tokens_all[i] = kw_toks
        toks = _tokenize_stemmed(
            s.id * " " * string(s.pillar) * " " * s.summary * " " * join(s.tags, " ") * " " *
            kw_str * " " * join([string(p.name) * " " * p.description for p in s.params], " "),
        )
        doc_tokens[i] = toks
        total_len += length(toks)
        for t in unique(toks)
            df[t] = get(df, t, 0) + 1
        end
    end
    avg_dl = max(1.0, total_len / n_docs)
    k1 = 1.5
    b = 0.75
    boosts = _canonical_boost_map(q_stem)

    scored = Tuple{Float64,OpSpec}[]
    for (i, s) in enumerate(candidates)
        score = get(boosts, s.id, 0.0)
        id_low = lowercase(s.id)
        if id_low == q_trimmed
            score += 50.0
        elseif startswith(id_low, q_trimmed)
            score += 10.0
        elseif contains(id_low, q_trimmed)
            score += 5.0
        end

        path_toks = _tokenize_stemmed(join(s.path, " "))
        tag_toks = _tokenize_stemmed(join(s.tags, " "))
        kw_toks = kw_tokens_all[i]
        param_toks = _tokenize_stemmed(join([string(p.name) for p in s.params], " "))
        pillar_str = _stem_search_token(string(s.pillar))
        dl = max(1, length(doc_tokens[i]))

        for qt in q_tokens
            if qt in path_toks
                score += 6.0
            elseif length(qt) >= 3 && any(t -> contains(t, qt), path_toks)
                score += 2.5
            end
            if qt == pillar_str
                score += 3.5
            end
            if qt in tag_toks
                score += 5.0
            elseif length(qt) >= 3 && any(t -> contains(t, qt), tag_toks)
                score += 2.0
            end
            if qt in kw_toks
                score += 6.0
            end
            if qt in param_toks
                score += 2.0
            end

            tf = count(==(qt), doc_tokens[i])
            if tf > 0
                doc_freq = get(df, qt, 0)
                idf = log(1.0 + (n_docs - doc_freq + 0.5) / (doc_freq + 0.5))
                score += idf * (tf * (k1 + 1.0)) / (tf + k1 * (1.0 - b + b * dl / avg_dl))
            elseif length(qt) >= 3 && any(t -> startswith(t, qt), doc_tokens[i])
                score += 0.75
            end
        end

        if score > 0.0
            push!(scored, (score, s))
        end
    end

    sort!(scored; by = pair -> (-pair[1], pair[2].id))
    top_k = min(limit, length(scored))
    results = Vector{Dict{String,Any}}(undef, top_k)
    for i in 1:top_k
        sc, s = scored[i]
        results[i] = Dict{String,Any}(
            "op" => s.id,
            "path" => s.path,
            "pillar" => string(s.pillar),
            "summary" => s.summary,
            "tags" => s.tags,
            "score" => round(sc; digits = 4),
        )
    end
    return results
end

function _suggest_unknown_op(
    attempted::AbstractString,
    cmd_tokens::Vector{String};
    pillar_mask::UInt16 = PILLAR_ALL_MASK,
)::Tuple{Union{Nothing,String},Vector{String}}
    matches = search_ops(attempted; pillar_mask = pillar_mask, limit = 5)
    suggs = String[String(m["op"]) for m in matches]
    if !isempty(matches)
        s1 = Float64(matches[1]["score"])
        s2 = length(matches) > 1 ? Float64(matches[2]["score"]) : 0.0
        if s1 >= 5.0 && s1 > s2 + 1.0
            return (String(matches[1]["op"]), suggs)
        end
    end

    ops = list_ops(; pillar_mask = pillar_mask)
    dot_attempt = lowercase(join(cmd_tokens, "."))
    fuzzy_best = nothing
    fuzzy_dist = typemax(Int)
    fuzzy_tie = false
    for s in ops
        d = _levenshtein(dot_attempt, lowercase(s.id))
        if d < fuzzy_dist
            fuzzy_dist = d
            fuzzy_best = s.id
            fuzzy_tie = false
        elseif d == fuzzy_dist
            fuzzy_tie = true
        end
    end
    if fuzzy_best !== nothing && !fuzzy_tie && fuzzy_dist <= 2
        filter!(!=(fuzzy_best), suggs)
        pushfirst!(suggs, fuzzy_best)
        length(suggs) > 5 && resize!(suggs, 5)
        return (fuzzy_best, suggs)
    end
    return (nothing, suggs)
end
