"""
Download and parse OSM data for the simulation area using LightOSM.jl.
Provides the road network graph used by Agents.jl's OpenStreetMapSpace.
"""

using LightOSM

"""
    download_osm_data(cfg::SimConfig) -> String

Download OSM data for the area centered on (center_lat, center_lon) with
radius area_size_km/2. Returns the path to the downloaded .osm file.
Creates a data/ directory if it doesn't exist.
"""
function download_osm_data(cfg::SimConfig)
    data_dir = joinpath(@__DIR__, "..", "..", "data")
    mkpath(data_dir)
    osm_path = joinpath(data_dir, "pobiedziska.json")

    if isfile(osm_path)
        @info "Using cached OSM data" path=osm_path
        return osm_path
    end

    # Half-side in km → compute bounding box
    # 1 degree latitude ≈ 111.32 km
    # 1 degree longitude ≈ 111.32 * cos(lat) km
    half_km = cfg.area_size_km / 2.0
    dlat = half_km / 111.32
    dlon = half_km / (111.32 * cosd(cfg.center_lat))

    @info "Downloading OSM data for Pobiedziska area..." center=(cfg.center_lat, cfg.center_lon) size_km=cfg.area_size_km

    download_osm_network(
        :bbox;
        minlat = cfg.center_lat - dlat,
        maxlat = cfg.center_lat + dlat,
        minlon = cfg.center_lon - dlon,
        maxlon = cfg.center_lon + dlon,
        network_type = :drive,
        save_to_file_location = osm_path
    )

    @info "OSM data downloaded" path=osm_path
    return osm_path
end

"""
    load_osm_graph(osm_path::String)

Load the OSM graph from a downloaded file. Returns the graph object
compatible with Agents.jl OpenStreetMapSpace.
"""
function load_osm_graph(osm_path::String)
    g = graph_from_file(osm_path;
        graph_type = :light,
        weight_type = :distance,
        precompute_dijkstra_states = false
    )
    return g
end

"""
    get_osm_bounds(cfg::SimConfig) -> (min_lat, max_lat, min_lon, max_lon)

Compute the bounding box for the simulation area.
"""
function get_osm_bounds(cfg::SimConfig)
    half_km = cfg.area_size_km / 2.0
    dlat = half_km / 111.32
    dlon = half_km / (111.32 * cosd(cfg.center_lat))
    return (
        cfg.center_lat - dlat,
        cfg.center_lat + dlat,
        cfg.center_lon - dlon,
        cfg.center_lon + dlon
    )
end
