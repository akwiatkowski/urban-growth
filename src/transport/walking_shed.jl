"""
Network-based walking sheds using Dijkstra isochrones on the walk graph.

Replaces Euclidean 500m circles with realistic walking distance isochrones
that respect the actual pedestrian road network. A location 500m away as
the crow flies may be 800m+ by foot if there's no direct path.

Walking shed = set of grid cells reachable within a given walk distance
from a transit stop, computed via shortest-path on the OSM walk graph.

Performance: ~50-100 Dijkstra runs on ~20k-node walk graph. < 1 second on M4 Pro.

References:
- TCRP Report 165 (2013): transit stop walk access ~400-500m for bus,
  ~800-1000m for rail (willing to walk further for higher service quality)
- O'Sullivan & Morrall (1996): 400m bus, 800m rail catchment as planning standard
"""

# Walking shed = Dict mapping a stop identifier (Int) to the set of grid cells
# reachable within walking distance. Bus stops use OSM node_id as key.
# Train stations use a negative hash to distinguish from bus stop keys.
const WalkingShedMap = Dict{Int, Set{Tuple{Int,Int}}}

"""
    compute_walk_shed(osm_graph_walk, start_lat, start_lon, max_dist_km,
                      grid, spatial_idx) -> Set{Tuple{Int,Int}}

Compute the set of grid cells reachable within `max_dist_km` walking distance
from (`start_lat`, `start_lon`) on the walk graph.

Algorithm:
1. Find nearest walk graph node to start coordinates (via KDTree)
2. Run Dijkstra single-source shortest paths from that node
3. Collect all walk graph nodes within max_dist_km
4. Map each reachable node to its grid cell
5. Return the set of unique reachable grid cells

Returns empty set if the start point has no nearby walk graph node.
"""
function compute_walk_shed(osm_graph_walk, start_lat::Float64, start_lon::Float64,
                           max_dist_km::Float64, grid::ZoneGrid,
                           spatial_idx::SpatialIndex)
    # 1. Find nearest walk graph node via KDTree
    walk_node_id = nearest_walk_node(spatial_idx, start_lat, start_lon)
    walk_node_id === nothing && return Set{Tuple{Int,Int}}()

    walk_idx = get(osm_graph_walk.node_to_index, walk_node_id, nothing)
    walk_idx === nothing && return Set{Tuple{Int,Int}}()

    # 2. Dijkstra from that node on walk graph
    # Edge weights are in km (LightOSM weight_type=:distance, graph_type=:light)
    ds = Graphs.dijkstra_shortest_paths(osm_graph_walk.graph, walk_idx,
                                         osm_graph_walk.weights)

    # 3. Collect all reachable nodes and map to grid cells
    reachable_cells = Set{Tuple{Int,Int}}()
    for (idx, dist) in enumerate(ds.dists)
        (isinf(dist) || dist > max_dist_km) && continue
        node_id = osm_graph_walk.index_to_node[idx]
        haskey(osm_graph_walk.nodes, node_id) || continue
        nd = osm_graph_walk.nodes[node_id]
        gc = latlon_to_grid(grid, nd.location.lat, nd.location.lon)
        gc !== nothing && push!(reachable_cells, gc)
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

    # Bus stops: 500m (0.5 km) walking distance
    # TCRP Report 165: bus stop catchment ~400-500m
    for stop in all_unique_stops(model.transit)
        sheds[stop.node_id] = compute_walk_shed(
            walk_graph, stop.lat, stop.lon, 0.5, grid, spatial_idx)
    end

    # Train stations: 1000m (1.0 km) walking distance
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
