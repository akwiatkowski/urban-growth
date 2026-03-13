"""
Load OSM building footprints and derive mixed land use, population, and
employment from real building data for the simulation area.
"""

using LightOSM

# ── Download / cache ─────────────────────────────────────────────────────────

"""
    download_building_data(cfg::SimConfig) -> Dict{Integer, Building}

Download OSM building polygons for the simulation bounding box via
`LightOSM.buildings_from_download(:bbox; ...)`. Caches raw data to
`data/<location>_buildings.json` so subsequent runs skip the download.
"""
function download_building_data(cfg::SimConfig)
    data_dir = joinpath(@__DIR__, "..", "..", "data")
    mkpath(data_dir)
    buildings_path = joinpath(data_dir, "$(cfg.location_key)_buildings.json")

    if isfile(buildings_path)
        @info "Using cached building data" path=buildings_path
        return buildings_from_file(buildings_path)
    end

    min_lat, max_lat, min_lon, max_lon = get_osm_bounds(cfg)

    @info "Downloading OSM buildings..." location=cfg.location_name bbox=(min_lat, max_lat, min_lon, max_lon)

    buildings = _retry_overpass() do
        buildings_from_download(
            :bbox;
            minlat = min_lat,
            maxlat = max_lat,
            minlon = min_lon,
            maxlon = max_lon,
            download_format = :json,
            save_to_file_location = buildings_path
        )
    end

    @info "Downloaded OSM buildings" count=length(buildings) path=buildings_path
    return buildings
end

# ── Polygon area ─────────────────────────────────────────────────────────────

"""
    polygon_area_m2(nodes) -> Float64

Compute area of a polygon defined by LightOSM `Node` objects using the
Shoelace formula with equirectangular projection to meters.

Projection: at latitude φ, 1° lat ≈ 111,320 m, 1° lon ≈ 111,320·cos(φ) m.
Error < 0.1 % over 10 km at lat 52° (Pobiedziska).
"""
function polygon_area_m2(nodes)
    n = length(nodes)
    n < 3 && return 0.0

    # Mean latitude for equirectangular projection
    mean_lat = sum(nd.location.lat for nd in nodes) / n
    # Meters per degree at this latitude
    m_per_deg_lat = 111_320.0
    m_per_deg_lon = 111_320.0 * cosd(mean_lat)

    # Shoelace formula on projected coordinates
    # A = 0.5 * |Σ(x_i * y_{i+1} - x_{i+1} * y_i)|
    # where x = lon in meters, y = lat in meters
    area = 0.0
    for i in 1:n
        j = mod1(i + 1, n)
        xi = nodes[i].location.lon * m_per_deg_lon
        yi = nodes[i].location.lat * m_per_deg_lat
        xj = nodes[j].location.lon * m_per_deg_lon
        yj = nodes[j].location.lat * m_per_deg_lat
        area += xi * yj - xj * yi
    end
    return abs(area) / 2.0
end

# ── Building classification ──────────────────────────────────────────────────

"""
    classify_building(tags) -> Union{LandUse, Nothing}

Map OSM building/amenity/shop tags to a `LandUse` enum. Returns `nothing` for
buildings that should be skipped (garages, sheds, ruins, etc.).

Classification priority:
1. `amenity=*` → SHOP (service/civic buildings)
2. `shop=*` → SHOP (retail)
3. `leisure=*` → PARK (recreation)
4. `building=*` tag value classification:
   - residential/apartments/house/detached/yes → RESIDENTIAL
   - commercial/retail/office/school/hospital/civic → SHOP
   - industrial/warehouse/factory → WORK
"""
function classify_building(tags::AbstractDict)
    bt = get(tags, "building", "")

    # Skip non-habitable structures
    bt in ("garage", "garages", "shed", "roof", "ruins", "collapsed",
           "construction", "barn", "greenhouse", "hut", "cabin",
           "carport", "parking") && return nothing

    # Priority 1: amenity tag → SHOP (services)
    amenity = get(tags, "amenity", "")
    if !isempty(amenity) && amenity ∉ ("parking", "bench", "waste_basket", "bicycle_parking")
        return SHOP
    end

    # Priority 2: shop tag → SHOP (retail)
    shop = get(tags, "shop", "")
    if !isempty(shop)
        return SHOP
    end

    # Priority 3: leisure tag → PARK
    leisure = get(tags, "leisure", "")
    if leisure in ("park", "garden", "playground", "sports_centre", "pitch")
        return PARK
    end

    # Priority 4: building tag classification
    # Residential
    bt in ("residential", "apartments", "house", "detached",
           "semidetached_house", "terrace", "dormitory", "farm",
           "yes") && return RESIDENTIAL

    # Shop / services (was COMMERCIAL)
    bt in ("commercial", "retail", "office", "school", "hospital",
           "public", "civic", "university", "kindergarten", "hotel",
           "church", "chapel", "train_station", "fire_station",
           "government", "library", "museum", "theatre",
           "sports_centre") && return SHOP

    # Work / industrial (was INDUSTRIAL)
    bt in ("industrial", "warehouse", "factory", "manufacture",
           "hangar", "service") && return WORK

    # Default: if building tag exists but unrecognized, treat as residential
    # (most untagged buildings in Polish towns are residential)
    return isempty(bt) ? nothing : RESIDENTIAL
end

# ── Bin buildings into grid cells ────────────────────────────────────────────

"""
    CellBuildingStats

Accumulated building statistics per grid cell, keyed by LandUse type.
"""
struct CellBuildingStats
    area_by_type::Dict{LandUse, Float64}   # m² of footprint per type
    count_by_type::Dict{LandUse, Int}
end

CellBuildingStats() = CellBuildingStats(
    Dict{LandUse, Float64}(),
    Dict{LandUse, Int}()
)

"""
    compute_cell_building_stats(buildings, grid) -> Matrix{CellBuildingStats}

For each building: compute centroid of its outer polygon, find the grid cell
via `latlon_to_grid`, classify by tags, and accumulate footprint area into
a per-cell stats matrix.
"""
function compute_cell_building_stats(buildings::AbstractDict, grid::ZoneGrid)
    stats = [CellBuildingStats() for _ in 1:grid.rows, _ in 1:grid.cols]

    n_classified = 0
    n_skipped = 0

    for (_, bldg) in buildings
        # Classify building
        lu = classify_building(bldg.tags)
        if lu === nothing
            n_skipped += 1
            continue
        end

        # Use the first outer polygon for centroid and area
        outer = nothing
        for poly in bldg.polygons
            if poly.is_outer
                outer = poly
                break
            end
        end
        outer === nothing && !isempty(bldg.polygons) && (outer = bldg.polygons[1])
        outer === nothing && continue
        nodes = outer.nodes
        isempty(nodes) && continue

        # Centroid: average of vertex coordinates
        clat = sum(nd.location.lat for nd in nodes) / length(nodes)
        clon = sum(nd.location.lon for nd in nodes) / length(nodes)

        # Find grid cell
        rc = latlon_to_grid(grid, clat, clon)
        rc === nothing && continue

        r, c = rc
        area = polygon_area_m2(nodes)

        # Accumulate stats
        cell = stats[r, c]
        cell.area_by_type[lu] = get(cell.area_by_type, lu, 0.0) + area
        cell.count_by_type[lu] = get(cell.count_by_type, lu, 0) + 1

        n_classified += 1
    end

    @info "Building classification" classified=n_classified skipped=n_skipped
    return stats
end

# ── Assign LandMix from building area fractions ─────────────────────────────

"""
    assign_land_use_from_buildings!(grid, stats, cfg)

Set each cell's `land_mix` based on the fractional distribution of building
footprint area by type. This gives genuinely mixed-use cells where multiple
building types coexist (e.g. 60% residential + 30% shop + 10% work).

Cells with no buildings:
- Within 1.5 km of center → VACANT (potential infill)
- Beyond 1.5 km → FARMLAND
"""
function assign_land_use_from_buildings!(grid::ZoneGrid, stats::Matrix{CellBuildingStats}, cfg::SimConfig)
    # Pass 1: assign land mix from building data (cells with buildings get real mix)
    has_buildings = falses(grid.rows, grid.cols)

    for r in 1:grid.rows, c in 1:grid.cols
        cell = stats[r, c]
        parcel = grid.parcels[r, c]

        total_area = sum(values(cell.area_by_type); init=0.0)
        total_count = sum(values(cell.count_by_type); init=0)

        parcel.building_count = total_count
        parcel.building_area_m2 = total_area

        # Count amenity/shop tagged buildings for the new fields
        parcel.shop_count = get(cell.count_by_type, SHOP, 0)
        parcel.amenity_count = parcel.shop_count  # amenities classified as SHOP

        if total_area > 0.0
            # Compute fractional mix from building area distribution
            fracs = Vector{Float64}(undef, 6)
            for i in 1:6
                lu = LandUse(i - 1)
                fracs[i] = get(cell.area_by_type, lu, 0.0) / total_area
            end
            parcel.land_mix = NTuple{6, Float64}(Tuple(fracs))
            has_buildings[r, c] = true
        end
    end

    # Pass 2: classify empty cells using neighborhood context.
    # Empty cells near buildings are urban gaps (streets, gardens, parking) → VACANT.
    # Empty cells far from any buildings are genuine farmland → FARMLAND.
    #
    # Scan a radius of URBAN_CONTEXT_RADIUS cells (~250m at 50m grid) around each
    # empty cell. If any neighbor has buildings, this is an urban gap, not farmland.
    # This eliminates the unrealistic green farmland ring inside built-up areas.
    urban_radius = URBAN_CONTEXT_RADIUS

    for r in 1:grid.rows, c in 1:grid.cols
        has_buildings[r, c] && continue  # already assigned from building data

        # Check if any cell within radius has buildings
        near_urban = false
        for dr in -urban_radius:urban_radius
            near_urban && break
            for dc in -urban_radius:urban_radius
                nr, nc = r + dr, c + dc
                if 1 <= nr <= grid.rows && 1 <= nc <= grid.cols && has_buildings[nr, nc]
                    near_urban = true
                    break
                end
            end
        end

        grid.parcels[r, c].land_mix = near_urban ? pure_mix(VACANT) : pure_mix(FARMLAND)
    end
end

# Radius in grid cells for detecting urban context around empty cells.
# At 50m cell size, 5 cells ≈ 250m — typical urban block spacing.
# Empty cells within this distance of any building are classified as
# VACANT (urban gap) rather than FARMLAND.
const URBAN_CONTEXT_RADIUS = 5

# ── Population and employment estimation ─────────────────────────────────────

"""
    populate_from_buildings!(grid, stats)

Estimate population and jobs per cell from building footprint area.

Assumptions (with sources):
- **Residential**: 1 person per 40 m² of floor area.
  Blended estimate: GUS "Gospodarka Mieszkaniowa" 2022 reports Wielkopolskie
  avg 30.8 m²/person for apartments; single-family homes ~50 m²/person.
  We use the footprint as a proxy for total floor area (conservative: assumes
  ~1 effective floor of living space per footprint m² for mixed housing stock).

- **SHOP (commercial) jobs**: 1 employee per 20 m² of floor area.
  BOMA (Building Owners and Managers Association) office/retail density standard.

- **WORK (industrial) jobs**: 1 employee per 50 m² of floor area.
  HCA (Homes and Communities Agency) Employment Densities Guide, 3rd ed., 2015.
"""
function populate_from_buildings!(grid::ZoneGrid, stats::Matrix{CellBuildingStats})
    total_pop = 0
    total_jobs = 0

    for r in 1:grid.rows, c in 1:grid.cols
        cell = stats[r, c]
        parcel = grid.parcels[r, c]

        # Residential → population
        res_area = get(cell.area_by_type, RESIDENTIAL, 0.0)
        pop = round(Int, res_area / 40.0)
        parcel.population = pop
        total_pop += pop

        # SHOP + WORK → jobs
        shop_area = get(cell.area_by_type, SHOP, 0.0)
        work_area = get(cell.area_by_type, WORK, 0.0)
        jobs = round(Int, shop_area / 20.0) + round(Int, work_area / 50.0)
        parcel.jobs = jobs
        total_jobs += jobs
    end

    @info "Building-derived estimates" population=total_pop jobs=total_jobs
    return (population=total_pop, jobs=total_jobs)
end
