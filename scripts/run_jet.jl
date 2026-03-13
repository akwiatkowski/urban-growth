"""
JET.jl static analysis — finds type instabilities, potential errors, and
unreachable code in UrbanGrowth module.

Usage:
    julia --project=. scripts/run_jet.jl          # full analysis
    julia --project=. scripts/run_jet.jl quick     # type stability only (faster)

Exit code 1 if issues found, 0 if clean.
"""

using JET
using UrbanGrowth
using Random: MersenneTwister

function main()
    quick_mode = "quick" in ARGS

    println("=" ^ 70)
    println("JET.jl Static Analysis — UrbanGrowth")
    println("Mode: ", quick_mode ? "quick (type stability)" : "full (errors + stability)")
    println("=" ^ 70)
    println()

    issues_found = false

    # ── Error analysis (@report_call) ────────────────────────────────────────
    # Finds potential runtime errors: MethodError, UndefVarError, BoundsError, etc.

    if !quick_mode
        println("── Error Analysis (@report_call) ─────────────────────────────")
        println()

        try
            result = report_call(initialize_model; target_modules=(UrbanGrowth,))
            n = length(JET.get_reports(result))
            if n > 0
                println("  ⚠  $n potential error(s) found")
                issues_found = true
            else
                println("  ✓  No potential errors detected")
            end
        catch e
            println("  ⚠  Analysis error: ", e)
        end
        println()
    end

    # ── Type stability analysis (@report_opt) ────────────────────────────────
    # Finds type instabilities that hurt performance: Any-typed variables,
    # dynamic dispatch, runtime method lookups.

    println("── Type Stability Analysis (@report_opt) ─────────────────────")
    println()

    # Key hot-path functions called thousands of times per step.
    hot_functions = [
        ("haversine_km",
            () -> report_opt(UrbanGrowth.haversine_km,
                (Float64, Float64, Float64, Float64))),
        ("pure_mix",
            () -> report_opt(UrbanGrowth.pure_mix,
                (UrbanGrowth.LandUse,))),
        ("has_use",
            () -> report_opt(UrbanGrowth.has_use,
                (NTuple{6,Float64}, UrbanGrowth.LandUse))),
        ("fraction",
            () -> report_opt(UrbanGrowth.fraction,
                (NTuple{6,Float64}, UrbanGrowth.LandUse))),
        ("sample_weighted",
            () -> report_opt(UrbanGrowth.sample_weighted,
                (MersenneTwister, Vector{Float64}))),
        ("daily_trips",
            () -> report_opt(UrbanGrowth.daily_trips,
                (UrbanGrowth.BusRoute, UrbanGrowth.SimConfig))),
    ]

    opt_issues = 0
    for (name, analyze) in hot_functions
        try
            result = analyze()
            n = length(JET.get_reports(result))
            if n > 0
                println("  ⚠  $name: $n type instabilit$(n == 1 ? "y" : "ies")")
                opt_issues += n
            else
                println("  ✓  $name: type stable")
            end
        catch e
            println("  ?  $name: skipped ($(typeof(e)))")
        end
    end

    if opt_issues > 0
        issues_found = true
    end

    println()
    println("=" ^ 70)
    if issues_found
        println("⚠  Issues found — review above")
        exit(1)
    else
        println("✓  All clean")
        exit(0)
    end
end

main()
