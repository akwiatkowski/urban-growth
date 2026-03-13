"""
Render classified road segments on a Makie axis.

Requires a Makie backend (GLMakie or CairoMakie) to be loaded.
Uses `_road_style` and `_ROAD_PRIORITY` from road_classifier.jl (UrbanGrowth module).
"""

using UrbanGrowth: RoadSegment, _road_style, _ROAD_PRIORITY

"""
    draw_roads!(ax, segments::Vector{RoadSegment})

Render classified road segments on a Makie axis.

Drawing order: service → path → residential → tertiary → secondary → primary.
This ensures important roads are drawn on top of minor ones.

Works with both GLMakie and CairoMakie (backend-agnostic function).
"""
function draw_roads!(ax, segments::Vector{RoadSegment})
    isempty(segments) && return

    # Sort by priority (lowest drawn first, highest on top)
    sorted = sort(segments, by = s -> get(_ROAD_PRIORITY, s.highway_type, 0))

    for seg in sorted
        style = _road_style(seg.highway_type)
        lines!(ax, seg.node_lons, seg.node_lats;
            color=style.color, linewidth=style.linewidth, linestyle=style.linestyle)
    end
end
