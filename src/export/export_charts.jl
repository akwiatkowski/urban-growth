"""
Time-series chart exports as SVG+PNG pairs.
Clean axes, proper labels, gridlines. ~800×500 px each.
PNG at 2× pixel density for retina displays.
"""

"""
    export_charts(model, output_dir)

Export all time-series charts as SVGs into `output_dir/charts/`.
"""
function export_charts(model, output_dir)
    charts_dir = joinpath(output_dir, "charts")
    mkpath(charts_dir)
    history = model.metrics_history
    steps_per_year = model.config.steps_per_year
    n = length(history[:population])
    n == 0 && return

    # X axis: years
    years = [(i / steps_per_year) for i in 1:n]

    _export_line_chart(charts_dir, "population_trend.svg",
        "Population Over Time", "Year", "Population",
        years, history[:population], :dodgerblue)

    _export_line_chart(charts_dir, "commute_trend.svg",
        "Average Commute Time", "Year", "Minutes",
        years, history[:avg_commute], :orangered)

    _export_line_chart(charts_dir, "satisfaction_trend.svg",
        "Average Resident Satisfaction", "Year", "Satisfaction (0–1)",
        years, history[:avg_satisfaction], :purple)

    _export_line_chart(charts_dir, "sprawl_trend.svg",
        "Sprawl Index", "Year", "Sprawl Index",
        years, history[:sprawl_index], :brown)

    _export_line_chart(charts_dir, "ridership_trend.svg",
        "Transit Ridership", "Year", "Daily Riders",
        years, history[:transit_ridership], :green3)

    # Mode split: stacked area chart
    _export_mode_split_chart(charts_dir, history, years)

    # Land use composition: stacked area
    _export_land_use_chart(charts_dir, history, years)

    # Energy composition: stacked area
    _export_energy_chart(charts_dir, history, years)

    # Transit access histogram: population by distance to nearest stop
    _export_transit_access_histogram(charts_dir, model)

    @info "Charts exported" dir=charts_dir count=9
end

"""
    _export_line_chart(dir, filename, title, xlabel, ylabel, x, y, color)

Simple single-line time series chart.
"""
function _export_line_chart(dir, filename, title, xlabel, ylabel,
                            x::Vector{Float64}, y::Vector{Float64}, color::Symbol)
    fig = Figure(size = (800, 500), fontsize = 14)
    ax = Axis(fig[1, 1],
        title = title, titlesize = 18,
        xlabel = xlabel, ylabel = ylabel,
        xgridvisible = true, ygridvisible = true,
        xgridstyle = :dash, ygridstyle = :dash,
        xgridcolor = (:gray, 0.3), ygridcolor = (:gray, 0.3),
    )
    lines!(ax, x, y; color = color, linewidth = 2)

    path_base = joinpath(dir, splitext(filename)[1])
    _save_dual(path_base, fig)
end

"""
    _export_mode_split_chart(dir, history, years)

Stacked area chart of commute mode split (car, train, bus, cycle, walk).
"""
function _export_mode_split_chart(dir, history, years)
    n = length(years)
    car = haskey(history, :mode_car) ? history[:mode_car] : zeros(n)
    train = haskey(history, :mode_train) ? history[:mode_train] : zeros(n)
    bus = haskey(history, :mode_bus) ? history[:mode_bus] : zeros(n)
    cycle = haskey(history, :mode_cycle) ? history[:mode_cycle] : zeros(n)
    walk = haskey(history, :mode_walk) ? history[:mode_walk] : zeros(n)

    fig = Figure(size = (800, 500), fontsize = 14)
    ax = Axis(fig[1, 1],
        title = "Commute Mode Split", titlesize = 18,
        xlabel = "Year", ylabel = "Number of Residents",
        xgridvisible = true, ygridvisible = true,
        xgridstyle = :dash, ygridstyle = :dash,
    )

    # Stacked bands: walk on bottom, cycle, bus, train, car on top
    walk_top = walk
    cycle_top = walk .+ cycle
    bus_top = walk .+ cycle .+ bus
    train_top = walk .+ cycle .+ bus .+ train
    car_top = walk .+ cycle .+ bus .+ train .+ car

    band!(ax, years, zeros(n), walk_top; color = (:green3, 0.6), label = "Walk")
    band!(ax, years, walk_top, cycle_top; color = (:hotpink, 0.6), label = "Cycle")
    band!(ax, years, cycle_top, bus_top; color = (:dodgerblue, 0.6), label = "Bus")
    band!(ax, years, bus_top, train_top; color = (:purple, 0.6), label = "Train")
    band!(ax, years, train_top, car_top; color = (:orangered, 0.6), label = "Car")

    axislegend(ax, position = :lt)

    _save_dual(joinpath(dir, "mode_split"), fig)
end

"""
    _export_land_use_chart(dir, history, years)

Stacked area chart of residential and commercial zone fractions over time.
"""
function _export_land_use_chart(dir, history, years)
    n = length(years)
    res = history[:residential_zones]
    shop = history[:commercial_zones]

    fig = Figure(size = (800, 500), fontsize = 14)
    ax = Axis(fig[1, 1],
        title = "Land Use Composition", titlesize = 18,
        xlabel = "Year", ylabel = "Fractional Cell Count",
        xgridvisible = true, ygridvisible = true,
        xgridstyle = :dash, ygridstyle = :dash,
    )

    res_top = res
    shop_top = res .+ shop
    band!(ax, years, zeros(n), res_top; color = (:gold, 0.6), label = "Residential")
    band!(ax, years, res_top, shop_top; color = (:red, 0.5), label = "Commercial")

    axislegend(ax, position = :lt)

    _save_dual(joinpath(dir, "land_use_composition"), fig)
end

"""
    _export_energy_chart(dir, history, years)

Stacked area chart of transport energy consumption by category:
- Car (EV): typically dominant
- Transit (electric bus + train): public transport
- Active (walk + cycle): near-zero but visible

Shows total kWh per step, making mode shifts visible as area changes.
"""
function _export_energy_chart(dir, history, years)
    n = length(years)
    e_car = haskey(history, :energy_car) ? history[:energy_car] : zeros(n)
    e_transit = haskey(history, :energy_transit) ? history[:energy_transit] : zeros(n)
    e_active = haskey(history, :energy_active) ? history[:energy_active] : zeros(n)

    fig = Figure(size = (800, 500), fontsize = 14)
    ax = Axis(fig[1, 1],
        title = "Transport Energy Consumption", titlesize = 18,
        xlabel = "Year", ylabel = "kWh per step",
        xgridvisible = true, ygridvisible = true,
        xgridstyle = :dash, ygridstyle = :dash,
    )

    # Stacked bands: active on bottom, transit, car on top
    active_top = e_active
    transit_top = e_active .+ e_transit
    car_top = e_active .+ e_transit .+ e_car

    band!(ax, years, zeros(n), active_top; color = (:green3, 0.6), label = "Active (walk+cycle)")
    band!(ax, years, active_top, transit_top; color = (:dodgerblue, 0.6), label = "Transit (bus+train)")
    band!(ax, years, transit_top, car_top; color = (:orangered, 0.6), label = "Car (EV)")

    axislegend(ax, position = :lt)

    _save_dual(joinpath(dir, "energy_trend"), fig)
end

"""
    _export_transit_access_histogram(dir, model)

Histogram of population by walking distance to nearest public transport stop.
Categories: bus stops and train stations, with distance bins.
People beyond 2km from any stop are "not covered".

Uses haversine distance from each populated cell center to the nearest stop.
"""
function _export_transit_access_histogram(dir, model)
    grid = model.zone_grid
    transit = model.transit
    features = model.map_features

    # Collect all bus stop positions from active routes
    bus_coords = Tuple{Float64, Float64}[]
    for route in transit.routes
        route.active || continue
        for s in route.stops
            push!(bus_coords, (s.lat, s.lon))
        end
    end

    # Collect all train station positions
    train_coords = Tuple{Float64, Float64}[]
    for pf in features.points
        pf.feature_type == :train_station || continue
        push!(train_coords, (pf.lat, pf.lon))
    end

    # Distance bins (meters): 0-200, 200-500, 500-1000, 1000-2000, >2000 (not covered)
    # Bin edges in meters
    bin_edges = [0.0, 200.0, 500.0, 1000.0, 2000.0, Inf]
    bin_labels = ["0–200m", "200–500m", "500–1000m", "1–2km", ">2km (no coverage)"]
    n_bins = length(bin_labels)

    # Count population in each bin for bus and train separately
    bus_pop = zeros(Int, n_bins)
    train_pop = zeros(Int, n_bins)
    nearest_any_pop = zeros(Int, n_bins)  # nearest of bus or train

    for r in 1:grid.rows, c in 1:grid.cols
        pop = grid.parcels[r, c].population
        pop == 0 && continue

        lat = grid.parcels[r, c].center_lat
        lon = grid.parcels[r, c].center_lon

        # Distance to nearest bus stop (meters)
        d_bus_m = Inf
        for (blat, blon) in bus_coords
            d = UrbanGrowth.haversine_km(lat, lon, blat, blon) * 1000.0
            d < d_bus_m && (d_bus_m = d)
        end

        # Distance to nearest train station (meters)
        d_train_m = Inf
        for (tlat, tlon) in train_coords
            d = UrbanGrowth.haversine_km(lat, lon, tlat, tlon) * 1000.0
            d < d_train_m && (d_train_m = d)
        end

        # Nearest of either
        d_any_m = min(d_bus_m, d_train_m)

        # Assign to bins
        for i in 1:n_bins
            if bin_edges[i] <= d_bus_m < bin_edges[i + 1]
                bus_pop[i] += pop
                break
            end
        end
        for i in 1:n_bins
            if bin_edges[i] <= d_train_m < bin_edges[i + 1]
                train_pop[i] += pop
                break
            end
        end
        for i in 1:n_bins
            if bin_edges[i] <= d_any_m < bin_edges[i + 1]
                nearest_any_pop[i] += pop
                break
            end
        end
    end

    # Grouped bar chart: bus, train, and combined for each distance bin
    fig = Figure(size = (900, 550), fontsize = 14)
    ax = Axis(fig[1, 1],
        title = "Population by Distance to Public Transport",
        titlesize = 18,
        xlabel = "Distance to Nearest Stop",
        ylabel = "Population",
        xticks = (1:n_bins, bin_labels),
        xticklabelrotation = π/8,
        xgridvisible = false,
        ygridvisible = true,
        ygridstyle = :dash,
        ygridcolor = (:gray, 0.3),
    )

    # Bar positions: 3 bars per group
    bar_width = 0.25
    x_bus = collect(1:n_bins) .- bar_width
    x_train = collect(1:n_bins)
    x_any = collect(1:n_bins) .+ bar_width

    barplot!(ax, x_bus, Float64.(bus_pop); color = :dodgerblue, width = bar_width, label = "Bus stops")
    barplot!(ax, x_train, Float64.(train_pop); color = :purple, width = bar_width, label = "Train stations")
    barplot!(ax, x_any, Float64.(nearest_any_pop); color = :green3, width = bar_width, label = "Any (nearest)")

    axislegend(ax, position = :rt)

    _save_dual(joinpath(dir, "transit_access_histogram"), fig)
end
