"""
Export orchestrator: creates output directory, calls all export functions.
"""

using Dates

"""
    export_all(model, osm_graph; base_dir="output")

Run all exports:
1. Create timestamped output directory
2. Maps: transport (SVG+PNG), data maps (PNG-only)
3. Charts (SVG+PNG)
4. JSON data file
5. Markdown report (+ PDF if pandoc+typst available)

Returns the output directory path.
"""
function export_all(model, osm_graph; base_dir::String="output")
    timestamp = Dates.format(now(), "yyyymmdd_HHMMSS")
    step = model.step_count
    step_padded = lpad(step, 6, '0')
    # Output organized by location: output/<location_key>/<timestamp>-<step>/
    output_dir = joinpath(base_dir, model.config.location_key, "$(timestamp)-$(step_padded)")
    mkpath(output_dir)

    @info "Exporting simulation results" output_dir=output_dir step=step

    # Maps — existing (reworked with Gaussian smoothing + base layer)
    export_transport_map(model, output_dir; osm_graph=osm_graph)
    export_population_map(model, output_dir)
    export_land_value_map(model, output_dir)
    export_transit_proximity_map(model, output_dir)
    export_functional_accessibility_map(model, output_dir)
    export_stop_catchment_map(model, output_dir)

    # Maps — new (Phase 11E)
    export_transit_comparison_map(model, output_dir)
    # export_commute_flow_map — disabled: output not usable yet
    export_land_use_change_map(model, output_dir)
    export_energy_intensity_map(model, output_dir)
    export_satisfaction_map(model, output_dir)

    # Walking shed map (network-based catchments)
    export_walking_shed_map(model, output_dir)

    # Schematic (metro-map style)
    export_schematic_map(model, output_dir)

    # Charts
    export_charts(model, output_dir)

    # Data
    export_json(model, output_dir)

    # Report
    export_report(model, output_dir)

    @info "All exports complete" output_dir=output_dir
    return output_dir
end
