"""
Land use types, mixed-use fractions, parcels, and the zone grid overlay.

## Land use taxonomy
- FARMLAND: agricultural land, open fields
- RESIDENTIAL: housing (detached, apartments, terraces)
- SHOP: commercial/retail/services (shops, offices, schools, hospitals)
- WORK: industrial/warehouse/factory (employment-generating non-retail)
- PARK: green space, recreation, forests, water
- VACANT: undeveloped land available for infill
"""

@enum LandUse begin
    FARMLAND      # 0 → index 1 in LandMix
    RESIDENTIAL   # 1 → index 2
    SHOP          # 2 → index 3  (was COMMERCIAL)
    WORK          # 3 → index 4  (was INDUSTRIAL)
    PARK          # 4 → index 5
    VACANT        # 5 → index 6
end

# ── LandMix: fractional land use per cell ────────────────────────────────────

"""
    LandMix = NTuple{6, Float64}

Fractional land use composition for a grid cell. Each element is the fraction
(0.0–1.0) of that land use type, indexed by `Int(lu) + 1`.

Order: (FARMLAND, RESIDENTIAL, SHOP, WORK, PARK, VACANT)

Fractions should sum to ≈1.0 but this is not strictly enforced — small
floating-point deviations are acceptable.
"""
const LandMix = NTuple{6, Float64}

"""
    EMPTY_MIX

A LandMix with all zeros — used as a starting point before building data.
"""
const EMPTY_MIX = ntuple(_ -> 0.0, 6)

"""
    pure_mix(lu::LandUse) -> LandMix

Create a LandMix that is 100% one land use type.
"""
function pure_mix(lu::LandUse)
    idx = Int(lu) + 1
    return ntuple(i -> i == idx ? 1.0 : 0.0, 6)
end

"""
    fraction(mix::LandMix, lu::LandUse) -> Float64

Get the fraction of a specific land use in the mix.
"""
fraction(mix::LandMix, lu::LandUse) = mix[Int(lu) + 1]

"""
    TIE_PRIORITY

Priority order for breaking ties in `dominant_use` when fractions are within ε.
Higher priority (lower index) wins. Rationale: RESIDENTIAL is the most common
land use in a growing town and the most impactful for agent behavior; SHOP and
WORK follow as employment generators; PARK and FARMLAND are passive; VACANT
is the least meaningful classification.
"""
const TIE_PRIORITY = (RESIDENTIAL, SHOP, WORK, PARK, FARMLAND, VACANT)

# Precomputed: TIE_PRIORITY[i] → priority rank (1 = highest)
const _TIE_RANK = let ranks = zeros(Int, 6)
    for (rank, lu) in enumerate(TIE_PRIORITY)
        ranks[Int(lu) + 1] = rank
    end
    ntuple(i -> ranks[i], 6)
end

"""
    dominant_use(mix::LandMix) -> LandUse

Return the land use type with the highest fraction in the mix.
When two or more fractions are within ε=1e-10 of the maximum,
ties are broken by `TIE_PRIORITY` (RESIDENTIAL > SHOP > WORK > PARK > FARMLAND > VACANT).
"""
function dominant_use(mix::LandMix)
    # Find the maximum fraction value
    best_val = mix[1]
    for i in 2:6
        mix[i] > best_val && (best_val = mix[i])
    end

    # Among all fractions within ε of the max, pick the one with best priority rank
    ε = 1e-10
    best_idx = 1
    best_rank = 7  # worse than any real rank
    for i in 1:6
        if best_val - mix[i] <= ε
            rank = _TIE_RANK[i]
            if rank < best_rank
                best_rank = rank
                best_idx = i
            end
        end
    end
    return LandUse(best_idx - 1)
end

"""
    has_use(mix::LandMix, lu::LandUse; threshold::Float64=0.05) -> Bool

Check whether a land use type is present above the given threshold.
"""
has_use(mix::LandMix, lu::LandUse; threshold::Float64=0.05) =
    fraction(mix, lu) >= threshold

# ── LandParcel ───────────────────────────────────────────────────────────────

"""
    LandParcel

Represents one grid cell in the zone overlay. Tracks mixed land use fractions,
population, jobs, value, and development pressure for a ~50m × 50m area.
"""
mutable struct LandParcel
    land_mix::LandMix                 # fractional land use composition
    population::Int
    jobs::Int
    land_value::Float64               # PLN/m²
    development_pressure::Float64     # 0-1
    transit_score::Float64            # 0-1, proximity to bus routes weighted by frequency
    center_lat::Float64               # geographic center of this cell
    center_lon::Float64
    nearest_node::Int                 # nearest OSM graph node ID (0 if unset)
    building_count::Int               # number of OSM buildings in this cell
    building_area_m2::Float64         # total building footprint area in m²
    amenity_count::Int                # number of amenity POIs in this cell
    shop_count::Int                   # number of shop POIs in this cell
    capacity::Int                     # max population this cell can hold (Phase 16)

    # ── Pre-computed static fields (Phase 12C) ────────────────────────────
    # Set once by precompute_static_fields!() after features loaded.
    distance_to_center_km::Float64    # haversine to cfg center, eliminates per-step recalc
    school_proximity::Float64         # 0-1, school utility for satisfaction
    has_train_access::Bool            # true if within train_access_km of a station

    # ── Per-step neighborhood stats (Phase 12D) ──────────────────────────
    # Updated once per step by update_neighborhood_stats!(), replaces 4+ radius scans.
    nearby_population::Int            # sum of pop in radius-4 neighborhood (200m)
    nearby_green_frac::Float64        # mean (PARK+FARMLAND) fraction in radius-4
    nearby_service_frac::Float64      # mean SHOP fraction in radius-4
    nearby_population_r6::Int         # sum of pop in radius-6 neighborhood (300m, for business)

    # ── Bidirectional transition tracking (Phase 12F) ─────────────────────
    vacancy_quarters::Int             # consecutive quarters with 0 population / no business
    last_satisfaction::Float64        # average satisfaction of residents (for decline check)
end

LandParcel(lu::LandUse, lat::Float64, lon::Float64) = LandParcel(
    pure_mix(lu), 0, 0, 0.0, 0.0, 0.0, lat, lon, 0, 0, 0.0, 0, 0, 0,
    0.0, 0.0, false,
    0, 0.0, 0.0, 0,
    0, 0.5
)

LandParcel(mix::LandMix, lat::Float64, lon::Float64) = LandParcel(
    mix, 0, 0, 0.0, 0.0, 0.0, lat, lon, 0, 0, 0.0, 0, 0, 0,
    0.0, 0.0, false,
    0, 0.0, 0.0, 0,
    0, 0.5
)

"""
    dominant_use(p::LandParcel) -> LandUse

Convenience: get the dominant land use of a parcel's mix.
"""
dominant_use(p::LandParcel) = dominant_use(p.land_mix)

# ── ZoneGrid ─────────────────────────────────────────────────────────────────

"""
    ZoneGrid

Grid overlaid on the OSM area. Each cell is a LandParcel.
`rows` and `cols` define the grid dimensions. `parcels` is stored row-major.
"""
struct ZoneGrid
    parcels::Matrix{LandParcel}
    rows::Int
    cols::Int
    min_lat::Float64
    max_lat::Float64
    min_lon::Float64
    max_lon::Float64
    cell_size_m::Float64
end

"""
    latlon_to_grid(grid, lat, lon) -> (row, col) or nothing

Convert geographic coordinates to grid indices. Returns nothing if outside bounds.
"""
function latlon_to_grid(grid::ZoneGrid, lat::Float64, lon::Float64)
    if lat < grid.min_lat || lat > grid.max_lat || lon < grid.min_lon || lon > grid.max_lon
        return nothing
    end
    # Fraction along each axis
    frac_row = (lat - grid.min_lat) / (grid.max_lat - grid.min_lat)
    frac_col = (lon - grid.min_lon) / (grid.max_lon - grid.min_lon)
    row = clamp(ceil(Int, frac_row * grid.rows), 1, grid.rows)
    col = clamp(ceil(Int, frac_col * grid.cols), 1, grid.cols)
    return (row, col)
end

"""
    grid_to_latlon(grid, row, col) -> (lat, lon)

Convert grid indices to the center geographic coordinates of that cell.
"""
function grid_to_latlon(grid::ZoneGrid, row::Int, col::Int)
    lat = grid.min_lat + (row - 0.5) / grid.rows * (grid.max_lat - grid.min_lat)
    lon = grid.min_lon + (col - 0.5) / grid.cols * (grid.max_lon - grid.min_lon)
    return (lat, lon)
end
