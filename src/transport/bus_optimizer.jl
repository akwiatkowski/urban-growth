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

    candidates = generate_candidate_routes(model)
    isempty(candidates) && return

    n = length(candidates)

    # Coverage: population within 500m of stops (real coverage metric)
    coverage = [r.ridership for r in candidates]
    # Cost per trip from real road distance
    costs = [r.cost_per_trip for r in candidates]

    # Cost weight: balance coverage vs cost (higher = more cost-conscious)
    cost_weight = 0.01

    m = Model(HiGHS.Optimizer)
    set_silent(m)

    @variable(m, x[1:n], Bin)           # route selection
    @variable(m, f[1:n] >= 0)           # frequency (trips/day)

    # Objective: maximize coverage minus cost
    @objective(m, Max,
        sum(coverage[r] * x[r] for r in 1:n) -
        cost_weight * sum(costs[r] * f[r] for r in 1:n)
    )

    # Budget constraint
    @constraint(m, sum(costs[r] * f[r] for r in 1:n) <= cfg.bus_budget)

    # Frequency bounds linked to selection
    for r in 1:n
        @constraint(m, f[r] >= cfg.bus_f_min * x[r])
        @constraint(m, f[r] <= cfg.bus_f_max * x[r])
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
            candidates[r].frequency = value(f[r])
            push!(active_routes, candidates[r])
            total_cost += costs[r] * value(f[r])
            total_ridership += coverage[r] * min(1.0, value(f[r]) / 10.0)
        end
    end

    transit.routes = active_routes
    transit.total_cost = total_cost
    transit.total_ridership = total_ridership

    # Update transit scores on the grid
    update_transit_scores!(model)

    @info "Bus optimization complete" active_routes=length(active_routes) total_cost total_ridership
end

"""
    update_transit_scores!(model)

Update transit_score for each grid cell based on proximity to active bus stops,
weighted by route frequency. Uses spatial index for efficient KDTree lookups.
Score decays exponentially with distance: e^(-d/0.3) where 0.3 km is the scale.
"""
function update_transit_scores!(model)
    grid = model.zone_grid
    transit = model.transit

    # Reset all scores
    for r in 1:grid.rows, c in 1:grid.cols
        grid.parcels[r, c].transit_score = 0.0
    end

    for route in transit.routes
        route.active || continue
        freq_weight = route.frequency / model.config.bus_f_max  # 0-1

        for stop in route.stops
            # Find grid cell of this stop
            gc = latlon_to_grid(grid, stop.lat, stop.lon)
            gc === nothing && continue

            # Spread score to nearby cells (decay with distance)
            # 500m walk radius ≈ 10 cells at 50m resolution
            sr, sc = gc
            for dr in -10:10, dc in -10:10
                nr, nc = sr + dr, sc + dc
                if 1 <= nr <= grid.rows && 1 <= nc <= grid.cols
                    cell_d_km = haversine_km(
                        grid.parcels[nr, nc].center_lat, grid.parcels[nr, nc].center_lon,
                        stop.lat, stop.lon
                    )
                    # Score decays exponentially: e^(-d/0.3) where 0.3 km is the scale
                    score_contrib = freq_weight * exp(-cell_d_km / 0.3)
                    grid.parcels[nr, nc].transit_score = min(1.0,
                        grid.parcels[nr, nc].transit_score + score_contrib)
                end
            end
        end
    end
end
