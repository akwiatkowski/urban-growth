"""
Congestion feedback using BPR (Bureau of Public Roads) volume-delay function.

Divides the simulation area into concentric rings from center:
  Ring 0: 0–1 km (town center, dense)
  Ring 1: 1–3 km (inner suburb)
  Ring 2: 3–5 km (outer suburb)
  Ring 3: 5+ km (rural/peri-urban)

Each ring has a road capacity derived from the total road network length
within it, and a traffic volume computed from car-mode agents.
The BPR function translates V/C ratio to a congestion multiplier on car speed.

  t_congested = t_free × (1 + α × (V/C)^β)

This creates an endogenous feedback loop: more car drivers → slower cars →
bus/train become relatively cheaper → some agents switch mode → less congestion.

Sources:
- Bureau of Public Roads (1964) "Traffic Assignment Manual"
- Spiess (1990) "Conical Volume-Delay Functions", Transportation Science 24(2)
- HCM 7th Edition (2022) for capacity values
"""

"""
    CongestionState

Pre-allocated state for ring-based congestion computation.
Created once at model init, updated each step.
"""
mutable struct CongestionState
    n_rings::Int
    ring_boundaries_km::Vector{Float64}     # [1, 3, 5] → 4 rings: 0-1, 1-3, 3-5, 5+
    ring_capacity::Vector{Float64}          # vehicles/day capacity per ring
    ring_volume::Vector{Float64}            # car-mode agents per ring (updated each step)
    ring_multiplier::Vector{Float64}        # congestion speed multiplier per ring (1.0 = free flow)
end

"""
    init_congestion(grid::ZoneGrid, cfg::SimConfig) -> CongestionState

Compute per-ring road capacity from the road network.
Capacity = total_road_km_in_ring × road_capacity_per_km.

Road length is estimated from parcels with road access (nearest_node > 0)
times the cell size, as a proxy for actual road network density.
"""
function init_congestion(grid::ZoneGrid, cfg::SimConfig)
    boundaries = collect(cfg.congestion_ring_km)
    n_rings = length(boundaries) + 1

    # Count road-km per ring (proxy: cells with road access × cell_size)
    road_km = zeros(n_rings)
    cell_km = grid.cell_size_m / 1000.0

    for r in 1:grid.rows, c in 1:grid.cols
        parcel = grid.parcels[r, c]
        parcel.nearest_node > 0 || continue

        d = parcel.distance_to_center_km
        ring = _ring_index(d, boundaries)
        # Each road-accessible cell contributes ~1 cell_km of road
        road_km[ring] += cell_km
    end

    # Capacity = road_km × capacity_per_km
    ring_cap = road_km .* cfg.road_capacity_per_km
    # Ensure minimum capacity to avoid division by zero
    ring_cap = max.(ring_cap, 100.0)

    @info "Congestion initialized" rings=n_rings road_km=round.(road_km, digits=1) capacity=round.(ring_cap, digits=0)

    CongestionState(
        n_rings,
        boundaries,
        ring_cap,
        zeros(n_rings),     # volume (updated each step)
        ones(n_rings),      # multiplier (1.0 = free flow)
    )
end

"""
    update_congestion!(cong::CongestionState, model)

Count car-mode agents per ring and compute BPR congestion multipliers.
Call once per step, before agent steps.
"""
function update_congestion!(cong::CongestionState, model)
    cfg = model.config
    grid = model.zone_grid
    boundaries = cong.ring_boundaries_km

    # Reset volumes
    fill!(cong.ring_volume, 0.0)

    # Count car drivers per ring (based on home zone, weighted by agent.weight)
    for agent in allagents(model)
        agent isa Resident || continue
        agent.commute_mode == :car || continue

        home = grid.parcels[agent.home_zone...]
        ring = _ring_index(home.distance_to_center_km, boundaries)
        cong.ring_volume[ring] += agent.weight
    end

    # BPR volume-delay: multiplier = 1 + α × (V/C)^β
    α = cfg.bpr_alpha
    β = cfg.bpr_beta
    for i in 1:cong.n_rings
        vc = cong.ring_volume[i] / cong.ring_capacity[i]
        cong.ring_multiplier[i] = 1.0 + α * vc^β
    end
end

"""
    congestion_multiplier(cong::CongestionState, d_center_km::Float64) -> Float64

Look up the congestion speed multiplier for a given distance from center.
Returns ≥ 1.0 (1.0 = free flow, higher = slower).
"""
function congestion_multiplier(cong::CongestionState, d_center_km::Float64)
    ring = _ring_index(d_center_km, cong.ring_boundaries_km)
    return cong.ring_multiplier[ring]
end

"""
    _ring_index(d_km, boundaries) -> Int

Determine which ring a distance falls into.
boundaries = [1, 3, 5] → rings 1 (0-1), 2 (1-3), 3 (3-5), 4 (5+)
"""
function _ring_index(d_km::Float64, boundaries::Vector{Float64})
    for (i, b) in enumerate(boundaries)
        d_km < b && return i
    end
    return length(boundaries) + 1
end
