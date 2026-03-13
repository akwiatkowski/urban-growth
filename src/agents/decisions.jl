"""
Agent decision-making: mode choice (car vs bus vs walk) and utility evaluation.
"""

"""
    choose_commute_mode!(model, agent::Resident)

Agent selects transport mode based on actual travel time comparison:
- Walk: if walk time < 15 min (~1.2 km on real paths)
- Bus: if transit_score > 0.3 at both home and work AND bus_time < car_time × 1.5
  (agents tolerate up to 50% longer trip by bus due to lower cost)
- Car: otherwise
"""
function choose_commute_mode!(model, agent::Resident)
    grid = model.zone_grid
    home = grid.parcels[agent.home_zone...]
    work = grid.parcels[agent.work_zone...]
    d_km = agent.cached_commute_km

    # Walk: viable for short distances (< 15 min at 5 km/h ≈ 1.25 km road distance)
    walk_time = (d_km / 5.0) * 60.0
    if walk_time < 15.0
        agent.commute_mode = :walk
        return
    end

    # Bus: check if both home and work have transit access
    if home.transit_score > 0.3 && work.transit_score > 0.3
        car_time = (d_km / 40.0) * 60.0

        # Estimate bus time (walk + wait + ride)
        walk_access = 2.0 * (0.3 / 5.0) * 60.0  # ~3.6 min per end
        avg_freq = _average_bus_frequency(model)
        wait_time = avg_freq > 0.0 ? (960.0 / avg_freq) / 2.0 : 30.0
        ride_time = (d_km / 25.0) * 60.0
        bus_time = walk_access + wait_time + ride_time

        # Agents accept bus if within 50% of car time (saves money)
        if bus_time < car_time * 1.5
            agent.commute_mode = :bus
            return
        end
    end

    agent.commute_mode = :car
end
