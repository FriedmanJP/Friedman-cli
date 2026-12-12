# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

using Test
using JLD2
using MacroEconometricModels
using Friedman

const _MEM = MacroEconometricModels

@testset "Storage & Pure-Base IO" begin
    @testset "Single .jld2 save_handle, inspect_handle, and load_handle round-trip" begin
        mktempdir() do dir
            ctx = Friedman.ExecutionContext(; cwd = dir, data_root = dir)
            cache = Friedman.ContentAddressableCache(; max_bytes = 64 * 1024 * 1024)
            var_fit = fixture_var_fit()

            art = Friedman.save_handle(var_fit, "var_fit.jld2"; ctx = ctx)
            @test art isa Friedman.ArtifactPayload
            @test art.format == "jld2"
            @test art.kind == "model"
            @test art.key === nothing
            @test art.mime_type == "application/x-jld2"
            @test art.bytes > 0
            @test occursin(r"^[0-9a-f]{64}$", art.sha256)
            @test art.meta["format_version"] == 2
            @test isfile(art.path)

            info = Friedman.inspect_handle("var_fit.jld2"; ctx = ctx)
            @test info["format_version"] == 2
            @test info["bundle"] === false
            @test info["type"] == "VARModel"
            @test occursin(r"^[0-9a-f]{64}$", info["payload_sha256"])

            reloaded = Friedman.load_handle("var_fit.jld2"; ctx = ctx, cache = cache)
            @test reloaded isa _MEM.VARModel
            @test reloaded.p == var_fit.p
            @test reloaded.varnames == var_fit.varnames
            @test reloaded.B == var_fit.B
            @test reloaded.Sigma == var_fit.Sigma

            # Overwrite protection when overwrite=false
            err_exists = try
                Friedman.save_handle(var_fit, "var_fit.jld2"; ctx = ctx, overwrite = false)
                nothing
            catch e
                e
            end
            @test err_exists isa Friedman.FrdcError
            @test err_exists.code == "data/file-exists"
            @test err_exists.exit_code == 3
        end
    end

    @testset "workspace.jld2#key zero-deserialization bundle upsert preserves sibling SHA-256" begin
        mktempdir() do dir
            ctx = Friedman.ExecutionContext(; cwd = dir, data_root = dir)
            cache = Friedman.ContentAddressableCache(; max_bytes = 64 * 1024 * 1024)
            var_fit = fixture_var_fit()
            ts_data = fixture_ts_data()
            io_data = fixture_io_data()

            a1 = Friedman.save_handle(var_fit, "workspace.jld2#var_fit"; ctx = ctx)
            @test a1.kind == "bundle"
            @test a1.key == "var_fit"

            info_before = Friedman.inspect_handle("workspace.jld2#var_fit"; ctx = ctx)
            sha_var_before = info_before["payload_sha256"]
            @test occursin(r"^[0-9a-f]{64}$", sha_var_before)

            # Upsert second and third siblings into the same workspace bundle
            a2 = Friedman.save_handle(ts_data, "workspace.jld2#ts_data"; ctx = ctx)
            @test a2.key == "ts_data"
            a3 = Friedman.save_handle(io_data, "workspace.jld2#io_data"; ctx = ctx)
            @test a3.key == "io_data"

            keys_list = Friedman.list_handle_keys("workspace.jld2"; ctx = ctx)
            @test keys_list == ["io_data", "ts_data", "var_fit"]

            # Sibling payload SHA-256 MUST remain bit-identical after subsequent upserts
            info_after = Friedman.inspect_handle("workspace.jld2#var_fit"; ctx = ctx)
            @test info_after["payload_sha256"] == sha_var_before

            # All three bundle entries deserialize cleanly
            r_var = Friedman.load_handle("workspace.jld2#var_fit"; ctx = ctx, cache = cache)
            r_ts = Friedman.load_handle("workspace.jld2#ts_data"; ctx = ctx, cache = cache)
            r_io = Friedman.load_handle("workspace.jld2#io_data"; ctx = ctx, cache = cache)
            @test r_var isa _MEM.VARModel && r_var.B == var_fit.B
            @test r_ts isa _MEM.TimeSeriesData && r_ts.data == ts_data.data
            @test r_io isa _MEM.IOData && r_io.Z == io_data.Z

            # Loading bundle without #key fails with actionable data/bundle-key-required
            err_nokey = try
                Friedman.load_handle("workspace.jld2"; ctx = ctx, cache = cache)
                nothing
            catch e
                e
            end
            @test err_nokey isa Friedman.FrdcError
            @test err_nokey.code == "data/bundle-key-required"
            @test err_nokey.exit_code == 3
        end
    end

    @testset "SHA-256 tamper rejection, corrupt archive, and non-.jld2 format rejection" begin
        mktempdir() do dir
            ctx = Friedman.ExecutionContext(; cwd = dir, data_root = dir)
            var_fit = fixture_var_fit()
            art = Friedman.save_handle(var_fit, "clean.jld2"; ctx = ctx)

            # Construct tampered archive preserving header structure but corrupting payload_sha256
            tampered_path = joinpath(dir, "tampered.jld2")
            hdr, payload = JLD2.jldopen(art.path, "r") do f
                return (deepcopy(f["header"]), deepcopy(f["payload"]))
            end
            hdr["payload_sha256"] = repeat("0", 64)
            JLD2.jldopen(tampered_path, "w") do f
                f["header"] = hdr
                f["payload"] = payload
            end

            # O(1) inspect_handle still reports header cleanly
            t_info = Friedman.inspect_handle("tampered.jld2"; ctx = ctx)
            @test t_info["format_version"] == 2
            @test t_info["payload_sha256"] == repeat("0", 64)

            # load_handle with verify_integrity=true rejects tampered payload
            err_tamper = try
                Friedman.load_handle("tampered.jld2"; ctx = ctx, verify_integrity = true, cache = nothing)
                nothing
            catch e
                e
            end
            @test err_tamper isa Friedman.FrdcError
            @test err_tamper.code in ("data/integrity-failed", "data/serialization")
            @test err_tamper.exit_code == 3

            # Corrupt non-HDF5 bytes rejected cleanly
            bad_bytes_path = joinpath(dir, "corrupt.jld2")
            write(bad_bytes_path, repeat("not-a-valid-jld2-file", 4))
            err_corrupt = try
                Friedman.load_handle("corrupt.jld2"; ctx = ctx, cache = nothing)
                nothing
            catch e
                e
            end
            @test err_corrupt isa Friedman.FrdcError
            @test err_corrupt.code == "data/corrupt-handle"
            @test err_corrupt.exit_code == 3

            # Corrupt mid-file HDF5 object header & post-header truncation map to data/corrupt-handle (exit 3)
            raw_valid = read(art.path)
            mid_corrupt = copy(raw_valid)
            mid_corrupt[560:min(length(mid_corrupt), 580)] .= 0xff
            write(joinpath(dir, "mid_corrupt.jld2"), mid_corrupt)
            write(joinpath(dir, "trunc_corrupt.jld2"), raw_valid[1:min(length(raw_valid), 600)])

            for corrupt_ref in ("mid_corrupt.jld2", "trunc_corrupt.jld2")
                for fn in (
                    () -> Friedman.load_handle(corrupt_ref; ctx = ctx, cache = nothing),
                    () -> Friedman.inspect_handle(corrupt_ref; ctx = ctx),
                    () -> Friedman.list_handle_keys(corrupt_ref; ctx = ctx),
                )
                    err_mid = try
                        fn()
                        nothing
                    catch e
                        e
                    end
                    @test err_mid isa Friedman.FrdcError
                    @test err_mid.code == "data/corrupt-handle"
                    @test err_mid.exit_code == 3
                end
            end

            # Appending a bundle key onto a mid-corrupted JLD2 file also maps to data/corrupt-handle (exit 3)
            err_bcorrupt = try
                Friedman.save_handle(var_fit, "mid_corrupt.jld2#extra"; ctx = ctx)
                nothing
            catch e
                e
            end
            @test err_bcorrupt isa Friedman.FrdcError
            @test err_bcorrupt.code == "data/corrupt-handle"
            @test err_bcorrupt.exit_code == 3

            # Non-.jld2 extensions rejected at parse_handle_ref
            for bad_ref in ("model.bin", "model.toml", "model.json", "model.dat")
                err_ext = try
                    Friedman.parse_handle_ref(bad_ref)
                    nothing
                catch e
                    e
                end
                @test err_ext isa Friedman.FrdcError
                @test err_ext.code == "data/unsupported-format"
                @test err_ext.exit_code == 3
            end
        end
    end

    @testset "FRDC_DATA_ROOT confinement blocks ../escape and symlink escape" begin
        mktempdir() do parent_dir
            sandbox = joinpath(parent_dir, "sandbox")
            outside = joinpath(parent_dir, "outside")
            mkpath(sandbox)
            mkpath(outside)

            ctx = Friedman.ExecutionContext(; cwd = sandbox, data_root = sandbox)

            ok_path = Friedman.resolve_confined_path("nested/model.jld2", ctx)
            @test startswith(ok_path, realpath(sandbox))

            # Direct relative ../ escape rejected
            err_rel = try
                Friedman.resolve_confined_path("../outside/escape.jld2", ctx)
                nothing
            catch e
                e
            end
            @test err_rel isa Friedman.FrdcError
            @test err_rel.code == "usage/path-denied"
            @test err_rel.exit_code == 2

            # Absolute outside path rejected
            err_abs = try
                Friedman.resolve_confined_path(joinpath(outside, "escape.jld2"), ctx)
                nothing
            catch e
                e
            end
            @test err_abs isa Friedman.FrdcError
            @test err_abs.code == "usage/path-denied"
            @test err_abs.exit_code == 2

            # Symlink pointing outside sandbox rejected (POSIX)
            if !Sys.iswindows()
                link_path = joinpath(sandbox, "escape_link")
                symlink(outside, link_path)
                err_sym = try
                    Friedman.resolve_confined_path(joinpath("escape_link", "secret.jld2"), ctx)
                    nothing
                catch e
                    e
                end
                @test err_sym isa Friedman.FrdcError
                @test err_sym.code == "usage/path-denied"
                @test err_sym.exit_code == 2
            end
        end
    end

    @testset "Pure-Base RFC-4180 CSV parser & writer edge cases" begin
        # Quotes, escaped quotes, embedded commas, embedded newlines, UTF-8 BOM, CRLF, missing values
        bom_crlf_csv = "\ufeffid,label,val,opt\r\n" *
                       "1,\"alpha, beta\",1.5,10\r\n" *
                       "2,\"say \"\"hello\"\"\",NA,\r\n" *
                       "3,\"line1\nline2\",-Inf,30\r\n" *
                       "4,plain,Inf,null\r\n"

        cols = Friedman.read_csv_columns(IOBuffer(bom_crlf_csv))
        @test keys(cols) == (:id, :label, :val, :opt)
        @test cols.id == Int64[1, 2, 3, 4]
        @test cols.label == ["alpha, beta", "say \"hello\"", "line1\nline2", "plain"]
        @test cols.val[1] == 1.5
        @test ismissing(cols.val[2])
        @test cols.val[3] === -Inf
        @test cols.val[4] === Inf
        @test cols.opt[1] == 10
        @test ismissing(cols.opt[2])
        @test cols.opt[3] == 30
        @test ismissing(cols.opt[4])

        # Non-finite NaN round-trip when NaN is not mapped to missing
        nt_nonfinite = (
            tag = ["a,b", "quote\"here", "multi\nline"],
            x = Float64[NaN, Inf, -Inf],
            m = Union{Missing,Float64}[1.25, missing, -2.5],
        )
        buf = IOBuffer()
        Friedman.write_csv_columns(buf, nt_nonfinite)
        csv_text = String(take!(buf))
        @test occursin("\"a,b\"", csv_text)
        @test occursin("\"quote\"\"here\"", csv_text)
        @test occursin("NaN", csv_text)
        @test occursin("Inf", csv_text)
        @test occursin("-Inf", csv_text)

        rt = Friedman.read_csv_columns(
            IOBuffer(csv_text);
            missing_strings = ("", "NA", "null", "NULL"),
        )
        @test rt.tag == nt_nonfinite.tag
        @test isnan(rt.x[1])
        @test rt.x[2] === Inf
        @test rt.x[3] === -Inf
        @test rt.m[1] == 1.25
        @test ismissing(rt.m[2])
        @test rt.m[3] == -2.5

        # Malformed CSV errors
        err_unterm = try
            Friedman.read_csv_columns(IOBuffer("a,b\n1,\"unterminated\n"))
            nothing
        catch e
            e
        end
        @test err_unterm isa Friedman.FrdcError
        @test err_unterm.code == "data/malformed-csv"
        @test err_unterm.exit_code == 3

        err_ragged = try
            Friedman.read_csv_columns(IOBuffer("a,b\n1,2\n3,4,5\n"))
            nothing
        catch e
            e
        end
        @test err_ragged isa Friedman.FrdcError
        @test err_ragged.code == "data/malformed-csv"

        # Container loaders: CSV -> TimeSeriesData and PanelData
        mktempdir() do dir
            ctx = Friedman.ExecutionContext(; cwd = dir, data_root = dir)
            ts_path = joinpath(dir, "macro.csv")
            write(ts_path, "date,gdp,cpi\n2020Q1,1.1,2.2\n2020Q2,1.3,2.4\n2020Q3,1.5,2.6\n")
            ts = Friedman.load_timeseries_input(ts_path; ctx = ctx, frequency = :quarterly)
            @test ts isa _MEM.TimeSeriesData
            @test ts.varnames == ["gdp", "cpi"]
            @test size(ts.data) == (3, 2)
            @test ts.dates == ["2020Q1", "2020Q2", "2020Q3"]

            panel_path = joinpath(dir, "panel.csv")
            write(panel_path, "id,time,y,x\n1,1,10.0,1.0\n1,2,11.0,2.0\n2,1,20.0,3.0\n2,2,21.0,4.0\n")
            pd = Friedman.load_panel_input(panel_path; ctx = ctx)
            @test pd isa _MEM.PanelData
            @test pd.n_groups == 2
            @test pd.balanced === true
            @test pd.varnames == ["y", "x"]
        end
    end
end
