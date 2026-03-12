"""
Draw bus routes and stops on the map.
Active routes are shown as colored lines, stops as markers.
"""

using GLMakie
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

    # We'll draw routes as lines and stops as scatter
    # Initial empty plots; updated when routes exist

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

        lons = [s.lon for s in route.stops]
        lats = [s.lat for s in route.stops]

        push!(new_route_lons, lons)
        push!(new_route_lats, lats)
        push!(new_colors, color)

        append!(all_stop_lons, lons)
        append!(all_stop_lats, lats)
    end

    route_lons[] = new_route_lons
    route_lats[] = new_route_lats
    route_colors[] = new_colors
    stop_lons[] = all_stop_lons
    stop_lats[] = all_stop_lats
end

"""
    draw_bus_routes!(ax, model)

One-shot draw of current bus routes on the axis. Call after each optimization.
"""
function draw_bus_routes!(ax, model)
    transit = model.transit

    for (i, route) in enumerate(transit.routes)
        route.active || continue
        color = ROUTE_COLORS[mod1(i, length(ROUTE_COLORS))]

        lons = [s.lon for s in route.stops]
        lats = [s.lat for s in route.stops]

        lines!(ax, lons, lats; color = color, linewidth = 3, alpha = 0.8)
        scatter!(ax, lons, lats;
            color = color, markersize = 8, marker = :circle,
            strokecolor = :white, strokewidth = 1
        )
    end
end
