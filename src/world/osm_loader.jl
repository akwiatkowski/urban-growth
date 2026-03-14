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

# ── SSSP cache for shortest_path_nodes ────────────────────────────────────────
# Route optimizer calls shortest_path_nodes from the same source nodes repeatedly
# (center node, station nodes). Cache Dijkstra results to avoid redundant O(E log V).
# Key = (source_graph_idx, objectid(weights)), Value = DijkstraState.
const _SSSP_CACHE = Dict{Tuple{Int, UInt64}, Any}()
const _SSSP_CACHE_MAX = 50

"""
    clear_sssp_cache!()

Clear the SSSP cache. Called at model init to avoid stale data.
"""
function clear_sssp_cache!()
    empty!(_SSSP_CACHE)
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
    shortest_path_nodes(osm_graph, node_id_a::Int, node_id_b::Int;
                        weights=nothing) -> Vector{Int}

Compute the shortest path between two OSM node IDs and return the full
sequence of OSM node IDs along the path (including start and end).

Returns empty vector if nodes are unreachable or invalid.

Optional `weights` parameter allows using a modified weight matrix (e.g.,
`bus_weights` that blocks non-bus-suitable roads). Defaults to the graph's
own edge weights.
"""
function shortest_path_nodes(osm_graph, node_id_a::Int, node_id_b::Int;
                             weights=nothing)
    node_id_a == 0 && return Int[]
    node_id_b == 0 && return Int[]
    node_id_a == node_id_b && return [node_id_a]

    idx_a = get(osm_graph.node_to_index, node_id_a, nothing)
    idx_b = get(osm_graph.node_to_index, node_id_b, nothing)
    (idx_a === nothing || idx_b === nothing) && return Int[]

    g = osm_graph.graph
    w = weights !== nothing ? weights : osm_graph.weights

    # Use SSSP cache: Dijkstra from the same source with same weights → reuse result.
    # Each SSSP gives paths to ALL nodes, so repeated calls from the same source are free.
    w_hash = objectid(w)
    cache_key = (idx_a, w_hash)
    ds = get(_SSSP_CACHE, cache_key, nothing)
    if ds === nothing
        ds = Graphs.dijkstra_shortest_paths(g, idx_a, w)
        # Evict entire cache when full (simple strategy for bounded memory)
        length(_SSSP_CACHE) >= _SSSP_CACHE_MAX && empty!(_SSSP_CACHE)
        _SSSP_CACHE[cache_key] = ds
    end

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

# Road types suitable for bus transit. Buses can't drive on unclassified
# forest tracks, service roads (parking lots, driveways), or paths.
# Reference: Polish transport law — regular bus service requires public roads.
const BUS_SUITABLE_HIGHWAY = Set([
    "motorway", "motorway_link",
    "trunk", "trunk_link",
    "primary", "primary_link",
    "secondary", "secondary_link",
    "tertiary", "tertiary_link",
    "residential",
    "living_street",
])

"""
    build_bus_weights(osm_graph) -> SparseMatrixCSC

Create a modified edge weight matrix where roads unsuitable for bus transit
(unclassified, service, track, path, etc.) have weight = Inf.

Bus routes planned with these weights will only use proper public roads:
primary, secondary, tertiary, residential, living_street, and their _link variants.

This doesn't affect car routing or walking — only bus route generation.
"""
function build_bus_weights(osm_graph)
    bus_w = copy(osm_graph.weights)
    n_blocked = 0

    for (edge_key, way_id) in osm_graph.edge_to_way
        haskey(osm_graph.ways, way_id) || continue
        way = osm_graph.ways[way_id]
        highway = get(way.tags, "highway", "")

        if !(highway in BUS_SUITABLE_HIGHWAY)
            nid_a, nid_b = edge_key[1], edge_key[2]
            idx_a = get(osm_graph.node_to_index, nid_a, nothing)
            idx_b = get(osm_graph.node_to_index, nid_b, nothing)
            if idx_a !== nothing && idx_b !== nothing
                bus_w[idx_a, idx_b] = Inf
                # Also block reverse direction (bus can't use this road either way)
                if bus_w[idx_b, idx_a] > 0.0
                    bus_w[idx_b, idx_a] = Inf
                end
                n_blocked += 1
            end
        end
    end

    @info "Bus weight matrix built" total_edges=length(osm_graph.edge_to_way) blocked=n_blocked
    return bus_w
end

"""
    expand_path_geometry(path_nodes::Vector{Int}, osm_graph)
        -> Vector{Tuple{Float64, Float64}}

Expand a sequence of graph vertex node IDs into full road geometry coordinates
(lon, lat) by inserting intermediate way-nodes between consecutive vertices.

LightOSM's simplified graph (graph_type=:light) only has vertices at road
intersections and endpoints. Between two adjacent vertices, the actual road
may curve through many intermediate OSM way-nodes. This function looks up the
original way geometry via `osm_graph.edge_to_way` and `osm_graph.ways` to
produce smooth curves that follow the real road shape.

Without this expansion, rendering draws straight lines between intersection
nodes — which visually cuts through forests, lakes, and buildings.

Falls back to direct vertex coordinates when way geometry lookup fails.
"""
function expand_path_geometry(path_nodes::Vector{Int}, osm_graph)
    coords = Tuple{Float64, Float64}[]
    length(path_nodes) < 2 && begin
        if length(path_nodes) == 1 && haskey(osm_graph.nodes, path_nodes[1])
            nd = osm_graph.nodes[path_nodes[1]]
            push!(coords, (nd.location.lon, nd.location.lat))
        end
        return coords
    end

    edge_to_way = osm_graph.edge_to_way
    ways = osm_graph.ways
    nodes = osm_graph.nodes

    for seg_i in 1:(length(path_nodes) - 1)
        nid_a = path_nodes[seg_i]
        nid_b = path_nodes[seg_i + 1]

        # Look up the OSM way connecting these two graph vertices.
        # edge_to_way key is [node_a, node_b] → way_id
        way_id = get(edge_to_way, [nid_a, nid_b], nothing)
        if way_id === nothing
            way_id = get(edge_to_way, [nid_b, nid_a], nothing)
        end

        expanded_segment = false

        if way_id !== nothing && haskey(ways, way_id)
            way = ways[way_id]
            # Find positions of nid_a and nid_b in the way's full node sequence
            pos_a = findfirst(==(nid_a), way.nodes)
            pos_b = findfirst(==(nid_b), way.nodes)

            if pos_a !== nothing && pos_b !== nothing
                # Extract sub-sequence between the two vertices (respecting direction)
                sub_nodes = if pos_a <= pos_b
                    way.nodes[pos_a:pos_b]
                else
                    reverse(way.nodes[pos_b:pos_a])
                end

                # Add coordinates, skipping first node if it duplicates the
                # last coordinate from the previous segment (junction node)
                start_idx = isempty(coords) ? 1 : 2
                for j in start_idx:length(sub_nodes)
                    snid = sub_nodes[j]
                    if haskey(nodes, snid)
                        nd = nodes[snid]
                        push!(coords, (nd.location.lon, nd.location.lat))
                    end
                end
                expanded_segment = true
            end
        end

        if !expanded_segment
            # Fallback: add vertex coordinates directly (straight line between vertices)
            if isempty(coords) && haskey(nodes, nid_a)
                nd = nodes[nid_a]
                push!(coords, (nd.location.lon, nd.location.lat))
            end
            if haskey(nodes, nid_b)
                nd = nodes[nid_b]
                push!(coords, (nd.location.lon, nd.location.lat))
            end
        end
    end

    return coords
end
