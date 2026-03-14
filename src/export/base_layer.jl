"""
Base layer renderer for data maps.

Provides geographic context (roads, railways, water outlines, landmarks)
without competing with the data layer. Two styles:

- `:data` — subtle outlines and small markers for data maps (default)
- `:route` — full colored fills for the transport/route map

The base layer answers "where am I?" while the data layer shows the data.
All features are drawn subtly so the colormap-based data layer remains
the visual focus.
"""

using UrbanGrowth: MapFeatures, GeoPolygon, GeoLine, PointFeature, PlaceLabel

# ── Main entry point ──────────────────────────────────────────────────────────

"""
    draw_base_layer!(ax, features::MapFeatures; style::Symbol=:data)

Draw geographic features as a cartographic base for data maps.

`:data` style (for heatmaps/raster data):
- Polygon outlines only (no fills) — thin blue for water, green dashed for forest
- Subtle gray road network + dashed railways
- Small point markers for landmarks (schools, stations, hospitals, etc.)
- Place name labels sized by settlement hierarchy

`:route` style delegates to the existing `draw_geo_features!()` renderer
with full colored polygon fills.
"""
function draw_base_layer!(ax, features::MapFeatures;
                          style::Symbol=:data,
                          road_segments::Vector{RoadSegment}=RoadSegment[])
    if style == :route
        # Full rendering — use existing geo_features renderer
        draw_geo_features!(ax, features; layer=:all)
        return
    end

    # ── :data or :frame style ────────────────────────────────────────────
    # :frame uses stronger alpha/linewidth for animation frames (dark bg)
    frame = (style == :frame)

    # 1. Polygon outlines (below data layer)
    _draw_polygon_outlines!(ax, features; strong=frame)

    # 2. Road network + railways
    if !isempty(road_segments)
        _draw_base_roads_classified!(ax, road_segments; strong=frame)
        _draw_base_nonroad_lines!(ax, features; strong=frame)
    else
        _draw_base_lines!(ax, features; strong=frame)
    end

    # 3. Point markers (landmarks)
    _draw_base_markers!(ax, features)

    # 4. Place name labels (topmost) — skip for :frame (handled by village layer)
    if !frame
        _draw_base_labels!(ax, features)
    end
end

# ── Polygon outlines ──────────────────────────────────────────────────────────

function _draw_polygon_outlines!(ax, features::MapFeatures; strong::Bool=false)
    # strong=true: higher alpha for animation frames with colored background
    a_water = strong ? 0.6 : 0.4
    a_forest = strong ? 0.45 : 0.3
    a_park = strong ? 0.4 : 0.3
    sw = strong ? 1.5 : 1.0

    for poly in features.polygons
        length(poly.lons) >= 3 || continue

        if poly.feature_type == :water
            try
                pts = [Point2f(poly.lons[i], poly.lats[i]) for i in eachindex(poly.lons)]
                poly!(ax, pts; color=RGBAf(0, 0, 0, 0),
                    strokecolor=RGBAf(0.3, 0.5, 0.9, a_water), strokewidth=sw)
            catch; end
        elseif poly.feature_type == :forest
            lines!(ax, poly.lons, poly.lats;
                color=RGBAf(0.2, 0.5, 0.2, a_forest), linewidth=0.8, linestyle=:dash)
        elseif poly.feature_type == :park
            lines!(ax, poly.lons, poly.lats;
                color=RGBAf(0.1, 0.6, 0.5, a_park), linewidth=0.5, linestyle=:dot)
            if !isempty(poly.name)
                mid = div(length(poly.lons), 2)
                mid > 0 && text!(ax, poly.lons[mid], poly.lats[mid];
                    text=poly.name, fontsize=6,
                    color=RGBAf(0.1, 0.5, 0.4, 0.5),
                    align=(:center, :center))
            end
        end
    end
end

# ── Classified roads for data map base (subtle, type-aware) ───────────────────

"""Draw classified road segments with subdued styling for data map backgrounds.

When `strong=true` (frame mode), uses boosted alphas (original × 1.65) and
two-pass rendering for primary/secondary and tertiary roads: a dark outline
underneath (wider) with the fill color on top, for visibility on dark navy bg.
"""
function _draw_base_roads_classified!(ax, segments::Vector{RoadSegment}; strong::Bool=false)
    # Sort by priority so important roads draw on top
    sorted = sort(segments, by = s -> get(UrbanGrowth._ROAD_PRIORITY, s.highway_type, 0))

    # Pass 1: outlines (strong/frame mode only, primary/secondary + tertiary)
    if strong
        for seg in sorted
            if seg.highway_type in (:primary, :secondary)
                # Outline: dark stroke, fill alpha × 0.7, linewidth = fill + 1.2
                lines!(ax, seg.node_lons, seg.node_lats;
                    color=RGBAf(0.05, 0.05, 0.05, 0.66 * 0.7), linewidth=1.4 + 1.2)
            elseif seg.highway_type == :tertiary
                lines!(ax, seg.node_lons, seg.node_lats;
                    color=RGBAf(0.05, 0.05, 0.05, 0.50 * 0.7), linewidth=1.0 + 0.8)
            end
        end
    end

    # Pass 2: fill colors
    for seg in sorted
        if seg.highway_type in (:primary, :secondary)
            a = strong ? 0.66 : 0.4      # 0.4 × 1.65 = 0.66
            lw = strong ? 1.4 : 1.0
            c = strong ? 0.25 : 0.35
            lines!(ax, seg.node_lons, seg.node_lats;
                color=RGBAf(c, c, c, a), linewidth=lw)
        elseif seg.highway_type == :tertiary
            a = strong ? 0.50 : 0.3       # 0.3 × 1.65 ≈ 0.50
            lw = strong ? 1.0 : 0.7
            c = strong ? 0.30 : 0.40
            lines!(ax, seg.node_lons, seg.node_lats;
                color=RGBAf(c, c, c, a), linewidth=lw)
        elseif seg.highway_type == :residential
            a = strong ? 0.33 : 0.2       # 0.2 × 1.65 = 0.33
            lw = strong ? 0.6 : 0.4
            c = strong ? 0.40 : 0.50
            lines!(ax, seg.node_lons, seg.node_lats;
                color=RGBAf(c, c, c, a), linewidth=lw)
        end
    end
end

"""Draw non-road lines (railways, waterways, boundaries) from features."""
function _draw_base_nonroad_lines!(ax, features::MapFeatures; strong::Bool=false)
    for line in features.lines
        length(line.lons) >= 2 || continue
        if line.feature_type == :railway
            a = strong ? 0.6 : 0.4
            lw = strong ? 1.4 : 1.0
            lines!(ax, line.lons, line.lats;
                color=RGBAf(0.2, 0.2, 0.2, a), linewidth=lw, linestyle=:dash)
        elseif line.feature_type == :waterway
            a = strong ? 0.6 : 0.4
            lines!(ax, line.lons, line.lats;
                color=RGBAf(0.2, 0.4, 0.85, a), linewidth=0.8)
        elseif line.feature_type == :admin_boundary
            a = strong ? 0.35 : 0.2
            lines!(ax, line.lons, line.lats;
                color=RGBAf(0.8, 0.2, 0.2, a), linewidth=0.5, linestyle=:dot)
        end
    end
end

# ── Lines (roads, railways, waterways) — legacy unclassified ──────────────────

function _draw_base_lines!(ax, features::MapFeatures; strong::Bool=false)
    for line in features.lines
        length(line.lons) >= 2 || continue

        if line.feature_type == :road
            a = strong ? 0.5 : 0.3
            lw = strong ? 0.8 : 0.5
            lines!(ax, line.lons, line.lats;
                color=RGBAf(0.35, 0.35, 0.35, a), linewidth=lw)
        elseif line.feature_type == :railway
            a = strong ? 0.6 : 0.4
            lw = strong ? 1.4 : 1.0
            lines!(ax, line.lons, line.lats;
                color=RGBAf(0.2, 0.2, 0.2, a), linewidth=lw, linestyle=:dash)
        elseif line.feature_type == :waterway
            a = strong ? 0.6 : 0.4
            lines!(ax, line.lons, line.lats;
                color=RGBAf(0.2, 0.4, 0.85, a), linewidth=0.8)
        elseif line.feature_type == :admin_boundary
            a = strong ? 0.35 : 0.2
            lines!(ax, line.lons, line.lats;
                color=RGBAf(0.8, 0.2, 0.2, a), linewidth=0.5, linestyle=:dot)
        elseif line.feature_type == :pedestrian
            lines!(ax, line.lons, line.lats;
                color=RGBAf(0.8, 0.5, 0.2, 0.3), linewidth=0.5, linestyle=:dot)
        end
    end
end

# ── Point markers ─────────────────────────────────────────────────────────────

function _draw_base_markers!(ax, features::MapFeatures)
    # Group points by type for batched rendering
    _scatter_by_type!(ax, features.points, :train_station,
        color=:red, markersize=6, marker=:rect,
        strokecolor=:darkred, strokewidth=0.8)
    _scatter_by_type!(ax, features.points, :school,
        color=:gold, markersize=5, marker=:diamond,
        strokecolor=:darkgoldenrod, strokewidth=0.8)
    _scatter_by_type!(ax, features.points, :kindergarten,
        color=:gold, markersize=4, marker=:diamond,
        strokecolor=:darkgoldenrod, strokewidth=0.5)
    _scatter_by_type!(ax, features.points, :church,
        color=:gray60, markersize=4, marker=:cross,
        strokecolor=:gray40, strokewidth=0.5)
    _scatter_by_type!(ax, features.points, :hospital,
        color=:white, markersize=5, marker=:circle,
        strokecolor=:red, strokewidth=1.0)
    _scatter_by_type!(ax, features.points, :supermarket,
        color=RGBAf(0.2, 0.7, 0.6, 0.8), markersize=4, marker=:circle,
        strokecolor=RGBAf(0.1, 0.5, 0.4, 0.8), strokewidth=0.5)
    _scatter_by_type!(ax, features.points, :sports,
        color=:orange, markersize=4, marker=:utriangle,
        strokecolor=:darkorange, strokewidth=0.5)
    _scatter_by_type!(ax, features.points, :bus_stop,
        color=RGBAf(0.5, 0.5, 0.5, 0.4), markersize=2, marker=:circle,
        strokecolor=RGBAf(0.4, 0.4, 0.4, 0.4), strokewidth=0.3)

    # Name labels for train stations only (other landmarks too small to label)
    for p in features.points
        p.feature_type == :train_station || continue
        isempty(p.name) && continue
        text!(ax, p.lon, p.lat; text=p.name,
            fontsize=7, color=RGBAf(0.5, 0.1, 0.1, 0.7),
            offset=(5, 3), align=(:left, :bottom))
    end
end

"""Batch scatter for a single feature type — avoids many individual scatter! calls."""
function _scatter_by_type!(ax, points::Vector{PointFeature}, ftype::Symbol; kwargs...)
    lons = Float64[p.lon for p in points if p.feature_type == ftype]
    lats = Float64[p.lat for p in points if p.feature_type == ftype]
    isempty(lons) && return
    scatter!(ax, lons, lats; kwargs...)
end

# ── Place name labels ─────────────────────────────────────────────────────────

function _draw_base_labels!(ax, features::MapFeatures)
    for place in features.places
        isempty(place.name) && continue

        fontsize, color = if place.place_type == :city
            (14, RGBAf(0.15, 0.15, 0.15, 0.8))
        elseif place.place_type == :town
            (12, RGBAf(0.2, 0.2, 0.2, 0.7))
        elseif place.place_type == :village
            (9, RGBAf(0.3, 0.3, 0.3, 0.6))
        elseif place.place_type == :hamlet
            (7, RGBAf(0.4, 0.4, 0.4, 0.5))
        else  # suburb
            (7, RGBAf(0.35, 0.35, 0.35, 0.45))
        end

        # White outline effect for readability on dark colormaps
        text!(ax, place.lon, place.lat; text=place.name,
            fontsize=fontsize, color=RGBAf(1, 1, 1, 0.6),
            align=(:center, :center), offset=(1, 1))
        text!(ax, place.lon, place.lat; text=place.name,
            fontsize=fontsize, color=color,
            align=(:center, :center))
    end

    # Road name labels at midpoint (very subtle, only for data maps orientation)
    road_names_seen = Set{String}()
    for line in features.lines
        line.feature_type == :road || continue
        isempty(line.name) && continue
        line.name in road_names_seen && continue
        push!(road_names_seen, line.name)
        length(line.lons) >= 2 || continue

        mid_idx = div(length(line.lons), 2)
        mid_idx > 0 || continue

        text!(ax, line.lons[mid_idx], line.lats[mid_idx]; text=line.name,
            fontsize=6, color=RGBAf(0.35, 0.35, 0.35, 0.5),
            align=(:center, :center))
    end
end
