"""
Road classification from raw OSM JSON data.

LightOSM's `:light` graph discards highway tags — it only keeps the graph
topology and edge weights. To render roads with classification-based styling
(primary roads thicker than residential, cycleways in green, etc.), we parse
the raw OSM JSON directly.

Highway classification follows the OpenStreetMap tagging scheme:
- primary/secondary/tertiary: numbered routes and important through-roads
- residential: streets within residential areas
- service: access roads, parking aisles, driveways
- path/cycleway/footway: non-motorized paths
- unclassified: minor roads without explicit classification

Rendering order (bottom to top): service → path → residential → tertiary
→ secondary → primary — so important roads are drawn on top.
"""

using JSON

"""
    RoadSegment

A road segment with its OSM highway classification and geometry.
"""
struct RoadSegment
    node_lats::Vector{Float64}
    node_lons::Vector{Float64}
    highway_type::Symbol    # :primary, :secondary, :tertiary, :residential, :service, :path, :unclassified
    name::String
end

# Classification priority (render order, lowest drawn first)
const _ROAD_PRIORITY = Dict{Symbol, Int}(
    :service => 1,
    :path => 2,
    :unclassified => 3,
    :residential => 4,
    :tertiary => 5,
    :secondary => 6,
    :primary => 7,
)

"""
    parse_road_segments(osm_json_path::String) -> Vector{RoadSegment}

Parse an OSM JSON file and extract road segments with highway classification.

Algorithm:
1. Read JSON elements array
2. Build Dict{Int, (lat, lon)} from "node" elements
3. For each "way" element with tags["highway"]:
   - Classify into primary/secondary/tertiary/residential/service/path
   - Look up node coordinates
   - Create RoadSegment with name from tags["name"]
"""
function parse_road_segments(osm_json_path::String)
    !isfile(osm_json_path) && return RoadSegment[]

    data = open(osm_json_path, "r") do f
        JSON.parse(f)
    end

    elements = get(data, "elements", [])
    isempty(elements) && return RoadSegment[]

    # Build node coordinate lookup
    node_coords = Dict{Int, Tuple{Float64, Float64}}()
    for el in elements
        get(el, "type", "") == "node" || continue
        nid = get(el, "id", 0)
        nid == 0 && continue
        lat = get(el, "lat", NaN)
        lon = get(el, "lon", NaN)
        (isnan(lat) || isnan(lon)) && continue
        node_coords[nid] = (lat, lon)
    end

    segments = RoadSegment[]

    for el in elements
        get(el, "type", "") == "way" || continue
        tags = get(el, "tags", Dict{String,Any}())
        hw = get(tags, "highway", nothing)
        hw === nothing && continue

        # Classify highway type
        hw_type = _classify_highway(hw)
        hw_type === nothing && continue

        # Get node coordinates
        node_ids = get(el, "nodes", Int[])
        length(node_ids) < 2 && continue

        lats = Float64[]
        lons = Float64[]
        for nid in node_ids
            if haskey(node_coords, nid)
                lat, lon = node_coords[nid]
                push!(lats, lat)
                push!(lons, lon)
            end
        end
        length(lats) < 2 && continue

        name = get(tags, "name", "")
        push!(segments, RoadSegment(lats, lons, hw_type, name))
    end

    @info "Parsed road segments" total=length(segments) primary=count(s -> s.highway_type == :primary, segments) secondary=count(s -> s.highway_type == :secondary, segments) tertiary=count(s -> s.highway_type == :tertiary, segments) residential=count(s -> s.highway_type == :residential, segments)

    return segments
end

"""
    _classify_highway(hw::String) -> Union{Symbol, Nothing}

Map an OSM highway tag value to our simplified classification.
Returns nothing for highway types we don't render (e.g., motorway, construction).
"""
function _classify_highway(hw::String)
    if hw in ("primary", "primary_link", "trunk", "trunk_link")
        return :primary
    elseif hw in ("secondary", "secondary_link")
        return :secondary
    elseif hw in ("tertiary", "tertiary_link")
        return :tertiary
    elseif hw in ("residential", "living_street")
        return :residential
    elseif hw in ("service", "track")
        return :service
    elseif hw in ("unclassified", "road")
        return :unclassified
    elseif hw in ("path", "footway", "cycleway", "pedestrian", "bridleway", "steps")
        return :path
    else
        return nothing  # skip motorway, construction, proposed, etc.
    end
end

"""
    _road_style(hw_type::Symbol) -> NamedTuple{(:color, :linewidth, :linestyle)}

Visual style for each road classification.
Primary roads are thick and dark, residential are thin and light,
paths/cycleways are thin dotted green.

Colors are (R, G, B, A) tuples — Makie-backend-agnostic (no RGBAf dependency).
Makie accepts tuples as color arguments natively.
"""
function _road_style(hw_type::Symbol)
    if hw_type == :primary
        return (color=(0.2, 0.2, 0.2, 0.9), linewidth=2.5, linestyle=:solid)
    elseif hw_type == :secondary
        return (color=(0.3, 0.3, 0.3, 0.8), linewidth=2.0, linestyle=:solid)
    elseif hw_type == :tertiary
        return (color=(0.4, 0.4, 0.4, 0.7), linewidth=1.5, linestyle=:solid)
    elseif hw_type == :residential
        return (color=(0.55, 0.55, 0.55, 0.5), linewidth=0.8, linestyle=:solid)
    elseif hw_type == :service
        return (color=(0.65, 0.65, 0.65, 0.35), linewidth=0.5, linestyle=:solid)
    elseif hw_type == :unclassified
        return (color=(0.5, 0.5, 0.5, 0.5), linewidth=1.0, linestyle=:solid)
    elseif hw_type == :path
        return (color=(0.2, 0.6, 0.2, 0.4), linewidth=0.6, linestyle=:dot)
    else
        return (color=(0.5, 0.5, 0.5, 0.3), linewidth=0.5, linestyle=:solid)
    end
end


# NOTE: draw_roads!() lives in src/visualization/road_rendering.jl — it requires
# a Makie backend (GLMakie or CairoMakie) and is included from scripts, not from
# this module. Only data structures and parsing are in the module scope.
