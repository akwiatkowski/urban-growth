"""
Download and parse OSM data for the simulation area using LightOSM.jl.
Provides drive and walk network graphs.
"""

using LightOSM

"""
    download_osm_data(cfg::SimConfig) -> String

Download OSM drive network data for the area centered on (center_lat, center_lon).
Returns the path to the downloaded .json file.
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

    @info "Downloading OSM drive network..." center=(cfg.center_lat, cfg.center_lon) size_km=cfg.area_size_km

    download_osm_network(
        :bbox;
        minlat = cfg.center_lat - dlat,
        maxlat = cfg.center_lat + dlat,
        minlon = cfg.center_lon - dlon,
        maxlon = cfg.center_lon + dlon,
        network_type = :drive,
        save_to_file_location = osm_path
    )

    @info "OSM drive data downloaded" path=osm_path
    return osm_path
end

"""
    download_walk_network(cfg::SimConfig) -> String

Download OSM walk network data for the simulation area.
Returns the path to the downloaded .json file.
Separate from drive network because walk network includes footpaths,
pedestrian streets, and paths excluded from drive network.
"""
function download_walk_network(cfg::SimConfig)
    data_dir = joinpath(@__DIR__, "..", "..", "data")
    mkpath(data_dir)
    walk_path = joinpath(data_dir, "pobiedziska_walk.json")

    if isfile(walk_path)
        @info "Using cached walk network" path=walk_path
        return walk_path
    end

    half_km = cfg.area_size_km / 2.0
    dlat = half_km / 111.32
    dlon = half_km / (111.32 * cosd(cfg.center_lat))

    @info "Downloading OSM walk network..."

    download_osm_network(
        :bbox;
        minlat = cfg.center_lat - dlat,
        maxlat = cfg.center_lat + dlat,
        minlon = cfg.center_lon - dlon,
        maxlon = cfg.center_lon + dlon,
        network_type = :walk,
        save_to_file_location = walk_path
    )

    @info "Walk network downloaded" path=walk_path
    return walk_path
end

"""
    load_osm_graph(osm_path::String)

Load an OSM graph from a downloaded file. Returns the LightOSM graph object.
Weight type is :distance (edge weights in meters).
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

"""
    graph_distance_km(osm_graph, node_id_a::Int, node_id_b::Int) -> Float64

Compute shortest-path distance between two OSM node IDs using Dijkstra's
algorithm on the graph's distance-weighted edges.

Returns distance in kilometers. Returns Inf if nodes are unreachable.

Uses Graphs.jl's `dijkstra_shortest_paths` on the underlying SimpleWeightedGraph.
Edge weights are in meters (LightOSM weight_type=:distance).
"""
function graph_distance_km(osm_graph, node_id_a::Int, node_id_b::Int)
    node_id_a == 0 && return Inf
    node_id_b == 0 && return Inf
    node_id_a == node_id_b && return 0.0

    # Convert OSM node IDs to graph vertex indices
    idx_a = get(osm_graph.node_to_index, node_id_a, nothing)
    idx_b = get(osm_graph.node_to_index, node_id_b, nothing)
    (idx_a === nothing || idx_b === nothing) && return Inf

    # Dijkstra from source node
    g = osm_graph.graph
    ds = Graphs.dijkstra_shortest_paths(g, idx_a, osm_graph.weights)

    # Distance in meters → km
    dist_m = ds.dists[idx_b]
    return isinf(dist_m) ? Inf : dist_m / 1000.0
end
