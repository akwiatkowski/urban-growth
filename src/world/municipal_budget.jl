"""
Municipal budget model (Phase 20B).

Property-tax-based municipal revenue that creates a feedback loop:
better transit → higher land values → more tax revenue → more transit budget.

Calibrated to Polish gmina data:
- GUS 2022: gmina Pobiedziska (pop ~20k) revenue ~50M PLN
- ~15M property taxes + ~18M PIT share → effective rate 0.15%
- Gminas spend 8-15% on transport (source: RIO audit reports)
"""

"""
    compute_municipal_revenue(grid, cfg) -> NamedTuple

Compute per-step municipal revenue from property tax and income tax.
Returns (total, property_tax, income_tax) in PLN per step.

    property_tax = Σ(land_value × cell_area_m²) × rate / steps_per_year
    income_tax   = population × per_capita_rate / steps_per_year
"""
function compute_municipal_revenue(grid::ZoneGrid, cfg::SimConfig)
    cell_area = cfg.grid_cell_size_m^2  # 50m × 50m = 2500 m²

    total_land_value = 0.0
    total_pop = 0
    for r in 1:grid.rows, c in 1:grid.cols
        p = grid.parcels[r, c]
        total_land_value += p.land_value * cell_area
        total_pop += p.population
    end

    # Per-step revenue (divide annual rates by steps_per_year)
    property_tax = total_land_value * cfg.property_tax_rate / cfg.steps_per_year
    income_tax = total_pop * cfg.income_tax_per_capita / cfg.steps_per_year

    return (total = property_tax + income_tax,
            property_tax = property_tax,
            income_tax = income_tax)
end

"""
    update_transit_budget!(model)

Set `cfg.bus_budget` from municipal revenue model.
Called from `compute_dynamic_budget!` when `municipal_budget_enabled == true`.

    transit_budget = clamp(revenue × transit_fraction, min, max)
"""
function update_transit_budget!(model)
    cfg = model.config
    grid = model.zone_grid

    rev = compute_municipal_revenue(grid, cfg)

    # Annual transit budget (the optimizer uses annual figures)
    annual_transit = rev.total * cfg.steps_per_year * cfg.transit_budget_fraction
    new_budget = clamp(annual_transit, cfg.transit_budget_min, cfg.transit_budget_max)

    old_budget = cfg.bus_budget
    cfg.bus_budget = new_budget

    # Store revenue breakdown for metrics collection
    model.municipal_revenue = rev.total * cfg.steps_per_year
    model.municipal_property_tax = rev.property_tax * cfg.steps_per_year
    model.municipal_income_tax = rev.income_tax * cfg.steps_per_year

    @info "Municipal budget" revenue=round(model.municipal_revenue, digits=0) property_tax=round(model.municipal_property_tax, digits=0) income_tax=round(model.municipal_income_tax, digits=0) transit_budget=round(new_budget, digits=0) delta=round(new_budget - old_budget, digits=0)
end
