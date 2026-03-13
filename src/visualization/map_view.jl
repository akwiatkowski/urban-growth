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

    fig = Figure(size = (1920, 1080), fontsize = 13)

    # Main map axis — fills as much space as possible
    min_lat, max_lat, min_lon, max_lon = UrbanGrowth.get_osm_bounds(cfg)
    # Geographic aspect: at this latitude, 1° lon ≈ cos(lat) × 1° lat in real distance
    geo_aspect = (max_lon - min_lon) * cosd(cfg.center_lat) / (max_lat - min_lat)

    ax = Axis(fig[1, 1],
        title = "Pobiedziska Urban Growth",
        titlesize = 14,
        xticklabelsize = 9, yticklabelsize = 9,
        aspect = AxisAspect(geo_aspect),
    )
    # Set tight limits matching the data extent
    xlims!(ax, min_lon, max_lon)
    ylims!(ax, min_lat, max_lat)

    # Draw OSM basemap
    osm_path = joinpath(@__DIR__, "..", "..", "data", "pobiedziska.json")
    osm_graph = graph_from_file(osm_path;
        graph_type = :light,
        weight_type = :distance,
        precompute_dijkstra_states = false
    )
    osmplot!(ax, osm_graph)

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
