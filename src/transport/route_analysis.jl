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
    compute_offset_routes(routes, osm_graph; offset_m=15.0)
        -> Dict{Int, Vector{Tuple{Float64, Float64}}}

For each active route, compute offset (lon, lat) coordinates. On segments shared
by multiple routes, each route is shifted perpendicular to the road direction so
they fan out evenly (like parallel rail tracks).

**Offset algorithm:**
1. For each consecutive node pair in path_nodes, look up the segment sharing count.
2. If shared by N routes, offset each route by `(position - center) × offset_m`
   perpendicular to the segment direction.
3. Perpendicular vector: rotate the segment direction 90° clockwise.
4. Convert meters to approximate degrees using cos(lat) correction.

Returns a Dict mapping route index (1-based) to a vector of (lon, lat) tuples.
"""
function compute_offset_routes(routes::Vector{BusRoute}, osm_graph;
                                offset_m::Float64=15.0)
    sharing = build_segment_sharing(routes)
    result = Dict{Int, Vector{Tuple{Float64, Float64}}}()

    # Meters per degree at mid-latitude (~52°N for Pobiedziska)
    # 1° lat ≈ 111,320 m; 1° lon ≈ 111,320 × cos(52°) ≈ 68,550 m
    m_per_deg_lat = 111_320.0
    m_per_deg_lon = 111_320.0 * cosd(52.0)

    for (idx, route) in enumerate(routes)
        route.active || continue
        coords = Tuple{Float64, Float64}[]

        if length(route.path_nodes) < 2
            # Fallback: just use stop coordinates
            for s in route.stops
                push!(coords, (s.lon, s.lat))
            end
            result[idx] = coords
            continue
        end

        for i in 1:length(route.path_nodes)
            nid = route.path_nodes[i]
            haskey(osm_graph.nodes, nid) || continue
            nd = osm_graph.nodes[nid]
            base_lon = nd.location.lon
            base_lat = nd.location.lat

            # Compute offset if this node is part of a shared segment
            off_lon = 0.0
            off_lat = 0.0

            if i < length(route.path_nodes)
                nid_next = route.path_nodes[i + 1]
                key = nid < nid_next ? (nid, nid_next) : (nid_next, nid)
                shared = get(sharing, key, Int[])

                if length(shared) > 1
                    # Find this route's position among shared routes
                    pos = findfirst(==(idx), shared)
                    pos === nothing && (pos = 1)
                    n_shared = length(shared)
                    # Center offset: position relative to midpoint
                    center = (n_shared + 1) / 2.0
                    shift = (pos - center) * offset_m

                    # Segment direction vector (in meters)
                    if haskey(osm_graph.nodes, nid_next)
                        nd_next = osm_graph.nodes[nid_next]
                        dx = (nd_next.location.lon - base_lon) * m_per_deg_lon
                        dy = (nd_next.location.lat - base_lat) * m_per_deg_lat
                        seg_len = sqrt(dx^2 + dy^2)
                        if seg_len > 0.01  # avoid division by zero
                            # Perpendicular: rotate 90° CW → (dy, -dx) normalized
                            perp_x = dy / seg_len
                            perp_y = -dx / seg_len
                            off_lon = (shift * perp_x) / m_per_deg_lon
                            off_lat = (shift * perp_y) / m_per_deg_lat
                        end
                    end
                end
            end

            push!(coords, (base_lon + off_lon, base_lat + off_lat))
        end

        result[idx] = coords
    end

    return result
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
    shed_cells = Set{Tuple{Int,Int}}()

    if !isempty(sheds) && haskey(sheds, stop.node_id)
        # Network-based walking shed
        shed_cells = sheds[stop.node_id]
        for (r, c) in shed_cells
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
            push!(shed_cells, (r, c))
        end
    end

    # Satisfaction: average across residents in the walking shed
    total_sat = 0.0
    n_residents = 0
    for agent in allagents(model)
        agent isa Resident || continue
        if agent.home_zone in shed_cells
            total_sat += agent.satisfaction
            n_residents += 1
        end
    end

    avg_value = n_cells > 0 ? total_value / n_cells : 0.0
    avg_sat = n_residents > 0 ? total_sat / n_residents : 0.0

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
