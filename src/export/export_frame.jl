"""
Animation frame exporter: population density heatmap + transport overlay.

Renders one PNG per simulation step, plus a JSON sidecar with route and
population data for debugging and analysis. The PNG sequence is stitched
into an MP4 by ffmpeg in `run_export.jl`.

Layers (bottom → top):
1. Population density heatmap (blue empty → blue-green-red populated, square cells)
2. Base layer (roads, railways, water — visible grayscale context)
3. Bus route lines (offset, colored by route index, multiline for shared segments)
4. Transit stops (white dots, black stroke)
5. Village labels with daily passenger counts (for bus-connected villages)
6. Stop modifications overlay (added/moved/removed markers with fade-out)
7. Status bar (bottom-left: year, population, bus/train/cycling stats)

Reuses:
- `build_data_matrix()` from raster_utils.jl
- `compute_ribbon_segments()`, `draw_ribbon_routes!()`, `ROUTE_COLORS`, `all_unique_stops()` from bus_routes.jl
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
                      osm_graph=nothing, resolution::Int=1080,
                      time_multiplier::Float64=1.0)
    grid = model.zone_grid
    transit = model.transit
    osm_g = osm_graph !== nothing ? osm_graph : model.osm_graph_drive

    # Clear EMA cache at first frame (prevents stale data from REPL reuse)
    step == 1 && empty!(_RIDERSHIP_EMA)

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
    # Navy (empty) → amber → yellow (populated).
    # Uses a FIXED color scale locked at the first frame's 95th percentile,
    # so the city visibly expands as population grows into new cells.
    # Log scale compresses the wide dynamic range from exponential growth.
    pop_mat = build_data_matrix(grid, p -> Float64(p.population); smooth_σ=2.0)

    nonzero = filter(x -> x > 0.01, vec(pop_mat))
    current_p95 = isempty(nonzero) ? 1.0 : quantile(nonzero, 0.95)

    # Lock the color scale to the first frame's value — as population grows
    # beyond this reference, more cells saturate to bright → city visually expands.
    if _FRAME_CLIP_REF[] <= 0.0
        _FRAME_CLIP_REF[] = current_p95
    end
    clip_ref = _FRAME_CLIP_REF[]

    lons, lats = _grid_ranges(grid)
    color_mat = Matrix{RGBAf}(undef, size(pop_mat)...)
    for i in eachindex(pop_mat)
        v = pop_mat[i]
        if v < 0.01
            # Navy blue night sky — HSL(225°, 0.45, 0.15)
            r, g, b = _hsl_to_rgb(225.0, 0.45, 0.15)
            color_mat[i] = RGBAf(r, g, b, 1.0)
        else
            # Log scale: compresses wide range so both sparse outskirts
            # and dense cores are visible in the same frame
            t = clamp(log(1.0 + v) / log(1.0 + clip_ref), 0.0, 1.0)
            # Hue: 225° (navy) → 50° (yellow) — sweep through warm tones
            hue = 225.0 - 175.0 * t
            # Saturation: 0.35 (muted) → 0.70 (vivid)
            sat = 0.35 + 0.35 * t
            # Lightness: 0.20 (dark) → 0.65 (bright starlight)
            lum = 0.20 + 0.45 * t
            r, g, b = _hsl_to_rgb(hue, sat, lum)
            color_mat[i] = RGBAf(r, g, b, 1.0)
        end
    end
    image!(ax, lons[1]..lons[end], lats[1]..lats[end], color_mat)

    # ── Layer 2: Base layer (visible grayscale road/railway context) ────
    if !isempty(model.road_segments)
        draw_base_layer!(ax, model.map_features; style=:frame,
                         road_segments=model.road_segments)
    else
        draw_base_layer!(ax, model.map_features; style=:frame)
    end

    # ── Layer 3: Bus routes (ribbon rendering for shared segments) ─────
    base_lw = 3.0 * scale
    px_width = Float64(resolution)
    ribbon_segs = compute_ribbon_segments(transit.routes, osm_g, grid;
                                           base_lw=base_lw, px_width=px_width)
    draw_ribbon_routes!(ax, transit.routes, ribbon_segs;
                         base_lw=base_lw, alpha=0.85)

    # ── Layer 4: Transit stops (tiered by route count, train stations) ──
    _draw_tiered_stops!(ax, transit, model.map_features, scale)

    # ── Layer 5: Village labels with daily passenger counts ─────────────
    # For each village/hamlet/town near a bus stop, show name + daily pax
    _draw_village_transit_labels!(ax, model, scale)

    # ── Layer 6: Stop modifications overlay (added/moved/removed markers)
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

    # ── Layer 7: Status bar (bottom-left) ──────────────────────────────
    cfg = model.config
    steps_per_year = cfg.steps_per_year
    # time_multiplier scales the displayed year (frame mode: 1 step ≈ 2.5 years)
    year = step * time_multiplier / steps_per_year
    year_str = isinteger(year) ? string(Int(year)) : string(round(year, digits=1))

    h = model.metrics_history
    total_pop = h[:population][end]
    bus_pax = h[:mode_bus][end]
    train_pax = h[:mode_train][end]
    cyclists = h[:mode_cycle][end]

    # Single status line at bottom-left
    status = "Year $year_str | Pop: $(_fmt_si(total_pop)) | Bus: $(_fmt_si(bus_pax)) | Train: $(_fmt_si(train_pax)) | Cycling: $(_fmt_si(cyclists))"

    # Position: bottom-left corner, 2-8px from bottom edge
    lon_margin = (grid.max_lon - grid.min_lon) * 0.01
    lat_margin = (grid.max_lat - grid.min_lat) * 0.008  # ~2-8px from bottom
    lx = grid.min_lon + lon_margin
    ly = grid.min_lat + lat_margin

    # Draw text with dark shadow outline for readability
    fs = round(Int, 12*scale)
    shadow_off = max(1, round(Int, 1.5 * scale))
    for dx in [-shadow_off, 0, shadow_off], dy in [-shadow_off, 0, shadow_off]
        (dx == 0 && dy == 0) && continue
        text!(ax, lx, ly; text=status, fontsize=fs,
            color=RGBAf(0, 0, 0, 0.8),
            align=(:left, :bottom), offset=(dx, dy))
    end
    text!(ax, lx, ly; text=status, fontsize=fs,
        color=:white, align=(:left, :bottom))

    # ── Save PNG ─────────────────────────────────────────────────────────
    mkpath(frames_dir)
    basename = "population_transport_$(lpad(step, 4, '0'))"
    save(joinpath(frames_dir, "$(basename).png"), fig; px_per_unit=1)

    # ── Save JSON sidecar (routes + population data for debugging) ─────
    _export_frame_json(model, frames_dir, basename, step;
                       time_multiplier=time_multiplier)

    return nothing
end

# ── SI-suffix number formatting ─────────────────────────────────────────────

"""
    _fmt_si(n) -> String

Format a number with SI suffixes for compact display:
- < 10,000: plain integer (e.g., "9,432")
- 10K–999K: "42.1K"
- 1M–999M: "3.2M"
- 1B+: "1.5B"
"""
function _fmt_si(n::Real)
    # Work in Float64 to avoid Int64 overflow on large weighted populations
    v = Float64(n)
    if v >= 999_500_000_000  # rounds to ≥1T
        return string(round(v / 1e12, digits=1), "T")
    elseif v >= 999_500_000  # rounds to ≥1B
        return string(round(v / 1e9, digits=1), "B")
    elseif v >= 999_500  # rounds to ≥1M
        return string(round(v / 1e6, digits=1), "M")
    elseif v >= 9_950  # rounds to ≥10K
        return string(round(v / 1e3, digits=1), "K")
    else
        # Add thousands separator for readability
        i = round(Int64, v)
        s = string(abs(i))
        parts = String[]
        while length(s) > 3
            push!(parts, s[end-2:end])
            s = s[1:end-3]
        end
        push!(parts, s)
        formatted = join(reverse(parts), ",")
        return i < 0 ? "-$formatted" : formatted
    end
end

# ── HSL → RGB conversion ────────────────────────────────────────────────────

"""
    _hsl_to_rgb(h, s, l) -> (r, g, b)

Convert HSL color (hue 0-360, saturation 0-1, lightness 0-1) to RGB (0-1).
Standard algorithm from CSS Color Module Level 3.
"""
function _hsl_to_rgb(h::Float64, s::Float64, l::Float64)
    h = mod(h, 360.0)
    c = (1.0 - abs(2.0 * l - 1.0)) * s
    x = c * (1.0 - abs(mod(h / 60.0, 2.0) - 1.0))
    m = l - c / 2.0

    r1, g1, b1 = if h < 60
        (c, x, 0.0)
    elseif h < 120
        (x, c, 0.0)
    elseif h < 180
        (0.0, c, x)
    elseif h < 240
        (0.0, x, c)
    elseif h < 300
        (x, 0.0, c)
    else
        (c, 0.0, x)
    end

    return (clamp(r1 + m, 0.0, 1.0),
            clamp(g1 + m, 0.0, 1.0),
            clamp(b1 + m, 0.0, 1.0))
end

# ── Tiered bus stop rendering ─────────────────────────────────────────────────

"""
    _draw_tiered_stops!(ax, transit, features, scale)

Draw transit stops with visual tiers based on route connectivity:
- 1 route: single circle (4px)
- 2-3 routes: double concentric circles (8px outer, 4px inner)
- 4+ routes: triple concentric circles (12, 8, 4px)
- Terminal stops (first/last of route): blue triangle (6px)
- Train stations (from features.points): blue square (8px)

All markers use transit blue: fill RGBAf(0.2, 0.4, 0.8, 0.9),
stroke RGBAf(0.1, 0.2, 0.5, 0.95).
"""
function _draw_tiered_stops!(ax, transit::TransitSystem, features::MapFeatures, scale::Float64)
    fill_color = RGBAf(1.0, 1.0, 1.0, 0.95)        # white fill for all stops
    stroke_color = RGBAf(0.1, 0.2, 0.5, 0.95)

    # Count routes per stop node_id
    routes_per_stop = Dict{Int, Int}()
    terminal_nodes = Set{Int}()
    for route in transit.routes
        route.active || continue
        isempty(route.stops) && continue
        seen_in_route = Set{Int}()
        for s in route.stops
            if !(s.node_id in seen_in_route)
                push!(seen_in_route, s.node_id)
                routes_per_stop[s.node_id] = get(routes_per_stop, s.node_id, 0) + 1
            end
        end
        # Mark terminals (first and last stop)
        push!(terminal_nodes, route.stops[1].node_id)
        push!(terminal_nodes, route.stops[end].node_id)
    end

    # Collect unique stops with their positions
    stop_positions = Dict{Int, Tuple{Float64, Float64}}()  # node_id → (lon, lat)
    for route in transit.routes
        route.active || continue
        for s in route.stops
            haskey(stop_positions, s.node_id) || (stop_positions[s.node_id] = (s.lon, s.lat))
        end
    end

    # Train station node_ids (for square markers)
    train_station_coords = Tuple{Float64, Float64}[]
    for p in features.points
        p.feature_type == :train_station || continue
        push!(train_station_coords, (p.lon, p.lat))
    end

    # Draw concentric circles by tier (larger rings first for proper layering)
    for tier in (3, 2, 1)
        lons_t = Float64[]
        lats_t = Float64[]
        for (nid, (lon, lat)) in stop_positions
            ncount = get(routes_per_stop, nid, 1)
            match = if tier == 3
                ncount >= 4
            elseif tier == 2
                ncount >= 2
            else
                true  # all stops get the inner circle
            end
            if match
                push!(lons_t, lon)
                push!(lats_t, lat)
            end
        end
        isempty(lons_t) && continue
        ms = if tier == 3
            16 * scale     # +30%: 12 → 16
        elseif tier == 2
            10 * scale     # +30%: 8 → 10
        else
            5 * scale      # +30%: 4 → 5
        end
        scatter!(ax, lons_t, lats_t;
            color=fill_color, markersize=ms, marker=:circle,
            strokecolor=stroke_color, strokewidth=1.0*scale)
    end

    # Terminal stops: blue triangle on top
    term_lons = Float64[]
    term_lats = Float64[]
    for nid in terminal_nodes
        haskey(stop_positions, nid) || continue
        lon, lat = stop_positions[nid]
        push!(term_lons, lon)
        push!(term_lats, lat)
    end
    if !isempty(term_lons)
        scatter!(ax, term_lons, term_lats;
            color=fill_color, markersize=8*scale, marker=:utriangle,
            strokecolor=stroke_color, strokewidth=1.0*scale)
    end

    # Train stations: blue square
    if !isempty(train_station_coords)
        scatter!(ax, [c[1] for c in train_station_coords],
                     [c[2] for c in train_station_coords];
            color=fill_color, markersize=10*scale, marker=:rect,
            strokecolor=stroke_color, strokewidth=1.2*scale)
    end
end

# ── Fixed color scale reference for animation ─────────────────────────────────
# Set once on the first frame — persists across frames within a session.
# As population grows beyond this reference, cells saturate → city visually expands.
const _FRAME_CLIP_REF = Ref(0.0)

# ── Ridership EMA cache for village labels ────────────────────────────────────

# Exponential moving average of ridership per stop node_id.
# Persists across frames within a session to smooth out per-step noise.
# α=0.3: 30% weight on new observation, 70% on prior EMA.
const _RIDERSHIP_EMA = Dict{Int, Float64}()
const _RIDERSHIP_EMA_ALPHA = 0.3

# ── Village transit labels ───────────────────────────────────────────────────

"""
    _draw_village_transit_labels!(ax, model, scale)

For each village/hamlet/town in the map features, check if there's a bus stop
within 500m. If so, draw the village name with total daily passengers
(boardings + alightings at nearby stops).

Label format: "Village Name (42/day)" — white text with dark outline.
"""
function _draw_village_transit_labels!(ax, model, scale::Float64)
    features = model.map_features
    transit = model.transit
    isempty(features.places) && return

    # Collect all active stops with their ridership
    active_stops = BusStop[]
    for route in transit.routes
        route.active || continue
        for s in route.stops
            push!(active_stops, s)
        end
    end
    isempty(active_stops) && return

    # Update EMA for all active stops (once per frame)
    seen_ema = Set{Int}()
    for s in active_stops
        s.node_id in seen_ema && continue
        push!(seen_ema, s.node_id)
        obs = s.export_boardings + s.export_alightings
        obs < 0.01 && !haskey(_RIDERSHIP_EMA, s.node_id) && continue  # skip zero-init
        if haskey(_RIDERSHIP_EMA, s.node_id)
            _RIDERSHIP_EMA[s.node_id] = (1 - _RIDERSHIP_EMA_ALPHA) * _RIDERSHIP_EMA[s.node_id] +
                                         _RIDERSHIP_EMA_ALPHA * obs
        else
            _RIDERSHIP_EMA[s.node_id] = obs  # seed with first nonzero observation
        end
    end

    # For each place, find nearby stops (within 500m) and sum EMA ridership
    for place in features.places
        place.place_type in (:village, :hamlet, :town, :suburb) || continue
        isempty(place.name) && continue

        total_pax = 0.0
        has_stop = false
        seen_nodes = Set{Int}()
        for s in active_stops
            s.node_id in seen_nodes && continue
            dist_km = UrbanGrowth.haversine_km(place.lat, place.lon, s.lat, s.lon)
            if dist_km <= 0.5  # 500m
                push!(seen_nodes, s.node_id)
                has_stop = true
                total_pax += get(_RIDERSHIP_EMA, s.node_id, 0.0)
            end
        end
        has_stop || continue

        pax_str = _fmt_si(total_pax)
        label = total_pax > 0.5 ? "$(place.name) ($pax_str/day)" : place.name

        # Font size by settlement type
        fs = if place.place_type == :town
            round(Int, 11 * scale)
        elseif place.place_type == :village
            round(Int, 9 * scale)
        else  # hamlet, suburb
            round(Int, 7 * scale)
        end

        # White text with dark outline, positioned above the place point
        shadow_off = max(1, round(Int, 1.0 * scale))
        y_offset = round(Int, 8 * scale)  # shift label above the point
        for dx in [-shadow_off, 0, shadow_off], dy in [-shadow_off, 0, shadow_off]
            (dx == 0 && dy == 0) && continue
            text!(ax, place.lon, place.lat; text=label, fontsize=fs,
                color=RGBAf(0, 0, 0, 0.7),
                align=(:center, :bottom), offset=(dx, dy + y_offset))
        end
        text!(ax, place.lon, place.lat; text=label, fontsize=fs,
            color=RGBAf(1.0, 1.0, 0.9, 0.95),
            align=(:center, :bottom), offset=(0, y_offset))
    end
end

# ── JSON sidecar ─────────────────────────────────────────────────────────────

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
function _export_frame_json(model, frames_dir::String, basename::String, step::Int;
                            time_multiplier::Float64=1.0)
    cfg = model.config
    grid = model.zone_grid
    transit = model.transit
    sheds = model.walking_sheds

    year = step * time_multiplier / cfg.steps_per_year
    h = model.metrics_history
    n = length(h[:population])

    # ── Population summary ──────────────────────────────────────────────
    # Use Float64 — weighted population can exceed Int64 at high step counts
    total_pop = n > 0 ? round(h[:population][end], digits=0) : 0.0

    # Population by ring (concentric bands from center)
    ring_pop = Dict{String, Float64}()
    for (r_min, r_max) in [(0.0, 1.0), (1.0, 2.0), (2.0, 3.0), (3.0, 5.0), (5.0, Inf)]
        label = isinf(r_max) ? "$(r_min)km+" : "$(r_min)-$(r_max)km"
        rpop = 0.0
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
        "car" => n > 0 && haskey(h, :mode_car) ? round(h[:mode_car][end], digits=0) : 0.0,
        "bus" => n > 0 && haskey(h, :mode_bus) ? round(h[:mode_bus][end], digits=0) : 0.0,
        "train" => n > 0 && haskey(h, :mode_train) ? round(h[:mode_train][end], digits=0) : 0.0,
        "cycle" => n > 0 && haskey(h, :mode_cycle) ? round(h[:mode_cycle][end], digits=0) : 0.0,
        "walk" => n > 0 && haskey(h, :mode_walk) ? round(h[:mode_walk][end], digits=0) : 0.0,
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
                "boardings" => round(s.export_boardings, digits=1),
                "alightings" => round(s.export_alightings, digits=1),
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

    # ── Construction events (Phase 18) ──────────────────────────────────
    all_events = model.construction_events
    cumulative_constructions = length(all_events)
    this_step_constructions = model.constructions_this_step
    # Export last 20 events for JSON sidecar
    recent_events = all_events[max(1, end-19):end]
    construction_data = Dict(
        "this_step" => this_step_constructions,
        "cumulative" => cumulative_constructions,
        "recent_events" => [Dict(
            "step" => ev.step,
            "cell" => [ev.cell[1], ev.cell[2]],
            "capacity_before" => ev.capacity_before,
            "capacity_after" => ev.capacity_after,
            "usage" => string(ev.usage),
            "attractiveness" => round(ev.attractiveness, digits=3),
            "lat" => round(ev.lat, digits=6),
            "lon" => round(ev.lon, digits=6),
        ) for ev in recent_events],
    )

    # ── Agent pool counts (Phase 18) ─────────────────────────────────────
    n_young_export = n > 0 && haskey(h, :young_agents) ? round(Int, h[:young_agents][end]) : 0
    n_mature_export = n > 0 && haskey(h, :mature_agents) ? round(Int, h[:mature_agents][end]) : 0
    agents_data = Dict(
        "young" => n_young_export,
        "mature" => n_mature_export,
        "merges_this_step" => model.merges_this_step,
    )

    # ── Budget breakdown ────────────────────────────────────────────────
    total_budget = cfg.bus_budget
    corridor_reserved = total_budget * cfg.corridor_budget_fraction
    corridor_used = sum(
        r.cost_per_trip * (r.peak_frequency * cfg.peak_hours + r.offpeak_frequency * cfg.offpeak_hours)
        for r in transit.routes if r.active && r.route_type == :corridor; init=0.0)
    regular_budget = total_budget - corridor_reserved
    regular_used = sum(
        r.cost_per_trip * (r.peak_frequency * cfg.peak_hours + r.offpeak_frequency * cfg.offpeak_hours)
        for r in transit.routes if r.active && r.route_type != :corridor; init=0.0)

    budget_data = Dict(
        "total" => round(total_budget, digits=0),
        "regular" => round(regular_budget, digits=0),
        "regular_used" => round(regular_used, digits=0),
        "corridor_reserved" => round(corridor_reserved, digits=0),
        "corridor_used" => round(corridor_used, digits=0),
    )

    # ── Corridor route details ────────────────────────────────────────────
    corridor_data = []
    for route in transit.routes
        route.active || continue
        route.route_type == :corridor || continue
        # Find target village name (last stop)
        target_village = !isempty(route.stops) ? route.stops[end].name : "Unknown"
        push!(corridor_data, Dict(
            "id" => route.id,
            "name" => route.name,
            "target_village" => target_village,
            "ridership" => round(route.observed_ridership, digits=1),
            "stops" => length(route.stops),
            "distance_km" => round(route_distance_km(route, osm_graph), digits=2),
        ))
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
        "construction" => construction_data,
        "agents" => agents_data,
        "budget" => budget_data,
        "corridor_routes" => corridor_data,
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
        "demographics" => _collect_demographics(model),
        "municipal" => Dict(
            "revenue" => round(model.municipal_revenue, digits=0),
            "property_tax" => round(model.municipal_property_tax, digits=0),
            "income_tax" => round(model.municipal_income_tax, digits=0),
            "transit_budget" => round(model.config.bus_budget, digits=0),
        ),
    )

    json_path = joinpath(frames_dir, "$(basename).json")
    open(json_path, "w") do io
        JSON.print(io, data, 2)
    end
end

"""
    _collect_demographics(model) -> Dict

Collect demographic data: household type counts and mode split by type.
Single pass over all agents.
"""
function _collect_demographics(model)
    type_counts = Dict(:young_professional => 0.0, :family => 0.0,
                       :couple => 0.0, :retiree => 0.0)
    mode_by_type = Dict{Symbol, Dict{Symbol, Float64}}()
    for ht in (:young_professional, :family, :couple, :retiree)
        mode_by_type[ht] = Dict(:car => 0.0, :bus => 0.0, :walk => 0.0,
                                :cycle => 0.0, :train => 0.0)
    end

    for a in allagents(model)
        a isa Resident || continue
        w = a.weight
        ht = a.household_type
        haskey(type_counts, ht) || continue
        type_counts[ht] += w
        mode_by_type[ht][a.commute_mode] += w
    end

    # Convert to string-keyed Dicts for JSON
    mode_split_by_type = Dict{String, Any}()
    for (ht, modes) in mode_by_type
        mode_split_by_type[string(ht)] = Dict(string(k) => round(v, digits=0)
                                               for (k, v) in modes)
    end

    return Dict(
        "young_professional" => round(type_counts[:young_professional], digits=0),
        "family" => round(type_counts[:family], digits=0),
        "couple" => round(type_counts[:couple], digits=0),
        "retiree" => round(type_counts[:retiree], digits=0),
        "mode_split_by_type" => mode_split_by_type,
    )
end
