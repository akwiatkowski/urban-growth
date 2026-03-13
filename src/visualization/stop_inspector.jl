"""
Interactive stop inspector: click a bus stop on the map to see its metrics
in the sidebar info panel.

Uses Makie's `pick()` to identify the clicked stop from a unified scatter plot,
then calls `compute_stop_metrics()` from the core module to populate the panel.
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
        :stop_name   => Observable("Click a stop..."),
        :stop_pop    => Observable(""),
        :stop_value  => Observable(""),
        :stop_sat    => Observable(""),
        :stop_routes => Observable(""),
        :stop_freq   => Observable(""),
        :stop_riders => Observable(""),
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
    rowgap!(info_layout, 1)

    state = StopInspectorState(stops, info_obs)

    # Click handler: find the nearest stop to mouse position
    on(events(ax).mousebutton) do event
        if event.button == Mouse.left && event.action == Mouse.press
            # Get mouse position in data coordinates
            mp = mouseposition(ax)
            if mp !== nothing
                click_lon, click_lat = mp[1], mp[2]
                _handle_stop_click!(state, model, click_lon, click_lat)
            end
        end
    end

    return state
end

"""
    _handle_stop_click!(state, model, click_lon, click_lat)

Find the nearest stop to the click position. If within ~200m, show its metrics.
"""
function _handle_stop_click!(state::StopInspectorState, model,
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

    obs[:stop_name][]   = metrics.name
    obs[:stop_pop][]    = "Pop (500m): $(metrics.pop_500m)"
    obs[:stop_value][]  = "Land value: $(round(metrics.land_value_avg, digits=1)) PLN/m²"
    obs[:stop_sat][]    = "Satisfaction: $(round(metrics.satisfaction_avg, digits=2))"
    n_routes = length(metrics.routes_served)
    obs[:stop_routes][] = "Routes: $n_routes"
    obs[:stop_freq][]   = "Freq: $(round(metrics.combined_freq, digits=1))/day"
    obs[:stop_riders][] = "Riders: $(round(Int, metrics.ridership_share))"
end

"""
    update_stop_inspector!(state, model)

Refresh the stop list after bus route re-optimization.
"""
function update_stop_inspector!(state::StopInspectorState, model)
    state.all_stops = all_unique_stops(model.transit)
end
