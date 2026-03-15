"""
Simulation configuration. Reads location parameters from YAML config files
in `locations/<location>.yml`.
"""

using YAML

"""
    ExternalCity

An external employment center reachable from the simulation area.
Used to model inter-city commuting (e.g. Pobiedziska residents working
in Poznań). Data from GUS (Central Statistical Office of Poland)
population data and PKP/Koleje Wielkopolskie timetables.

`train_time_min = nothing` means no direct train — car access only.
"""
struct ExternalCity
    name::String
    population::Int
    jobs::Int
    train_time_min::Union{Float64, Nothing}  # nothing = no train connection
    car_time_min::Float64
end

"""
    SimConfig

Global simulation parameters. Center coordinates and area size come from
per-location YAML config files in `locations/`.

- `location_key`: file-safe identifier used for data caching and output paths
  (e.g. "pobiedziska", "gorowo-ilawieckie")
- `location_name`: human-readable display name from YAML, may contain
  diacritics and spaces (e.g. "Górowo Iławieckie")
"""
Base.@kwdef mutable struct SimConfig
    # Location identity
    location_key::String = "pobiedziska"    # file-safe key (YAML filename stem)
    location_name::String = "Pobiedziska"   # display name (from YAML `name` field)

    # Map center (from config YAML)
    center_lat::Float64 = 52.4747
    center_lon::Float64 = 17.2872
    area_size_km::Float64 = 10.0

    # Time
    steps_per_year::Int = 4          # 1 step = 1 quarter
    total_steps::Int = 80            # 20 years

    # Grid
    grid_cell_size_m::Float64 = 50.0   # meters per grid cell (50m → ~200×200 grid)

    # OSM Buildings
    use_osm_buildings::Bool = true      # use real OSM building data for land use + population

    # Population
    initial_residents::Int = 300
    initial_businesses::Int = 50

    # Economics (land value model)
    # V = V_base * (1 + k_center/(1+d_center)) * (1 + α_transit*transit) * (1 + α_pop*pop)
    v_base::Float64 = 5.0             # PLN/m², rural baseline near Pobiedziska
    k_center::Float64 = 9.0           # centrality premium (town center ~10x rural)
    alpha_transit::Float64 = 0.20     # transit premium — Debrezion et al. (2007), DOI:10.1007/s11146-007-9032-z
    alpha_pop::Float64 = 0.10         # agglomeration factor — Combes et al. (2012), Econometrica 80(5)

    # Development pressure thresholds
    dev_threshold::Float64 = 0.6      # pressure above which land transitions
    w_pop::Float64 = 0.3              # weight: nearby population
    w_road::Float64 = 0.2             # weight: road access
    w_value::Float64 = 0.3            # weight: value/build cost ratio
    w_zone::Float64 = 0.2             # weight: zone penalty
    build_cost::Float64 = 3000.0      # PLN/m² construction cost

    # Resident satisfaction weights (sum to 1.0)
    w_commute::Float64 = 0.35
    w_rent::Float64 = 0.30
    w_green::Float64 = 0.15
    w_service::Float64 = 0.20
    satisfaction_threshold::Float64 = 0.3
    relocation_rate::Float64 = 0.10   # max fraction relocating per step

    # Transport
    bus_reoptimize_interval::Int = 2  # re-optimize routes every 2 steps (semi-annually)
    mode_stability_threshold::Float64 = 0.6  # min fraction of stable agents to allow optimization
    bus_stop_spacing_m::Float64 = 500.0
    bus_budget::Float64 = 100000.0    # annual transit budget (PLN)

    # Dynamic budget formula: budget = base + per_capita × pop + per_passenger × daily_riders
    # Uses grid population (real-world count from OSM buildings, not agent count).
    # Activated when any BUS_BUDGET_BASE/PER_CAPITA/PER_PASSENGER ENV var is set.
    bus_budget_base::Float64 = 80_000.0        # fixed overhead (depot, admin, PLN/year)
    bus_budget_per_capita::Float64 = 15.0      # PLN per person per year
    bus_budget_per_passenger::Float64 = 10.0   # PLN per daily rider per year
    bus_budget_dynamic::Bool = true              # dynamic budget grows with population (default on)
    bus_f_min::Float64 = 2.0          # min frequency (trips/day) if route active
    bus_f_max::Float64 = 20.0         # max frequency (trips/day)
    bus_cost_per_trip_km::Float64 = 15.0  # PLN per trip-km
    max_candidate_routes::Int = 15

    # Peak/off-peak frequency split
    # Peak = morning (7-9) + evening (16-18) commute hours = 4h total
    # Off-peak = rest of operating day (6-22 minus peak) = 12h
    peak_hours::Float64 = 4.0           # total peak hours per day
    offpeak_hours::Float64 = 12.0       # total off-peak operating hours
    bus_f_min_peak::Float64 = 1.0       # min trips/hr during peak
    bus_f_max_peak::Float64 = 6.0       # max trips/hr during peak (every 10 min)
    bus_f_min_offpeak::Float64 = 0.5    # min trips/hr off-peak
    bus_f_max_offpeak::Float64 = 3.0    # max trips/hr off-peak

    # Transfer modeling
    transfer_penalty_min::Float64 = 5.0    # psychological + wait cost per transfer (min)
    max_transfers::Int = 1                  # max allowed transfers
    transfer_walk_max_m::Float64 = 200.0   # max walk distance between transfer stops

    # Phase 14B: Ridership feedback loop
    # Coverage blending α decays from 1.0 to alpha_min over optimization cycles.
    # At α=1.0, coverage is pure population proximity; at α=0.5, half comes from
    # observed ridership data (boardings+alightings from previous simulation steps).
    ridership_blend_alpha_min::Float64 = 0.5   # min weight for population coverage
    ridership_blend_decay::Float64 = 0.1       # alpha decay per optimization cycle

    # Phase 14C: Transfer coverage discount
    # Routes with all shared stops (transfer-dependent) get discounted coverage.
    # Range: [transfer_coverage_discount, 1.0]. 0.6 = 40% discount for pure transfer routes.
    transfer_coverage_discount::Float64 = 0.6

    # Phase 14D: Demand-responsive frequency
    # Small MILP weight nudging peak frequency allocation toward high-demand routes.
    # Keeps the optimizer from spreading frequency evenly regardless of ridership.
    demand_freq_weight::Float64 = 0.001

    # School proximity weight (opt-in, default 0 — satisfaction formula unchanged)
    # When enabled (w_school > 0), represents households with children.
    # School utility: 1 - clamp(d_nearest_school_km / school_max_km, 0, 1)
    w_school::Float64 = 0.0

    # ── Agent behavior constants ──────────────────────────────────────────────
    # Previously hardcoded magic numbers, now configurable for sensitivity analysis.

    # Walking speed: Bohannon (1997) "Comfortable and maximum walking speed of
    #   adults aged 20-79 years", Age and Ageing 26(1):15-19. Mean 4.5-5.5 km/h.
    walk_speed_kmh::Float64 = 5.0

    # Bus in-vehicle speed: lower than car due to stops every 500m.
    # MZK Poznań reports 18-22 km/h average for intra-city, 25-30 km/h suburban.
    # Source: ZTM Poznań 2023 operational report.
    bus_ride_speed_kmh::Float64 = 25.0

    # Max acceptable walking commute: ~15 min ≈ 1.25 km.
    # Source: Daniels & Mulley (2013) "Explaining walking distance to public
    #   transport", J. Transport & Land Use 6(2):5-20.
    walk_max_min::Float64 = 15.0

    # Average walk to bus stop (one-way): 300m typical for suburban bus networks.
    # Source: El-Geneidy et al. (2014) "New evidence on walking distances to
    #   transit stops", Transportation Research Record 2403(1):70-79.
    walk_to_stop_km::Float64 = 0.3

    # Bus operating hours: 6:00-22:00 = 16 hours/day.
    # Standard for Polish gmina bus systems (ZTM/MZK operating hours).
    bus_operating_hours::Float64 = 16.0

    # Walk to train station: ~1 km at 5 km/h = 12 min.
    # Captures the typical access time for suburban rail in Poland (PKP/KW stops).
    walk_to_train_min::Float64 = 12.0

    # Train wait time: half of regional headway (~30 min) = 15 min.
    # Source: Koleje Wielkopolskie 2024 timetable (Poznań suburban: 2 trains/hr peak).
    train_wait_min::Float64 = 15.0

    # Max walk distance to qualify for train access.
    # Source: Cervero (2001) "Walk-and-Ride: Factors Influencing Pedestrian
    #   Access to Transit", J. Public Transportation 3(4):1-23.
    train_access_km::Float64 = 1.0

    # Commute misery threshold: satisfaction → 0 when commute ≥ this value.
    # Source: Stutzer & Frey (2008) "Stress That Doesn't Pay: The Commuting
    #   Paradox", Scandinavian J. Economics 110(2):339-366. 90 min one-way.
    commute_misery_min::Float64 = 90.0

    # Maximum acceptable school distance (Polish gmina obligation radius).
    # Source: Polish Education Law (Prawo oświatowe, Art. 39), gminas must
    #   provide transport if school > 3 km for grades 1-4.
    school_max_km::Float64 = 3.0

    # Population growth rate per simulation step (~1% per quarter ≈ 4% annual).
    # Accelerated 2× from real GUS data (gmina Pobiedziska ~2%/year 2010-2020)
    # to make simulation dynamics visible while keeping growth realistic.
    growth_rate_per_step::Float64 = 0.01

    # Agent cap: when > 0, limits the number of Resident agents in the simulation.
    # Excess population is represented via agent weights (each agent represents
    # multiple households). Dramatically reduces compute cost while preserving
    # aggregate behavior. Set via MAX_AGENTS env var.
    max_agents::Int = 0

    # ── Organic growth lifecycle (Phase 18) ──────────────────────────────
    #
    # Two-pool agent system: mature (stable population) + young (growth frontier).
    # Young agents spawn on overcrowding, find settlement sites, build if needed,
    # then promote to mature after maturation period. GC merges similar mature
    # agents to free slots for promotion.
    max_mature::Int = 1000               # max agents in the stable pool
    max_young::Int = 1000                # max agents in the growth frontier pool
    merge_interval::Int = 4              # GC merge every N steps
    merge_income_tolerance::Float64 = 0.3  # relative income diff for "similar" agents
    construction_radius_cells::Int = 2   # ~100m at 50m/cell — search radius for construction sites
    min_maturation_steps::Int = 8        # young must exist ≥8 steps (~2 years) before promotion

    # ── Growth corridor routes (Phase 19) ──────────────────────────────
    #
    # Policy-driven bus routes connecting growing villages to town center
    # or train stations. Reserved budget ensures villages get service even
    # when city-center routes are more cost-efficient. This is a public
    # service obligation, not a profit-driven decision.
    corridor_budget_fraction::Float64 = 0.25     # 25% of total bus budget reserved for corridors
    max_corridor_routes::Int = 2                  # max active corridor routes at any time
    corridor_min_population::Int = 50             # min population for village to trigger corridor
    corridor_growth_lookback::Int = 8             # steps to check for positive growth trend
    corridor_graduation_ridership::Float64 = 50.0 # daily ridership to graduate corridor → regular route
    corridor_coverage_radius_m::Float64 = 1000.0  # cells within this radius of a stop are "covered"

    # ── Commercial construction (Phase 20A) ──────────────────────────────
    #
    # When population clusters lack local shops, trigger SHOP construction.
    # Follows the Polish village pattern: first sklep spożywczy appears once
    # ~80 people have settled, then larger retail as density grows.
    commercial_trigger_population::Int = 80        # cluster pop needed to trigger shop
    commercial_trigger_shop_distance_cells::Int = 8  # ~400m — min gap to nearest existing SHOP
    commercial_cluster_radius_cells::Int = 6       # ~300m — radius for pop aggregation
    commercial_check_interval::Int = 2             # check every 2 steps (semi-annually)
    commercial_max_per_step::Int = 2               # max shops built per step
    commercial_jobs_village::Int = 5               # sklep spożywczy
    commercial_jobs_suburban::Int = 15             # mixed retail strip
    commercial_jobs_center::Int = 30               # full commercial
    commercial_area_village_m2::Float64 = 150.0    # small village shop footprint
    commercial_area_suburban_m2::Float64 = 400.0   # suburban retail strip
    commercial_area_center_m2::Float64 = 800.0     # town center commercial

    # ── Route diversity constraints ──────────────────────────────────────
    #
    # Prevents near-duplicate routes that waste budget. Two metrics:
    # - Jaccard: stop-level similarity (shared unique stop nodes / union)
    # - Path overlap: Szymkiewicz-Simpson on undirected path edges
    #   (containment-based — flags a short feeder sharing 80% of a long loop)
    max_route_jaccard::Float64 = 0.35       # Jaccard stop similarity → MILP mutual exclusion
    max_path_overlap::Float64 = 0.4         # Szymkiewicz-Simpson path edge overlap → mutual exclusion

    # ── Municipal budget (Phase 20B) ──────────────────────────────────────
    #
    # Property-tax-based municipal revenue replaces the simple dynamic budget.
    # Creates feedback: transit → higher land values → more tax → more transit.
    # Calibrated to Polish gmina data (GUS 2022, gmina Pobiedziska ~20k pop).
    municipal_budget_enabled::Bool = false            # opt-in (preserves existing behavior)
    property_tax_rate::Float64 = 0.0015              # 0.15% of assessed value/m² (property tax + PIT share)
    income_tax_per_capita::Float64 = 150.0           # PLN/year PIT share to gmina
    transit_budget_fraction::Float64 = 0.10          # Polish gminas spend 8-15% on transport
    transit_budget_min::Float64 = 50_000.0           # floor: min viable transit budget (PLN)
    transit_budget_max::Float64 = 2_000_000.0        # ceiling: prevents runaway feedback

    # ── Settlement model (Phase 16) ────────────────────────────────────────
    #
    # Cell capacity: maximum population a cell can hold, derived from building
    # stock (building_area_m2 / area_per_person_m2) or distance-based fallback.
    # Source: GUS 2021 avg dwelling space 29 m²/person, ~35 m² gross.
    area_per_person_m2::Float64 = 35.0        # m² gross floor area per resident
    default_capacity_center::Int = 40         # fallback for center (<1km), ~4-story building
    default_capacity_middle::Int = 12         # fallback for middle ring (1-3km), terraced house
    default_capacity_outer::Int = 4           # fallback for outer ring (>3km), single-family
    min_capacity::Int = 2                     # absolute minimum (at least one household)

    # Capacity growth: near-full cells with high dev pressure can expand.
    # occupancy >= capacity_growth_occupancy AND dev_pressure >= dev_threshold
    # → capacity grows by capacity_growth_rate each step.
    capacity_growth_rate::Float64 = 0.1       # 10% capacity increase per step when triggered
    capacity_growth_occupancy::Float64 = 0.8  # min occupancy fraction to trigger growth

    # Settlement attractiveness weights (used for weighted placement)
    # Higher weight = more attractive for new residents.
    settle_w_service::Float64 = 0.20          # SHOP fraction in neighborhood
    settle_w_transit::Float64 = 0.15          # transit quality (stop proximity × frequency)
    settle_w_green::Float64 = 0.10            # green space fraction
    settle_w_center::Float64 = 0.15           # centrality (1 / (1 + d_center))
    settle_w_road::Float64 = 0.10             # road access (nearest_node > 0)
    settle_w_crowd::Float64 = 0.15            # crowding penalty (1 - occupancy)
    settle_w_price::Float64 = 0.15            # affordability (inverse land value)

    # Park-density interaction: parks soften crowding penalty.
    # When green_frac > threshold, crowding penalty reduced by relief factor.
    # Source: McCord et al. (2014) — apartments near parks +42-49% premium
    green_crowd_threshold::Float64 = 0.15     # min green fraction for relief
    green_crowd_relief::Float64 = 0.3         # 30% reduction in crowding penalty near parks

    # Settlement sharpness: temperature parameter for softmax sampling.
    # Higher β → more deterministic (always pick best cell).
    # Lower β → more exploration (spread across eligible cells).
    settlement_beta::Float64 = 5.0

    # School distance constraint for settlement eligibility.
    # When true, cells beyond school_max_km from nearest school are excluded.
    # Source: 2023 Polish spatial planning reform — 1500m/3000m for new development.
    enforce_school_distance::Bool = false

    # Transit quality reference: max observed boardings for normalization.
    # Auto-computed at runtime; this is a fallback if no transit data exists.
    transit_ridership_reference::Float64 = 100.0

    # Transport mode: :full runs MILP optimizer each reoptimize interval.
    # :growth freezes routes after init bootstrap — fast growth-only simulation.
    transport_mode::Symbol = :full

    # Density satisfaction: weight for occupancy comfort in satisfaction formula.
    # High occupancy (>80% of capacity) reduces satisfaction.
    w_density::Float64 = 0.10

    # External employment centers (populated from YAML external_cities section)
    external_cities::Vector{ExternalCity} = ExternalCity[]

    # Generalized cost mode choice parameters
    #
    # Mode choice uses generalized cost: GC = VOT × time + monetary_cost
    # Agent chooses mode with lowest GC (subject to feasibility constraints).
    #
    # VOT (value of travel time): PLN per minute
    # Source: Kłos-Adamkiewicz (2021) "Generalized Cost of Daily Trips on the Example
    #   of Public Transport and Private Car Selection", Springer.
    #   Polish Ministry of Infrastructure 2018: 34.38 PLN/hr for work travel time.
    vot_pln_per_min::Float64 = 0.57    # 34.38 PLN/hr ÷ 60
    #
    # In-vehicle time multiplier for transit (bus/train) passengers.
    # Transit time perceived as fraction of car driving time because passengers can
    # read, use phone, rest instead of actively driving.
    # Source: Litman (2023) "Travel Time Costs", Victoria Transport Policy Institute:
    #   car driver VOT 25-50% of wage, transit passenger 20-35% → ratio ~0.8-0.9
    # Also: Wardman et al. (2016) "Valuation of travel time savings",
    #   Journal of Transport Economics & Policy 50(1): bus IVT valued at 80-90% of car
    ivt_multiplier_transit::Float64 = 0.85
    #
    # Car costs: effective speed + parking time + monetary cost per km
    # Speed: GDDKiA 2022, average Polish urban speed 25-35 km/h including stops
    # Parking: NCHRP Report 684, 3-10 min depending on density
    # Cost/km: fuel 0.50 + depreciation 0.30 + insurance 0.15 + maintenance 0.10 + parking 0.10
    #   Source: "Costs of Owning a Car in Poland" 2024 (~1 PLN/km baseline,
    #   +15% for 2024 insurance increases per WBJ)
    car_speed_kmh::Float64 = 30.0      # effective door-to-door urban speed
    car_parking_min::Float64 = 5.0     # finding parking + walking from parking lot
    car_cost_per_km::Float64 = 1.15    # PLN per km (round-trip uses d_km × 2)
    #
    # Bus costs: monthly pass amortized per trip
    # Source: Statista/GUS: Polish monthly bus pass 90-130 PLN. Small-town ~100 PLN.
    #   100 PLN ÷ 40 trips/month (20 workdays × 2) = 2.50 PLN/trip
    bus_cost_per_trip::Float64 = 2.50
    #
    # Train costs: regional rail ticket
    # Source: Koleje Wielkopolskie 2024 tariff: Pobiedziska→Poznań ~8.50 PLN
    #   Monthly pass ~320 PLN ÷ 40 trips = 8.00 PLN/trip
    train_cost_per_trip::Float64 = 8.00
    #
    # Cycle costs: e-bike electricity only
    # ~0.5 kWh/100km × 1.0 PLN/kWh + battery wear ≈ 0.02 PLN/km
    cycle_cost_per_km::Float64 = 0.02

    # Cycling
    # E-bike default: Poland's e-bike adoption growing fast (GUS 2023: 12% of new bike sales).
    # For forward-looking sustainability model, e-bike represents realistic cycling ceiling.
    cycle_speed_kmh::Float64 = 15.0    # e-bike average speed in urban setting with stops
    cycle_max_min::Float64 = 30.0      # max acceptable cycling commute (minutes)
    cycle_preference::Float64 = 0.3    # fraction of population willing to cycle (age/fitness)

    # Energy per transport mode (kWh per passenger-km)
    # Sources cited in comments below. All values are "well-to-wheel" (grid electricity for EVs).
    #
    # Walk: Ainsworth et al. (2011) "Compendium of Physical Activities"
    #   Medicine & Science in Sports & Exercise 43(8):1575-1581
    #   MET 3.5 for walking 5 km/h → ~70 kcal/km → 0.05 kWh/km net above BMR
    energy_walk::Float64 = 0.05
    #
    # E-bike: Fishman & Cherry (2016) "E-bikes in the Mainstream"
    #   Transport Reviews 36(1):72-91. Battery: 0.5-1.5 kWh/100km
    energy_cycle::Float64 = 0.01
    #
    # EV car: Messagie (2014) "Life Cycle Analysis of Climate Impact of EVs"
    #   Transport & Environment. Updated with ADAC 2023 real-world EV tests.
    #   Polish car mix (VW ID.3: 16.7, Hyundai Kona: 18.2 kWh/100km)
    energy_car::Float64 = 0.18
    #
    # Electric bus: Gallet et al. (2018) "Estimation of energy demand of electric buses"
    #   Applied Energy 230:1314-1325. ~1.0 kWh/km vehicle ÷ 25 avg passengers
    energy_bus::Float64 = 0.04
    #
    # Regional train: González-Gil et al. (2014) "Systems approach to reduce rail energy"
    #   Energy Conversion & Management 80:509-524. Confirmed by UTK Poland 2023:
    #   EN76 Impuls ~4 kWh/km ÷ 80 avg passengers
    energy_train::Float64 = 0.05

    # ── Agent demographics (Phase 20C/D) ──────────────────────────────────
    #
    # Four household types with different shares, cycling willingness, and
    # relocation rates. Creates realistic heterogeneity: families need schools,
    # retirees can't cycle, young professionals prefer urban living.
    demo_share_young_professional::Float64 = 0.25
    demo_share_family::Float64 = 0.35
    demo_share_couple::Float64 = 0.20
    demo_share_retiree::Float64 = 0.20
    # Type-specific cycling willingness (fraction willing to cycle)
    demo_cycle_pref_young_professional::Float64 = 0.60
    demo_cycle_pref_family::Float64 = 0.15
    demo_cycle_pref_couple::Float64 = 0.30
    demo_cycle_pref_retiree::Float64 = 0.0   # retirees cannot cycle
    # Type-specific relocation rates (max fraction per step)
    demo_reloc_rate_young_professional::Float64 = 0.20   # high mobility
    demo_reloc_rate_family::Float64 = 0.05               # very stable
    demo_reloc_rate_couple::Float64 = 0.10               # moderate
    demo_reloc_rate_retiree::Float64 = 0.03              # very low

    # ── Congestion feedback (Phase 12A) ──────────────────────────────────
    #
    # BPR (Bureau of Public Roads) volume-delay function:
    #   t_congested = t_free × (1 + α × (V/C)^β)
    # Source: Bureau of Public Roads (1964); calibration by Spiess (1990),
    #   "Conical Volume-Delay Functions", Transportation Science 24(2):153-158.
    #
    # Standard BPR parameters: α=0.15, β=4.0.
    # These match the "soft knee" behavior: travel time increases slowly
    # until V/C > 0.8, then rises steeply.
    bpr_alpha::Float64 = 0.15
    bpr_beta::Float64 = 4.0

    # Ring definitions for aggregated congestion computation.
    # Each ring covers a distance band from center; capacity is derived
    # from road network length within the ring.
    #
    # Ring boundaries (km from center): [0, 1, 3, 5, ∞)
    # Represents: center (0-1), inner suburb (1-3), outer suburb (3-5), rural (5+)
    congestion_ring_km::NTuple{3, Float64} = (1.0, 3.0, 5.0)

    # Base road capacity per km of road (vehicles per day, both directions).
    # Source: HCM (Highway Capacity Manual, 7th ed., 2022), Table 12-1:
    #   - Urban collector: ~8,000-15,000 AADT per lane
    #   - Local street: ~2,000-5,000 AADT
    #   - Polish small-town average: ~5,000 AADT (GDDKiA GPR 2022)
    # We use a blended figure per km of road network, not per lane.
    road_capacity_per_km::Float64 = 5000.0
end

"""
    load_config(location::String="pobiedziska") -> SimConfig

Load config from `locations/<location>.yml`, falling back to defaults if missing.
The YAML file can override: name, center_lat, center_lon, area_size_km.

The `location` argument becomes `location_key` (used for file paths/caching).
The YAML `name` field becomes `location_name` (used for display/titles).
"""
function load_config(location::String="pobiedziska")
    cfg = SimConfig(location_key = location, location_name = location)
    config_path = joinpath(@__DIR__, "..", "..", "locations", "$(location).yml")

    if isfile(config_path)
        data = YAML.load_file(config_path)
        haskey(data, "name") && (cfg.location_name = data["name"])
        haskey(data, "center_lat") && (cfg.center_lat = Float64(data["center_lat"]))
        haskey(data, "center_lon") && (cfg.center_lon = Float64(data["center_lon"]))
        haskey(data, "area_size_km") && (cfg.area_size_km = Float64(data["area_size_km"]))

        # Parse external employment centers
        if haskey(data, "external_cities")
            cities = ExternalCity[]
            for c in data["external_cities"]
                # YAML null (~) parses as `nothing` — means no train connection
                train = get(c, "train_time_min", nothing)
                train_val = train === nothing ? nothing : Float64(train)
                push!(cities, ExternalCity(
                    get(c, "name", ""),
                    get(c, "population", 0),
                    get(c, "jobs", 0),
                    train_val,
                    Float64(get(c, "car_time_min", 60)),
                ))
            end
            cfg.external_cities = cities
        end
    else
        @warn "Config file not found, using defaults" path=config_path
    end

    return cfg
end

"""
    apply_overrides!(cfg::SimConfig, data::Dict)

Apply key-value overrides from a Dict to a SimConfig. Keys must match
SimConfig field names exactly. Unknown keys and unconvertible values
(e.g. NTuple, Vector{ExternalCity}) are silently skipped.
"""
function apply_overrides!(cfg::SimConfig, data::Dict)
    for (key, value) in data
        sym = Symbol(key)
        hasfield(SimConfig, sym) || continue
        T = fieldtype(SimConfig, sym)
        try
            if T === Symbol
                # convert(Symbol, "growth") throws MethodError — handle explicitly
                setfield!(cfg, sym, Symbol(value))
            else
                setfield!(cfg, sym, convert(T, value))
            end
        catch
            # Skip unconvertible types (NTuple, Vector{ExternalCity}, etc.)
        end
    end
    return cfg
end

"""
    load_scenario(path::String) -> (config::SimConfig, scenario::Dict)

Load a scenario YAML file. The `location` key selects the base location
config from `locations/<location>.yml`, then remaining keys are applied
as SimConfig field overrides. Non-SimConfig keys (e.g. `task`, `sweep`,
`policy_packages`) are preserved in the returned scenario dict for
script-specific use.

Example YAML:
```yaml
location: pobiedziska
total_steps: 80
seed: 42
bus_budget: 100000
```
"""
function load_scenario(path::String)
    data = YAML.load_file(path)
    location = get(data, "location", "pobiedziska")
    cfg = load_config(location)
    apply_overrides!(cfg, data)
    return (config=cfg, scenario=data)
end
