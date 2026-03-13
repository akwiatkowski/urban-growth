"""
Loop route generation on real road networks.

Algorithm:
1. Compute OD matrix, identify high-demand super-zones
2. For each candidate route, select 4–6 anchor nodes in dense areas
3. Order anchors as a loop (nearest-neighbor TSP heuristic)
4. Connect consecutive anchors via shortest path on drive graph
5. Concatenate into path_nodes (full road path)
6. Close the loop: last anchor → first anchor

Routes follow real roads (drive network), not straight lines.
"""

"""
    generate_candidate_routes(model) -> Vector{BusRoute}

Generate candidate loop bus routes on the real road network.
"""
function generate_candidate_routes(model)
    cfg = model.config
    grid = model.zone_grid
    osm_graph = model.osm_graph_drive

    od, srows, scols = compute_od_matrix(model)
    top_pairs = top_od_pairs(od, cfg.max_candidate_routes * 3)

    isempty(top_pairs) && return BusRoute[]

    # Collect unique high-demand super-zones as potential anchors
    demand_by_sz = Dict{Int, Int}()
    for (origin, dest, vol) in top_pairs
        demand_by_sz[origin] = get(demand_by_sz, origin, 0) + vol
        demand_by_sz[dest] = get(demand_by_sz, dest, 0) + vol
    end

    # Sort super-zones by demand
    sorted_szs = sort(collect(demand_by_sz), by = x -> -x[2])

    candidates = BusRoute[]

    # Generate loop routes from different subsets of high-demand zones
    for route_idx in 1:min(cfg.max_candidate_routes, length(sorted_szs) ÷ 3)
        # Select 4-6 anchor super-zones for this route
        # Each route uses a different starting offset to get variety
        offset = (route_idx - 1) * 2
        n_anchors = min(6, length(sorted_szs) - offset)
        n_anchors < 3 && continue

        anchor_szs = [sorted_szs[offset + i][1] for i in 1:n_anchors]

        # Convert super-zone indices to lat/lon centers
        anchor_coords = [(superzone_idx_to_center(sz, scols, grid)) for sz in anchor_szs]

        # Find nearest drive graph nodes for each anchor
        anchor_nodes = Int[]
        for (lat, lon) in anchor_coords
            gc = latlon_to_grid(grid, lat, lon)
            if gc !== nothing
                nid = grid.parcels[gc...].nearest_node
                nid > 0 && push!(anchor_nodes, nid)
            end
        end

        length(anchor_nodes) < 3 && continue
        # Remove duplicates while preserving order
        unique!(anchor_nodes)
        length(anchor_nodes) < 3 && continue

        # Order anchors as a loop using nearest-neighbor TSP heuristic
        ordered = _nearest_neighbor_tsp(anchor_nodes, osm_graph)

        # Connect consecutive anchors via shortest path on drive graph
        path_nodes = Int[]
        for i in 1:length(ordered)
            j = mod1(i + 1, length(ordered))  # wrap around for loop
            segment = shortest_path_nodes(osm_graph, ordered[i], ordered[j])
            if !isempty(segment)
                # Avoid duplicating the junction node between segments
                if !isempty(path_nodes) && !isempty(segment) && path_nodes[end] == segment[1]
                    append!(path_nodes, segment[2:end])
                else
                    append!(path_nodes, segment)
                end
            end
        end

        isempty(path_nodes) && continue

        # Place stops along the path using greedy coverage
        stops = place_stops_on_path(path_nodes, osm_graph, grid, model, cfg)
        length(stops) < 2 && continue

        # Enrich stop names with nearby landmarks from MapFeatures
        map_features = model.map_features
        stops = [BusStop(s.node_id, s.lat, s.lon,
                         name_stop(s.lat, s.lon, map_features, s.name))
                 for s in stops]

        # Build human-readable route name from notable stops
        route_name = _build_route_name(stops)

        # Compute route cost from real road distance
        route = BusRoute(
            length(candidates) + 1,
            route_name,
            stops,
            path_nodes,
            cfg.bus_f_min,
            0.0,   # cost computed below
            0.0,   # ridership computed by optimizer
            false
        )
        route.cost_per_trip = route_distance_km(route, osm_graph) * cfg.bus_cost_per_trip_km

        # Estimate ridership: population within 500m of stops
        route.ridership = Float64(_estimate_route_ridership(stops, grid))

        push!(candidates, route)
    end

    @info "Generated candidate loop routes" count=length(candidates)
    return candidates
end

"""
    _nearest_neighbor_tsp(nodes, osm_graph) -> Vector{Int}

Order nodes in a loop using the nearest-neighbor TSP heuristic.
Starts from the first node, greedily visits the nearest unvisited neighbor.

Uses haversine distance (fast approximation) rather than graph routing
since this is just for ordering, not for the actual path.
"""
function _nearest_neighbor_tsp(nodes::Vector{Int}, osm_graph)
    n = length(nodes)
    n <= 2 && return copy(nodes)

    # Get coordinates for each node
    coords = [(osm_graph.nodes[nid].location.lat, osm_graph.nodes[nid].location.lon)
              for nid in nodes]

    visited = falses(n)
    order = Int[]
    current = 1  # start from first node
    visited[current] = true
    push!(order, current)

    for _ in 2:n
        best_dist = Inf
        best_next = 0
        lat1, lon1 = coords[current]
        for j in 1:n
            visited[j] && continue
            lat2, lon2 = coords[j]
            d = haversine_km(lat1, lon1, lat2, lon2)
            if d < best_dist
                best_dist = d
                best_next = j
            end
        end
        best_next == 0 && break
        visited[best_next] = true
        push!(order, best_next)
        current = best_next
    end

    return [nodes[i] for i in order]
end

"""
    place_stops_on_path(path_nodes, osm_graph, grid, model, cfg) -> Vector{BusStop}

Greedy coverage-maximizing stop placement along a route path.

Algorithm:
1. Every node on path_nodes is a candidate stop
2. Score each: uncovered population within 500m (using grid proximity)
3. Greedily pick highest-scoring, mark nearby cells as covered
4. Among candidates within 10% of best score, prefer intersections (degree ≥ 3)
5. Enforce minimum 300m spacing between stops
"""
function place_stops_on_path(path_nodes::Vector{Int}, osm_graph, grid, model, cfg)
    stops = BusStop[]
    min_spacing_m = 300.0
    cover_radius_m = 500.0

    # Pre-compute node coordinates
    node_coords = Dict{Int, Tuple{Float64, Float64}}()
    for nid in path_nodes
        if haskey(osm_graph.nodes, nid)
            nd = osm_graph.nodes[nid]
            node_coords[nid] = (nd.location.lat, nd.location.lon)
        end
    end

    # Track which cells are "covered" by existing stops
    covered = Set{Tuple{Int,Int}}()

    # Subsample path nodes to reduce computation (every 3rd node ≈ 50-100m spacing)
    candidates = unique(path_nodes[1:min(3, length(path_nodes)):end])
    # Always include first and last
    if !isempty(path_nodes)
        candidates = unique(vcat([path_nodes[1]], candidates, [path_nodes[end]]))
    end

    max_stops = max(2, round(Int, length(path_nodes) / 10))  # rough limit

    for _ in 1:max_stops
        best_score = 0.0
        best_node = 0
        best_cells = Tuple{Int,Int}[]

        # Score each candidate
        scored = Tuple{Float64, Int, Vector{Tuple{Int,Int}}}[]
        for nid in candidates
            !haskey(node_coords, nid) && continue

            # Check spacing from existing stops
            lat, lon = node_coords[nid]
            too_close = false
            for s in stops
                d = haversine_km(lat, lon, s.lat, s.lon) * 1000.0
                if d < min_spacing_m
                    too_close = true
                    break
                end
            end
            too_close && continue

            # Count uncovered population within radius
            pop = 0
            nearby_cells = Tuple{Int,Int}[]
            gc = latlon_to_grid(grid, lat, lon)
            gc === nothing && continue

            r0, c0 = gc
            radius_cells = round(Int, cover_radius_m / grid.cell_size_m)
            for dr in -radius_cells:radius_cells, dc in -radius_cells:radius_cells
                nr, nc = r0 + dr, c0 + dc
                if 1 <= nr <= grid.rows && 1 <= nc <= grid.cols
                    (nr, nc) in covered && continue
                    p = grid.parcels[nr, nc]
                    d_m = haversine_km(lat, lon, p.center_lat, p.center_lon) * 1000.0
                    if d_m <= cover_radius_m
                        pop += p.population
                        push!(nearby_cells, (nr, nc))
                    end
                end
            end

            pop > 0 && push!(scored, (Float64(pop), nid, nearby_cells))
        end

        isempty(scored) && break

        # Sort by score, pick best (with intersection preference)
        sort!(scored, by = x -> -x[1])

        # Among top 10% of scores, prefer intersections (degree ≥ 3)
        threshold = scored[1][1] * 0.9
        top_candidates = filter(x -> x[1] >= threshold, scored)

        chosen = top_candidates[1]  # default: highest score
        for tc in top_candidates
            nid = tc[2]
            idx = get(osm_graph.node_to_index, nid, nothing)
            if idx !== nothing && Graphs.degree(osm_graph.graph, idx) >= 3
                chosen = tc
                break
            end
        end

        score, nid, cells = chosen
        lat, lon = node_coords[nid]

        push!(stops, BusStop(nid, lat, lon, "R-S$(length(stops)+1)"))

        # Mark cells as covered
        for cell in cells
            push!(covered, cell)
        end
    end

    return stops
end

"""
    name_stop(lat, lon, map_features::MapFeatures, fallback::String) -> String

Enrich a bus stop name with the nearest named feature from MapFeatures.
Searches PointFeatures (schools, stations, churches) and PlaceLabels
(town/village names) within 200m. Returns `fallback` if no named
feature is found nearby.

Priority: PointFeatures first (more specific), then PlaceLabels.
"""
function name_stop(lat::Float64, lon::Float64, map_features::MapFeatures,
                   fallback::String)
    best_name = fallback
    best_dist = 200.0  # meters

    # Search PointFeatures (schools, stations, churches, hospitals)
    for pf in map_features.points
        pf.feature_type == :bus_stop && continue  # skip existing OSM bus stops
        isempty(pf.name) && continue
        d_m = haversine_km(lat, lon, pf.lat, pf.lon) * 1000.0
        if d_m < best_dist
            best_dist = d_m
            best_name = pf.name
        end
    end

    # Also check PlaceLabels (town/village names) — only if no PointFeature found
    if best_name == fallback
        for pl in map_features.places
            isempty(pl.name) && continue
            d_m = haversine_km(lat, lon, pl.lat, pl.lon) * 1000.0
            if d_m < best_dist
                best_dist = d_m
                best_name = pl.name
            end
        end
    end

    return best_name
end

"""
    _build_route_name(stops::Vector{BusStop}) -> String

Build a human-readable route name from the first and last stop names.
If any notable intermediate stop exists (school, station in name),
include it. Format: "First → Last" or "First → Notable → Last".
"""
function _build_route_name(stops::Vector{BusStop})
    isempty(stops) && return "Route"
    length(stops) == 1 && return stops[1].name

    first_name = stops[1].name
    last_name = stops[end].name

    # Look for a notable intermediate stop (school, stacja, kościół in name)
    notable_keywords = ("szkoł", "stacj", "kościół", "szpital", "dworzec",
                        "school", "station", "church", "hospital")
    for i in 2:length(stops)-1
        sname = lowercase(stops[i].name)
        for kw in notable_keywords
            if occursin(kw, sname)
                return "$(first_name) → $(stops[i].name) → $(last_name)"
            end
        end
    end

    return "$(first_name) → $(last_name)"
end

"""
    _estimate_route_ridership(stops, grid) -> Int

Estimate ridership as total population within 500m of any stop.
"""
function _estimate_route_ridership(stops::Vector{BusStop}, grid::ZoneGrid)
    covered_pop = 0
    covered = Set{Tuple{Int,Int}}()

    for stop in stops
        gc = latlon_to_grid(grid, stop.lat, stop.lon)
        gc === nothing && continue
        r0, c0 = gc
        radius_cells = round(Int, 500.0 / grid.cell_size_m)

        for dr in -radius_cells:radius_cells, dc in -radius_cells:radius_cells
            nr, nc = r0 + dr, c0 + dc
            if 1 <= nr <= grid.rows && 1 <= nc <= grid.cols
                (nr, nc) in covered && continue
                p = grid.parcels[nr, nc]
                d_m = haversine_km(stop.lat, stop.lon, p.center_lat, p.center_lon) * 1000.0
                if d_m <= 500.0
                    covered_pop += p.population
                    push!(covered, (nr, nc))
                end
            end
        end
    end

    return covered_pop
end
