"""
Base map rendering using GLMakie + OSMMakie.
Draws the OSM road network and overlays agents as colored dots.
"""

using GLMakie
using OSMMakie
using LightOSM
using Agents
using UrbanGrowth

"""
    create_map_figure(model) -> (Figure, LScene or Axis, observables_dict)

Create the base GLMakie figure with OSM map background.
Returns the figure, axis, and a dict of Observable objects for dynamic updates.
"""
function create_map_figure(model)
    cfg = model.config
    min_lat, max_lat, min_lon, max_lon = UrbanGrowth.get_osm_bounds(cfg)

    fig = Figure(size = (1400, 900), fontsize = 14)

    # Main map axis (left side, takes ~70% width)
    ax = Axis(fig[1:3, 1:3],
        title = "Pobiedziska Urban Growth Simulation",
        xlabel = "Longitude",
        ylabel = "Latitude",
        aspect = DataAspect()
    )

    # Draw OSM basemap — osmplot! requires an OSMGraph object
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
        # Get agent's position as lat/lon from the OSM space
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
