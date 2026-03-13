"""
Download and parse points of interest (POIs) from OpenStreetMap via the
Overpass API. Captures amenities, shops, parks, forests, and water bodies
that enrich the LandMix grid with real-world land use data beyond buildings.

Data sources:
- Amenities (node): restaurants, schools, pharmacies, etc.
- Shops (node): supermarkets, bakeries, etc.
- Leisure (way): parks, gardens, playgrounds
- Landuse (way): forests, recreation grounds, meadows
- Natural (way): woods, water bodies
"""

using Downloads
using JSON

"""
    _urlencode(s) -> String

Percent-encode a string for use in application/x-www-form-urlencoded POST bodies.
Encodes all characters except unreserved ones (RFC 3986: A-Z a-z 0-9 - _ . ~).
"""
function _urlencode(s::AbstractString)
    io = IOBuffer()
    for c in s
        if c in 'A':'Z' || c in 'a':'z' || c in '0':'9' || c in ('-', '_', '.', '~')
            write(io, c)
        elseif c == ' '
            write(io, '+')
        else
            for byte in codeunits(string(c))
                write(io, '%', uppercase(string(byte; base=16, pad=2)))
            end
        end
    end
    return String(take!(io))
end

# ── POI type ─────────────────────────────────────────────────────────────────

"""
    POI

A point of interest from OSM. For ways (polygons), lat/lon is the centroid.
"""
struct POI
    lat::Float64
    lon::Float64
    category::Symbol          # :amenity, :shop, :leisure, :park, :natural
    subcategory::String       # tag value ("restaurant", "supermarket", "forest")
    area_m2::Float64          # estimated area for ways; 0.0 for nodes
end

# ── Overpass query ───────────────────────────────────────────────────────────

"""
    build_overpass_query(min_lat, max_lat, min_lon, max_lon) -> String

Construct an Overpass QL query that fetches:
- Nodes with amenity=* or shop=* tags
- Ways with leisure, landuse, or natural tags relevant to land use
"""
function build_overpass_query(min_lat::Float64, max_lat::Float64,
                              min_lon::Float64, max_lon::Float64)
    bbox = "$(min_lat),$(min_lon),$(max_lat),$(max_lon)"

    # Overpass QL: fetch nodes (point POIs) and ways (area features)
    # out center; gives us the centroid for ways instead of full geometry
    return """
    [out:json][timeout:60];
    (
      node["amenity"]($(bbox));
      node["shop"]($(bbox));
      way["leisure"~"^(park|garden|playground|pitch|sports_centre)\$"]($(bbox));
      way["landuse"~"^(forest|recreation_ground|meadow|orchard|vineyard)\$"]($(bbox));
      way["natural"~"^(wood|water|wetland|scrub)\$"]($(bbox));
      way["amenity"]($(bbox));
      way["shop"]($(bbox));
    );
    out center;
    """
end

# ── Download / cache ─────────────────────────────────────────────────────────

"""
    download_poi_data(cfg::SimConfig) -> Vector{POI}

Download POIs from Overpass API, cache to `data/<location_key>_pois.json`.
On subsequent runs, loads from cache.
"""
function download_poi_data(cfg::SimConfig)
    data_dir = joinpath(@__DIR__, "..", "..", "data")
    mkpath(data_dir)
    poi_path = joinpath(data_dir, "$(cfg.location_key)_pois.json")

    if isfile(poi_path)
        @info "Using cached POI data" path=poi_path
        return parse_overpass_response(poi_path)
    end

    min_lat, max_lat, min_lon, max_lon = get_osm_bounds(cfg)
    query = build_overpass_query(min_lat, max_lat, min_lon, max_lon)

    @info "Downloading POIs from Overpass API..."

    # Overpass API endpoint (public, rate-limited)
    # Use GET with query as URL parameter (simpler than POST with body)
    encoded_query = _urlencode(query)
    url = "https://overpass-api.de/api/interpreter?data=" * encoded_query

    _retry_overpass() do
        Downloads.download(url, poi_path; timeout=120)
    end

    @info "POI data downloaded" path=poi_path
    return parse_overpass_response(poi_path)
end

# ── Parse Overpass JSON ──────────────────────────────────────────────────────

"""
    parse_overpass_response(path) -> Vector{POI}

Parse the Overpass API JSON response into a vector of POI structs.

For nodes: lat/lon come directly from the element.
For ways: lat/lon come from the `center` field (requested via `out center`).
"""
function parse_overpass_response(path::String)
    data = JSON.parsefile(path)
    elements = get(data, "elements", [])

    pois = POI[]
    sizehint!(pois, length(elements))

    for el in elements
        el_type = get(el, "type", "")
        tags = get(el, "tags", Dict{String,Any}())

        # Extract coordinates
        lat, lon = if el_type == "node"
            get(el, "lat", 0.0), get(el, "lon", 0.0)
        elseif el_type == "way"
            center = get(el, "center", nothing)
            if center !== nothing
                get(center, "lat", 0.0), get(center, "lon", 0.0)
            else
                continue  # skip ways without center
            end
        else
            continue
        end

        # Skip elements with invalid coordinates
        (lat == 0.0 && lon == 0.0) && continue

        # Classify into category + subcategory
        category, subcategory = classify_poi(tags)
        category === nothing && continue

        # Estimate area for ways (rough: use bounding box if available, else default)
        # For nodes, area is 0 (point feature)
        area = el_type == "way" ? estimate_way_area(el) : 0.0

        push!(pois, POI(lat, lon, category, subcategory, area))
    end

    @info "Parsed POIs" total=length(pois) amenities=count(p -> p.category == :amenity, pois) shops=count(p -> p.category == :shop, pois) parks=count(p -> p.category in (:leisure, :park, :natural), pois)
    return pois
end

"""
    classify_poi(tags) -> (category::Symbol, subcategory::String) or (nothing, "")

Map OSM tags to a POI category. Priority order:
1. shop=* → :shop
2. amenity=* → :amenity (skip non-interesting: parking, bench, etc.)
3. leisure=* → :leisure
4. landuse=forest/meadow/recreation_ground → :park
5. natural=wood/water/wetland → :natural
"""
function classify_poi(tags::AbstractDict)
    # Shop tag
    shop = get(tags, "shop", "")
    if !isempty(shop)
        return (:shop, shop)
    end

    # Amenity tag (filter out uninteresting street furniture)
    amenity = get(tags, "amenity", "")
    if !isempty(amenity)
        # Skip non-meaningful amenities for land use purposes
        amenity in ("parking", "bench", "waste_basket", "bicycle_parking",
                     "post_box", "telephone", "drinking_water", "fountain",
                     "vending_machine", "recycling", "toilets") && return (nothing, "")
        return (:amenity, amenity)
    end

    # Leisure tag → parks/recreation
    leisure = get(tags, "leisure", "")
    if leisure in ("park", "garden", "playground", "pitch", "sports_centre")
        return (:leisure, leisure)
    end

    # Landuse tag → green areas
    landuse = get(tags, "landuse", "")
    if landuse in ("forest", "recreation_ground", "meadow", "orchard", "vineyard")
        return (:park, landuse)
    end

    # Natural tag → woods/water
    natural = get(tags, "natural", "")
    if natural in ("wood", "water", "wetland", "scrub")
        return (:natural, natural)
    end

    return (nothing, "")
end

"""
    estimate_way_area(element) -> Float64

Rough area estimate for a way element. Uses the `bounds` field if present,
otherwise returns a default area based on typical feature sizes.

Default areas (m²):
- Park/garden: 5,000 (small urban park, ~70m × 70m)
- Forest/wood: 20,000 (200m × 100m patch)
- Water: 10,000
- Other: 2,000
"""
function estimate_way_area(el::AbstractDict)
    bounds = get(el, "bounds", nothing)
    if bounds !== nothing
        min_lat = get(bounds, "minlat", 0.0)
        max_lat = get(bounds, "maxlat", 0.0)
        min_lon = get(bounds, "minlon", 0.0)
        max_lon = get(bounds, "maxlon", 0.0)

        if min_lat > 0.0 && max_lat > 0.0
            # Equirectangular projection
            mean_lat = (min_lat + max_lat) / 2.0
            h = (max_lat - min_lat) * 111_320.0
            w = (max_lon - min_lon) * 111_320.0 * cosd(mean_lat)
            # Rectangular bounding box × 0.7 (typical fill factor for irregular polygons)
            return abs(h * w) * 0.7
        end
    end

    # Fallback: guess from tags
    tags = get(el, "tags", Dict{String,Any}())
    landuse = get(tags, "landuse", "")
    natural = get(tags, "natural", "")

    if landuse == "forest" || natural == "wood"
        return 20_000.0
    elseif natural == "water"
        return 10_000.0
    elseif get(tags, "leisure", "") in ("park", "garden")
        return 5_000.0
    else
        return 2_000.0
    end
end

# ── Integrate POIs into zone grid ────────────────────────────────────────────

"""
    integrate_pois_into_grid!(grid::ZoneGrid, pois::Vector{POI})

Bin POIs into grid cells and adjust LandMix fractions:
- Parks/forests/water (:leisure, :park, :natural) → boost PARK fraction
- Shops/amenities (:shop, :amenity) → boost SHOP fraction

The boost is proportional to POI density and area relative to cell area.
Cell area at 50m = 2,500 m². Fractions are renormalized after boosting.

Also updates `amenity_count` and `shop_count` on affected parcels.
"""
function integrate_pois_into_grid!(grid::ZoneGrid, pois::Vector{POI})
    cell_area_m2 = grid.cell_size_m^2  # 50m × 50m = 2,500 m²

    # Accumulate POI influence per cell
    # Each cell gets: park_area boost (m²) and shop_count boost
    park_boost = zeros(Float64, grid.rows, grid.cols)
    shop_boost = zeros(Int, grid.rows, grid.cols)
    amenity_boost = zeros(Int, grid.rows, grid.cols)

    n_binned = 0
    for poi in pois
        rc = latlon_to_grid(grid, poi.lat, poi.lon)
        rc === nothing && continue
        r, c = rc

        if poi.category in (:leisure, :park, :natural)
            # Green space: boost proportional to area
            # For nodes (area=0), use a small default (100 m² footprint)
            area = poi.area_m2 > 0.0 ? poi.area_m2 : 100.0
            park_boost[r, c] += area
        elseif poi.category == :shop
            shop_boost[r, c] += 1
        elseif poi.category == :amenity
            amenity_boost[r, c] += 1
            # Amenities like restaurants, cafes also boost SHOP slightly
            shop_boost[r, c] += 1
        end

        n_binned += 1
    end

    # Apply boosts to LandMix
    n_modified = 0
    for r in 1:grid.rows, c in 1:grid.cols
        parcel = grid.parcels[r, c]
        park_area = park_boost[r, c]
        n_shops = shop_boost[r, c]
        n_amenities = amenity_boost[r, c]

        # Update counts
        parcel.amenity_count += n_amenities
        parcel.shop_count += n_shops

        # Compute fraction boosts
        # Park boost: capped at 0.5 (a cell can't become more than 50% park from POIs alone)
        park_frac_boost = clamp(park_area / cell_area_m2, 0.0, 0.5)

        # Shop boost: each shop/amenity contributes ~5% SHOP fraction, capped at 0.3
        shop_frac_boost = clamp(n_shops * 0.05, 0.0, 0.3)

        (park_frac_boost < 0.01 && shop_frac_boost < 0.01) && continue

        # Modify the LandMix: add boost fractions and renormalize
        old_mix = parcel.land_mix
        new_fracs = collect(Float64, old_mix)

        # Add boosts to the relevant indices
        new_fracs[Int(PARK) + 1] += park_frac_boost
        new_fracs[Int(SHOP) + 1] += shop_frac_boost

        # Renormalize to sum to 1.0
        total = sum(new_fracs)
        if total > 0.0
            new_fracs ./= total
        end

        parcel.land_mix = NTuple{6, Float64}(Tuple(new_fracs))
        n_modified += 1
    end

    @info "POI grid integration" pois_binned=n_binned cells_modified=n_modified
end
