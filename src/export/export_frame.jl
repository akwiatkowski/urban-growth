"""
Animation frame exporter: population density heatmap + transport overlay.

Renders one PNG per simulation step, plus a JSON sidecar with route and
population data for debugging and analysis. The PNG sequence is stitched
into an MP4 by ffmpeg in `run_export.jl`.

Layers (bottom → top):
1. Population density heatmap (Gaussian-smoothed, YlOrRd, quantile-normalized)
2. Base layer (roads, railways, water — subtle context)
3. Bus route lines (offset, colored by route index)
4. Transit stops (white dots, black stroke — no labels for cleaner animation)
5. Stop modifications overlay (added/moved/removed markers with fade-out)
6. Step counter overlay ("Step N | Year Y.Q") + ridership/cycling stats

Reuses:
- `build_data_matrix()` from raster_utils.jl
- `compute_offset_routes()`, `ROUTE_COLORS`, `all_unique_stops()` from bus_routes.jl
- `draw_base_layer!()` from base_layer.jl
- `_grid_ranges()` from export_maps.jl
"""

using Statistics: quantile
using JSON

"""
    export_frame(model, frames_dir::String, step::Int;
                 osm_graph=nothing, resolution::Int=1080)

Render a single animation frame as a square PNG at the given resolution.

Default 1080×1080; use `resolution=3840` for 4K output.
Font sizes and line widths scale proportionally.

# Arguments
- `model`: simulation model (after stepping)
- `frames_dir`: directory to write PNGs into (created if missing)
- `step`: current step number (used for filename zero-padding and label)
- `osm_graph`: LightOSM graph for route rendering (falls back to model)
- `resolution`: pixel size of square frame (default 1080, use 3840 for 4K)
"""
function export_frame(model, frames_dir::String, step::Int;
                      osm_graph=nothing, resolution::Int=1080)
    grid = model.zone_grid
    transit = model.transit
    osm_g = osm_graph !== nothing ? osm_graph : model.osm_graph_drive

    # Scale factor for fonts and line widths relative to 1080p baseline
    scale = resolution / 1080.0

    # ── Figure: borderless, square ──────────────────────────────────────
    fig = Figure(size=(resolution, resolution), figure_padding=0)
    ax = Axis(fig[1, 1], aspect=AxisAspect(1.0))
    hidedecorations!(ax)
    hidespines!(ax)
    xlims!(ax, grid.min_lon, grid.max_lon)
    ylims!(ax, grid.min_lat, grid.max_lat)

    # ── Layer 1: Population density heatmap ──────────────────────────────
    # Gaussian-smoothed (σ=3 → ~150m), quantile-normalized at 95th percentile
    pop_mat = build_data_matrix(grid, p -> Float64(p.population); smooth_σ=3.0)

    nonzero = filter(x -> x > 0.01, vec(pop_mat))
    clip_max = isempty(nonzero) ? 1.0 : quantile(nonzero, 0.95)

    lons, lats = _grid_ranges(grid)
    color_mat = Matrix{RGBAf}(undef, size(pop_mat)...)
    for i in eachindex(pop_mat)
        v = pop_mat[i]
        if v < 0.01
            # Light gray for empty cells
            color_mat[i] = RGBAf(0.92, 0.92, 0.92, 1.0)
        else
            # YlOrRd: yellow (low) → orange → red (high)
            t = clamp(v / clip_max, 0.0, 1.0)
            r = clamp(1.0, 0.0, 1.0)
            g = clamp(1.0 - 0.7t, 0.0, 1.0)
            b = clamp(0.2 - 0.2t, 0.0, 1.0)
            color_mat[i] = RGBAf(r, g, b, 0.85)
        end
    end
    image!(ax, lons[1]..lons[end], lats[1]..lats[end], color_mat)

    # ── Layer 2: Base layer (subtle road/railway context) ────────────────
    if !isempty(model.road_segments)
        draw_base_layer!(ax, model.map_features; style=:data,
                         road_segments=model.road_segments)
    else
        draw_base_layer!(ax, model.map_features; style=:data)
    end

    # ── Layer 3: Bus routes (offset, colored) ────────────────────────────
    (offset_coords, sharing_counts) = compute_offset_routes(transit.routes, osm_g)
    for (i, route) in enumerate(transit.routes)
        route.active || continue
        color = ROUTE_COLORS[mod1(i, length(ROUTE_COLORS))]

        if haskey(offset_coords, i) && length(offset_coords[i]) >= 2
            rlons = [c[1] for c in offset_coords[i]]
            rlats = [c[2] for c in offset_coords[i]]
            lw = 3*scale * (get(sharing_counts, i, 1) > 1 ? 1.5 : 1.0)
            lines!(ax, rlons, rlats; color=color, linewidth=lw, alpha=0.85)
        end
    end

    # ── Layer 4: Transit stops (white dots, no labels) ───────────────────
    stops = all_unique_stops(transit)
    if !isempty(stops)
        slons = [s.lon for s in stops]
        slats = [s.lat for s in stops]
        scatter!(ax, slons, slats;
            color=:white, markersize=5*scale, marker=:circle,
            strokecolor=:black, strokewidth=1.0*scale)
    end

    # ── Layer 5: Stop modifications overlay (added/moved/removed markers) ──
    # Recent stop changes fade out over 6 steps for visual continuity.
    # Green diamond = added, orange triangle = moved_to, red × = removed/moved_from
    fade_steps = 6
    for mod in transit.recent_modifications
        age = step - mod.step
        (0 <= age <= fade_steps) || continue
        # Fade alpha from 1.0 → 0.2 over fade_steps
        alpha = 1.0 - 0.8 * (age / fade_steps)

        if mod.mod_type == :added
            scatter!(ax, [mod.lon], [mod.lat];
                marker=:diamond, markersize=10*scale,
                color=RGBAf(0.2, 0.8, 0.2, alpha),
                strokecolor=RGBAf(0.0, 0.4, 0.0, alpha), strokewidth=1.5*scale)
        elseif mod.mod_type == :moved_to
            scatter!(ax, [mod.lon], [mod.lat];
                marker=:utriangle, markersize=10*scale,
                color=RGBAf(1.0, 0.6, 0.0, alpha),
                strokecolor=RGBAf(0.6, 0.3, 0.0, alpha), strokewidth=1.5*scale)
        elseif mod.mod_type in (:removed, :moved_from)
            scatter!(ax, [mod.lon], [mod.lat];
                marker=:xcross, markersize=10*scale,
                color=RGBAf(0.9, 0.1, 0.1, alpha),
                strokecolor=RGBAf(0.5, 0.0, 0.0, alpha), strokewidth=2.0*scale)
        end
    end

    # ── Layer 6: HUD overlay (top-left, white text with dark shadow) ────
    # Line 1: step/year counter
    steps_per_year = model.config.steps_per_year
    year = step / steps_per_year
    year_str = isinteger(year) ? string(Int(year)) : string(round(year, digits=2))
    line1 = "Step $step | Year $year_str"

    # Line 2: ridership stats from metrics_history
    h = model.metrics_history
    bus_pax = round(Int, h[:mode_bus][end])
    train_pax = round(Int, h[:mode_train][end])
    cyclists = round(Int, h[:mode_cycle][end])
    line2 = "Bus: $bus_pax | Train: $train_pax | Cycling: $cyclists"

    # Position in data coordinates: top-left corner with small margin
    lon_margin = (grid.max_lon - grid.min_lon) * 0.03
    lat_margin = (grid.max_lat - grid.min_lat) * 0.03
    lx = grid.min_lon + lon_margin
    ly1 = grid.max_lat - lat_margin

    # Helper: draw text with dark shadow outline for readability
    function _hud_text!(ax, x, y, txt; fontsize=16)
        shadow_off = round(Int, 2 * scale)
        for dx in [-shadow_off, 0, shadow_off], dy in [-shadow_off, 0, shadow_off]
            (dx == 0 && dy == 0) && continue
            text!(ax, x, y; text=txt, fontsize=fontsize,
                color=RGBAf(0, 0, 0, 0.7),
                align=(:left, :top), offset=(dx, dy))
        end
        text!(ax, x, y; text=txt, fontsize=fontsize,
            color=:white, align=(:left, :top))
    end

    _hud_text!(ax, lx, ly1, line1; fontsize=round(Int, 16*scale))
    # Second line offset below first
    ly2 = ly1 - (grid.max_lat - grid.min_lat) * 0.035
    _hud_text!(ax, lx, ly2, line2; fontsize=round(Int, 13*scale))

    # ── Save PNG ─────────────────────────────────────────────────────────
    mkpath(frames_dir)
    basename = "population_transport_$(lpad(step, 4, '0'))"
    save(joinpath(frames_dir, "$(basename).png"), fig; px_per_unit=1)

    # ── Save JSON sidecar (routes + population data for debugging) ─────
    _export_frame_json(model, frames_dir, basename, step)

    return nothing
end

"""
    _export_frame_json(model, frames_dir, basename, step)

Write a JSON sidecar alongside the PNG frame with route and population
data for debugging and analysis.

Contents:
- `step`, `year`: simulation time
- `population`: grid-level population summary (total, by ring, top cells)
- `mode_split`: current agent count per transport mode
- `transit`: system totals + per-route details with per-stop ridership
- `walking_sheds`: summary statistics
"""
function _export_frame_json(model, frames_dir::String, basename::String, step::Int)
    cfg = model.config
    grid = model.zone_grid
    transit = model.transit
    sheds = model.walking_sheds

    year = step / cfg.steps_per_year
    h = model.metrics_history
    n = length(h[:population])

    # ── Population summary ──────────────────────────────────────────────
    total_pop = n > 0 ? round(Int, h[:population][end]) : 0

    # Population by ring (concentric bands from center)
    ring_pop = Dict{String, Int}()
    for (r_min, r_max) in [(0.0, 1.0), (1.0, 2.0), (2.0, 3.0), (3.0, 5.0), (5.0, Inf)]
        label = isinf(r_max) ? "$(r_min)km+" : "$(r_min)-$(r_max)km"
        rpop = 0
        for r in 1:grid.rows, c in 1:grid.cols
            p = grid.parcels[r, c]
            d = UrbanGrowth.haversine_km(p.center_lat, p.center_lon,
                                         cfg.center_lat, cfg.center_lon)
            if r_min <= d < r_max
                rpop += p.population
            end
        end
        ring_pop[label] = rpop
    end

    # Top 20 cells by population (for spotting anomalies)
    top_cells = Tuple{Int, Int, Int, Float64, Float64}[]  # (pop, row, col, lat, lon)
    for r in 1:grid.rows, c in 1:grid.cols
        p = grid.parcels[r, c]
        p.population > 0 && push!(top_cells, (p.population, r, c, p.center_lat, p.center_lon))
    end
    sort!(top_cells, by=x -> -x[1])
    top_cells = first(top_cells, 20)

    # ── Mode split ──────────────────────────────────────────────────────
    mode_split = Dict(
        "car" => n > 0 && haskey(h, :mode_car) ? round(Int, h[:mode_car][end]) : 0,
        "bus" => n > 0 && haskey(h, :mode_bus) ? round(Int, h[:mode_bus][end]) : 0,
        "train" => n > 0 && haskey(h, :mode_train) ? round(Int, h[:mode_train][end]) : 0,
        "cycle" => n > 0 && haskey(h, :mode_cycle) ? round(Int, h[:mode_cycle][end]) : 0,
        "walk" => n > 0 && haskey(h, :mode_walk) ? round(Int, h[:mode_walk][end]) : 0,
    )

    # ── Routes ──────────────────────────────────────────────────────────
    osm_graph = model.osm_graph_drive
    route_data = []
    for route in transit.routes
        dist_km = route_distance_km(route, osm_graph)
        dt = route.peak_frequency * cfg.peak_hours + route.offpeak_frequency * cfg.offpeak_hours

        stop_data = []
        for s in route.stops
            # Walking shed stats for this stop
            shed_info = Dict{String, Any}()
            if haskey(sheds, s.node_id)
                shed_cells = sheds[s.node_id]
                if !isempty(shed_cells)
                    dists_m = [d * 1000.0 for (_, d) in shed_cells]
                    shed_pop = sum(grid.parcels[rc...].population for (rc, _) in shed_cells; init=0)
                    shed_info = Dict(
                        "cells" => length(shed_cells),
                        "pop" => shed_pop,
                        "avg_walk_m" => round(sum(dists_m) / length(dists_m), digits=0),
                        "max_walk_m" => round(maximum(dists_m), digits=0),
                    )
                end
            end

            push!(stop_data, Dict(
                "name" => s.name,
                "lat" => round(s.lat, digits=6),
                "lon" => round(s.lon, digits=6),
                "node_id" => s.node_id,
                "boardings" => round(s.daily_boardings, digits=1),
                "alightings" => round(s.daily_alightings, digits=1),
                "walking_shed" => shed_info,
            ))
        end

        push!(route_data, Dict(
            "id" => route.id,
            "name" => route.name,
            "type" => string(route.route_type),
            "active" => route.active,
            "distance_km" => round(dist_km, digits=2),
            "daily_trips" => round(dt, digits=1),
            "peak_freq" => round(route.peak_frequency, digits=2),
            "offpeak_freq" => round(route.offpeak_frequency, digits=2),
            "cost_per_trip" => round(route.cost_per_trip, digits=1),
            "ridership_est" => round(route.ridership, digits=0),
            "observed_ridership" => round(route.observed_ridership, digits=1),
            "stops" => stop_data,
        ))
    end

    # ── Walking shed summary ────────────────────────────────────────────
    bus_sheds = count(k -> k > 0, keys(sheds))
    train_sheds = count(k -> k < 0, keys(sheds))
    total_shed_cells = 0
    for (_, cells) in sheds
        total_shed_cells += length(cells)
    end

    # ── Assemble ────────────────────────────────────────────────────────
    data = Dict(
        "step" => step,
        "year" => round(year, digits=2),
        "population" => Dict(
            "total" => total_pop,
            "by_ring" => ring_pop,
            "top_cells" => [Dict(
                "pop" => tc[1], "row" => tc[2], "col" => tc[3],
                "lat" => round(tc[4], digits=6), "lon" => round(tc[5], digits=6),
            ) for tc in top_cells],
        ),
        "mode_split" => mode_split,
        "avg_satisfaction" => n > 0 ? round(h[:avg_satisfaction][end], digits=3) : 0.0,
        "transit" => Dict(
            "total_ridership" => round(transit.total_ridership, digits=0),
            "total_cost" => round(transit.total_cost, digits=0),
            "optimization_count" => transit.optimization_count,
            "routes" => route_data,
        ),
        "walking_sheds" => Dict(
            "bus_stops" => bus_sheds,
            "train_stations" => train_sheds,
            "total_cells_covered" => total_shed_cells,
        ),
    )

    json_path = joinpath(frames_dir, "$(basename).json")
    open(json_path, "w") do io
        JSON.print(io, data, 2)
    end
end
