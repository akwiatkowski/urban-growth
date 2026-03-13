"""
Download and parse OSM data for the simulation area using LightOSM.jl.
Provides drive and walk network graphs.

All downloads go through the Overpass API which enforces rate limits.
The `_retry_overpass` helper retries on HTTP 429 with exponential backoff.
"""

using LightOSM

# ── Retry helper ──────────────────────────────────────────────────────────────

"""
    _retry_overpass(f; max_retries=5, base_delay=30.0)

Execute `f()` with retry on HTTP 429 (Too Many Requests) and other transient
errors from the Overpass API. Uses exponential backoff starting at `base_delay`
seconds, doubling each attempt.

Overpass API public instances enforce per-IP rate limits. When multiple
downloads happen in sequence (drive, walk, buildings, POIs), the later
requests often hit the limit. Retrying with backoff handles this gracefully.
"""
function _retry_overpass(f::Function; max_retries::Int=5, base_delay::Float64=30.0)
    for attempt in 1:max_retries
        try
            return f()
        catch e
            # Check if it's a rate limit (429) or server overload (503)
            err_msg = string(e)
            is_rate_limit = occursin("429", err_msg) || occursin("Too Many Requests", err_msg)
            is_overloaded = occursin("503", err_msg) || occursin("504", err_msg) ||
                            occursin("Service Unavailable", err_msg)

            if (is_rate_limit || is_overloaded) && attempt < max_retries
                delay = base_delay * 2.0^(attempt - 1)  # 30s, 60s, 120s, 240s
                @warn "Overpass API rate limited, retrying..." attempt=attempt max=max_retries delay_s=delay
                sleep(delay)
            else
                rethrow()
            end
        end
    end
end

# ── Drive network ─────────────────────────────────────────────────────────────

"""
    download_osm_data(cfg::SimConfig) -> String

Download OSM drive network data for the area centered on (center_lat, center_lon).
Returns the path to the downloaded .json file. Retries on HTTP 429.
"""
function download_osm_data(cfg::SimConfig)
    data_dir = joinpath(@__DIR__, "..", "..", "data")
    mkpath(data_dir)
    osm_path = joinpath(data_dir, "$(cfg.location_key).json")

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

    _retry_overpass() do
        download_osm_network(
            :bbox;
            minlat = cfg.center_lat - dlat,
            maxlat = cfg.center_lat + dlat,
            minlon = cfg.center_lon - dlon,
            maxlon = cfg.center_lon + dlon,
            network_type = :drive,
            save_to_file_location = osm_path
        )
    end

    @info "OSM drive data downloaded" path=osm_path
    return osm_path
end

# ── Walk network ──────────────────────────────────────────────────────────────

"""
    download_walk_network(cfg::SimConfig) -> String

Download OSM walk network data for the simulation area.
Returns the path to the downloaded .json file. Retries on HTTP 429.
Separate from drive network because walk network includes footpaths,
pedestrian streets, and paths excluded from drive network.
"""
function download_walk_network(cfg::SimConfig)
    data_dir = joinpath(@__DIR__, "..", "..", "data")
    mkpath(data_dir)
    walk_path = joinpath(data_dir, "$(cfg.location_key)_walk.json")

    if isfile(walk_path)
        @info "Using cached walk network" path=walk_path
        return walk_path
    end

    half_km = cfg.area_size_km / 2.0
    dlat = half_km / 111.32
    dlon = half_km / (111.32 * cosd(cfg.center_lat))

    @info "Downloading OSM walk network..."

    _retry_overpass() do
        download_osm_network(
            :bbox;
            minlat = cfg.center_lat - dlat,
            maxlat = cfg.center_lat + dlat,
            minlon = cfg.center_lon - dlon,
            maxlon = cfg.center_lon + dlon,
            network_type = :walk,
            save_to_file_location = walk_path
        )
    end

    @info "Walk network downloaded" path=walk_path
    return walk_path
end

# ── Graph loading ─────────────────────────────────────────────────────────────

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

# ── Graph algorithms ──────────────────────────────────────────────────────────

"""
    graph_distance_km(osm_graph, node_id_a::Int, node_id_b::Int) -> Float64

Compute shortest-path distance between two OSM node IDs using Dijkstra's
algorithm on the graph's distance-weighted edges.

Returns distance in kilometers. Returns Inf if nodes are unreachable.

Uses Graphs.jl's `dijkstra_shortest_paths` on the underlying SimpleWeightedGraph.
Edge weights are in kilometers (LightOSM weight_type=:distance with graph_type=:light).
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

    # Weights are already in km (LightOSM :distance + :light graph)
    dist_km = ds.dists[idx_b]
    return isinf(dist_km) ? Inf : dist_km
end

"""
    shortest_path_nodes(osm_graph, node_id_a::Int, node_id_b::Int) -> Vector{Int}

Compute the shortest path between two OSM node IDs and return the full
sequence of OSM node IDs along the path (including start and end).

Returns empty vector if nodes are unreachable or invalid.
"""
function shortest_path_nodes(osm_graph, node_id_a::Int, node_id_b::Int)
    node_id_a == 0 && return Int[]
    node_id_b == 0 && return Int[]
    node_id_a == node_id_b && return [node_id_a]

    idx_a = get(osm_graph.node_to_index, node_id_a, nothing)
    idx_b = get(osm_graph.node_to_index, node_id_b, nothing)
    (idx_a === nothing || idx_b === nothing) && return Int[]

    g = osm_graph.graph
    ds = Graphs.dijkstra_shortest_paths(g, idx_a, osm_graph.weights)

    isinf(ds.dists[idx_b]) && return Int[]

    # Trace path backwards from destination to source using parents
    path_indices = Int[]
    current = idx_b
    while current != 0 && current != idx_a
        push!(path_indices, current)
        parent = ds.parents[current]
        parent == 0 && break  # unreachable
        current = parent
    end
    push!(path_indices, idx_a)
    reverse!(path_indices)

    # Convert graph indices back to OSM node IDs
    return [osm_graph.index_to_node[i] for i in path_indices]
end
