# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

using Test
using Aqua
using Friedman

@testset "Aqua.jl package quality" begin
    Aqua.test_all(
        Friedman;
        ambiguities = false,
        deps_compat = (check_extras = false,),
        persistent_tasks = (tmax = 60,),
    )
end
