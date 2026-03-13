"""
Download and parse comprehensive geographic features from OpenStreetMap
via the Overpass API. Fetches water bodies, forests, railways, admin
boundaries, schools, train stations, roads, and more in a single query
using `out geom;` for full geometries.

Follows the same 3-stage pattern as `osm_poi_loader.jl`:
1. Build Overpass QL query
2. Download + cache to `data/<location_key>_features.json`
3. Parse JSON into typed MapFeatures struct

The `out geom;` output mode provides full node geometries inline,
avoiding the need for separate node lookups. This gives us polygon
coordinates for ways and relation members directly.
"""

using Downloads
using JSON

# ── Overpass query ───────────────────────────────────────────────────────────

"""
    build_features_query(min_lat, max_lat, min_lon, max_lon) -> String

Construct an Overpass QL query that fetches comprehensive geographic
features for the simulation area. Uses `out geom;` to get full
geometries inline (coordinates embedded in each element).

Categories fetched:
- Places (nodes): city, town, village, hamlet, suburb
- Water (ways+relations): natural=water, waterway=river/stream/canal
- Forests (ways+relations): landuse=forest, natural=wood
- Railways (ways): railway=rail
- Train stations (nodes): railway=station/halt
- Admin boundaries (relations): boundary=administrative, level 6–8
- Major roads (ways): highway=motorway/trunk/primary/secondary with name
- Schools (nodes+ways): amenity=school/kindergarten
- Churches (nodes+ways): amenity=place_of_worship
- Healthcare (nodes+ways): amenity=hospital/clinic/doctors
- Industrial zones (ways): landuse=industrial
- Cemeteries (ways): landuse=cemetery
- Bus stops (nodes): highway=bus_stop
- Sports facilities (nodes+ways): leisure=sports_centre/stadium/pitch
- Supermarkets (nodes+ways): shop=supermarket
- Named parks (ways+relations): leisure=park with name
- Pedestrian zones (ways): highway=pedestrian
- Town squares (ways): place=square
- Playgrounds (ways): leisure=playground
"""
function build_features_query(min_lat::Float64, max_lat::Float64,
                               min_lon::Float64, max_lon::Float64)
    bbox = "$(min_lat),$(min_lon),$(max_lat),$(max_lon)"

    return """
    [out:json][timeout:90];
    (
      node["place"~"^(city|town|village|hamlet|suburb)\$"]($(bbox));

      way["natural"="water"]($(bbox));
      relation["natural"="water"]($(bbox));
      way["waterway"~"^(river|stream|canal)\$"]($(bbox));

      way["landuse"="forest"]($(bbox));
      way["natural"="wood"]($(bbox));
      relation["landuse"="forest"]($(bbox));
      relation["natural"="wood"]($(bbox));

      way["railway"="rail"]($(bbox));
      node["railway"~"^(station|halt)\$"]($(bbox));

      relation["boundary"="administrative"]["admin_level"~"^(6|7|8)\$"]($(bbox));

      way["highway"~"^(motorway|trunk|primary|secondary)\$"]["name"]($(bbox));

      node["amenity"="school"]($(bbox));
      way["amenity"="school"]($(bbox));
      node["amenity"="kindergarten"]($(bbox));
      way["amenity"="kindergarten"]($(bbox));

      node["amenity"="place_of_worship"]($(bbox));
      way["amenity"="place_of_worship"]($(bbox));

      node["amenity"~"^(hospital|clinic|doctors)\$"]($(bbox));
      way["amenity"~"^(hospital|clinic|doctors)\$"]($(bbox));

      way["landuse"="industrial"]($(bbox));

      way["landuse"="cemetery"]($(bbox));

      node["highway"="bus_stop"]($(bbox));

      node["leisure"~"^(sports_centre|stadium)\$"]($(bbox));
      way["leisure"~"^(sports_centre|stadium|pitch)\$"]($(bbox));

      node["shop"="supermarket"]($(bbox));
      way["shop"="supermarket"]($(bbox));

      way["leisure"="park"]["name"]($(bbox));
      relation["leisure"="park"]["name"]($(bbox));

      way["highway"="pedestrian"]($(bbox));
      way["place"="square"]($(bbox));
      way["leisure"="playground"]($(bbox));
    );
    out geom;
    """
end

# ── Download / cache ─────────────────────────────────────────────────────────

"""
    download_map_features(cfg::SimConfig) -> MapFeatures

Download geographic features from Overpass API, cache to
`data/<location_key>_features.json`. On subsequent runs, loads from cache.

Returns a MapFeatures struct with all parsed places, polygons, lines,
and point features.
"""
function download_map_features(cfg::SimConfig)
    data_dir = joinpath(@__DIR__, "..", "..", "data")
    mkpath(data_dir)
    features_path = joinpath(data_dir, "$(cfg.location_key)_features.json")

    if isfile(features_path)
        @info "Using cached map features" path=features_path
        return parse_features_response(features_path)
    end

    min_lat, max_lat, min_lon, max_lon = get_osm_bounds(cfg)
    query = build_features_query(min_lat, max_lat, min_lon, max_lon)

    @info "Downloading map features from Overpass API..."

    encoded_query = _urlencode(query)
    url = "https://overpass-api.de/api/interpreter?data=" * encoded_query

    _retry_overpass() do
        Downloads.download(url, features_path; timeout=180)
    end

    @info "Map features downloaded" path=features_path
    return parse_features_response(features_path)
end

# ── Parse Overpass JSON ──────────────────────────────────────────────────────

"""
    parse_features_response(path) -> MapFeatures

Parse the Overpass API JSON response (with `out geom;` format) into a
MapFeatures struct.

`out geom;` format:
- Nodes: `el["lat"]`, `el["lon"]` — coordinates directly on element
- Ways: `el["geometry"]` → array of `{"lat":..., "lon":...}` vertex coords
- Relations: `el["members"]` → array of member objects, each with:
  - `"type"`: "way" or "node"
  - `"role"`: "outer", "inner", etc.
  - `"geometry"`: array of vertex coords (for ways)
"""
function parse_features_response(path::String)
    data = JSON.parsefile(path)
    elements = get(data, "elements", [])

    places = PlaceLabel[]
    polygons = GeoPolygon[]
    lines = GeoLine[]
    points = PointFeature[]

    for el in elements
        el_type = get(el, "type", "")
        tags = get(el, "tags", Dict{String,Any}())

        if el_type == "node"
            _parse_node_feature!(places, points, el, tags)
        elseif el_type == "way"
            _parse_way_feature!(polygons, lines, points, el, tags)
        elseif el_type == "relation"
            _parse_relation_feature!(polygons, lines, el, tags)
        end
    end

    @info "Parsed map features" places=length(places) polygons=length(polygons) lines=length(lines) points=length(points)
    return MapFeatures(places, polygons, lines, points)
end

# ── Node parsing ─────────────────────────────────────────────────────────────

"""Parse a node element into PlaceLabel or PointFeature."""
function _parse_node_feature!(places, points, el, tags)
    lat = get(el, "lat", 0.0)
    lon = get(el, "lon", 0.0)
    (lat == 0.0 && lon == 0.0) && return
    name = get(tags, "name", "")

    # Place labels (city/town/village/hamlet/suburb)
    place = get(tags, "place", "")
    if place in ("city", "town", "village", "hamlet", "suburb")
        push!(places, PlaceLabel(lat, lon, name, Symbol(place)))
        return
    end

    # Train stations
    railway = get(tags, "railway", "")
    if railway in ("station", "halt")
        push!(points, PointFeature(lat, lon, name, :train_station))
        return
    end

    # Schools and kindergartens
    amenity = get(tags, "amenity", "")
    if amenity == "school"
        push!(points, PointFeature(lat, lon, name, :school))
        return
    elseif amenity == "kindergarten"
        push!(points, PointFeature(lat, lon, name, :kindergarten))
        return
    elseif amenity == "place_of_worship"
        push!(points, PointFeature(lat, lon, name, :church))
        return
    elseif amenity in ("hospital", "clinic", "doctors")
        push!(points, PointFeature(lat, lon, name, :hospital))
        return
    end

    # Bus stops (stored for validation, not rendered)
    highway = get(tags, "highway", "")
    if highway == "bus_stop"
        push!(points, PointFeature(lat, lon, name, :bus_stop))
        return
    end

    # Sports facilities
    leisure = get(tags, "leisure", "")
    if leisure in ("sports_centre", "stadium")
        push!(points, PointFeature(lat, lon, name, :sports))
        return
    end

    # Supermarkets
    shop = get(tags, "shop", "")
    if shop == "supermarket"
        push!(points, PointFeature(lat, lon, name, :supermarket))
        return
    end
end

# ── Way parsing ──────────────────────────────────────────────────────────────

"""
    _extract_way_coords(el) -> (lats, lons)

Extract coordinate arrays from a way element's `geometry` field.
Returns empty arrays if geometry is missing or malformed.
"""
function _extract_way_coords(el)
    geom = get(el, "geometry", nothing)
    (geom === nothing || isempty(geom)) && return (Float64[], Float64[])

    lats = Float64[]
    lons = Float64[]
    sizehint!(lats, length(geom))
    sizehint!(lons, length(geom))

    for vertex in geom
        lat = get(vertex, "lat", nothing)
        lon = get(vertex, "lon", nothing)
        (lat === nothing || lon === nothing) && continue
        push!(lats, Float64(lat))
        push!(lons, Float64(lon))
    end

    return (lats, lons)
end

"""
    _way_centroid(lats, lons) -> (lat, lon)

Compute the centroid of a way's coordinates. Simple arithmetic mean —
sufficient for the small areas we deal with (equirectangular is fine at 52°N).
"""
function _way_centroid(lats::Vector{Float64}, lons::Vector{Float64})
    isempty(lats) && return (0.0, 0.0)
    return (sum(lats) / length(lats), sum(lons) / length(lons))
end

"""
    _validate_polygon!(lats, lons) -> Bool

Validate and fix polygon coordinates:
- Deduplicate consecutive identical vertices
- Close unclosed polygons (first ≠ last vertex)
- Return false if polygon has < 3 unique vertices (degenerate)
"""
function _validate_polygon!(lats::Vector{Float64}, lons::Vector{Float64})
    # Deduplicate consecutive identical vertices
    i = 2
    while i <= length(lats)
        if lats[i] == lats[i-1] && lons[i] == lons[i-1]
            deleteat!(lats, i)
            deleteat!(lons, i)
        else
            i += 1
        end
    end

    length(lats) < 3 && return false

    # Close unclosed polygon (first ≠ last vertex)
    if lats[1] != lats[end] || lons[1] != lons[end]
        push!(lats, lats[1])
        push!(lons, lons[1])
    end

    return true
end

"""Parse a way element into GeoPolygon, GeoLine, or PointFeature."""
function _parse_way_feature!(polygons, lines, points, el, tags)
    lats, lons = _extract_way_coords(el)
    isempty(lats) && return
    name = get(tags, "name", "")

    # Water polygon (natural=water)
    natural = get(tags, "natural", "")
    if natural == "water"
        _validate_polygon!(lats, lons) || return
        push!(polygons, GeoPolygon(lats, lons, :water, name))
        return
    end

    # Forest polygon (landuse=forest or natural=wood)
    landuse = get(tags, "landuse", "")
    if landuse == "forest" || natural == "wood"
        _validate_polygon!(lats, lons) || return
        push!(polygons, GeoPolygon(lats, lons, :forest, name))
        return
    end

    # Industrial zone polygon
    if landuse == "industrial"
        _validate_polygon!(lats, lons) || return
        push!(polygons, GeoPolygon(lats, lons, :industrial, name))
        return
    end

    # Cemetery polygon
    if landuse == "cemetery"
        _validate_polygon!(lats, lons) || return
        push!(polygons, GeoPolygon(lats, lons, :cemetery, name))
        return
    end

    # Waterway line (river/stream/canal)
    waterway = get(tags, "waterway", "")
    if waterway in ("river", "stream", "canal")
        push!(lines, GeoLine(lats, lons, :waterway, name))
        return
    end

    # Railway line
    railway = get(tags, "railway", "")
    if railway == "rail"
        push!(lines, GeoLine(lats, lons, :railway, name))
        return
    end

    # Named road (for labels only, not full road network)
    highway = get(tags, "highway", "")
    if highway in ("motorway", "trunk", "primary", "secondary") && !isempty(name)
        push!(lines, GeoLine(lats, lons, :road, name))
        return
    end

    # Pedestrian zones
    if highway == "pedestrian"
        push!(lines, GeoLine(lats, lons, :pedestrian, name))
        return
    end

    # Area amenities (school, kindergarten, church, hospital as ways)
    amenity = get(tags, "amenity", "")
    if amenity in ("school", "kindergarten", "place_of_worship", "hospital", "clinic", "doctors")
        clat, clon = _way_centroid(lats, lons)
        (clat == 0.0 && clon == 0.0) && return
        ftype = if amenity == "school"
            :school
        elseif amenity == "kindergarten"
            :kindergarten
        elseif amenity == "place_of_worship"
            :church
        else
            :hospital
        end
        push!(points, PointFeature(clat, clon, name, ftype))
        return
    end

    # Sports facilities as ways → centroid PointFeature or polygon
    leisure = get(tags, "leisure", "")
    if leisure in ("sports_centre", "stadium", "pitch")
        clat, clon = _way_centroid(lats, lons)
        (clat == 0.0 && clon == 0.0) && return
        push!(points, PointFeature(clat, clon, name, :sports))
        return
    end

    # Named parks → polygon with boundaries
    if leisure == "park" && !isempty(name)
        _validate_polygon!(lats, lons) || return
        push!(polygons, GeoPolygon(lats, lons, :park, name))
        return
    end

    # Playgrounds → polygon (stored subtly)
    if leisure == "playground"
        _validate_polygon!(lats, lons) || return
        push!(polygons, GeoPolygon(lats, lons, :playground, name))
        return
    end

    # Supermarkets as ways → centroid PointFeature
    shop = get(tags, "shop", "")
    if shop == "supermarket"
        clat, clon = _way_centroid(lats, lons)
        (clat == 0.0 && clon == 0.0) && return
        push!(points, PointFeature(clat, clon, name, :supermarket))
        return
    end

    # Town squares → polygon
    place = get(tags, "place", "")
    if place == "square"
        _validate_polygon!(lats, lons) || return
        push!(polygons, GeoPolygon(lats, lons, :square, name))
        return
    end
end

# ── Relation parsing ─────────────────────────────────────────────────────────

"""Parse a relation element into GeoPolygon or GeoLine."""
function _parse_relation_feature!(polygons, lines, el, tags)
    members = get(el, "members", [])
    isempty(members) && return
    name = get(tags, "name", "")

    # Determine feature type from tags
    natural = get(tags, "natural", "")
    landuse = get(tags, "landuse", "")
    boundary = get(tags, "boundary", "")

    # Water or forest relation → extract outer members as polygons
    if natural == "water" || landuse == "forest" || natural == "wood"
        ftype = natural == "water" ? :water : :forest
        for member in members
            role = get(member, "role", "")
            (role == "outer" || role == "") || continue
            geom = get(member, "geometry", nothing)
            (geom === nothing || isempty(geom)) && continue

            lats = Float64[Float64(get(v, "lat", 0.0)) for v in geom]
            lons = Float64[Float64(get(v, "lon", 0.0)) for v in geom]
            _validate_polygon!(lats, lons) || continue

            push!(polygons, GeoPolygon(lats, lons, ftype, name))
        end
        return
    end

    # Admin boundary → extract outer members as lines
    if boundary == "administrative"
        for member in members
            role = get(member, "role", "")
            (role == "outer" || role == "") || continue
            geom = get(member, "geometry", nothing)
            (geom === nothing || isempty(geom)) && continue

            lats = Float64[Float64(get(v, "lat", 0.0)) for v in geom]
            lons = Float64[Float64(get(v, "lon", 0.0)) for v in geom]
            length(lats) >= 2 || continue

            push!(lines, GeoLine(lats, lons, :admin_boundary, name))
        end
        return
    end

    # Named park relations → extract outer members as polygons
    leisure = get(tags, "leisure", "")
    if leisure == "park" && !isempty(name)
        for member in members
            role = get(member, "role", "")
            (role == "outer" || role == "") || continue
            geom = get(member, "geometry", nothing)
            (geom === nothing || isempty(geom)) && continue

            lats = Float64[Float64(get(v, "lat", 0.0)) for v in geom]
            lons = Float64[Float64(get(v, "lon", 0.0)) for v in geom]
            _validate_polygon!(lats, lons) || continue

            push!(polygons, GeoPolygon(lats, lons, :park, name))
        end
        return
    end
end
