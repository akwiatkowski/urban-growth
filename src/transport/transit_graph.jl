"""
Transit graph for multi-route journey planning with transfers.

Builds a graph where nodes are transit stops and edges are:
1. Same-route edges: consecutive stops on the same route (time = distance / bus speed)
2. Walking transfer edges: stops within transfer_walk_max_m of each other
   (time = walk distance / 5 km/h + transfer_penalty_min)

Enables agents to reach destinations via two routes with one transfer,
dramatically expanding the effective transit network.

References:
- Dijkstra on transit graph gives optimal path including transfers
- TCRP Report 100: transfer penalties of 5-12 min are typical for bus-to-bus
- Horni et al. (2016) MATSim: multi-modal transit assignment
"""

"""
    TransitGraph

Lightweight graph for transit journey planning.

- `stop_ids`: unique OSM node IDs for all active transit stops
- `stop_to_idx`: mapping from node_id → 1-based index
- `adj`: adjacency list — adj[i] = [(neighbor_idx, time_min, route_id), ...]
         route_id = 0 for walking transfer edges
"""
struct TransitGraph
    stop_ids::Vector{Int}
    stop_to_idx::Dict{Int, Int}
    adj::Vector{Vector{Tuple{Int, Float64, Int}}}  # (neighbor_idx, time_min, route_id)
end

TransitGraph() = TransitGraph(Int[], Dict{Int,Int}(), Vector{Tuple{Int,Float64,Int}}[])

"""
    build_transit_graph(model) -> TransitGraph

Build the transit graph from active routes and walking connections.

Edges:
1. **Same-route edges**: between consecutive stops on each active route.
   Time = segment distance / bus speed (25 km/h) × 60 minutes.
2. **Walking transfer edges**: between stops from different routes within
   `transfer_walk_max_m` of each other. Uses walking sheds overlap if available,
   otherwise Euclidean distance.
   Time = walk distance / 5 km/h × 60 + transfer_penalty_min.
"""
function build_transit_graph(model)
    cfg = model.config
    transit = model.transit
    osm_graph = model.osm_graph_drive

    # Collect all unique stops from active routes
    stops = all_unique_stops(transit)
    isempty(stops) && return TransitGraph()

    stop_ids = [s.node_id for s in stops]
    stop_to_idx = Dict(nid => i for (i, nid) in enumerate(stop_ids))
    n = length(stop_ids)

    # Build stop coordinate lookup
    stop_coords = Dict(s.node_id => (s.lat, s.lon) for s in stops)

    adj = [Tuple{Int, Float64, Int}[] for _ in 1:n]

    # 1. Same-route edges: consecutive stops along each route
    bus_speed_kmh = 25.0
    for route in transit.routes
        route.active || continue
        for i in 1:(length(route.stops) - 1)
            s1 = route.stops[i]
            s2 = route.stops[i + 1]
            idx1 = get(stop_to_idx, s1.node_id, nothing)
            idx2 = get(stop_to_idx, s2.node_id, nothing)
            (idx1 === nothing || idx2 === nothing) && continue

            # Distance between consecutive stops (haversine)
            d_km = haversine_km(s1.lat, s1.lon, s2.lat, s2.lon)
            time_min = (d_km / bus_speed_kmh) * 60.0

            # Bidirectional (bus goes both ways)
            push!(adj[idx1], (idx2, time_min, route.id))
            push!(adj[idx2], (idx1, time_min, route.id))
        end
    end

    # 2. Walking transfer edges: stops from different routes within walk distance
    max_walk_m = cfg.transfer_walk_max_m
    walk_speed_kmh = 5.0

    for i in 1:n
        lat_i, lon_i = stop_coords[stop_ids[i]]
        for j in (i + 1):n
            lat_j, lon_j = stop_coords[stop_ids[j]]
            d_m = haversine_km(lat_i, lon_i, lat_j, lon_j) * 1000.0
            if d_m <= max_walk_m
                # Walk time + transfer penalty
                walk_time = (d_m / 1000.0 / walk_speed_kmh) * 60.0
                transfer_time = walk_time + cfg.transfer_penalty_min

                # Walking transfer edges (route_id = 0 means walking)
                push!(adj[i], (j, transfer_time, 0))
                push!(adj[j], (i, transfer_time, 0))
            end
        end
    end

    @info "Transit graph built" stops=n edges=sum(length(a) for a in adj) routes=count(r -> r.active, transit.routes)

    return TransitGraph(stop_ids, stop_to_idx, adj)
end

"""
    transit_travel_time(model, home_zone, work_zone)
        -> Union{Nothing, NamedTuple{(:time_min, :n_transfers, :board_stop_id, :alight_stop_id)}}

Compute the best transit travel time from home_zone to work_zone,
including possible transfers.

Algorithm:
1. Find candidate origin stops (home_zone in their walking shed, or nearest stop)
2. Find candidate destination stops (work_zone in their walking shed, or nearest stop)
3. For each (origin, dest) pair: Dijkstra on transit graph (with transfer counting)
4. Add walk-to-stop + walk-from-stop times
5. Return best option with (time_min, n_transfers, board_stop_id, alight_stop_id)

Returns nothing if no transit path exists.
"""
function transit_travel_time(model, home_zone::Tuple{Int,Int}, work_zone::Tuple{Int,Int})
    tg = model.transit_graph
    isempty(tg.stop_ids) && return nothing

    grid = model.zone_grid
    sheds = model.walking_sheds
    cfg = model.config

    # Find candidate origin stops (home zone in their walking shed)
    origin_stops = Int[]  # indices into tg.stop_ids
    dest_stops = Int[]

    # Walk distances from each stop to origin/destination zones (km)
    origin_walk_km = Dict{Int, Float64}()   # stop_idx → walk distance to home
    dest_walk_km = Dict{Int, Float64}()     # stop_idx → walk distance to work

    if !isempty(sheds)
        for (node_id, shed_cells) in sheds
            node_id < 0 && continue  # skip train station sheds
            haskey(tg.stop_to_idx, node_id) || continue
            idx = tg.stop_to_idx[node_id]
            if haskey(shed_cells, home_zone)
                push!(origin_stops, idx)
                origin_walk_km[idx] = shed_cells[home_zone]
            end
            if haskey(shed_cells, work_zone)
                push!(dest_stops, idx)
                dest_walk_km[idx] = shed_cells[work_zone]
            end
        end
    end

    # Fallback: find nearest stop by Euclidean distance if no shed match
    if isempty(origin_stops) || isempty(dest_stops)
        home_p = grid.parcels[home_zone...]
        work_p = grid.parcels[work_zone...]

        if isempty(origin_stops)
            # Find nearest stop to home
            best_d = Inf
            best_idx = 0
            for (i, nid) in enumerate(tg.stop_ids)
                haskey(model.osm_graph_drive.nodes, nid) || continue
                nd = model.osm_graph_drive.nodes[nid]
                d = haversine_km(home_p.center_lat, home_p.center_lon,
                                 nd.location.lat, nd.location.lon)
                if d < best_d && d < 0.8  # max 800m walk
                    best_d = d
                    best_idx = i
                end
            end
            best_idx > 0 && push!(origin_stops, best_idx)
        end

        if isempty(dest_stops)
            best_d = Inf
            best_idx = 0
            for (i, nid) in enumerate(tg.stop_ids)
                haskey(model.osm_graph_drive.nodes, nid) || continue
                nd = model.osm_graph_drive.nodes[nid]
                d = haversine_km(work_p.center_lat, work_p.center_lon,
                                 nd.location.lat, nd.location.lon)
                if d < best_d && d < 0.8
                    best_d = d
                    best_idx = i
                end
            end
            best_idx > 0 && push!(dest_stops, best_idx)
        end
    end

    (isempty(origin_stops) || isempty(dest_stops)) && return nothing

    # Use precomputed transit time matrix for O(1) lookups per (origin, dest) pair.
    # The matrix stores pure ride times between stops; we add walk access/egress here.
    time_mat = model.transit_time_matrix
    transfer_mat = model.transit_transfer_matrix

    best_time = Inf
    best_board = 0
    best_alight = 0
    best_transfers = 0

    for orig_idx in origin_stops
        origin_walk = get(origin_walk_km, orig_idx, cfg.walk_to_stop_km)
        origin_walk_time = (origin_walk / cfg.walk_speed_kmh) * 60.0

        for dest_idx in dest_stops
            # O(1) matrix lookup instead of per-origin Dijkstra
            if size(time_mat, 1) >= orig_idx && size(time_mat, 2) >= dest_idx
                ride_time = time_mat[orig_idx, dest_idx]
            else
                # Matrix not yet computed or size mismatch — skip
                continue
            end
            isinf(ride_time) && continue

            dest_walk = get(dest_walk_km, dest_idx, cfg.walk_to_stop_km)
            dest_walk_time = (dest_walk / cfg.walk_speed_kmh) * 60.0
            total = origin_walk_time + ride_time + dest_walk_time

            if total < best_time
                best_time = total
                best_board = tg.stop_ids[orig_idx]
                best_alight = tg.stop_ids[dest_idx]
                best_transfers = transfer_mat[orig_idx, dest_idx]
            end
        end
    end

    isinf(best_time) && return nothing

    total_time = best_time

    return (time_min=total_time, n_transfers=best_transfers,
            board_stop_id=best_board, alight_stop_id=best_alight)
end

"""
    precompute_transit_matrix!(model)

Run Dijkstra from every transit stop to all others (77 × O(77²) = ~457K ops, <1ms)
and store the results as dense matrices. Per-agent `transit_travel_time` then uses
O(1) matrix lookups instead of per-call Dijkstra.

Stores:
- `model.transit_time_matrix[i,j]`: ride time from stop i to stop j (minutes, Inf if unreachable)
- `model.transit_transfer_matrix[i,j]`: number of transfers from stop i to stop j
"""
function precompute_transit_matrix!(model)
    tg = model.transit_graph
    n = length(tg.stop_ids)

    if n == 0
        model.transit_time_matrix = Matrix{Float64}(undef, 0, 0)
        model.transit_transfer_matrix = Matrix{Int}(undef, 0, 0)
        return
    end

    cfg = model.config
    time_mat = fill(Inf, n, n)
    transfer_mat = fill(0, n, n)

    # Run Dijkstra from each stop — same algorithm as transit_travel_time
    # but without the walk access/egress (those are added per-agent)
    for orig_idx in 1:n
        dist = fill(Inf, n)
        transfers = fill(0, n)
        prev_route = fill(0, n)
        dist[orig_idx] = 0.0  # pure ride time, no walk access

        visited = falses(n)

        for _ in 1:n
            # Find unvisited node with smallest distance (O(n) scan, n≈77 so fine)
            u = 0
            u_dist = Inf
            for v in 1:n
                if !visited[v] && dist[v] < u_dist
                    u_dist = dist[v]
                    u = v
                end
            end
            u == 0 && break
            visited[u] = true

            for (v, time_min, route_id) in tg.adj[u]
                new_transfers = transfers[u]
                if route_id == 0
                    new_transfers += 1
                elseif prev_route[u] != 0 && prev_route[u] != route_id
                    new_transfers += 1
                end

                new_transfers > cfg.max_transfers && continue

                new_dist = dist[u] + time_min
                if new_dist < dist[v]
                    dist[v] = new_dist
                    transfers[v] = new_transfers
                    prev_route[v] = route_id == 0 ? prev_route[u] : route_id
                end
            end
        end

        time_mat[orig_idx, :] = dist
        transfer_mat[orig_idx, :] = transfers
    end

    model.transit_time_matrix = time_mat
    model.transit_transfer_matrix = transfer_mat

    @info "Transit matrix precomputed" stops=n reachable_pairs=count(!isinf, time_mat) - n
end
