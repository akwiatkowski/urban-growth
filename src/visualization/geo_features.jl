"""
Three-layer rendering of geographic map features (water, forests, railways,
train stations, schools, place names, etc.) from MapFeatures data.

Layers are drawn at different z-positions in the map stack:

1. `:background` — filled polygons (forests, water) behind the land overlay
2. `:midground` — lines + point symbols (railways, waterways, stations, schools)
   after basemap but before agents
3. `:foreground` — place name labels on top of everything

Each layer is drawn once (static features) — no Observables needed.

Usage:
    draw_geo_features!(ax, features; layer=:background)
    draw_geo_features!(ax, features; layer=:midground)
    draw_geo_features!(ax, features; layer=:foreground)
"""

using UrbanGrowth: MapFeatures, GeoPolygon, GeoLine, PointFeature, PlaceLabel

# ── Colors for geographic features ───────────────────────────────────────────

# Forest: semi-transparent green (lets underlying basemap show through)
const FOREST_COLOR = RGBAf(0.1, 0.5, 0.2, 0.5)

# Water: semi-transparent blue
const WATER_COLOR = RGBAf(0.2, 0.4, 0.85, 0.4)

# Industrial: muted gray-brown
const INDUSTRIAL_COLOR = RGBAf(0.5, 0.4, 0.35, 0.3)

# Cemetery: muted dark green
const CEMETERY_COLOR = RGBAf(0.3, 0.4, 0.3, 0.3)

# ── Main dispatch function ───────────────────────────────────────────────────

"""
    draw_geo_features!(ax, features::MapFeatures; layer::Symbol)

Draw geographic features on the given axis at the specified layer.

Layers:
- `:background` — filled polygons (forest, water, industrial, cemetery)
- `:midground` — lines (railway, waterway, admin) + point markers (stations, schools, churches)
- `:foreground` — place name labels + road name labels
- `:all` — draw all layers in order (convenience for static export maps)
"""
function draw_geo_features!(ax, features::MapFeatures; layer::Symbol=:all)
    if layer == :all
        _draw_background!(ax, features)
        _draw_midground!(ax, features)
        _draw_foreground!(ax, features)
    elseif layer == :background
        _draw_background!(ax, features)
    elseif layer == :midground
        _draw_midground!(ax, features)
    elseif layer == :foreground
        _draw_foreground!(ax, features)
    else
        @warn "Unknown geo feature layer" layer
    end
end

# ── Background: filled polygons ──────────────────────────────────────────────

function _draw_background!(ax, features::MapFeatures)
    for poly in features.polygons
        length(poly.lons) >= 3 || continue

        color = if poly.feature_type == :forest
            FOREST_COLOR
        elseif poly.feature_type == :water
            WATER_COLOR
        elseif poly.feature_type == :industrial
            INDUSTRIAL_COLOR
        elseif poly.feature_type == :cemetery
            CEMETERY_COLOR
        else
            continue
        end

        # Convert to Point2f for Makie's poly!
        # poly! expects Vector{Point2f} for a single polygon
        # try-catch: some OSM polygons are self-intersecting or degenerate,
        # causing CairoMakie's triangulation to fail
        pts = [Point2f(poly.lons[i], poly.lats[i]) for i in eachindex(poly.lons)]
        try
            poly!(ax, pts; color=color, strokewidth=0)
        catch
            # Skip malformed polygons silently
        end
    end
end

# ── Midground: lines + point markers ────────────────────────────────────────

function _draw_midground!(ax, features::MapFeatures)
    # Railway lines: dark gray dashed
    for line in features.lines
        line.feature_type == :railway || continue
        length(line.lons) >= 2 || continue
        lines!(ax, line.lons, line.lats;
            color=RGBAf(0.3, 0.3, 0.3, 0.8), linewidth=1.5, linestyle=:dash)
    end

    # Waterway lines: blue
    for line in features.lines
        line.feature_type == :waterway || continue
        length(line.lons) >= 2 || continue
        lines!(ax, line.lons, line.lats;
            color=RGBAf(0.2, 0.4, 0.85, 0.7), linewidth=1.5)
    end

    # Admin boundary lines: red dotted, subtle
    for line in features.lines
        line.feature_type == :admin_boundary || continue
        length(line.lons) >= 2 || continue
        lines!(ax, line.lons, line.lats;
            color=RGBAf(0.8, 0.2, 0.2, 0.4), linewidth=1.0, linestyle=:dot)
    end

    # Train stations: red squares + name labels
    stations = [p for p in features.points if p.feature_type == :train_station]
    if !isempty(stations)
        slons = [s.lon for s in stations]
        slats = [s.lat for s in stations]
        scatter!(ax, slons, slats;
            color=:red, markersize=8, marker=:rect,
            strokecolor=:darkred, strokewidth=1)
        for s in stations
            isempty(s.name) && continue
            text!(ax, s.lon, s.lat; text=s.name,
                fontsize=8, color=:darkred,
                offset=(6, 3), align=(:left, :bottom))
        end
    end

    # Schools: yellow diamonds + name labels (small)
    schools = [p for p in features.points if p.feature_type in (:school, :kindergarten)]
    if !isempty(schools)
        slons = [s.lon for s in schools]
        slats = [s.lat for s in schools]
        scatter!(ax, slons, slats;
            color=:gold, markersize=7, marker=:diamond,
            strokecolor=:darkgoldenrod, strokewidth=1)
        for s in schools
            isempty(s.name) && continue
            text!(ax, s.lon, s.lat; text=s.name,
                fontsize=6, color=:saddlebrown,
                offset=(5, 2), align=(:left, :bottom))
        end
    end

    # Churches: gray cross markers
    churches = [p for p in features.points if p.feature_type == :church]
    if !isempty(churches)
        clons = [c.lon for c in churches]
        clats = [c.lat for c in churches]
        scatter!(ax, clons, clats;
            color=:gray60, markersize=6, marker=:cross,
            strokecolor=:gray40, strokewidth=1)
    end

    # Hospitals: white circle with red stroke
    hospitals = [p for p in features.points if p.feature_type == :hospital]
    if !isempty(hospitals)
        hlons = [h.lon for h in hospitals]
        hlats = [h.lat for h in hospitals]
        scatter!(ax, hlons, hlats;
            color=:white, markersize=7, marker=:circle,
            strokecolor=:red, strokewidth=1.5)
    end
end

# ── Foreground: place name + road name labels ────────────────────────────────

function _draw_foreground!(ax, features::MapFeatures)
    # Place name labels — size by settlement hierarchy
    for place in features.places
        isempty(place.name) && continue

        fontsize, color = if place.place_type == :city
            (16, :black)
        elseif place.place_type == :town
            (14, :black)
        elseif place.place_type == :village
            (11, RGBAf(0.1, 0.1, 0.1, 0.9))
        elseif place.place_type == :hamlet
            (9, RGBAf(0.3, 0.3, 0.3, 0.8))
        else  # suburb
            (9, RGBAf(0.2, 0.2, 0.2, 0.7))
        end

        # White outline effect: draw text twice, white behind then colored on top
        text!(ax, place.lon, place.lat; text=place.name,
            fontsize=fontsize, color=RGBAf(1, 1, 1, 0.8),
            align=(:center, :center),
            offset=(1, 1))
        text!(ax, place.lon, place.lat; text=place.name,
            fontsize=fontsize, color=color,
            align=(:center, :center))
    end

    # Road name labels at midpoint, small and subtle
    road_names_seen = Set{String}()  # deduplicate (same road appears as multiple ways)
    for line in features.lines
        line.feature_type == :road || continue
        isempty(line.name) && continue
        line.name in road_names_seen && continue
        push!(road_names_seen, line.name)
        length(line.lons) >= 2 || continue

        # Place label at midpoint of the line
        mid_idx = div(length(line.lons), 2)
        mid_lon = line.lons[mid_idx]
        mid_lat = line.lats[mid_idx]

        # Compute rotation angle from road direction at midpoint
        if mid_idx > 1
            dlon = line.lons[mid_idx] - line.lons[mid_idx - 1]
            dlat = line.lats[mid_idx] - line.lats[mid_idx - 1]
            angle = atan(dlat, dlon)
        else
            angle = 0.0
        end

        text!(ax, mid_lon, mid_lat; text=line.name,
            fontsize=7, color=RGBAf(0.3, 0.3, 0.3, 0.6),
            rotation=angle,
            align=(:center, :center))
    end
end
