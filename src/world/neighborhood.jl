"""
Per-step neighborhood statistics precomputation.

Replaces 4+ independent radius scans (in economics.jl, land_dynamics.jl,
resident.jl, business.jl) with a single pass that writes to LandParcel fields.
Called once at the start of each model step.

Two radii:
  - radius 4 (200m): population, green fraction, service fraction
    Used by: compute_satisfaction, update_land_values!, update_development_pressure!
  - radius 6 (300m): population for business revenue model
    Used by: update_business!
"""

"""
    update_neighborhood_stats!(grid::ZoneGrid)

Single-pass neighborhood computation. Writes to:
  - `nearby_population`   (radius 4)
  - `nearby_green_frac`   (radius 4)
  - `nearby_service_frac` (radius 4)
  - `nearby_population_r6` (radius 6)

Called once per model step, before agent steps.
"""
function update_neighborhood_stats!(grid::ZoneGrid)
    R, C = grid.rows, grid.cols

    for r in 1:R, c in 1:C
        parcel = grid.parcels[r, c]

        pop4 = 0
        pop6 = 0
        green_sum = 0.0
        service_sum = 0.0
        count4 = 0

        # Single loop over the larger radius (6), accumulate both
        for dr in -6:6, dc in -6:6
            nr, nc = r + dr, c + dc
            (1 <= nr <= R && 1 <= nc <= C) || continue
            neighbor = grid.parcels[nr, nc]

            pop6 += neighbor.population

            # Inner radius check (|dr| ≤ 4 && |dc| ≤ 4)
            if -4 <= dr <= 4 && -4 <= dc <= 4
                pop4 += neighbor.population
                mix = neighbor.land_mix
                green_sum += fraction(mix, PARK) + fraction(mix, FARMLAND)
                service_sum += fraction(mix, SHOP)
                count4 += 1
            end
        end

        parcel.nearby_population = pop4
        parcel.nearby_green_frac = count4 > 0 ? green_sum / count4 : 0.0
        parcel.nearby_service_frac = count4 > 0 ? service_sum / count4 : 0.0
        parcel.nearby_population_r6 = pop6
    end
end
