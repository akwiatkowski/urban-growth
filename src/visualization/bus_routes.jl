"""
Draw bus routes and stops on the map using ribbon rendering.

Shared road segments render N colored parallel sub-lines packed into a
fixed-width ribbon (≈ 2× normal route linewidth). Solo segments are centered.
"""

# No explicit Makie backend import — this file is included by scripts that load
# either GLMakie (dashboard) or CairoMakie (export). Both re-export Makie types.
using UrbanGrowth

# Palette for distinguishing bus routes
const ROUTE_COLORS = [
    :dodgerblue, :orangered, :green3, :purple, :gold,
    :cyan, :magenta, :lime, :salmon, :turquoise,
    :hotpink, :slateblue, :coral, :springgreen, :crimson
]

"""
    _route_path_coords(route, model) -> (lons, lats)

Extract lat/lon coordinates from a route's path_nodes.
Falls back to stop coordinates if path_nodes is empty.
"""
function _route_path_coords(route::BusRoute, model)
    osm_graph = model.osm_graph_drive

    if !isempty(route.path_nodes) && length(route.path_nodes) >= 2
        # Expand graph vertices to full way geometry (intermediate road nodes)
        # so routes follow real road curves instead of straight-line jumps
        expanded = expand_path_geometry(route.path_nodes, osm_graph)
        if length(expanded) >= 2
            lons = [c[1] for c in expanded]
            lats = [c[2] for c in expanded]
            return (lons, lats)
        end
    end

    # Fallback: straight lines between stops
    lons = [s.lon for s in route.stops]
    lats = [s.lat for s in route.stops]
    return (lons, lats)
end

"""
    draw_ribbon_routes!(ax, routes, ribbon_segments; base_lw, alpha, ribbon_factor)

Draw pre-computed ribbon segments for all active routes. Each segment is one
`lines!()` call with linewidth adapted to sharing count:
- N=1: `base_lw` (normal width, centered on road)
- N≥2: `max(1.0, base_lw × ribbon_factor / N)` (sub-line within packed ribbon)

`ribbon_factor` controls the total ribbon width as a multiple of `base_lw`.
Default 2.0 → ribbon is 2× normal route width.
"""
function draw_ribbon_routes!(ax, routes::Vector{BusRoute},
                              ribbon_segments::Dict{Int, Vector{RibbonSegment}};
                              base_lw::Float64=3.0, alpha::Float64=0.8,
                              ribbon_factor::Float64=2.0)
    for (i, route) in enumerate(routes)
        route.active || continue
        haskey(ribbon_segments, i) || continue
        color = ROUTE_COLORS[mod1(i, length(ROUTE_COLORS))]

        for seg in ribbon_segments[i]
            length(seg.coords) >= 2 || continue
            lons = [c[1] for c in seg.coords]
            lats = [c[2] for c in seg.coords]

            # Linewidth: solo = base_lw, shared = ribbon packed into 2× width
            lw = if seg.n_shared <= 1
                base_lw
            else
                max(1.0, base_lw * ribbon_factor / seg.n_shared)
            end

            lines!(ax, lons, lats; color=color, linewidth=lw, alpha=alpha)
        end
    end
end

"""
    draw_bus_routes!(ax, model)

One-shot draw of current bus routes on the axis. Call after each optimization.
Routes are drawn as ribbon segments: shared road sections show N parallel
colored sub-lines packed into a fixed-width ribbon (≈ 2× normal linewidth).
"""
function draw_bus_routes!(ax, model)
    transit = model.transit
    osm_graph = model.osm_graph_drive
    grid = model.zone_grid

    # Dashboard rendering: base_lw=3, approximate pixel width ~850
    base_lw = 3.0
    px_width = 850.0
    ribbon_segs = compute_ribbon_segments(transit.routes, osm_graph, grid;
                                           base_lw=base_lw, px_width=px_width)
    draw_ribbon_routes!(ax, transit.routes, ribbon_segs;
                         base_lw=base_lw, alpha=0.8)
    # Note: individual stop markers are now drawn by setup_stop_inspector!
    # as a single unified scatter for pick() interactivity.
end
