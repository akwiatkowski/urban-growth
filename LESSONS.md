<!-- Generated and maintained by Claude -->

# Lessons Learned

## GLMakie: colsize!/rowsize! requires existing content
**Date:** 2026-03-13
**Context:** Dashboard crashed with "Can't set size of invalid column 2" because `colsize!(fig.layout, 2, ...)` was called in `create_map_figure` before any content was placed in column 2 (the sidebar was added later in `run_dashboard`).
**Fix:** Move `colsize!`/`rowsize!` calls after all content is placed in the grid positions they reference.
**Prevention:** Always place content first, size second. Visualization files are loaded separately from the module and not covered by `runtests.jl` — added a visualization smoke test to catch layout errors.

## Makie: barplot bar_labels accepts Vector{String}, not :values Symbol
**Date:** 2026-03-15
**Context:** `barplot(..., bar_labels = :values)` crashed with a type error in newer Makie versions. The `:values` shorthand for auto-formatting bar labels was removed or changed.
**Fix:** Pre-format labels as `Vector{String}` (e.g., `bar_labels = ["$(round(v, digits=1))%" for v in values]`).
**Prevention:** Makie's API surface changes frequently between minor versions. When using convenience shortcuts (Symbols, special values), check the current docs or use explicit types.

## LightOSM: weight_type=:distance with graph_type=:light gives km, not meters
**Date:** 2026-03-13
**Context:** `route_distance_km` and `graph_distance_km` both divided by 1000 assuming meter-scale weights. Actual edge weights matched haversine_km values with ratio ≈ 1.0, confirming they're already in km.
**Fix:** Remove `/ 1000.0` from both functions.
**Prevention:** Always verify units empirically when using third-party graph libraries — compare edge weights against known distances.
