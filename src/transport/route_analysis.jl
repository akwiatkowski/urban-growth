"""
Route analysis utilities: segment sharing, perpendicular offsets for overlapping
routes, and per-stop metrics aggregation.

These functions are pure logic (no Makie dependency) so both the GLMakie dashboard
and CairoMakie export scripts can use them.
"""

"""
    build_segment_sharing(routes::Vector{BusRoute}) -> Dict{Tuple{Int,Int}, Vector{Int}}

Identify shared road segments between active routes. A segment is a pair of
consecutive OSM nodes along a route's path_nodes. The key is (min_node, max_node)
so direction doesn't matter. The value is a vector of 1-based route indices that
traverse that segment.

Used to compute perpendicular offsets so overlapping routes don't occlude each other.
"""
function build_segment_sharing(routes::Vector{BusRoute})
    sharing = Dict{Tuple{Int,Int}, Vector{Int}}()

    for (idx, route) in enumerate(routes)
        route.active || continue
        length(route.path_nodes) < 2 && continue

        for i in 1:(length(route.path_nodes) - 1)
            a = route.path_nodes[i]
            b = route.path_nodes[i + 1]
            key = a < b ? (a, b) : (b, a)

            if haskey(sharing, key)
                # Avoid duplicate entries for the same route on the same segment
                idx in sharing[key] || push!(sharing[key], idx)
            else
                sharing[key] = [idx]
            end
        end
    end

    return sharing
end

"""
    _expand_segment_coords(nid_a, nid_b, osm_graph) -> Vector{Tuple{Float64, Float64}}

Get full road geometry coordinates (lon, lat) between two graph vertices
by looking up the parent OSM way and extracting intermediate nodes.

Falls back to just the two vertex coordinates if way geometry is unavailable.
"""
function _expand_segment_coords(nid_a::Int, nid_b::Int, osm_graph)
    edge_to_way = osm_graph.edge_to_way
    ways = osm_graph.ways
    nodes = osm_graph.nodes

    # Look up parent way for this edge (try both directions)
    way_id = get(edge_to_way, [nid_a, nid_b], nothing)
    if way_id === nothing
        way_id = get(edge_to_way, [nid_b, nid_a], nothing)
    end

    if way_id !== nothing && haskey(ways, way_id)
        way = ways[way_id]
        pos_a = findfirst(==(nid_a), way.nodes)
        pos_b = findfirst(==(nid_b), way.nodes)

        if pos_a !== nothing && pos_b !== nothing
            sub_nodes = if pos_a <= pos_b
                way.nodes[pos_a:pos_b]
            else
                reverse(way.nodes[pos_b:pos_a])
            end

            coords = Tuple{Float64, Float64}[]
            for snid in sub_nodes
                if haskey(nodes, snid)
                    nd = nodes[snid]
                    push!(coords, (nd.location.lon, nd.location.lat))
                end
            end
            length(coords) >= 2 && return coords
        end
    end

    # Fallback: direct vertex coordinates
    coords = Tuple{Float64, Float64}[]
    if haskey(nodes, nid_a)
        nd = nodes[nid_a]
        push!(coords, (nd.location.lon, nd.location.lat))
    end
    if haskey(nodes, nid_b)
        nd = nodes[nid_b]
        push!(coords, (nd.location.lon, nd.location.lat))
    end
    return coords
end

"""
    compute_offset_routes(routes, osm_graph; offset_m=25.0)
        -> Dict{Int, Vector{Tuple{Float64, Float64}}}

For each active route, compute offset (lon, lat) coordinates. On segments shared
by multiple routes, each route is shifted perpendicular to the road direction so
they fan out as a multicolor "bus corridor" stripe — like real transit maps where
shared road segments show all route colors side by side.

**Offset algorithm:**
1. For each consecutive node pair in path_nodes, look up the segment sharing count.
2. If shared by N routes, offset each by `(position - center) × offset_m`
   perpendicular to the segment direction.
3. Perpendicular vector: rotate the segment direction 90° clockwise.
4. Convert meters to approximate degrees using cos(lat) correction.

The 25m offset per route makes shared segments clearly visible as parallel
colored bands even at map-level zoom. With linewidth ~4-5, three shared routes
create a ~150m-wide color ribbon.

Returns a Dict mapping route index (1-based) to a vector of (lon, lat) tuples.
"""
function compute_offset_routes(routes::Vector{BusRoute}, osm_graph;
                                offset_m::Float64=25.0)
    sharing = build_segment_sharing(routes)
    result = Dict{Int, Vector{Tuple{Float64, Float64}}}()
    # Track max sharing count per route (for linewidth scaling)
    max_sharing = Dict{Int, Int}()

    # Meters per degree at mid-latitude (~52°N for Pobiedziska)
    # 1° lat ≈ 111,320 m; 1° lon ≈ 111,320 × cos(52°) ≈ 68,550 m
    m_per_deg_lat = 111_320.0
    m_per_deg_lon = 111_320.0 * cosd(52.0)

    for (idx, route) in enumerate(routes)
        route.active || continue
        coords = Tuple{Float64, Float64}[]
        route_max_share = 1

        if length(route.path_nodes) < 2
            for s in route.stops
                push!(coords, (s.lon, s.lat))
            end
            result[idx] = coords
            max_sharing[idx] = 1
            continue
        end

        # Process each graph-level segment: expand to full way geometry,
        # then apply per-segment perpendicular offset for shared roads.
        for seg_i in 1:(length(route.path_nodes) - 1)
            nid = route.path_nodes[seg_i]
            nid_next = route.path_nodes[seg_i + 1]

            # Determine offset shift for this segment from sharing data
            key = nid < nid_next ? (nid, nid_next) : (nid_next, nid)
            shared = get(sharing, key, Int[])
            shift = 0.0
            n_shared = length(shared)
            route_max_share = max(route_max_share, n_shared)
            if n_shared > 1
                # Sort shared indices for consistent stacking order across renders
                pos = findfirst(==(idx), shared)
                pos === nothing && (pos = 1)
                center = (n_shared + 1) / 2.0
                shift = (pos - center) * offset_m
            end

            # Expand to full way geometry (intermediate road nodes)
            seg_coords = _expand_segment_coords(nid, nid_next, osm_graph)

            # Skip first node if already in coords (junction with previous segment)
            start_idx = isempty(coords) ? 1 : 2

            for ci in start_idx:length(seg_coords)
                base_lon, base_lat = seg_coords[ci]
                off_lon = 0.0
                off_lat = 0.0

                # Apply perpendicular offset based on local road direction
                if shift != 0.0 && ci < length(seg_coords)
                    next_lon, next_lat = seg_coords[ci + 1]
                    dx = (next_lon - base_lon) * m_per_deg_lon
                    dy = (next_lat - base_lat) * m_per_deg_lat
                    seg_len = sqrt(dx^2 + dy^2)
                    if seg_len > 0.01
                        perp_x = dy / seg_len
                        perp_y = -dx / seg_len
                        off_lon = (shift * perp_x) / m_per_deg_lon
                        off_lat = (shift * perp_y) / m_per_deg_lat
                    end
                end

                push!(coords, (base_lon + off_lon, base_lat + off_lat))
            end
        end

        result[idx] = coords
        max_sharing[idx] = route_max_share
    end

    return result, max_sharing
end

"""
    compute_stop_metrics(model, stop::BusStop)
        -> NamedTuple{(:name, :lat, :lon, :pop_500m, :land_value_avg,
                        :satisfaction_avg, :routes_served, :combined_freq,
                        :ridership_share), ...}

Aggregate metrics for a single bus stop by scanning grid cells within 500m:
- **pop_500m**: total population in cells within 500m radius
- **land_value_avg**: mean land value (PLN/m²) of nearby cells
- **satisfaction_avg**: mean satisfaction of residents in nearby cells
- **routes_served**: vector of (route_id, frequency) tuples for routes using this stop
- **combined_freq**: sum of frequencies of all routes through this stop
- **ridership_share**: estimated ridership attributed to this stop
  (total ridership × this_stop_freq / sum_of_all_stop_freqs across system)
"""
function compute_stop_metrics(model, stop::BusStop)
    grid = model.zone_grid
    transit = model.transit
    cell_size_m = grid.cell_size_m
    sheds = model.walking_sheds

    # Find the grid cell closest to this stop
    rc = latlon_to_grid(grid, stop.lat, stop.lon)
    if rc === nothing
        return (name=stop.name, lat=stop.lat, lon=stop.lon,
                pop_500m=0, land_value_avg=0.0, satisfaction_avg=0.0,
                routes_served=Tuple{Int, Float64}[], combined_freq=0.0,
                ridership_share=0.0,
                boardings=stop.daily_boardings, alightings=stop.daily_alightings)
    end
    stop_r, stop_c = rc

    # Collect cells to scan: walking shed (network-based) or Euclidean fallback
    total_pop = 0
    total_value = 0.0
    n_cells = 0
    shed_cells = Dict{Tuple{Int,Int}, Float64}()

    if !isempty(sheds) && haskey(sheds, stop.node_id)
        # Network-based walking shed (Dict{cell => walk_distance_km})
        shed_cells = sheds[stop.node_id]
        for ((r, c), _d) in shed_cells
            p = grid.parcels[r, c]
            total_pop += p.population
            total_value += p.land_value
            n_cells += 1
        end
    else
        # Euclidean 500m fallback
        radius_cells = ceil(Int, 500.0 / cell_size_m)
        for dr in -radius_cells:radius_cells, dc in -radius_cells:radius_cells
            r = stop_r + dr
            c = stop_c + dc
            (1 <= r <= grid.rows && 1 <= c <= grid.cols) || continue
            dist_m = sqrt(Float64(dr^2 + dc^2)) * cell_size_m
            dist_m <= 500.0 || continue
            p = grid.parcels[r, c]
            total_pop += p.population
            total_value += p.land_value
            n_cells += 1
            shed_cells[(r, c)] = dist_m / 1000.0  # store distance in km
        end
    end

    # Satisfaction: weighted average across residents in the walking shed
    total_sat = 0.0
    n_residents = 0.0
    for agent in allagents(model)
        agent isa Resident || continue
        if haskey(shed_cells, agent.home_zone)
            total_sat += agent.satisfaction * agent.weight
            n_residents += agent.weight
        end
    end

    avg_value = n_cells > 0 ? total_value / n_cells : 0.0
    avg_sat = n_residents > 0.0 ? total_sat / n_residents : 0.0

    # Routes serving this stop
    routes_served = Tuple{Int, Float64}[]
    combined_freq = 0.0
    cfg = model.config
    for route in transit.routes
        route.active || continue
        for s in route.stops
            if s.node_id == stop.node_id
                dt = daily_trips(route, cfg)
                push!(routes_served, (route.id, dt))
                combined_freq += dt
                break
            end
        end
    end

    # Ridership share: proportional to this stop's combined frequency
    # relative to total frequency across all stops in the system
    total_system_freq = 0.0
    for route in transit.routes
        route.active || continue
        total_system_freq += daily_trips(route, cfg) * length(route.stops)
    end
    ridership_share = total_system_freq > 0.0 ?
        transit.total_ridership * (combined_freq / total_system_freq) : 0.0

    return (name=stop.name, lat=stop.lat, lon=stop.lon,
            pop_500m=total_pop, land_value_avg=avg_value,
            satisfaction_avg=avg_sat, routes_served=routes_served,
            combined_freq=combined_freq, ridership_share=ridership_share,
            boardings=stop.daily_boardings, alightings=stop.daily_alightings)
end

"""
    all_unique_stops(transit::TransitSystem) -> Vector{BusStop}

Collect all unique stops across active routes (by node_id).
"""
function all_unique_stops(transit::TransitSystem)
    seen = Set{Int}()
    stops = BusStop[]
    for route in transit.routes
        route.active || continue
        for s in route.stops
            if !(s.node_id in seen)
                push!(seen, s.node_id)
                push!(stops, s)
            end
        end
    end
    return stops
end
