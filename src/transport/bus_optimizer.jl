"""
JuMP MILP optimizer for bus route selection and frequency setting.

Formulation:
  max  Σ_r coverage[r] * x[r]  -  cost_weight * Σ_r cost[r] * f[r] * x[r]
  s.t. Σ_r cost[r] * f[r]  ≤  budget
       f[r] ≥ f_min * x[r]       ∀r
       f[r] ≤ f_max * x[r]       ∀r
       x[r] ∈ {0,1}, f[r] ≥ 0

Where:
- x[r]: binary, whether route r is active
- f[r]: frequency (trips/day) for route r
- coverage[r]: population within 500m of route stops (real coverage)
- cost[r]: cost per trip from real road distance
"""

using JuMP, HiGHS

"""
    optimize_routes!(model)

Run the MILP optimizer to select active bus routes and set frequencies.
Updates the TransitSystem in the model.
"""
function optimize_routes!(model)
    cfg = model.config
    transit = model.transit

    # Generate all three route types: loop, feeder, and radial
    loop_candidates = generate_candidate_routes(model)
    feeder_candidates = generate_feeder_routes(model)
    radial_candidates = generate_radial_routes(model)

    # Concatenate all candidates for the MILP optimizer to select from
    candidates = vcat(loop_candidates, feeder_candidates, radial_candidates)
    isempty(candidates) && return

    # Merge nearby stops across routes: when two stops from different routes are
    # within STOP_MERGE_DIST_M, snap the later one to the earlier one's node.
    # Near train stations, use STOP_MERGE_NEAR_STATION_M (larger radius) and
    # prefer the train station stop as canonical anchor.
    # This prevents duplicate stops at nearby OSM nodes and improves transfer detection.
    _merge_nearby_stops!(candidates, model.map_features)

    n = length(candidates)

    # Coverage: population within walking distance of stops
    coverage = [r.ridership for r in candidates]
    # Cost per trip from real road distance
    costs = [r.cost_per_trip for r in candidates]

    # Feeder route bonus: routes connecting to train stations get coverage boost
    # proportional to external city job accessibility via rail
    feeder_bonus_factor = 1.0
    if !isempty(cfg.external_cities)
        train_jobs = sum(c.jobs for c in cfg.external_cities if c.train_time_min !== nothing; init=0)
        feeder_bonus_factor = 1.0 + train_jobs / 100_000
    end

    for r in 1:n
        if candidates[r].route_type == :feeder
            coverage[r] *= feeder_bonus_factor
        end
    end

    # Cost weight: balance coverage vs cost (higher = more cost-conscious)
    cost_weight = 0.01

    m = Model(HiGHS.Optimizer)
    set_silent(m)

    @variable(m, x[1:n], Bin)           # route selection
    @variable(m, fp[1:n] >= 0)          # peak frequency (trips/hr)
    @variable(m, fo[1:n] >= 0)          # off-peak frequency (trips/hr)

    # Daily trips for each route: fp[r]*peak_hours + fo[r]*offpeak_hours
    # Objective: maximize coverage minus cost
    @objective(m, Max,
        sum(coverage[r] * x[r] for r in 1:n) -
        cost_weight * sum(costs[r] * (fp[r] * cfg.peak_hours + fo[r] * cfg.offpeak_hours) for r in 1:n)
    )

    # Budget constraint: total daily operating cost
    @constraint(m, sum(costs[r] * (fp[r] * cfg.peak_hours + fo[r] * cfg.offpeak_hours) for r in 1:n) <= cfg.bus_budget)

    # Frequency bounds linked to route selection
    for r in 1:n
        @constraint(m, fp[r] >= cfg.bus_f_min_peak * x[r])
        @constraint(m, fp[r] <= cfg.bus_f_max_peak * x[r])
        @constraint(m, fo[r] >= cfg.bus_f_min_offpeak * x[r])
        @constraint(m, fo[r] <= cfg.bus_f_max_offpeak * x[r])
    end

    optimize!(m)

    if termination_status(m) != OPTIMAL && termination_status(m) != LOCALLY_SOLVED
        @warn "Bus optimization did not find optimal solution" status=termination_status(m)
        return
    end

    # Update transit system
    active_routes = BusRoute[]
    total_cost = 0.0
    total_ridership = 0.0

    for r in 1:n
        if value(x[r]) > 0.5
            candidates[r].active = true
            fp_val = value(fp[r])
            fo_val = value(fo[r])
            candidates[r].peak_frequency = fp_val
            candidates[r].offpeak_frequency = fo_val
            # Total daily trips = peak trips + offpeak trips
            candidates[r].frequency = fp_val * cfg.peak_hours + fo_val * cfg.offpeak_hours
            push!(active_routes, candidates[r])
            total_cost += costs[r] * candidates[r].frequency
            total_ridership += coverage[r] * min(1.0, fp_val / 3.0)  # scale by peak service quality
        end
    end

    transit.routes = active_routes
    transit.total_cost = total_cost
    transit.total_ridership = total_ridership

    # Update transit scores on the grid
    update_transit_scores!(model)

    @info "Bus optimization complete" active_routes=length(active_routes) total_cost total_ridership
end

# ── Stop merging constants ────────────────────────────────────────────────────
# Default merge radius: stops within this distance are snapped to the same node
const STOP_MERGE_DIST_M = 200.0
# Near train stations: larger merge radius (passengers walk further to rail)
const STOP_MERGE_NEAR_STATION_M = 300.0

"""
    _merge_nearby_stops!(candidates, map_features)

Merge bus stops that are physically close across all candidate routes.
Within `STOP_MERGE_DIST_M` (200m) of each other, later stops snap to the
first-seen canonical stop. Near train stations the radius expands to
`STOP_MERGE_NEAR_STATION_M` (300m) and the station becomes the canonical anchor.

This prevents different routes from creating nearly-duplicate stops at adjacent
OSM nodes (e.g. on parallel road segments or opposite sides of an intersection).
Shared node_ids also improve transfer detection in the transit graph.
"""
function _merge_nearby_stops!(candidates::Vector{BusRoute}, map_features::MapFeatures)
    # Pre-compute train station positions for proximity checks
    station_coords = Tuple{Float64, Float64}[]
    for pf in map_features.points
        pf.feature_type == :train_station || continue
        push!(station_coords, (pf.lat, pf.lon))
    end

    # Helper: is a position near any train station?
    function near_station(lat, lon)
        for (slat, slon) in station_coords
            haversine_km(lat, lon, slat, slon) * 1000.0 < STOP_MERGE_NEAR_STATION_M && return true
        end
        return false
    end

    # First-seen stop at each location becomes the canonical version.
    # Train station stops (from feeder routes) are promoted to canonical first.
    canonical = BusStop[]
    n_merged = 0

    # Pass 1: seed canonical list with stops near train stations (they become anchors)
    for route in candidates
        for stop in route.stops
            if near_station(stop.lat, stop.lon)
                # Check if already close to an existing canonical
                already = false
                for cs in canonical
                    d_m = haversine_km(stop.lat, stop.lon, cs.lat, cs.lon) * 1000.0
                    if d_m < STOP_MERGE_NEAR_STATION_M
                        already = true
                        break
                    end
                end
                if !already
                    push!(canonical, BusStop(stop.node_id, stop.lat, stop.lon, stop.name))
                end
            end
        end
    end

    # Pass 2: merge all stops into canonical list
    for route in candidates
        for (si, stop) in enumerate(route.stops)
            # Determine merge radius for this stop
            merge_r = near_station(stop.lat, stop.lon) ? STOP_MERGE_NEAR_STATION_M : STOP_MERGE_DIST_M

            # Check if this stop is near an existing canonical stop
            merged = false
            for cs in canonical
                d_m = haversine_km(stop.lat, stop.lon, cs.lat, cs.lon) * 1000.0
                if d_m < merge_r
                    # Snap to the canonical stop
                    stop.node_id = cs.node_id
                    stop.lat = cs.lat
                    stop.lon = cs.lon
                    # Keep the more descriptive name (prefer named over generic "R-S4")
                    if startswith(stop.name, "R-S") || startswith(stop.name, "F-S")
                        stop.name = cs.name
                    end
                    route.stops[si] = stop
                    merged = true
                    n_merged += 1
                    break
                end
            end
            if !merged
                push!(canonical, stop)
            end
        end
    end

    # Remove duplicate consecutive stops within each route
    # (can happen if adjacent stops both got merged to the same canonical)
    for route in candidates
        isempty(route.stops) && continue
        unique_stops = BusStop[route.stops[1]]
        for i in 2:length(route.stops)
            if route.stops[i].node_id != unique_stops[end].node_id
                push!(unique_stops, route.stops[i])
            end
        end
        route.stops = unique_stops
    end

    n_merged > 0 && @info "Merged nearby stops" merged=n_merged canonical=length(canonical)
end

"""
    update_transit_scores!(model)

Update transit_score for each grid cell based on walking shed reachability
from active bus stops, weighted by route frequency.

If walking sheds are available (computed via Dijkstra on walk graph), cells
within a stop's walking shed get a high score (network-reachable within 500m).
Falls back to Euclidean distance decay if sheds are not yet computed.

Score = frequency_weight for cells in the walking shed, decaying exponentially
with walking distance for cells outside the shed but within Euclidean range.
"""
function update_transit_scores!(model)
    grid = model.zone_grid
    transit = model.transit
    sheds = model.walking_sheds

    # Reset all scores
    for r in 1:grid.rows, c in 1:grid.cols
        grid.parcels[r, c].transit_score = 0.0
    end

    use_sheds = !isempty(sheds)

    for route in transit.routes
        route.active || continue
        freq_weight = route.frequency / model.config.bus_f_max  # 0-1

        for stop in route.stops
            if use_sheds && haskey(sheds, stop.node_id)
                # Network-based: cells in walking shed get full score
                for (r, c) in sheds[stop.node_id]
                    grid.parcels[r, c].transit_score = min(1.0,
                        grid.parcels[r, c].transit_score + freq_weight)
                end
            else
                # Fallback: Euclidean distance decay (e.g., at init before sheds computed)
                gc = latlon_to_grid(grid, stop.lat, stop.lon)
                gc === nothing && continue
                sr, sc = gc
                for dr in -10:10, dc in -10:10
                    nr, nc = sr + dr, sc + dc
                    if 1 <= nr <= grid.rows && 1 <= nc <= grid.cols
                        cell_d_km = haversine_km(
                            grid.parcels[nr, nc].center_lat, grid.parcels[nr, nc].center_lon,
                            stop.lat, stop.lon
                        )
                        score_contrib = freq_weight * exp(-cell_d_km / 0.3)
                        grid.parcels[nr, nc].transit_score = min(1.0,
                            grid.parcels[nr, nc].transit_score + score_contrib)
                    end
                end
            end
        end
    end
end
