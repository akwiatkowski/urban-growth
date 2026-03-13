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

    @info "Charts exported" dir=charts_dir count=8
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
    band!(ax, years, walk_top, cycle_top; color = (:limegreen, 0.6), label = "Cycle")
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
