"""
Business agent behavior: location choice, hiring, and revenue estimation.
"""

"""
    update_business!(model, agent::Business)

Update business revenue based on local conditions:
- Revenue scales with nearby population (customers) and land use mix
- Businesses in zones with high SHOP fraction get a zone bonus
"""
function update_business!(model, agent::Business)
    grid = model.zone_grid
    parcel = grid.parcels[agent.zone...]
    r, c = agent.zone

    # Count nearby population (customers within radius 6 cells × 50m = 300m)
    nearby_pop = 0
    for dr in -6:6, dc in -6:6
        nr, nc = r + dr, c + dc
        if 1 <= nr <= grid.rows && 1 <= nc <= grid.cols
            nearby_pop += grid.parcels[nr, nc].population
        end
    end

    # Revenue model: base + population-driven demand
    base_revenue = if agent.sector == :retail
        5000.0
    elseif agent.sector == :office
        8000.0
    elseif agent.sector == :industrial
        10000.0
    else  # :service
        4000.0
    end

    # Zone bonus: higher SHOP fraction → more foot traffic (continuous, not binary)
    # Linear: 1.0 at 0% shop, up to 1.3 at 100% shop
    shop_frac = fraction(parcel.land_mix, SHOP)
    zone_bonus = 1.0 + 0.3 * shop_frac

    # Transit bonus: better connected = more customers
    transit_bonus = 1.0 + 0.2 * parcel.transit_score

    agent.revenue = base_revenue * (1.0 + 0.01 * nearby_pop) * zone_bonus * transit_bonus

    # Hiring: businesses grow if revenue is high enough
    target_employees = round(Int, agent.revenue / 3000.0)
    if target_employees > agent.employees && rand() < 0.3
        agent.employees += 1
        parcel.jobs += 1
    elseif target_employees < agent.employees && agent.employees > 1 && rand() < 0.1
        agent.employees -= 1
        parcel.jobs = max(0, parcel.jobs - 1)
    end
end
