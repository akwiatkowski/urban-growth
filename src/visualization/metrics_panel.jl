"""
Compact metrics sidebar for the dashboard.

Stacked vertically in the narrow right column:
- Step/year counter
- Population, Avg Commute, Bus Riders, Satisfaction KPI labels
- One mini sparkline chart (population + satisfaction)
"""

using GLMakie
using UrbanGrowth

"""
    setup_metrics_panel!(fig, model) -> (Dict{Symbol, Observable}, GridLayout)

Create the compact sidebar metrics panel at `fig[1, 2]`.
Returns a dict of Observables for dynamic updates and the sidebar GridLayout
(so other panels like stop inspector can be added to it).
"""
function setup_metrics_panel!(fig, model)
    obs = Dict{Symbol, Any}()

    sidebar = fig[1, 2] = GridLayout()
    # Sidebar must not drive the shared row height — the map axis should.
    # Without this, the sidebar's small content collapses the row to ~300px.
    sidebar.tellheight = false
    sidebar.valign = :top

    # Step / year display at top
    obs[:step_label] = Observable("Step: 0 | Year: 0")
    Label(sidebar[1, 1], obs[:step_label], fontsize = 12, halign = :center)

    # KPI labels stacked vertically with colored values
    obs[:pop_label] = Observable("$(model.config.initial_residents)")
    obs[:commute_label] = Observable("0.0 min")
    obs[:ridership_label] = Observable("0")
    obs[:satisfaction_label] = Observable("0.50")
    obs[:sprawl_label] = Observable("0.00")

    # Each KPI: small header + larger value
    kpi_grid = sidebar[2, 1] = GridLayout()
    rowgap!(kpi_grid, 2)

    _kpi_row!(kpi_grid, 1, "Population",  obs[:pop_label],         :dodgerblue)
    _kpi_row!(kpi_grid, 2, "Avg Commute", obs[:commute_label],     :orangered)
    _kpi_row!(kpi_grid, 3, "Bus Riders",  obs[:ridership_label],   :green3)
    _kpi_row!(kpi_grid, 4, "Satisfaction", obs[:satisfaction_label], :purple)
    _kpi_row!(kpi_grid, 5, "Sprawl Idx",  obs[:sprawl_label],      :brown)

    # Mini sparkline chart: population + satisfaction
    ax_spark = Axis(sidebar[3, 1],
        height = 110, width = Auto(),
        xlabelsize = 9,
        xticklabelsize = 8, yticklabelsize = 8,
        yticksize = 2, xticksize = 2,
    )
    hideydecorations!(ax_spark, ticks = false, ticklabels = false)
    hidexdecorations!(ax_spark, ticks = false, ticklabels = false)

    obs[:pop_line] = Observable(Point2f[])
    obs[:sat_line] = Observable(Point2f[])
    lines!(ax_spark, obs[:pop_line], color = :dodgerblue, linewidth = 1.5, label = "Pop")
    lines!(ax_spark, obs[:sat_line], color = :purple, linewidth = 1.5, label = "Sat×k")
    axislegend(ax_spark, position = :lt, framevisible = false, labelsize = 9, patchsize = (12, 8))

    return obs, sidebar
end

"""
    _kpi_row!(grid, row, header, value_obs, color)

Add a KPI row: small gray header label + colored value label.
"""
function _kpi_row!(grid, row, header::String, value_obs::Observable, color::Symbol)
    Label(grid[row, 1], header,
        fontsize = 10, halign = :left, color = :gray50)
    Label(grid[row, 2], value_obs,
        fontsize = 13, halign = :right, color = color, font = :bold)
end

"""
    update_metrics_panel!(obs, model)

Update all KPI labels and sparkline data from the model's metrics history.
"""
function update_metrics_panel!(obs, model)
    history = model.metrics_history
    step = model.step_count
    year = step / model.config.steps_per_year

    obs[:step_label][] = "Step: $step | Year: $(round(Int, year))"

    if !isempty(history[:population])
        pop = round(Int, history[:population][end])
        obs[:pop_label][] = _format_number(pop)
    end

    if !isempty(history[:avg_commute])
        ct = round(history[:avg_commute][end], digits=1)
        obs[:commute_label][] = "$ct min"
    end

    if !isempty(history[:transit_ridership])
        rid = round(Int, history[:transit_ridership][end])
        obs[:ridership_label][] = _format_number(rid)
    end

    if !isempty(history[:avg_satisfaction])
        sat = round(history[:avg_satisfaction][end], digits=2)
        obs[:satisfaction_label][] = "$sat"
    end

    if !isempty(history[:sprawl_index])
        si = round(history[:sprawl_index][end], digits=2)
        obs[:sprawl_label][] = "$si"
    end

    # Update sparkline: population and satisfaction × scale_factor
    # Scale satisfaction to same order of magnitude as population for shared axis
    n = length(history[:population])
    if n > 0
        obs[:pop_line][] = [Point2f(i, history[:population][i]) for i in 1:n]
        # Scale satisfaction (0-1) to population scale
        pop_scale = maximum(history[:population])
        obs[:sat_line][] = [Point2f(i, history[:avg_satisfaction][i] * pop_scale)
                           for i in 1:n]
    end
end

"""
    _format_number(n::Int) -> String

Format number with thousands separator for readability.
"""
function _format_number(n::Int)
    s = string(abs(n))
    parts = String[]
    while length(s) > 3
        pushfirst!(parts, s[end-2:end])
        s = s[1:end-3]
    end
    pushfirst!(parts, s)
    result = join(parts, ",")
    return n < 0 ? "-$result" : result
end
