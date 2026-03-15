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
    _remove_path_loops(path_nodes::Vector{Int}) -> Vector{Int}

Strip internal revisits from a path. If a node appears twice, collapse
everything between the two occurrences (removes the loop). This is
defense-in-depth against anchor-bounce paths where road topology
causes a node to be visited multiple times.
"""
function _remove_path_loops(path_nodes::Vector{Int})
    isempty(path_nodes) && return path_nodes
    seen = Dict{Int, Int}()  # node_id → index in result
    result = Int[]
    for nid in path_nodes
        if haskey(seen, nid)
            # Collapse: remove everything after the first occurrence.
            # The first occurrence stays in result at seen[nid].
            resize!(result, seen[nid])
            filter!(p -> p.second <= length(result), seen)
        else
            push!(result, nid)
            seen[nid] = length(result)
        end
    end
    return result
end

"""
    generate_candidate_routes(model) -> Vector{BusRoute}

Generate candidate loop bus routes on the real road network.
"""
function generate_candidate_routes(model)
    cfg = model.config
    grid = model.zone_grid
    osm_graph = model.osm_graph_drive
    bus_w = model.bus_weights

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
        # Collapse anchors within 500m — first anchor wins (higher demand
        # since sorted_szs is demand-sorted). Prevents bouncing paths when
        # two super-zones map to OSM nodes only 300m apart.
        kept_anchors = Int[]
        for nid in anchor_nodes
            haskey(osm_graph.nodes, nid) || continue
            nd = osm_graph.nodes[nid]
            lat, lon = nd.location.lat, nd.location.lon
            too_close = any(kept_anchors) do kid
                kd = osm_graph.nodes[kid]
                haversine_km(lat, lon, kd.location.lat, kd.location.lon) * 1000.0 < 500.0
            end
            too_close || push!(kept_anchors, nid)
        end
        anchor_nodes = kept_anchors
        length(anchor_nodes) < 3 && continue

        # Order anchors as a loop using nearest-neighbor TSP heuristic
        ordered = _nearest_neighbor_tsp(anchor_nodes, osm_graph)

        # Connect consecutive anchors via shortest path on bus-suitable roads.
        # If a direct segment fails (no bus-suitable path), bridge from the
        # current path endpoint to the next anchor. This avoids gaps that
        # would render as straight lines through non-road areas.
        path_nodes = Int[]
        for i in 1:length(ordered)
            j = mod1(i + 1, length(ordered))  # wrap around for loop
            from_node = isempty(path_nodes) ? ordered[i] : path_nodes[end]
            segment = shortest_path_nodes(osm_graph, from_node, ordered[j]; weights=bus_w)
            if !isempty(segment)
                # Avoid duplicating the junction node between segments
                if !isempty(path_nodes) && !isempty(segment) && path_nodes[end] == segment[1]
                    append!(path_nodes, segment[2:end])
                else
                    append!(path_nodes, segment)
                end
            end
            # If segment is empty, anchor j is unreachable via bus roads — skip it.
            # Next iteration will try from path_nodes[end] to ordered[j+1].
        end

        # Strip internal revisits (defense-in-depth against bounce paths)
        path_nodes = _remove_path_loops(path_nodes)

        # Validate: remove any remaining gaps so routes never have straight-line shortcuts
        path_nodes = validate_path_continuity(path_nodes, osm_graph)
        isempty(path_nodes) && continue

        # Place stops along the path using greedy coverage
        stops = place_stops_on_path(path_nodes, osm_graph, grid, model, cfg)
        length(stops) < 2 && continue

        # Enrich stop names with nearby landmarks from MapFeatures
        map_features = model.map_features
        stops = [BusStop(s.node_id, s.lat, s.lon,
                         name_stop(s.lat, s.lon, map_features, s.name;
                                   center_lat=cfg.center_lat, center_lon=cfg.center_lon))
                 for s in stops]

        # Build human-readable route name from notable stops
        route_name = _build_route_name(stops)

        # Compute route cost from real road distance
        route = BusRoute(
            length(candidates) + 1,
            route_name,
            stops,
            path_nodes,
            cfg.bus_f_min,        # frequency (total trips/day, set by optimizer)
            0.0,                  # cost computed below
            0.0,                  # ridership computed by optimizer
            false,
            :loop,                # route_type
            cfg.bus_f_min_peak,   # peak_frequency (set by optimizer)
            cfg.bus_f_min_offpeak, # offpeak_frequency (set by optimizer)
            0.0                   # observed_ridership (Phase 14B)
        )
        route.cost_per_trip = route_distance_km(route, osm_graph) * cfg.bus_cost_per_trip_km

        # Estimate ridership: population within walking distance of stops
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
    validate_path_continuity(path_nodes, osm_graph) -> Vector{Int}

Verify that every consecutive pair of nodes in path_nodes has a valid edge
in the graph. If a gap is found (no edge between consecutive nodes), keep
only the longest connected sub-path.

This ensures bus routes NEVER have straight-line shortcuts through non-road areas.
Gaps can occur when bus-weight filtering blocks the only road between two anchors.
"""
function validate_path_continuity(path_nodes::Vector{Int}, osm_graph)
    length(path_nodes) < 2 && return path_nodes

    # Find all gap positions (consecutive nodes without a graph edge)
    gaps = Int[]
    for i in 1:(length(path_nodes) - 1)
        nid_a = path_nodes[i]
        nid_b = path_nodes[i + 1]
        idx_a = get(osm_graph.node_to_index, nid_a, nothing)
        idx_b = get(osm_graph.node_to_index, nid_b, nothing)
        if idx_a === nothing || idx_b === nothing
            push!(gaps, i)
        else
            w = osm_graph.weights[idx_a, idx_b]
            if w <= 0.0 || isinf(w)
                push!(gaps, i)
            end
        end
    end

    isempty(gaps) && return path_nodes  # no gaps, path is clean

    # Split at gaps, keep longest connected segment
    # Segment boundaries: [1, gap1], [gap1+1, gap2], ..., [gapN+1, end]
    segments = UnitRange{Int}[]
    prev = 1
    for g in gaps
        if g >= prev
            push!(segments, prev:g)
        end
        prev = g + 1
    end
    if prev <= length(path_nodes)
        push!(segments, prev:length(path_nodes))
    end

    # Keep the longest segment
    best = argmax(length, segments)
    @debug "Path continuity: removed gaps" total_nodes=length(path_nodes) gaps=length(gaps) kept=length(best)
    return path_nodes[best]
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
    name_stop(lat, lon, map_features::MapFeatures, fallback::String;
              center_lat::Float64=0.0, center_lon::Float64=0.0) -> String

Enrich a bus stop name with the nearest named feature from MapFeatures.
Searches PointFeatures (schools, stations, churches) and PlaceLabels
(town/village names) within 200m.

If no named feature is found, resolves the fallback code (e.g. "R-S14")
to "<nearest place> <cardinal direction>" using the stop's bearing
from the town center.

Priority: PointFeatures first (more specific), then PlaceLabels.
"""
function name_stop(lat::Float64, lon::Float64, map_features::MapFeatures,
                   fallback::String;
                   center_lat::Float64=0.0, center_lon::Float64=0.0)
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

    # Shorten long institution names (e.g. "Liceum Ogólnokształcące im. ...")
    # by keeping just the type keyword + nearest place name
    best_name = _shorten_stop_name(best_name, lat, lon, map_features)

    # If still a fallback code (R-S14, F-S3 etc.), resolve to place + direction.
    # Only resolve if there's a nearby place (within 2km) — otherwise keep the code.
    if occursin(r"^[A-Z]+-?S\d+$", best_name)
        place = _nearest_place_name(lat, lon, map_features; max_km=2.0)
        if !isempty(place) && center_lat != 0.0 && center_lon != 0.0
            dir = _cardinal_direction(lat, lon, center_lat, center_lon)
            best_name = "$place $dir"
        elseif !isempty(place)
            best_name = place
        end
    end

    return best_name
end

"""
    _cardinal_direction(lat, lon, center_lat, center_lon) -> String

Compute compass direction label (N, NE, E, SE, S, SW, W, NW) from
the town center to the given point. Used for stop naming when no
landmark is available.
"""
function _cardinal_direction(lat::Float64, lon::Float64,
                             center_lat::Float64, center_lon::Float64)
    dlat = lat - center_lat
    dlon = lon - center_lon
    # atan(y, x) where y=dlon (east), x=dlat (north) → angle from north
    angle = atan(dlon, dlat) * 180.0 / π
    angle < 0 && (angle += 360.0)

    # 8 compass sectors, each 45° wide, centered on the cardinal direction
    dirs = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"]
    idx = mod(round(Int, angle / 45.0), 8) + 1
    return dirs[idx]
end

"""
    _shorten_stop_name(name, lat, lon, map_features) -> String

Shorten verbose stop names to fit on maps.

Rules (applied in order):
1. Schools: "Szkoła Podstawowa nr 6 im. …" → "Szkoła Podstawowa 6"
2. Zespół Szkół: "Zespół Szkół Nr 1 im. …" → "Zespół Szkół 1"
3. Liceum/Gimnazjum/Technikum → "Liceum <place>"
4. Kindergartens: strip "Niepubliczne" and quotes around nickname
5. Churches/chapels: "Kościół pw. …" → "Kościół <place>", same for Cerkiew, Kaplica
6. Hospitals: "Szpital w Szczecinku" → "Szpital <place>"
7. Hard limit: 30 characters (truncate with "…")
"""
function _shorten_stop_name(name::String, lat::Float64, lon::Float64,
                            map_features::MapFeatures)
    lname = lowercase(name)

    # ── 1. Schools: extract type + number ────────────────────────────────
    # "Szkoła Podstawowa nr 6 im. Zdobywców Kosmosu" → "Szkoła Podstawowa 6"
    m_school = match(r"(Szkoła Podstawowa)\s*(nr\.?\s*)?(\d+)"i, name)
    if m_school !== nothing
        return "Szkoła Podstawowa $(m_school[3])"
    end

    # ── 2. Zespół Szkół: extract number, drop patronage ──────────────────
    m_zs = match(r"(Zespół Szkół\w*)\s*(Nr\.?\s*)?(\d+)"i, name)
    if m_zs !== nothing
        return "Zespół Szkół $(m_zs[3])"
    end

    # ── 3. Liceum / Gimnazjum / Technikum → "Type <place>" ──────────────
    type_place_keywords = [
        ("liceum", "Liceum"),
        ("gimnazjum", "Gimnazjum"),
        ("technikum", "Technikum"),
    ]
    for (kw, label) in type_place_keywords
        if occursin(kw, lname)
            place = _nearest_place_name(lat, lon, map_features)
            return isempty(place) ? label : "$label $place"
        end
    end

    # ── 4. Kindergartens: simplify verbose forms ─────────────────────────
    # "Przedszkole Niepubliczne "Nutka"" → "Przedszkole Nutka"
    # "Niepubliczne Przedszkole i Żłobek Zaczarowany…" → "Przedszkole <place>"
    if occursin("przedszkol", lname)
        # Try to extract a short nickname from quotes (", „, ")
        m_nick = match(r"[\x22\u201E\u201C]([^\x22\u201D]+)[\x22\u201D]", name)
        if m_nick !== nothing
            return "Przedszkole $(m_nick[1])"
        end
        # Try to extract a single-word name after "Przedszkole"
        m_name = match(r"Przedszkole\s+(?:Niepubliczne\s+)?(\w+)"i, name)
        if m_name !== nothing && length(m_name[1]) > 2
            return "Przedszkole $(m_name[1])"
        end
        place = _nearest_place_name(lat, lon, map_features)
        return isempty(place) ? "Przedszkole" : "Przedszkole $place"
    end

    # ── 5. Churches / Chapels: strip patron details ──────────────────────
    # "Kościół pw. Świętego Krzysztofa" → "Kościół <place>"
    # "Cerkiew pw. Świętego Michała Archanioła" → "Cerkiew <place>"
    # "Kaplica pw. Miłosierdzia Bożego" → "Kaplica <place>"
    church_keywords = [
        ("kościół", "Kościół"),
        ("cerkiew", "Cerkiew"),
        ("kaplica", "Kaplica"),
    ]
    for (kw, label) in church_keywords
        if occursin(kw, lname)
            place = _nearest_place_name(lat, lon, map_features)
            return isempty(place) ? label : "$label $place"
        end
    end

    # ── 6. Hospitals: shorten ────────────────────────────────────────────
    if occursin("szpital", lname)
        place = _nearest_place_name(lat, lon, map_features)
        return isempty(place) ? "Szpital" : "Szpital $place"
    end

    # ── 7. Hard limit: truncate at 30 characters ─────────────────────────
    # Use first() for correct Unicode character counting (Polish diacritics are multi-byte)
    if length(name) > 30
        return first(name, 30) * "…"
    end

    return name
end

"""
Find the nearest place label (town/village/suburb) name.
Optional `max_km` limits search radius (default: unlimited).
"""
function _nearest_place_name(lat::Float64, lon::Float64, map_features::MapFeatures;
                             max_km::Float64=Inf)
    best = ""
    best_d = max_km
    for pl in map_features.places
        isempty(pl.name) && continue
        d = haversine_km(lat, lon, pl.lat, pl.lon)
        if d < best_d
            best_d = d
            best = pl.name
        end
    end
    return best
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
    generate_feeder_routes(model) -> Vector{BusRoute}

Generate feeder bus routes connecting train stations to nearby population clusters.
Feeder routes are short, branching paths (not loops) designed to bring passengers
to/from rail stations.

Algorithm:
1. For each train station: find nearest drive graph node
2. Identify top 3-4 high-population nodes within 3km of the station
3. Build path: station → cluster₁ → cluster₂ (tree, not loop)
4. Place stops every 500m along the path
5. route_type = :feeder
"""
function generate_feeder_routes(model)
    cfg = model.config
    grid = model.zone_grid
    osm_graph = model.osm_graph_drive
    bus_w = model.bus_weights
    features = model.map_features
    spatial_idx = model.spatial_index

    feeders = BusRoute[]

    # Find train stations
    stations = [pf for pf in features.points if pf.feature_type == :train_station]
    isempty(stations) && return feeders

    for station in stations
        # Find nearest drive node to station
        station_node = nearest_drive_node(spatial_idx, station.lat, station.lon)
        station_node == 0 && continue

        # Find high-population cells within 3km of station
        cells_nearby = cells_within_radius(spatial_idx, station.lat, station.lon, 3000.0)
        isempty(cells_nearby) && continue

        # Score cells by population and pick top 3-4 as cluster anchors
        lin = LinearIndices(grid.parcels)
        scored = Tuple{Int, Int}[]  # (population, linear_idx)
        for li in cells_nearby
            # Convert linear index back to (r, c)
            r = ((li - 1) % grid.rows) + 1
            c = ((li - 1) ÷ grid.rows) + 1
            pop = grid.parcels[r, c].population
            pop > 0 && push!(scored, (pop, li))
        end
        sort!(scored, by = x -> -x[1])
        isempty(scored) && continue

        # Pick top 3-4 clusters, ensuring they're reasonably spread out
        n_clusters = min(4, length(scored))
        anchor_nodes = Int[station_node]
        for i in 1:min(length(scored), 10)
            length(anchor_nodes) > n_clusters && break
            li = scored[i][2]
            r = ((li - 1) % grid.rows) + 1
            c = ((li - 1) ÷ grid.rows) + 1
            nid = grid.parcels[r, c].nearest_node
            nid <= 0 && continue
            # Proximity collapse: skip if within 500m of an existing anchor
            haskey(osm_graph.nodes, nid) || continue
            nd = osm_graph.nodes[nid]
            lat_n, lon_n = nd.location.lat, nd.location.lon
            too_close = any(anchor_nodes) do kid
                haskey(osm_graph.nodes, kid) || return false
                kd = osm_graph.nodes[kid]
                haversine_km(lat_n, lon_n, kd.location.lat, kd.location.lon) * 1000.0 < 500.0
            end
            too_close || push!(anchor_nodes, nid)
        end
        length(anchor_nodes) < 2 && continue

        # Build path: station → cluster1 → cluster2 → ... (linear, not loop)
        # Bridge from current endpoint if direct segment fails (no bus-suitable road)
        path_nodes = Int[]
        for i in 1:(length(anchor_nodes) - 1)
            from_node = isempty(path_nodes) ? anchor_nodes[i] : path_nodes[end]
            segment = shortest_path_nodes(osm_graph, from_node, anchor_nodes[i + 1]; weights=bus_w)
            if !isempty(segment)
                if !isempty(path_nodes) && !isempty(segment) && path_nodes[end] == segment[1]
                    append!(path_nodes, segment[2:end])
                else
                    append!(path_nodes, segment)
                end
            end
        end
        path_nodes = _remove_path_loops(path_nodes)
        path_nodes = validate_path_continuity(path_nodes, osm_graph)
        isempty(path_nodes) && continue

        # Place stops along path
        stops = place_stops_on_path(path_nodes, osm_graph, grid, model, cfg)
        length(stops) < 2 && continue

        # Enrich stop names
        stops = [BusStop(s.node_id, s.lat, s.lon,
                         name_stop(s.lat, s.lon, features, s.name;
                                   center_lat=cfg.center_lat, center_lon=cfg.center_lon))
                 for s in stops]

        # Build name: "Station → Cluster"
        sname = isempty(station.name) ? "Stacja" : station.name
        route_name = "F: $sname → $(stops[end].name)"

        route = BusRoute(
            1000 + length(feeders) + 1,  # ID range: 1000+ for feeders
            route_name,
            stops, path_nodes,
            cfg.bus_f_min,
            0.0, 0.0, false,
            :feeder,
            cfg.bus_f_min_peak,
            cfg.bus_f_min_offpeak,
            0.0  # observed_ridership
        )
        route.cost_per_trip = route_distance_km(route, osm_graph) * cfg.bus_cost_per_trip_km
        route.ridership = Float64(_estimate_route_ridership(stops, grid))

        push!(feeders, route)
    end

    @info "Generated feeder routes" count=length(feeders)
    return feeders
end

"""
    generate_radial_routes(model) -> Vector{BusRoute}

Generate radial bus routes from the town center to peripheral high-demand areas.
These are linear routes (not loops) connecting the center to outlying settlements.

Algorithm:
1. Find the center node (nearest to cfg.center_lat/lon)
2. Identify 4-6 peripheral high-demand nodes (> 2km from center)
3. For each: shortest path center → peripheral, stops every 500m
4. route_type = :radial
"""
function generate_radial_routes(model)
    cfg = model.config
    grid = model.zone_grid
    osm_graph = model.osm_graph_drive
    bus_w = model.bus_weights
    features = model.map_features
    spatial_idx = model.spatial_index

    radials = BusRoute[]

    # Find center node
    center_node = nearest_drive_node(spatial_idx, cfg.center_lat, cfg.center_lon)
    center_node == 0 && return radials

    # Find peripheral high-demand cells (> 2km from center)
    all_cells = cells_within_radius(spatial_idx, cfg.center_lat, cfg.center_lon, 5000.0)
    peripheral = Tuple{Int, Int, Int}[]  # (population, row, col)

    for li in all_cells
        r = ((li - 1) % grid.rows) + 1
        c = ((li - 1) ÷ grid.rows) + 1
        p = grid.parcels[r, c]
        d_km = haversine_km(p.center_lat, p.center_lon, cfg.center_lat, cfg.center_lon)
        if d_km > 2.0 && p.population > 0
            push!(peripheral, (p.population, r, c))
        end
    end
    sort!(peripheral, by = x -> -x[1])
    isempty(peripheral) && return radials

    # Pick top 4-6 peripheral targets, spread across different directions
    targets = Tuple{Int, Int}[]  # (row, col)
    target_angles = Float64[]
    for (pop, r, c) in peripheral
        length(targets) >= 6 && break
        p = grid.parcels[r, c]
        angle = atan(p.center_lon - cfg.center_lon, p.center_lat - cfg.center_lat)
        # Ensure angular separation > 30° from existing targets
        too_close = any(abs(angle - a) < π/6 for a in target_angles)
        if !too_close
            push!(targets, (r, c))
            push!(target_angles, angle)
        end
    end
    isempty(targets) && return radials

    for (r, c) in targets
        target_node = grid.parcels[r, c].nearest_node
        target_node == 0 && continue

        # Build path: center → peripheral
        path_nodes = shortest_path_nodes(osm_graph, center_node, target_node; weights=bus_w)
        isempty(path_nodes) && continue
        path_nodes = _remove_path_loops(path_nodes)

        # Place stops
        stops = place_stops_on_path(path_nodes, osm_graph, grid, model, cfg)
        length(stops) < 2 && continue

        # Enrich stop names
        stops = [BusStop(s.node_id, s.lat, s.lon,
                         name_stop(s.lat, s.lon, features, s.name;
                                   center_lat=cfg.center_lat, center_lon=cfg.center_lon))
                 for s in stops]

        route_name = "R: $(stops[1].name) → $(stops[end].name)"

        route = BusRoute(
            2000 + length(radials) + 1,  # ID range: 2000+ for radials
            route_name,
            stops, path_nodes,
            cfg.bus_f_min,
            0.0, 0.0, false,
            :radial,
            cfg.bus_f_min_peak,
            cfg.bus_f_min_offpeak,
            0.0  # observed_ridership
        )
        route.cost_per_trip = route_distance_km(route, osm_graph) * cfg.bus_cost_per_trip_km
        route.ridership = Float64(_estimate_route_ridership(stops, grid))

        push!(radials, route)
    end

    @info "Generated radial routes" count=length(radials)
    return radials
end

"""
    _estimate_route_ridership(stops, grid; walking_sheds=nothing) -> Int

Estimate ridership as total population within walking distance of any stop.

If `walking_sheds` is provided, uses network-based walking shed cells for
accurate reachability. Falls back to Euclidean 500m circles for candidate
generation (before sheds are computed).
"""
function _estimate_route_ridership(stops::Vector{BusStop}, grid::ZoneGrid;
                                   walking_sheds::Union{WalkingShedMap, Nothing}=nothing)
    covered_pop = 0
    covered = Set{Tuple{Int,Int}}()

    for stop in stops
        if walking_sheds !== nothing && haskey(walking_sheds, stop.node_id)
            # Network-based: use pre-computed walking shed cells with distance decay
            # Decay: exp(-walk_dist / 0.3) — further cells contribute less to ridership
            for ((r, c), walk_dist) in walking_sheds[stop.node_id]
                (r, c) in covered && continue
                pop = grid.parcels[r, c].population
                covered_pop += round(Int, pop * exp(-walk_dist / 0.3))
                push!(covered, (r, c))
            end
        else
            # Euclidean fallback: 500m circle (used during candidate generation)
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
    end

    return covered_pop
end
