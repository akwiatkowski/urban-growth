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

    # ── Data style: subtle base for heatmaps ──────────────────────────────

    # 1. Polygon outlines (below data layer)
    _draw_polygon_outlines!(ax, features)

    # 2. Road network + railways (subtle lines)
    if !isempty(road_segments)
        # Use classified road segments with subdued styling for data maps
        _draw_base_roads_classified!(ax, road_segments)
        # Still draw railways and waterways from features
        _draw_base_nonroad_lines!(ax, features)
    else
        _draw_base_lines!(ax, features)
    end

    # 3. Point markers (landmarks)
    _draw_base_markers!(ax, features)

    # 4. Place name labels (topmost)
    _draw_base_labels!(ax, features)
end

# ── Polygon outlines ──────────────────────────────────────────────────────────

function _draw_polygon_outlines!(ax, features::MapFeatures)
    for poly in features.polygons
        length(poly.lons) >= 3 || continue

        if poly.feature_type == :water
            # Thin blue outline, no fill
            try
                pts = [Point2f(poly.lons[i], poly.lats[i]) for i in eachindex(poly.lons)]
                poly!(ax, pts; color=RGBAf(0, 0, 0, 0),
                    strokecolor=RGBAf(0.3, 0.5, 0.9, 0.4), strokewidth=1.0)
            catch; end
        elseif poly.feature_type == :forest
            # Thin green dashed outline, no fill
            lines!(ax, poly.lons, poly.lats;
                color=RGBAf(0.2, 0.5, 0.2, 0.3), linewidth=0.8, linestyle=:dash)
        elseif poly.feature_type == :park
            # Thin teal dotted outline + name label if named
            lines!(ax, poly.lons, poly.lats;
                color=RGBAf(0.1, 0.6, 0.5, 0.3), linewidth=0.5, linestyle=:dot)
            if !isempty(poly.name)
                mid = div(length(poly.lons), 2)
                mid > 0 && text!(ax, poly.lons[mid], poly.lats[mid];
                    text=poly.name, fontsize=6,
                    color=RGBAf(0.1, 0.5, 0.4, 0.5),
                    align=(:center, :center))
            end
        end
        # Industrial, cemetery, playground, square: skip (not useful as base context)
    end
end

# ── Classified roads for data map base (subtle, type-aware) ───────────────────

"""Draw classified road segments with subdued styling for data map backgrounds."""
function _draw_base_roads_classified!(ax, segments::Vector{RoadSegment})
    # Sort by priority so important roads draw on top
    sorted = sort(segments, by = s -> get(UrbanGrowth._ROAD_PRIORITY, s.highway_type, 0))
    for seg in sorted
        # Subdued version of the road style (lower alpha, thinner)
        if seg.highway_type in (:primary, :secondary)
            lines!(ax, seg.node_lons, seg.node_lats;
                color=RGBAf(0.35, 0.35, 0.35, 0.4), linewidth=1.0)
        elseif seg.highway_type == :tertiary
            lines!(ax, seg.node_lons, seg.node_lats;
                color=RGBAf(0.4, 0.4, 0.4, 0.3), linewidth=0.7)
        elseif seg.highway_type == :residential
            lines!(ax, seg.node_lons, seg.node_lats;
                color=RGBAf(0.5, 0.5, 0.5, 0.2), linewidth=0.4)
        end
        # Skip service/path/unclassified for data maps (too cluttered)
    end
end

"""Draw non-road lines (railways, waterways, boundaries) from features."""
function _draw_base_nonroad_lines!(ax, features::MapFeatures)
    for line in features.lines
        length(line.lons) >= 2 || continue
        if line.feature_type == :railway
            lines!(ax, line.lons, line.lats;
                color=RGBAf(0.3, 0.3, 0.3, 0.4), linewidth=1.0, linestyle=:dash)
        elseif line.feature_type == :waterway
            lines!(ax, line.lons, line.lats;
                color=RGBAf(0.2, 0.4, 0.85, 0.4), linewidth=0.8)
        elseif line.feature_type == :admin_boundary
            lines!(ax, line.lons, line.lats;
                color=RGBAf(0.8, 0.2, 0.2, 0.2), linewidth=0.5, linestyle=:dot)
        end
    end
end

# ── Lines (roads, railways, waterways) — legacy unclassified ──────────────────

function _draw_base_lines!(ax, features::MapFeatures)
    for line in features.lines
        length(line.lons) >= 2 || continue

        if line.feature_type == :road
            # Thin gray road lines — only primary/secondary visible
            lines!(ax, line.lons, line.lats;
                color=RGBAf(0.4, 0.4, 0.4, 0.3), linewidth=0.5)
        elseif line.feature_type == :railway
            # Thin dark dashed railways
            lines!(ax, line.lons, line.lats;
                color=RGBAf(0.3, 0.3, 0.3, 0.4), linewidth=1.0, linestyle=:dash)
        elseif line.feature_type == :waterway
            # Thin blue waterways
            lines!(ax, line.lons, line.lats;
                color=RGBAf(0.2, 0.4, 0.85, 0.4), linewidth=0.8)
        elseif line.feature_type == :admin_boundary
            # Very subtle red dotted admin borders
            lines!(ax, line.lons, line.lats;
                color=RGBAf(0.8, 0.2, 0.2, 0.2), linewidth=0.5, linestyle=:dot)
        elseif line.feature_type == :pedestrian
            # Thin orange dotted pedestrian zones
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
