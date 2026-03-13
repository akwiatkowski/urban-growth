"""
Base map rendering using GLMakie + OSMMakie.
Draws the OSM road network. Used as the base layer for all map overlays.
"""

using GLMakie
using OSMMakie
using LightOSM
using Agents
using UrbanGrowth

"""
    create_map_figure(model) -> (Figure, Axis)

Create the base GLMakie figure with OSM map background.
Layout: 85% map + 15% sidebar, controls at bottom.
"""
function create_map_figure(model)
    cfg = model.config

    # The simulation area is a 10km × 10km square (equal real-world distance).
    # In lon/lat degrees it's ~0.15° lon × ~0.09° lat due to latitude distortion.
    # AxisAspect(1.0) makes the square area display as a square on screen.
    # Figure width is sized so the square map + narrow sidebar fills the window snugly.
    fig_height = 1050
    sidebar_width = 170
    controls_height = 40
    map_side = fig_height - controls_height  # square map fills full height
    fig_width = map_side + sidebar_width + 80  # 80px padding for axis ticks/labels
    fig = Figure(size = (fig_width, fig_height), fontsize = 13)

    min_lat, max_lat, min_lon, max_lon = UrbanGrowth.get_osm_bounds(cfg)

    ax = Axis(fig[1, 1],
        title = "$(model.config.location_name) Urban Growth",
        titlesize = 14,
        xticklabelsize = 9, yticklabelsize = 9,
        # Square axis — the 10km × 10km area is a geographic square.
        # With lon/lat data ranges and AxisAspect(1.0), 0.15° lon and 0.09° lat
        # both map to the same screen dimension, correctly compensating for cos(52°).
        aspect = AxisAspect(1.0),
    )
    xlims!(ax, min_lon, max_lon)
    ylims!(ax, min_lat, max_lat)

    # Draw classified road network (or OSM basemap fallback)
    if !isempty(model.road_segments)
        draw_roads!(ax, model.road_segments)
    else
        osm_path = joinpath(@__DIR__, "..", "..", "data", "$(model.config.location_key).json")
        osm_graph = graph_from_file(osm_path;
            graph_type = :light,
            weight_type = :distance,
            precompute_dijkstra_states = false
        )
        osmplot!(ax, osm_graph)
    end

    return fig, ax
end

"""
    setup_agent_observables(model) -> (resident_positions, business_positions)

Create Observable arrays for agent positions that update each frame.
Returns Observables for resident and business (lat, lon) arrays.
"""
function setup_agent_observables(model)
    res_lats = Observable(Float64[])
    res_lons = Observable(Float64[])
    biz_lats = Observable(Float64[])
    biz_lons = Observable(Float64[])

    update_agent_positions!(model, res_lats, res_lons, biz_lats, biz_lons)

    return (res_lats, res_lons, biz_lats, biz_lons)
end

"""
    update_agent_positions!(model, res_lats, res_lons, biz_lats, biz_lons)

Update the observable position arrays from current agent locations.
"""
function update_agent_positions!(model, res_lats, res_lons, biz_lats, biz_lons)
    rlats = Float64[]
    rlons = Float64[]
    blats = Float64[]
    blons = Float64[]

    for agent in allagents(model)
        lonlat = OSM.lonlat(agent.pos, model)
        lon, lat = lonlat

        if agent isa Resident
            push!(rlats, lat)
            push!(rlons, lon)
        elseif agent isa Business
            push!(blats, lat)
            push!(blons, lon)
        end
    end

    res_lats[] = rlats
    res_lons[] = rlons
    biz_lats[] = blats
    biz_lons[] = blons
end
