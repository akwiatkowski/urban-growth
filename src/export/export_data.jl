"""
JSON export of simulation results — structured data for further analysis.
"""

using JSON
using Dates
using UrbanGrowth: route_distance_km, all_unique_stops, compute_stop_metrics,
                   fraction, RESIDENTIAL, SHOP, WORK, PARK, FARMLAND

"""
    export_json(model, output_dir)

Export complete simulation data as `simulation_data.json`.

Structure:
- metadata: timestamp, steps, years, config, grid_size, bounds
- metrics_history: all time series
- final_state: summary statistics at final step
- transit: system totals + per-route details
- per_stop_analysis: metrics for each unique stop
- grid_summary: land use fractions, developed fraction, transit coverage
- ring_analysis: concentric rings (0-1km, 1-2km, 2-3km, 3-5km)
"""
function export_json(model, output_dir)
    cfg = model.config
    grid = model.zone_grid
    transit = model.transit
    history = model.metrics_history
    osm_graph = model.osm_graph_drive

    # Metadata
    metadata = Dict(
        "timestamp" => Dates.format(now(), "yyyy-mm-dd HH:MM:SS"),
        "steps" => model.step_count,
        "years" => model.step_count / cfg.steps_per_year,
        "grid_size" => [grid.rows, grid.cols],
        "cell_size_m" => grid.cell_size_m,
        "bounds" => Dict(
            "min_lat" => grid.min_lat, "max_lat" => grid.max_lat,
            "min_lon" => grid.min_lon, "max_lon" => grid.max_lon,
        ),
        "config" => Dict(
            "location_key" => cfg.location_key,
            "location_name" => cfg.location_name,
            "center_lat" => cfg.center_lat, "center_lon" => cfg.center_lon,
            "area_size_km" => cfg.area_size_km,
            "bus_budget" => cfg.bus_budget,
            "initial_residents" => cfg.initial_residents,
            "initial_businesses" => cfg.initial_businesses,
        ),
    )

    # Metrics history: convert to simple arrays
    metrics = Dict{String, Any}()
    for (key, vals) in history
        metrics[string(key)] = vals
    end

    # Final state
    n_steps = length(history[:population])
    final_state = Dict(
        "population" => n_steps > 0 ? history[:population][end] : 0.0,
        "jobs" => sum(grid.parcels[r, c].jobs for r in 1:grid.rows, c in 1:grid.cols),
        "mode_split" => Dict(
            "car" => n_steps > 0 && haskey(history, :mode_car) ? history[:mode_car][end] : 0.0,
            "train" => n_steps > 0 && haskey(history, :mode_train) ? history[:mode_train][end] : 0.0,
            "bus" => n_steps > 0 && haskey(history, :mode_bus) ? history[:mode_bus][end] : 0.0,
            "cycle" => n_steps > 0 && haskey(history, :mode_cycle) ? history[:mode_cycle][end] : 0.0,
            "walk" => n_steps > 0 && haskey(history, :mode_walk) ? history[:mode_walk][end] : 0.0,
        ),
        "avg_satisfaction" => n_steps > 0 ? history[:avg_satisfaction][end] : 0.0,
        "sprawl_index" => n_steps > 0 ? history[:sprawl_index][end] : 0.0,
    )

    # Transit details
    route_data = []
    for route in transit.routes
        dist_km = route_distance_km(route, osm_graph)
        push!(route_data, Dict(
            "id" => route.id,
            "active" => route.active,
            "frequency" => route.frequency,
            "cost_per_trip" => route.cost_per_trip,
            "ridership" => route.ridership,
            "distance_km" => round(dist_km, digits=2),
            "stops" => [Dict("name" => s.name, "lat" => s.lat, "lon" => s.lon,
                             "node_id" => s.node_id) for s in route.stops],
        ))
    end

    transit_data = Dict(
        "system_totals" => Dict(
            "ridership" => transit.total_ridership,
            "cost" => transit.total_cost,
            "coverage_fraction" => transit.coverage_fraction,
        ),
        "routes" => route_data,
    )

    # Per-stop analysis
    stops = all_unique_stops(transit)
    stop_analysis = []
    for s in stops
        m = compute_stop_metrics(model, s)
        push!(stop_analysis, Dict(
            "name" => m.name,
            "lat" => m.lat, "lon" => m.lon,
            "routes_served" => length(m.routes_served),
            "combined_freq" => round(m.combined_freq, digits=1),
            "pop_500m" => m.pop_500m,
            "ridership_share" => round(m.ridership_share, digits=1),
            "satisfaction_avg" => round(m.satisfaction_avg, digits=3),
            "land_value_avg" => round(m.land_value_avg, digits=1),
        ))
    end

    # Grid summary
    total_cells = grid.rows * grid.cols
    res_frac = sum(fraction(grid.parcels[r, c].land_mix, RESIDENTIAL)
                   for r in 1:grid.rows, c in 1:grid.cols) / total_cells
    shop_frac = sum(fraction(grid.parcels[r, c].land_mix, SHOP)
                    for r in 1:grid.rows, c in 1:grid.cols) / total_cells
    work_frac = sum(fraction(grid.parcels[r, c].land_mix, WORK)
                    for r in 1:grid.rows, c in 1:grid.cols) / total_cells
    park_frac = sum(fraction(grid.parcels[r, c].land_mix, PARK)
                    for r in 1:grid.rows, c in 1:grid.cols) / total_cells
    farm_frac = sum(fraction(grid.parcels[r, c].land_mix, FARMLAND)
                    for r in 1:grid.rows, c in 1:grid.cols) / total_cells

    developed = sum(fraction(grid.parcels[r, c].land_mix, RESIDENTIAL) +
                    fraction(grid.parcels[r, c].land_mix, SHOP) +
                    fraction(grid.parcels[r, c].land_mix, WORK)
                    for r in 1:grid.rows, c in 1:grid.cols) / total_cells

    transit_covered = count(grid.parcels[r, c].transit_score > 0.1
                           for r in 1:grid.rows, c in 1:grid.cols) / total_cells

    grid_summary = Dict(
        "land_use_fractions" => Dict(
            "residential" => round(res_frac, digits=4),
            "commercial" => round(shop_frac, digits=4),
            "industrial" => round(work_frac, digits=4),
            "park" => round(park_frac, digits=4),
            "farmland" => round(farm_frac, digits=4),
        ),
        "developed_fraction" => round(developed, digits=4),
        "transit_covered_fraction" => round(transit_covered, digits=4),
    )

    # Ring analysis: concentric rings from center
    rings = [(0.0, 1.0), (1.0, 2.0), (2.0, 3.0), (3.0, 5.0)]
    ring_data = []
    for (r_min, r_max) in rings
        ring_pop = 0
        ring_cells = 0
        ring_transit = 0
        for r in 1:grid.rows, c in 1:grid.cols
            p = grid.parcels[r, c]
            d = UrbanGrowth.haversine_km(p.center_lat, p.center_lon,
                                         cfg.center_lat, cfg.center_lon)
            if r_min <= d < r_max
                ring_pop += p.population
                ring_cells += 1
                if p.transit_score > 0.1
                    ring_transit += 1
                end
            end
        end
        density = ring_cells > 0 ? ring_pop / ring_cells : 0.0
        coverage = ring_cells > 0 ? ring_transit / ring_cells : 0.0
        push!(ring_data, Dict(
            "range_km" => "$(r_min)-$(r_max)",
            "population" => ring_pop,
            "cells" => ring_cells,
            "density_per_cell" => round(density, digits=2),
            "transit_coverage" => round(coverage, digits=3),
        ))
    end

    # Assemble full JSON
    data = Dict(
        "metadata" => metadata,
        "metrics_history" => metrics,
        "final_state" => final_state,
        "transit" => transit_data,
        "per_stop_analysis" => stop_analysis,
        "grid_summary" => grid_summary,
        "ring_analysis" => ring_data,
    )

    path = joinpath(output_dir, "simulation_data.json")
    open(path, "w") do io
        JSON.print(io, data, 2)  # pretty-print with 2-space indent
    end
    @info "Exported" file=path
    return path
end
