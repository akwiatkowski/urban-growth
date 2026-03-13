"""
Geographic map features parsed from OpenStreetMap via Overpass API.
Used for rich map rendering (water, forests, railways, admin boundaries)
and simulation enrichment (schools, train stations, hospitals).

These types are intentionally decoupled from the LandMix grid system —
they represent geographic vector data for rendering and distance queries,
not cell-level land use fractions.
"""

# ── Place labels ─────────────────────────────────────────────────────────────

"""
    PlaceLabel

A named settlement from OSM `place` tags. Rendered as text labels on maps
with size proportional to settlement importance.

Place hierarchy (OSM wiki):
- :city — major urban center (population > 100k)
- :town — smaller urban area (population ~10k–100k)
- :village — rural center (population ~500–10k)
- :hamlet — very small settlement (population < 500)
- :suburb — named district of a town/city
"""
struct PlaceLabel
    lat::Float64
    lon::Float64
    name::String
    place_type::Symbol  # :city / :town / :village / :hamlet / :suburb
end

# ── Geographic polygons ──────────────────────────────────────────────────────

"""
    GeoPolygon

A closed polygon feature from OSM (ways or relation outer members).
Coordinate arrays define the polygon boundary in lat/lon.

Feature types:
- :water — lakes, ponds, reservoirs (natural=water)
- :forest — forests and woodlands (landuse=forest, natural=wood)
- :industrial — industrial zones (landuse=industrial)
- :cemetery — cemeteries (landuse=cemetery, build constraint)
"""
struct GeoPolygon
    lats::Vector{Float64}
    lons::Vector{Float64}
    feature_type::Symbol  # :water / :forest / :industrial / :cemetery
    name::String          # from OSM name tag, "" if absent
end

# ── Geographic lines ─────────────────────────────────────────────────────────

"""
    GeoLine

A linear feature from OSM ways (or relation outer members for boundaries).

Feature types:
- :railway — rail lines (railway=rail)
- :waterway — rivers, streams, canals (waterway=river/stream/canal)
- :admin_boundary — administrative borders (boundary=administrative, admin_level 6–8)
- :road — major named roads for label rendering (highway=motorway/trunk/primary/secondary)
"""
struct GeoLine
    lats::Vector{Float64}
    lons::Vector{Float64}
    feature_type::Symbol  # :railway / :waterway / :admin_boundary / :road
    name::String
end

# ── Point features ───────────────────────────────────────────────────────────

"""
    PointFeature

A point-of-interest from OSM nodes (or way centroids for area features).

Feature types:
- :train_station — railway station or halt (rendered + used for inter-city transport)
- :school — primary/secondary schools (amenity=school)
- :kindergarten — kindergartens (amenity=kindergarten)
- :church — places of worship (amenity=place_of_worship)
- :hospital — hospitals, clinics, doctors (amenity=hospital/clinic/doctors)
- :bus_stop — existing bus stops from OSM (stored, not rendered — for validation)
"""
struct PointFeature
    lat::Float64
    lon::Float64
    name::String
    feature_type::Symbol  # :train_station / :school / :kindergarten / :church / :hospital / :bus_stop
end

# ── Aggregate container ──────────────────────────────────────────────────────

"""
    MapFeatures

Container for all geographic features parsed from a single Overpass query.
Stored as a model property and passed to rendering functions.

Usage:
    features = download_map_features(cfg)
    draw_geo_features!(ax, features; layer=:background)
"""
struct MapFeatures
    places::Vector{PlaceLabel}
    polygons::Vector{GeoPolygon}
    lines::Vector{GeoLine}
    points::Vector{PointFeature}
end

"""Empty MapFeatures constructor — used as default before data is loaded."""
MapFeatures() = MapFeatures(PlaceLabel[], GeoPolygon[], GeoLine[], PointFeature[])
