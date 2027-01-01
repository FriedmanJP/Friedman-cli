# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

const _GENERIC_MEM_TEST_STRUCTS = (
    :HansenJTestResult,
    :PanelTestResult,
    :PretrendTestResult,
    :AndersonRubinTest,
    :BrantTestResult,
    :DispersionTest,
    :HausmanIIAResult,
    :SignBiasTestResult,
    :NyblomTestResult,
    :FisherTestResult,
    :BartlettWhiteNoiseResult,
    :DMTestResult,
    :ClarkWestResult,
    :MincerZarnowitzResult,
    :ForecastEncompassingResult,
    :HansenLinearityTest,
    :STARLinearityTest,
    :MCARTestResult,
    :MIWaldTestResult,
    :OnatskiQTestResult,
    :QFMLoadingConstancyTest,
    :SVARHypothesisTest,
    :FundamentalnessTestResult,
    :SufficientInformationTestResult,
    :PVARTestResult,
    :NARDLSymmetryTest,
    :CGTestResult,
)

@inline function _tm_prop(obj, sym::Symbol)
    return hasproperty(obj, sym) ? getproperty(obj, sym) : nothing
end

function _tm_put!(d::Dict{String,Any}, key::String, val)::Nothing
    val === nothing && return nothing
    if val isa Symbol
        d[key] = String(val)
    elseif val isa AbstractFloat
        isfinite(val) && (d[key] = Float64(val))
    elseif val isa Bool || val isa Integer || val isa AbstractString
        d[key] = val isa AbstractString ? String(val) : val
    elseif val isa Tuple
        d[key] = Int[Int(x) for x in val if x isa Integer]
    elseif val isa AbstractVector{<:Integer}
        d[key] = Int[Int(x) for x in val]
    end
    return nothing
end

function _tm_put_spec_fields!(d::Dict{String,Any}, obj)::Nothing
    _tm_put!(d, "nobs", _tm_prop(obj, :nobs))
    if !haskey(d, "nobs")
        _tm_put!(d, "nobs", _tm_prop(obj, :n))
    end
    if !haskey(d, "nobs")
        _tm_put!(d, "nobs", _tm_prop(obj, :n_obs))
    end
    _tm_put!(d, "nobs_eff", _tm_prop(obj, :nobs_eff))
    _tm_put!(d, "n_units", _tm_prop(obj, :n_units))
    _tm_put!(d, "n_vars", _tm_prop(obj, :n_vars))
    _tm_put!(d, "n_params", _tm_prop(obj, :n_params))
    _tm_put!(d, "lags", _tm_prop(obj, :lags))
    _tm_put!(d, "bandwidth", _tm_prop(obj, :bandwidth))
    _tm_put!(d, "kernel", _tm_prop(obj, :kernel))
    _tm_put!(d, "trend", _tm_prop(obj, :trend))
    det = _tm_prop(obj, :deterministic)
    if det !== nothing
        _tm_put!(d, "deterministic", det)
        !haskey(d, "trend") && _tm_put!(d, "trend", det)
    end
    reg = _tm_prop(obj, :regression)
    if reg !== nothing
        _tm_put!(d, "regression", reg)
        !haskey(d, "trend") && _tm_put!(d, "trend", reg)
    end
    _tm_put!(d, "df", _tm_prop(obj, :df))
    _tm_put!(d, "mc_reps", _tm_prop(obj, :mc_reps))
    _tm_put!(d, "cv_method", _tm_prop(obj, :cv_method))
    _tm_put!(d, "pvalue_method", _tm_prop(obj, :pvalue_method))
    _tm_put!(d, "reference", _tm_prop(obj, :reference))
    _tm_put!(d, "h0", _tm_prop(obj, :h0))
    _tm_put!(d, "h1", _tm_prop(obj, :h1))
    return nothing
end

function _tm_normality_ref(test_name)::Union{Nothing,String}
    test_name === :jarque_bera && return "Jarque & Bera (1980)"
    test_name === :mardia_skewness && return "Mardia (1970)"
    test_name === :mardia_kurtosis && return "Mardia (1970)"
    test_name === :doornik_hansen && return "Doornik & Hansen (2008)"
    test_name === :henze_zirkler && return "Henze & Zirkler (1990)"
    return nothing
end

"""
    extract_test_metadata(obj) -> Union{Nothing, Dict{String,Any}}

Extract structured statistical methodology and specification metadata (`h0`, `h1`,
`cv_method`, `pvalue_method`, `tail`, `nobs`, `nobs_eff`, `lags`, `bandwidth`,
`kernel`, `trend`/`deterministic`, `mc_reps`, `reference`, etc.) for
`MacroEconometricModels` hypothesis test result objects.

Returns `nothing` for non-test objects so `meta["test_metadata"]` is attached
strictly on test envelopes.
"""
function extract_test_metadata(obj)::Union{Nothing,Dict{String,Any}}
    obj === nothing && return nothing

    # Special case: MEM.test_weak_instruments returns a NamedTuple.
    if obj isa NamedTuple &&
       keys(obj) == (:F_stats, :weak_horizons, :min_F, :passes_threshold, :threshold)
        d = Dict{String,Any}(
            "test" => "weak_instruments",
            "h0" => "instruments are weak (first-stage F below threshold)",
            "h1" => "instruments are relevant (first-stage F >= threshold)",
            "cv_method" => "staiger_stock_rule_of_thumb",
            "pvalue_method" => "none",
            "reference" => "Staiger & Stock (1997) rule-of-thumb F threshold (not Stock-Yogo critical values)",
        )
        _tm_put!(d, "threshold", obj.threshold)
        return d
    end

    # Special case: MEM.unit_root_summary returns (results=Dict{Symbol,AbstractUnitRootTest}, conclusion=String).
    if obj isa NamedTuple &&
       hasproperty(obj, :results) &&
       hasproperty(obj, :conclusion) &&
       obj.results isa AbstractDict &&
       all(k -> k isa Symbol, keys(obj.results)) &&
       (valtype(typeof(obj.results)) <: MEM.AbstractUnitRootTest ||
        (!isempty(obj.results) && all(v -> v isa MEM.AbstractUnitRootTest, values(obj.results))))
        tkeys = sort!(collect(keys(obj.results)); by = string)
        per_test = Dict{String,Any}()
        for k in tkeys
            md = extract_test_metadata(obj.results[k])
            md !== nothing && (per_test[String(k)] = md)
        end
        d = Dict{String,Any}(
            "test" => "unit_root_summary",
            "tests" => String[String(k) for k in tkeys],
            "conclusion" => string(obj.conclusion),
            "note" => "ADF and PP use MacKinnon (1996) + Cheung & Lai (1995) finite-sample adjustments; KPSS/ZA/Ng-Perron/Fourier-ADF/DFGLS map trend=:none to :constant.",
        )
        !isempty(per_test) && (d["per_test"] = per_test)
        return d
    end

    T = typeof(obj)
    is_ur = obj isa MEM.AbstractUnitRootTest
    is_mem = parentmodule(T) === MEM
    (is_ur || is_mem) || return nothing

    tname = nameof(T)
    d = Dict{String,Any}()

    if tname === :ADFResult
        d["h0"] = "unit root (non-stationary)"
        d["h1"] = "stationary"
        d["cv_method"] = "mackinnon1996+cheung_lai1995"
        d["pvalue_method"] = "mackinnon1996+cheung_lai1995"
        d["tail"] = "left"
        d["reference"] = "Dickey & Fuller (1979); Said & Dickey (1984); Cheung & Lai (1995); MacKinnon (1996)"
        _tm_put_spec_fields!(d, obj)
    elseif tname === :PPResult
        d["h0"] = "unit root (non-stationary)"
        d["h1"] = "stationary"
        d["cv_method"] = "mackinnon1996+cheung_lai1995"
        d["pvalue_method"] = "mackinnon1996+cheung_lai1995"
        d["tail"] = "left"
        d["kernel"] = "bartlett"
        d["reference"] = "Phillips & Perron (1988); Cheung & Lai (1995); MacKinnon (1996)"
        _tm_put_spec_fields!(d, obj)
    elseif tname === :KPSSResult
        d["h0"] = "stationary"
        d["h1"] = "unit root (non-stationary)"
        d["cv_method"] = "kpss1992_asymptotic"
        d["pvalue_method"] = "kpss1992_interpolated"
        d["tail"] = "right"
        d["kernel"] = "bartlett"
        d["reference"] = "Kwiatkowski, Phillips, Schmidt & Shin (1992)"
        _tm_put_spec_fields!(d, obj)
    elseif tname === :ZAResult
        d["h0"] = "unit root without structural break"
        d["h1"] = "stationary with single endogenous break"
        d["cv_method"] = "zivot_andrews1992"
        d["pvalue_method"] = "zivot_andrews1992_interpolated"
        d["tail"] = "left"
        d["reference"] = "Zivot & Andrews (1992)"
        _tm_put_spec_fields!(d, obj)
        _tm_put!(d, "break_index", _tm_prop(obj, :break_index))
        _tm_put!(d, "break_fraction", _tm_prop(obj, :break_fraction))
    elseif tname === :NgPerronResult
        d["h0"] = "unit root (non-stationary)"
        d["h1"] = "stationary"
        d["cv_method"] = "ng_perron2001_table1"
        d["pvalue_method"] = "critical_values_only"
        d["tail"] = "left"
        d["reference"] = "Ng & Perron (2001)"
        _tm_put_spec_fields!(d, obj)
    elseif tname === :DFGLSResult
        d["h0"] = "unit root (non-stationary)"
        d["h1"] = "stationary"
        d["cv_method"] = "ers1996_table1+ng_perron2001"
        d["pvalue_method"] = "ers1996_interpolated"
        d["tail"] = "left"
        d["reference"] = "Elliott, Rothenberg & Stock (1996); Ng & Perron (2001)"
        _tm_put_spec_fields!(d, obj)
    elseif tname === :ERSResult
        d["h0"] = "unit root (non-stationary)"
        d["h1"] = "stationary"
        d["cv_method"] = "ers1996_table1"
        d["pvalue_method"] = "ers1996_interpolated"
        d["tail"] = "left"
        d["reference"] = "Elliott, Rothenberg & Stock (1996)"
        _tm_put_spec_fields!(d, obj)
    elseif tname === :FourierADFResult
        d["h0"] = "unit root (non-stationary)"
        d["h1"] = "stationary with smooth Fourier break"
        d["cv_method"] = "enders_lee2012"
        d["pvalue_method"] = "enders_lee2012_interpolated"
        d["tail"] = "left"
        d["reference"] = "Enders & Lee (2012)"
        _tm_put_spec_fields!(d, obj)
        _tm_put!(d, "frequency", _tm_prop(obj, :frequency))
    elseif tname === :FourierKPSSResult
        d["h0"] = "stationary with smooth Fourier break"
        d["h1"] = "unit root (non-stationary)"
        d["cv_method"] = "becker_enders_lee2006"
        d["pvalue_method"] = "becker_enders_lee2006_interpolated"
        d["tail"] = "right"
        d["kernel"] = "bartlett"
        d["reference"] = "Becker, Enders & Lee (2006)"
        _tm_put_spec_fields!(d, obj)
        _tm_put!(d, "frequency", _tm_prop(obj, :frequency))
    elseif tname === :LMUnitRootResult
        d["h0"] = "unit root with possible break(s)"
        d["h1"] = "stationary around broken trend"
        d["cv_method"] = "schmidt_phillips1992_lee_strazicich2003_2013"
        d["pvalue_method"] = "interpolated_table"
        d["tail"] = "left"
        d["reference"] = "Schmidt & Phillips (1992); Lee & Strazicich (2003, 2013)"
        _tm_put_spec_fields!(d, obj)
        _tm_put!(d, "breaks", _tm_prop(obj, :breaks))
    elseif tname === :ADF2BreakResult
        d["h0"] = "unit root with two possible breaks"
        d["h1"] = "stationary with two endogenous breaks"
        d["cv_method"] = "narayan_popp2010"
        d["pvalue_method"] = "interpolated_table"
        d["tail"] = "left"
        d["reference"] = "Narayan & Popp (2010)"
        _tm_put_spec_fields!(d, obj)
        _tm_put!(d, "trend", _tm_prop(obj, :model))
    elseif tname === :HEGYResult
        d["h0"] = "unit root at target frequency"
        d["h1"] = "stationary at target frequency"
        d["cv_method"] = "hegy1990_beaulieu_miron1993"
        d["pvalue_method"] = "zero_freq_cv_interpolated"
        d["reference"] = "Hylleberg, Engle, Granger & Yoo (1990); Beaulieu & Miron (1993)"
        _tm_put_spec_fields!(d, obj)
        _tm_put!(d, "frequency", _tm_prop(obj, :frequency))
    elseif tname === :BubbleResult
        kind = _tm_prop(obj, :kind)
        d["h0"] = "unit root (no explosive episode)"
        d["h1"] = "mildly explosive (rational bubble)"
        d["pvalue_method"] = "mc_simulation"
        d["tail"] = "right"
        d["reference"] = kind === :sadf ? "Phillips, Wu & Yu (2011)" : "Phillips, Shi & Yu (2015)"
        _tm_put_spec_fields!(d, obj)
        _tm_put!(d, "lags", _tm_prop(obj, :adflag))
        _tm_put!(d, "r0", _tm_prop(obj, :r0))
        _tm_put!(d, "kind", kind)
    elseif tname === :JohansenResult
        d["h0"] = "cointegration rank <= r"
        d["h1"] = "cointegration rank > r"
        d["cv_method"] = "doornik1998_mhm1999_or_osterwald_lenum1992"
        d["pvalue_method"] = "doornik1998_gamma"
        d["tail"] = "right"
        d["reference"] = "Johansen (1991, 1995); Doornik (1998); MacKinnon, Haug & Michelis (1999)"
        _tm_put_spec_fields!(d, obj)
        _tm_put!(d, "rank", _tm_prop(obj, :rank))
    elseif tname === :EngleGrangerResult
        d["h0"] = "no cointegration"
        d["h1"] = "cointegration"
        d["cv_method"] = "mackinnon1996_2010_cointegration"
        d["pvalue_method"] = "mackinnon1996_2010_cointegration"
        d["tail"] = "left"
        d["reference"] = "Engle & Granger (1987); MacKinnon (1996, 2010)"
        _tm_put_spec_fields!(d, obj)
        _tm_put!(d, "n_regressors", _tm_prop(obj, :k))
        _tm_put!(d, "n_series", _tm_prop(obj, :N))
    elseif tname === :PhillipsOuliarisResult
        d["h0"] = "no cointegration"
        d["h1"] = "cointegration"
        d["cv_method"] = "mackinnon1996_2010_zt+mc_po_za"
        d["pvalue_method"] = "mackinnon1996_2010_zt+mc_bracket_za"
        d["tail"] = "left"
        d["reference"] = "Phillips & Ouliaris (1990); MacKinnon (1996, 2010)"
        _tm_put_spec_fields!(d, obj)
        _tm_put!(d, "n_regressors", _tm_prop(obj, :k))
        _tm_put!(d, "n_series", _tm_prop(obj, :N))
    elseif tname === :GregoryHansenResult
        d["h0"] = "no cointegration"
        d["h1"] = "cointegration with regime shift"
        d["cv_method"] = "gregory_hansen1996"
        d["pvalue_method"] = "gregory_hansen1996_interpolated"
        d["tail"] = "left"
        d["reference"] = "Gregory & Hansen (1996)"
        _tm_put_spec_fields!(d, obj)
        _tm_put!(d, "trend", _tm_prop(obj, :model))
        _tm_put!(d, "n_regressors", _tm_prop(obj, :n_regressors))
    elseif tname === :ARDLBoundsTest
        d["h0"] = "no levels relationship (no cointegration)"
        d["h1"] = "levels relationship exists"
        d["pvalue_method"] = "bounds_table_decision"
        d["tail"] = "right"
        d["reference"] = "Pesaran, Shin & Smith (2001); Narayan (2005)"
        _tm_put_spec_fields!(d, obj)
        _tm_put!(d, "cv_method", _tm_prop(obj, :cv_source))
        _tm_put!(d, "case", _tm_prop(obj, :case))
        _tm_put!(d, "n_regressors", _tm_prop(obj, :k))
        _tm_put!(d, "significance_level", _tm_prop(obj, :level))
    elseif tname === :HansenInstabilityResult
        d["h0"] = "cointegration with stable parameters"
        d["h1"] = "parameter instability"
        d["cv_method"] = "mc_hansen_lc_table"
        d["pvalue_method"] = "mc_bracket"
        d["tail"] = "right"
        d["reference"] = "Hansen (1992)"
        _tm_put_spec_fields!(d, obj)
        _tm_put!(d, "n_params", _tm_prop(obj, :nparam))
        _tm_put!(d, "n_regressors", _tm_prop(obj, :k))
    elseif tname === :ParkAddedResult
        d["h0"] = "cointegration (superfluous trends zero)"
        d["h1"] = "spurious regression"
        d["cv_method"] = "chisq_asymptotic"
        d["pvalue_method"] = "chisq_upper_tail"
        d["tail"] = "right"
        d["reference"] = "Park (1990)"
        _tm_put_spec_fields!(d, obj)
        _tm_put!(d, "df", _tm_prop(obj, :q_add))
        _tm_put!(d, "base_order", _tm_prop(obj, :base_order))
        _tm_put!(d, "n_regressors", _tm_prop(obj, :k))
    elseif tname === :BaiPerronResult
        d["h0"] = "l structural breaks (no additional break)"
        d["h1"] = "l+1 or more structural breaks"
        d["cv_method"] = "bai_perron1998_2003"
        d["pvalue_method"] = "bai_perron1998_2003"
        d["tail"] = "right"
        d["reference"] = "Bai & Perron (1998, 2003)"
        _tm_put_spec_fields!(d, obj)
        _tm_put!(d, "trimming", _tm_prop(obj, :trimming))
        _tm_put!(d, "n_breaks", _tm_prop(obj, :n_breaks))
        _tm_put!(d, "conf_level", _tm_prop(obj, :conf_level))
    elseif tname === :AndrewsResult
        d["h0"] = "no structural break"
        d["h1"] = "single unknown structural break"
        d["cv_method"] = "andrews1993_hansen1997"
        d["pvalue_method"] = "hansen1997_asymptotic"
        d["tail"] = "right"
        d["reference"] = "Andrews (1993); Andrews & Ploberger (1994); Hansen (1997)"
        _tm_put_spec_fields!(d, obj)
        _tm_put!(d, "trimming", _tm_prop(obj, :trimming))
        _tm_put!(d, "test_type", _tm_prop(obj, :test_type))
        _tm_put!(d, "break_index", _tm_prop(obj, :break_index))
        _tm_put!(d, "break_fraction", _tm_prop(obj, :break_fraction))
    elseif tname === :StabilityResult
        d["h0"] = "parameter stability"
        d["h1"] = "structural instability"
        d["cv_method"] = "brown_durbin_evans1975"
        d["pvalue_method"] = "boundary_crossing"
        d["reference"] = "Brown, Durbin & Evans (1975); Edgerton & Wells (1994)"
        _tm_put_spec_fields!(d, obj)
        _tm_put!(d, "n_params", _tm_prop(obj, :k))
        _tm_put!(d, "kind", _tm_prop(obj, :kind))
        _tm_put!(d, "level", _tm_prop(obj, :level))
    elseif tname === :FactorBreakResult
        d["h0"] = "stable factor loadings"
        d["h1"] = "break in factor loadings"
        d["cv_method"] = "andrews_hansen_or_simulated_null"
        d["pvalue_method"] = "andrews_hansen_or_simulated_null"
        d["tail"] = "right"
        d["reference"] = "Breitung & Eickmeier (2011); Chen, Dolado & Gonzalo (2014); Han & Inoue (2015)"
        _tm_put_spec_fields!(d, obj)
        _tm_put!(d, "method", _tm_prop(obj, :method))
        _tm_put!(d, "n_factors", _tm_prop(obj, :n_factors))
    elseif tname === :LLCResult
        d["h0"] = "all panels contain unit roots"
        d["h1"] = "panels are stationary (common AR)"
        d["cv_method"] = "normal_asymptotic"
        d["pvalue_method"] = "normal_left_tail"
        d["tail"] = "left"
        d["reference"] = "Levin, Lin & Chu (2002)"
        _tm_put_spec_fields!(d, obj)
    elseif tname === :IPSResult
        d["h0"] = "all panels contain unit roots"
        d["h1"] = "some panels are stationary"
        d["cv_method"] = "ips2003_table3_normal"
        d["pvalue_method"] = "normal_left_tail"
        d["tail"] = "left"
        d["reference"] = "Im, Pesaran & Shin (2003)"
        _tm_put_spec_fields!(d, obj)
    elseif tname === :BreitungPanelResult
        d["h0"] = "all panels contain unit roots"
        d["h1"] = "panels are stationary"
        d["cv_method"] = "normal_asymptotic"
        d["pvalue_method"] = "normal_left_tail"
        d["tail"] = "left"
        d["reference"] = "Breitung (2000)"
        _tm_put_spec_fields!(d, obj)
    elseif tname === :FisherPanelResult
        d["h0"] = "all panels contain unit roots"
        d["h1"] = "at least one panel is stationary"
        d["cv_method"] = "chisq_or_normal_or_t"
        d["pvalue_method"] = "fisher_combination"
        d["tail"] = "right"
        d["reference"] = "Maddala & Wu (1999); Choi (2001)"
        _tm_put_spec_fields!(d, obj)
        _tm_put!(d, "base", _tm_prop(obj, :base))
        _tm_put!(d, "combine", _tm_prop(obj, :combine))
    elseif tname === :HadriResult
        d["h0"] = "all panels are stationary"
        d["h1"] = "some panels contain unit roots"
        d["cv_method"] = "normal_asymptotic"
        d["pvalue_method"] = "normal_right_tail"
        d["tail"] = "right"
        d["reference"] = "Hadri (2000)"
        _tm_put_spec_fields!(d, obj)
        _tm_put!(d, "hetero", _tm_prop(obj, :hetero))
    elseif tname === :PesaranCIPSResult
        d["h0"] = "all panels contain unit roots (with cross-sectional dependence)"
        d["h1"] = "some panels are stationary"
        d["cv_method"] = "pesaran2007_tables"
        d["pvalue_method"] = "pesaran2007_interpolated"
        d["tail"] = "left"
        d["reference"] = "Pesaran (2007)"
        _tm_put_spec_fields!(d, obj)
    elseif tname === :MoonPerronResult
        d["h0"] = "all panels contain unit roots (with common factors)"
        d["h1"] = "panels are stationary"
        d["cv_method"] = "normal_asymptotic"
        d["pvalue_method"] = "normal_left_tail"
        d["tail"] = "left"
        d["reference"] = "Moon & Perron (2004)"
        _tm_put_spec_fields!(d, obj)
        _tm_put!(d, "n_factors", _tm_prop(obj, :n_factors))
    elseif tname === :PANICResult
        d["h0"] = "unit root in factor or idiosyncratic component"
        d["h1"] = "stationary component"
        d["cv_method"] = "bai_ng2004_2010"
        d["pvalue_method"] = "adf_and_normal_pooled"
        d["tail"] = "left"
        d["reference"] = "Bai & Ng (2004, 2010)"
        _tm_put_spec_fields!(d, obj)
        _tm_put!(d, "n_factors", _tm_prop(obj, :n_factors))
        _tm_put!(d, "method", _tm_prop(obj, :method))
    elseif tname === :PedroniResult
        d["h0"] = "no panel cointegration"
        d["h1"] = "panel cointegration"
        d["cv_method"] = "pedroni1999_table2_normal"
        d["pvalue_method"] = "normal_asymptotic"
        d["kernel"] = "bartlett"
        d["reference"] = "Pedroni (1999, 2004)"
        _tm_put_spec_fields!(d, obj)
        _tm_put!(d, "lags", _tm_prop(obj, :adf_lags))
        _tm_put!(d, "n_regressors", _tm_prop(obj, :n_regressors))
    elseif tname === :KaoResult
        d["h0"] = "no panel cointegration"
        d["h1"] = "panel cointegration"
        d["cv_method"] = "normal_asymptotic"
        d["pvalue_method"] = "normal_left_tail"
        d["tail"] = "left"
        d["kernel"] = "bartlett"
        d["reference"] = "Kao (1999)"
        _tm_put_spec_fields!(d, obj)
        _tm_put!(d, "bandwidth", _tm_prop(obj, :kernel_lags))
        _tm_put!(d, "n_regressors", _tm_prop(obj, :n_regressors))
    elseif tname === :WesterlundResult
        bs = _tm_prop(obj, :bootstrap)
        has_bs = bs isa Integer && bs > 0
        d["h0"] = "no panel cointegration"
        d["h1"] = "panel cointegration"
        d["cv_method"] = "normal_asymptotic"
        d["pvalue_method"] = has_bs ? "normal_and_bootstrap" : "normal_left_tail"
        d["tail"] = "left"
        d["kernel"] = "bartlett"
        d["reference"] = "Westerlund (2007)"
        _tm_put_spec_fields!(d, obj)
        _tm_put!(d, "leads", _tm_prop(obj, :leads))
        _tm_put!(d, "bandwidth", _tm_prop(obj, :lrwindow))
        _tm_put!(d, "mc_reps", has_bs ? bs : nothing)
        _tm_put!(d, "n_regressors", _tm_prop(obj, :n_regressors))
    elseif tname === :FisherJohansenResult
        d["h0"] = "no panel cointegration at rank r"
        d["h1"] = "panel cointegration rank > r"
        d["cv_method"] = "fisher_johansen"
        d["pvalue_method"] = "fisher_combination"
        d["tail"] = "right"
        d["reference"] = "Maddala & Wu (1999); Johansen (1991)"
        _tm_put_spec_fields!(d, obj)
        _tm_put!(d, "combine", _tm_prop(obj, :combine))
        _tm_put!(d, "n_series", _tm_prop(obj, :n_series))
        _tm_put!(d, "rank", _tm_prop(obj, :rank))
    elseif tname === :DumitrescuHurlinResult
        bs = _tm_prop(obj, :bootstrap)
        has_bs = bs isa Integer && bs > 0
        d["h0"] = "homogeneous non-causality"
        d["h1"] = "Granger causality for at least one panel unit"
        d["cv_method"] = "normal_asymptotic"
        d["pvalue_method"] = has_bs ? "normal_and_bootstrap" : "normal_right_tail"
        d["tail"] = "right"
        d["reference"] = "Dumitrescu & Hurlin (2012)"
        _tm_put_spec_fields!(d, obj)
        _tm_put!(d, "n_units", _tm_prop(obj, :N))
        _tm_put!(d, "lags", _tm_prop(obj, :p))
        _tm_put!(d, "n_skipped", _tm_prop(obj, :n_skipped))
        _tm_put!(d, "mc_reps", has_bs ? bs : nothing)
    elseif tname === :LjungBoxResult
        d["h0"] = "no serial correlation up to lag h"
        d["h1"] = "serial correlation present"
        d["cv_method"] = "chisq_asymptotic"
        d["pvalue_method"] = "chisq_upper_tail"
        d["tail"] = "right"
        d["reference"] = "Ljung & Box (1978)"
        _tm_put_spec_fields!(d, obj)
    elseif tname === :BoxPierceResult
        d["h0"] = "no serial correlation up to lag h"
        d["h1"] = "serial correlation present"
        d["cv_method"] = "chisq_asymptotic"
        d["pvalue_method"] = "chisq_upper_tail"
        d["tail"] = "right"
        d["reference"] = "Box & Pierce (1970)"
        _tm_put_spec_fields!(d, obj)
    elseif tname === :DurbinWatsonResult
        d["h0"] = "no first-order serial correlation"
        d["h1"] = "first-order serial correlation"
        d["cv_method"] = "durbin_watson_approx"
        d["pvalue_method"] = "normal_or_pan_approx"
        d["tail"] = "two-sided"
        d["reference"] = "Durbin & Watson (1950, 1951)"
        _tm_put_spec_fields!(d, obj)
    elseif tname === :NormalityTestResult
        tn = _tm_prop(obj, :test_name)
        dfv = _tm_prop(obj, :df)
        has_df = dfv isa Integer && dfv > 0
        d["h0"] = "residuals are multivariate normal"
        d["h1"] = "residuals are non-normal"
        d["cv_method"] = has_df ? (tn === :mardia_kurtosis ? "normal_asymptotic" : "chisq_asymptotic") : "lognormal_approx"
        d["pvalue_method"] = has_df ? "asymptotic" : "lognormal_approx"
        d["tail"] = "right"
        _tm_put!(d, "test_name", tn)
        _tm_put!(d, "reference", _tm_normality_ref(tn))
        _tm_put_spec_fields!(d, obj)
        !has_df && delete!(d, "df")
    elseif tname === :NormalityTestSuite
        d["test"] = "normality_summary"
        d["h0"] = "residuals are multivariate normal"
        d["h1"] = "residuals are non-normal"
        d["tail"] = "right"
        d["reference"] = "Jarque & Bera (1980); Mardia (1970); Doornik & Hansen (2008); Henze & Zirkler (1990)"
        _tm_put_spec_fields!(d, obj)
        !haskey(d, "nobs") && _tm_put!(d, "nobs", _tm_prop(obj, :T_obs))
        !haskey(d, "n_vars") && _tm_put!(d, "n_vars", _tm_prop(obj, :k))
        res_vec = _tm_prop(obj, :results)
        if res_vec isa AbstractVector
            d["tests"] = String[
                string(_tm_prop(r, :test_name)) for r in res_vec if _tm_prop(r, :test_name) !== nothing
            ]
        end
    elseif tname === :RegDiagnosticResult
        d["cv_method"] = "chisq_or_f_asymptotic"
        d["pvalue_method"] = "asymptotic_upper_tail"
        d["tail"] = "right"
        _tm_put!(d, "test_name", _tm_prop(obj, :test_name))
        _tm_put_spec_fields!(d, obj)
    elseif tname === :GrangerCausalityResult
        d["h0"] = "excluded lags are jointly zero (no Granger causality)"
        d["h1"] = "Granger causality exists"
        d["cv_method"] = "chisq_or_f_asymptotic"
        d["pvalue_method"] = "asymptotic_upper_tail"
        d["tail"] = "right"
        d["reference"] = "Granger (1969)"
        _tm_put_spec_fields!(d, obj)
        _tm_put!(d, "lags", _tm_prop(obj, :p))
        _tm_put!(d, "test_type", _tm_prop(obj, :test_type))
    elseif tname === :LRTestResult
        d["h0"] = "restricted model holds"
        d["h1"] = "unrestricted model preferred"
        d["cv_method"] = "chisq_asymptotic"
        d["pvalue_method"] = "chisq_upper_tail"
        d["tail"] = "right"
        _tm_put_spec_fields!(d, obj)
        _tm_put!(d, "nobs", _tm_prop(obj, :nobs_unrestricted))
    elseif tname === :LMTestResult
        d["h0"] = "restricted model holds"
        d["h1"] = "score differs from zero"
        d["cv_method"] = "chisq_asymptotic"
        d["pvalue_method"] = "chisq_upper_tail"
        d["tail"] = "right"
        _tm_put_spec_fields!(d, obj)
    elseif tname === :ArellanoBondARTestResult
        d["h0"] = "no order-k autocorrelation in first-differenced residuals"
        d["h1"] = "autocorrelation present"
        d["cv_method"] = "normal_asymptotic"
        d["pvalue_method"] = "normal_two_sided"
        d["tail"] = "two-sided"
        d["reference"] = "Arellano & Bond (1991)"
        _tm_put!(d, "order", _tm_prop(obj, :order))
    elseif tname === :EDFTestResult
        d["h0"] = "sample follows specified distribution"
        d["h1"] = "sample departs from distribution"
        d["tail"] = "right"
        _tm_put!(d, "cv_method", _tm_prop(obj, :case))
        _tm_put!(d, "test", _tm_prop(obj, :test))
        _tm_put!(d, "dist", _tm_prop(obj, :dist))
        _tm_put_spec_fields!(d, obj)
    elseif tname === :VarianceRatioResult
        bs = _tm_prop(obj, :bootstrap)
        has_bs = bs isa Integer && bs > 0
        d["h0"] = "random walk (VR(q) = 1)"
        d["h1"] = "serial dependence (VR(q) != 1)"
        d["pvalue_method"] = has_bs ? "asymptotic_and_wild_bootstrap" : "asymptotic"
        d["reference"] = "Lo & MacKinlay (1988); Chow & Denning (1993); Wright (2000); Kim (2006)"
        _tm_put_spec_fields!(d, obj)
        _tm_put!(d, "cv_method", _tm_prop(obj, :method))
        _tm_put!(d, "method", _tm_prop(obj, :method))
        _tm_put!(d, "robust", _tm_prop(obj, :robust))
        _tm_put!(d, "mc_reps", has_bs ? bs : nothing)
    elseif tname === :BDSResult
        bs = _tm_prop(obj, :bootstrap)
        has_bs = bs isa Integer && bs > 0
        d["h0"] = "series is i.i.d."
        d["h1"] = "nonlinear/serial dependence"
        d["cv_method"] = "normal_asymptotic"
        d["pvalue_method"] = has_bs ? "normal_and_bootstrap" : "normal_two_sided"
        d["tail"] = "two-sided"
        d["reference"] = "Brock, Dechert, Scheinkman & LeBaron (1996)"
        _tm_put_spec_fields!(d, obj)
        _tm_put!(d, "small_sample", _tm_prop(obj, :small_sample))
        _tm_put!(d, "mc_reps", has_bs ? bs : nothing)
    elseif tname === :EqualityTestResult
        ex = _tm_prop(obj, :exact) === true
        d["h0"] = "equal distribution across groups"
        d["h1"] = "distributions differ"
        d["pvalue_method"] = ex ? "exact" : "asymptotic"
        d["tail"] = "two-sided"
        _tm_put!(d, "test_name", _tm_prop(obj, :test_name))
        _tm_put!(d, "n_groups", _tm_prop(obj, :n_groups))
        _tm_put!(d, "df1", _tm_prop(obj, :df1))
        _tm_put!(d, "df2", _tm_prop(obj, :df2))
        _tm_put!(d, "exact", ex)
    elseif tname === :CorTestResult
        ex = _tm_prop(obj, :exact) === true
        d["h0"] = "zero association"
        d["h1"] = "nonzero association"
        d["pvalue_method"] = ex ? "exact" : "asymptotic"
        d["tail"] = "two-sided"
        _tm_put_spec_fields!(d, obj)
        _tm_put!(d, "method", _tm_prop(obj, :method))
        _tm_put!(d, "exact", ex)
        _tm_put!(d, "conf_level", _tm_prop(obj, :conf_level))
    elseif is_ur || (tname in _GENERIC_MEM_TEST_STRUCTS)
        _tm_put_spec_fields!(d, obj)
        _tm_put!(d, "test_name", _tm_prop(obj, :test_name))
        _tm_put!(d, "cv_method", _tm_prop(obj, :cv_source))
        _tm_put!(d, "order", _tm_prop(obj, :order))
        _tm_put!(d, "trimming", _tm_prop(obj, :trimming))
        _tm_put!(d, "conf_level", _tm_prop(obj, :conf_level))
    else
        return nothing
    end

    isempty(d) && return nothing
    return d
end
