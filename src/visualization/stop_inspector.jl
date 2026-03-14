"""
Interactive stop inspector: click a bus stop on the map to see its metrics
in the sidebar info panel.

Enhanced with Phase 13 features:
- Walking shed polygon overlay (convex hull of network-reachable cells)
- Per-stop boarding/alighting counts
- Reachable destinations via transit graph (stops within 45 min)
- Nearby POIs (schools, shops, hospitals within walking shed)
- Time from town center via transit graph
"""

using GLMakie
using UrbanGrowth

"""
    StopInspectorState

Holds references to the scatter plot, the stop data vector, and the info panel
observables so the click handler can update the sidebar.
"""
mutable struct StopInspectorState
    all_stops::Vector{BusStop}                  # ordered list matching scatter indices
    info_obs::Dict{Symbol, Observable{String}}  # sidebar label observables
    shed_plot::Union{Nothing, Any}              # current walking shed polygon plot (for removal)
end

"""
    setup_stop_inspector!(fig, ax, model, sidebar_row) -> StopInspectorState

Draw all unique stops from all active routes in a single scatter! call
(required for pick() to work across stops from different routes), and set
up the click handler + info panel in the sidebar.

`sidebar_row` is the GridLayout position in the sidebar for the info panel
(e.g. sidebar[4, 1]).
"""
function setup_stop_inspector!(fig, ax, model, info_layout)
    transit = model.transit

    # Collect all unique stops across active routes
    stops = all_unique_stops(transit)

    # Draw all stops as one scatter for pick() support
    if !isempty(stops)
        slons = [s.lon for s in stops]
        slats = [s.lat for s in stops]
        scatter!(ax, slons, slats;
            color = :white, markersize = 10, marker = :circle,
            strokecolor = :black, strokewidth = 1.5,
            inspectable = true
        )
    end

    # Info panel observables
    info_obs = Dict{Symbol, Observable{String}}(
        :stop_name     => Observable("Click a stop..."),
        :stop_pop      => Observable(""),
        :stop_value    => Observable(""),
        :stop_sat      => Observable(""),
        :stop_routes   => Observable(""),
        :stop_freq     => Observable(""),
        :stop_riders   => Observable(""),
        :stop_pois     => Observable(""),
        :stop_reach    => Observable(""),
        :stop_center   => Observable(""),
    )

    # Build info panel layout
    Label(info_layout[1, 1], "Stop Info", fontsize = 11, halign = :center,
          color = :gray40, font = :bold)
    Label(info_layout[2, 1], info_obs[:stop_name], fontsize = 11, halign = :left,
          color = :dodgerblue, font = :bold)
    Label(info_layout[3, 1], info_obs[:stop_pop], fontsize = 10, halign = :left)
    Label(info_layout[4, 1], info_obs[:stop_value], fontsize = 10, halign = :left)
    Label(info_layout[5, 1], info_obs[:stop_sat], fontsize = 10, halign = :left)
    Label(info_layout[6, 1], info_obs[:stop_routes], fontsize = 10, halign = :left)
    Label(info_layout[7, 1], info_obs[:stop_freq], fontsize = 10, halign = :left)
    Label(info_layout[8, 1], info_obs[:stop_riders], fontsize = 10, halign = :left)
    Label(info_layout[9, 1], info_obs[:stop_pois], fontsize = 9, halign = :left,
          color = :gray50)
    Label(info_layout[10, 1], info_obs[:stop_reach], fontsize = 9, halign = :left,
          color = :gray50)
    Label(info_layout[11, 1], info_obs[:stop_center], fontsize = 9, halign = :left,
          color = :gray50)
    rowgap!(info_layout, 1)

    state = StopInspectorState(stops, info_obs, nothing)

    # Click handler: find the nearest stop to mouse position
    on(events(ax).mousebutton) do event
        if event.button == Mouse.left && event.action == Mouse.press
            # Get mouse position in data coordinates
            mp = mouseposition(ax)
            if mp !== nothing
                click_lon, click_lat = mp[1], mp[2]
                _handle_stop_click!(state, model, ax, click_lon, click_lat)
            end
        end
    end

    return state
end

"""
    _handle_stop_click!(state, model, ax, click_lon, click_lat)

Find the nearest stop to the click position. If within ~200m, show its metrics
plus walking shed, POIs, reachability, and time from center.
"""
function _handle_stop_click!(state::StopInspectorState, model, ax,
                              click_lon::Float64, click_lat::Float64)
    isempty(state.all_stops) && return

    # Find nearest stop (simple linear scan — typically <100 stops)
    best_dist = Inf
    best_idx = 0
    for (i, s) in enumerate(state.all_stops)
        # Approximate distance in degrees (~200m threshold)
        dlat = s.lat - click_lat
        dlon = (s.lon - click_lon) * cosd(52.0)
        d = dlat^2 + dlon^2
        if d < best_dist
            best_dist = d
            best_idx = i
        end
    end

    # ~200m threshold in degrees: 200m / 111320 ≈ 0.0018°
    threshold_deg = 0.0018
    best_dist > threshold_deg^2 && return

    stop = state.all_stops[best_idx]
    metrics = compute_stop_metrics(model, stop)
    obs = state.info_obs
    grid = model.zone_grid

    # ── Basic metrics ────────────────────────────────────────────────────
    obs[:stop_name][]   = metrics.name
    obs[:stop_pop][]    = "Pop (shed): $(metrics.pop_500m)"
    obs[:stop_value][]  = "Land value: $(round(metrics.land_value_avg, digits=1)) PLN/m²"
    obs[:stop_sat][]    = "Satisfaction: $(round(metrics.satisfaction_avg, digits=2))"
    n_routes = length(metrics.routes_served)
    obs[:stop_routes][] = "Routes: $n_routes"

    # Show peak/offpeak frequencies if available
    freq_parts = String[]
    for route in model.transit.routes
        route.active || continue
        for s in route.stops
            if s.node_id == stop.node_id
                if route.peak_frequency > 0.0
                    push!(freq_parts, "pk:$(round(route.peak_frequency, digits=1)) op:$(round(route.offpeak_frequency, digits=1))/hr")
                else
                    push!(freq_parts, "$(round(route.frequency, digits=1))/day")
                end
                break
            end
        end
    end
    freq_str = isempty(freq_parts) ? "—" : join(freq_parts, ", ")
    obs[:stop_freq][]   = "Freq: $freq_str"

    # ── Boarding/alighting ───────────────────────────────────────────────
    boardings = round(Int, metrics.boardings)
    alightings = round(Int, metrics.alightings)
    obs[:stop_riders][] = "Board: $boardings  Alight: $alightings"

    # ── Nearby POIs within walking shed ──────────────────────────────────
    sheds = model.walking_sheds
    shed_cells = get(sheds, stop.node_id, Dict{Tuple{Int,Int}, Float64}())
    poi_counts = Dict{Symbol, Int}()
    if !isempty(shed_cells)
        for pf in model.map_features.points
            gc = UrbanGrowth.latlon_to_grid(grid, pf.lat, pf.lon)
            gc === nothing && continue
            if haskey(shed_cells, gc)
                poi_counts[pf.feature_type] = get(poi_counts, pf.feature_type, 0) + 1
            end
        end
    end
    if isempty(poi_counts)
        obs[:stop_pois][] = "POIs: —"
    else
        parts = ["$(v) $(k)" for (k, v) in poi_counts if k != :bus_stop]
        obs[:stop_pois][] = "POIs: " * (isempty(parts) ? "—" : join(parts, ", "))
    end

    # ── Reachable destinations (stops within 45 min via transit graph) ───
    tg = model.transit_graph
    reach_count = 0
    if !isempty(tg.stop_ids)
        stop_idx = get(tg.stop_to_idx, stop.node_id, nothing)
        if stop_idx !== nothing
            # Simple BFS/Dijkstra to count reachable stops within 45 min
            n = length(tg.stop_ids)
            dist = fill(Inf, n)
            dist[stop_idx] = 0.0
            visited = falses(n)
            for _ in 1:n
                u = 0
                u_dist = Inf
                for v in 1:n
                    if !visited[v] && dist[v] < u_dist
                        u_dist = dist[v]
                        u = v
                    end
                end
                (u == 0 || u_dist > 45.0) && break
                visited[u] = true
                for (v, t, _) in tg.adj[u]
                    new_d = dist[u] + t
                    new_d < dist[v] && (dist[v] = new_d)
                end
            end
            reach_count = count(d -> d <= 45.0 && d > 0.0, dist)
        end
    end
    obs[:stop_reach][] = "Reach (45m): $reach_count stops"

    # ── Time from town center via transit ────────────────────────────────
    center_gc = UrbanGrowth.latlon_to_grid(grid, model.config.center_lat, model.config.center_lon)
    if center_gc !== nothing
        stop_gc = UrbanGrowth.latlon_to_grid(grid, stop.lat, stop.lon)
        if stop_gc !== nothing
            result = transit_travel_time(model, center_gc, stop_gc)
            if result !== nothing
                obs[:stop_center][] = "From center: $(round(result.time_min, digits=1)) min ($(result.n_transfers) xfer)"
            else
                obs[:stop_center][] = "From center: no route"
            end
        end
    end

    # ── Draw walking shed polygon on map ─────────────────────────────────
    # Remove previous shed polygon if any
    if state.shed_plot !== nothing
        try
            delete!(ax, state.shed_plot)
        catch; end
        state.shed_plot = nothing
    end

    if !isempty(shed_cells) && length(shed_cells) >= 3
        pts = Tuple{Float64,Float64}[]
        for ((r, c), _d) in shed_cells
            p = grid.parcels[r, c]
            push!(pts, (p.center_lon, p.center_lat))
        end
        if length(pts) >= 3
            hull = _convex_hull_inspector(pts)
            if length(hull) >= 3
                hull_lons = [h[1] for h in hull]
                hull_lats = [h[2] for h in hull]
                push!(hull_lons, hull_lons[1])
                push!(hull_lats, hull_lats[1])
                state.shed_plot = lines!(ax, hull_lons, hull_lats;
                    color=RGBAf(0.2, 0.5, 1.0, 0.7), linewidth=2.5, linestyle=:dash)
            end
        end
    end
end

"""Simple convex hull for the inspector (same algorithm as export_maps version)."""
function _convex_hull_inspector(points::Vector{Tuple{Float64,Float64}})
    length(points) <= 2 && return copy(points)
    sorted = sort(points, by = p -> (p[1], p[2]))
    lower = Tuple{Float64,Float64}[]
    for p in sorted
        while length(lower) >= 2
            o = lower[end-1]; a = lower[end]
            cross = (a[1]-o[1])*(p[2]-o[2]) - (a[2]-o[2])*(p[1]-o[1])
            cross <= 0 ? pop!(lower) : break
        end
        push!(lower, p)
    end
    upper = Tuple{Float64,Float64}[]
    for p in reverse(sorted)
        while length(upper) >= 2
            o = upper[end-1]; a = upper[end]
            cross = (a[1]-o[1])*(p[2]-o[2]) - (a[2]-o[2])*(p[1]-o[1])
            cross <= 0 ? pop!(upper) : break
        end
        push!(upper, p)
    end
    pop!(lower); pop!(upper)
    return vcat(lower, upper)
end

"""
    update_stop_inspector!(state, model)

Refresh the stop list after bus route re-optimization.
"""
function update_stop_inspector!(state::StopInspectorState, model)
    state.all_stops = all_unique_stops(model.transit)
end
