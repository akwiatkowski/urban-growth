"""
Draw bus routes and stops on the map.
Active routes are drawn along real road paths (path_nodes), stops as markers.
"""

# No explicit Makie backend import — this file is included by scripts that load
# either GLMakie (dashboard) or CairoMakie (export). Both re-export Makie types.
using UrbanGrowth

# Palette for distinguishing bus routes
const ROUTE_COLORS = [
    :dodgerblue, :orangered, :green3, :purple, :gold,
    :cyan, :magenta, :lime, :salmon, :turquoise,
    :hotpink, :slateblue, :coral, :springgreen, :crimson
]

"""
    setup_bus_overlay!(ax, model) -> (route_lines_obs, stop_markers_obs)

Create observables for bus route lines and stop markers.
"""
function setup_bus_overlay!(ax, model)
    route_lons_obs = Observable(Vector{Float64}[])
    route_lats_obs = Observable(Vector{Float64}[])
    route_colors_obs = Observable(Symbol[])

    stop_lons_obs = Observable(Float64[])
    stop_lats_obs = Observable(Float64[])

    return (route_lons_obs, route_lats_obs, route_colors_obs,
            stop_lons_obs, stop_lats_obs)
end

"""
    update_bus_overlay!(ax, model, bus_obs)

Redraw bus routes and stops. Clears old route plots and draws fresh.
"""
function update_bus_overlay!(ax, model, bus_obs)
    transit = model.transit
    route_lons, route_lats, route_colors, stop_lons, stop_lats = bus_obs

    all_stop_lons = Float64[]
    all_stop_lats = Float64[]
    new_route_lons = Vector{Float64}[]
    new_route_lats = Vector{Float64}[]
    new_colors = Symbol[]

    for (i, route) in enumerate(transit.routes)
        route.active || continue
        color = ROUTE_COLORS[mod1(i, length(ROUTE_COLORS))]

        # Draw route along path_nodes (real road geometry)
        lons, lats = _route_path_coords(route, model)
        if !isempty(lons)
            push!(new_route_lons, lons)
            push!(new_route_lats, lats)
            push!(new_colors, color)
        end

        # Collect stop positions
        for s in route.stops
            push!(all_stop_lons, s.lon)
            push!(all_stop_lats, s.lat)
        end
    end

    route_lons[] = new_route_lons
    route_lats[] = new_route_lats
    route_colors[] = new_colors
    stop_lons[] = all_stop_lons
    stop_lats[] = all_stop_lats
end

"""
    _route_path_coords(route, model) -> (lons, lats)

Extract lat/lon coordinates from a route's path_nodes.
Falls back to stop coordinates if path_nodes is empty.
"""
function _route_path_coords(route::BusRoute, model)
    osm_graph = model.osm_graph_drive

    if !isempty(route.path_nodes) && length(route.path_nodes) >= 2
        # Expand graph vertices to full way geometry (intermediate road nodes)
        # so routes follow real road curves instead of straight-line jumps
        expanded = expand_path_geometry(route.path_nodes, osm_graph)
        if length(expanded) >= 2
            lons = [c[1] for c in expanded]
            lats = [c[2] for c in expanded]
            return (lons, lats)
        end
    end

    # Fallback: straight lines between stops
    lons = [s.lon for s in route.stops]
    lats = [s.lat for s in route.stops]
    return (lons, lats)
end

"""
    draw_bus_routes!(ax, model)

One-shot draw of current bus routes on the axis. Call after each optimization.
Routes are drawn with perpendicular offsets on shared segments so overlapping
routes are visible side-by-side.
"""
function draw_bus_routes!(ax, model)
    transit = model.transit
    osm_graph = model.osm_graph_drive

    # Compute offset coordinates for all active routes
    (offset_coords, sharing_counts) = compute_offset_routes(transit.routes, osm_graph)

    for (i, route) in enumerate(transit.routes)
        route.active || continue
        color = ROUTE_COLORS[mod1(i, length(ROUTE_COLORS))]
        lw = 3 * (get(sharing_counts, i, 1) > 1 ? 1.5 : 1.0)

        # Use offset coordinates if available, fallback to raw path
        if haskey(offset_coords, i) && length(offset_coords[i]) >= 2
            lons = [c[1] for c in offset_coords[i]]
            lats = [c[2] for c in offset_coords[i]]
            lines!(ax, lons, lats; color = color, linewidth = lw, alpha = 0.8)
        else
            lons, lats = _route_path_coords(route, model)
            if length(lons) >= 2
                lines!(ax, lons, lats; color = color, linewidth = lw, alpha = 0.8)
            end
        end
    end
    # Note: individual stop markers are now drawn by setup_stop_inspector!
    # as a single unified scatter for pick() interactivity.
end
