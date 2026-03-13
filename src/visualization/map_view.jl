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

    fig = Figure(size = (1600, 1000), fontsize = 14)

    # Column widths: 85% map, 15% sidebar
    colsize!(fig.layout, 1, Relative(0.85))
    colsize!(fig.layout, 2, Relative(0.15))

    # Row heights: map takes all space except fixed control bar
    rowsize!(fig.layout, 2, Fixed(45))

    # Main map axis — occupies most of the figure
    ax = Axis(fig[1, 1],
        title = "Pobiedziska Urban Growth",
        titlesize = 16,
        xlabel = "Longitude", ylabel = "Latitude",
        xlabelsize = 11, ylabelsize = 11,
        xticklabelsize = 10, yticklabelsize = 10,
        aspect = DataAspect()
    )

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
