"""
Network-based walking sheds using Dijkstra isochrones on the walk graph.

Replaces Euclidean 500m circles with realistic walking distance isochrones
that respect the actual pedestrian road network. A location 500m away as
the crow flies may be 800m+ by foot if there's no direct path.

Walking shed = dict of grid cells reachable within a given walk distance
from a transit stop, with walk distance in km as value. Computed via
shortest-path (Dijkstra) on the OSM walk graph.

Performance: ~50-100 Dijkstra runs on ~20k-node walk graph. < 1 second on M4 Pro.

References:
- TCRP Report 165 (2013): transit stop walk access ~400-500m for bus,
  ~800-1000m for rail (willing to walk further for higher service quality)
- O'Sullivan & Morrall (1996): 400m bus, 800m rail catchment as planning standard
"""

# Walking shed = Dict mapping a stop identifier (Int) to a Dict of grid cells
# reachable within walking distance, with the walk distance in km as the value.
# Bus stops use OSM node_id as key.
# Train stations use a negative hash to distinguish from bus stop keys.
# Value = cell → walk distance in km (min distance if multiple walk nodes map to same cell).
const WalkingShedMap = Dict{Int, Dict{Tuple{Int,Int}, Float64}}

"""
    compute_walk_shed(osm_graph_walk, start_lat, start_lon, max_dist_km,
                      grid, spatial_idx) -> Dict{Tuple{Int,Int}, Float64}

Compute the grid cells reachable within `max_dist_km` walking distance
from (`start_lat`, `start_lon`) on the walk graph, with walk distances in km.

Algorithm:
1. Find nearest walk graph node to start coordinates (via KDTree)
2. Run Dijkstra single-source shortest paths from that node
3. Collect all walk graph nodes within max_dist_km
4. Map each reachable node to its grid cell, keeping minimum distance

Returns empty Dict if the start point has no nearby walk graph node.
"""
function compute_walk_shed(osm_graph_walk, start_lat::Float64, start_lon::Float64,
                           max_dist_km::Float64, grid::ZoneGrid,
                           spatial_idx::SpatialIndex)
    # 1. Find nearest walk graph node via KDTree
    walk_node_id = nearest_walk_node(spatial_idx, start_lat, start_lon)
    walk_node_id === nothing && return Dict{Tuple{Int,Int}, Float64}()

    walk_idx = get(osm_graph_walk.node_to_index, walk_node_id, nothing)
    walk_idx === nothing && return Dict{Tuple{Int,Int}, Float64}()

    # 2. Dijkstra from that node on walk graph
    # Edge weights are in km (LightOSM weight_type=:distance, graph_type=:light)
    ds = Graphs.dijkstra_shortest_paths(osm_graph_walk.graph, walk_idx,
                                         osm_graph_walk.weights)

    # 3. Collect all reachable nodes and map to grid cells, keeping min distance
    reachable_cells = Dict{Tuple{Int,Int}, Float64}()
    for (idx, dist) in enumerate(ds.dists)
        (isinf(dist) || dist > max_dist_km) && continue
        node_id = osm_graph_walk.index_to_node[idx]
        haskey(osm_graph_walk.nodes, node_id) || continue
        nd = osm_graph_walk.nodes[node_id]
        gc = latlon_to_grid(grid, nd.location.lat, nd.location.lon)
        if gc !== nothing
            if !haskey(reachable_cells, gc) || dist < reachable_cells[gc]
                reachable_cells[gc] = dist
            end
        end
    end

    return reachable_cells
end

"""
    compute_all_walking_sheds!(model)

Compute walking sheds for all active bus stops (500m) and train stations (1000m).
Stores result in `model.walking_sheds`.

Bus stops use their OSM node_id as the key in the WalkingShedMap.
Train stations use `-(abs(hash(pf)) % typemax(Int))` as key to distinguish
from bus stop node IDs (which are always positive OSM IDs).

Called after route optimization (when stop locations change).
"""
function compute_all_walking_sheds!(model)
    sheds = WalkingShedMap()
    grid = model.zone_grid
    walk_graph = model.osm_graph_walk
    spatial_idx = model.spatial_index

    # Bus stops: 500m (0.5 km) walking distance — threaded across stops.
    # Each stop's Dijkstra is independent; with M4 Pro (14 cores) → ~6× speedup.
    # TCRP Report 165: bus stop catchment ~400-500m
    stops_vec = all_unique_stops(model.transit)
    n_stops = length(stops_vec)

    if n_stops > 0
        shed_results = Vector{Pair{Int, Dict{Tuple{Int,Int}, Float64}}}(undef, n_stops)
        Threads.@threads for i in 1:n_stops
            stop = stops_vec[i]
            shed_results[i] = stop.node_id => compute_walk_shed(
                walk_graph, stop.lat, stop.lon, 0.5, grid, spatial_idx)
        end
        for pair in shed_results
            sheds[pair.first] = pair.second
        end
    end

    # Train stations: 1000m (1.0 km) walking distance (few stations, not worth threading)
    # TCRP Report 165: rail station catchment ~800-1000m
    for pf in model.map_features.points
        pf.feature_type == :train_station || continue
        # Use negative key to distinguish from bus stop OSM node IDs.
        # hash() returns UInt64 — truncate to fit Int64, then negate.
        key = -Int(hash(pf) % UInt(typemax(Int)))
        sheds[key] = compute_walk_shed(
            walk_graph, pf.lat, pf.lon, 1.0, grid, spatial_idx)
    end

    model.walking_sheds = sheds
    @info "Walking sheds computed" bus_stops=count(k -> k > 0, keys(sheds)) train_stations=count(k -> k < 0, keys(sheds))
end
