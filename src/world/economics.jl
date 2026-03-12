"""
Land value model: distance-decay from center + transit premium + agglomeration.

V = V_base * (1 + k_center / (1 + d_center)) * (1 + α_transit * transit_score) * (1 + α_pop * pop_density_normalized)

Sources:
- Transit premium α_transit ≈ 0.15–0.25: Debrezion et al. (2007), DOI:10.1007/s11146-007-9032-z
- Agglomeration α_pop ≈ 0.10: Combes et al. (2012), Econometrica 80(5), pp. 2077–2115
- Base land values calibrated to Pobiedziska area (~5 PLN/m² farmland, ~50 PLN/m² town center)
"""

"""
    update_land_values!(grid::ZoneGrid, cfg::SimConfig)

Recompute land values for all parcels using the distance-decay + transit + agglomeration model.
"""
function update_land_values!(grid::ZoneGrid, cfg::SimConfig)
    # Find max population for normalization
    max_pop = max(1, maximum(p.population for p in grid.parcels))

    for r in 1:grid.rows, c in 1:grid.cols
        parcel = grid.parcels[r, c]

        # Distance to town center in km
        d_center = haversine_km(parcel.center_lat, parcel.center_lon,
                                cfg.center_lat, cfg.center_lon)

        # Normalized population density (this cell + neighbors)
        local_pop = parcel.population
        for dr in -1:1, dc in -1:1
            (dr == 0 && dc == 0) && continue
            nr, nc = r + dr, c + dc
            if 1 <= nr <= grid.rows && 1 <= nc <= grid.cols
                local_pop += grid.parcels[nr, nc].population
            end
        end
        pop_normalized = local_pop / max_pop

        # Land value formula
        centrality = 1.0 + cfg.k_center / (1.0 + d_center)
        transit = 1.0 + cfg.alpha_transit * parcel.transit_score
        agglomeration = 1.0 + cfg.alpha_pop * pop_normalized

        # Land use multiplier: commercial/industrial land worth more per m²
        use_mult = if parcel.land_use == COMMERCIAL
            1.5
        elseif parcel.land_use == INDUSTRIAL
            0.8
        elseif parcel.land_use == PARK
            0.3  # parks have low market value but high amenity value
        else
            1.0
        end

        parcel.land_value = cfg.v_base * centrality * transit * agglomeration * use_mult
    end
end
