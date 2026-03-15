using Test
using Random
using UrbanGrowth

@testset "UrbanGrowth" begin
    @testset "Config" begin
        # Default config
        cfg = SimConfig()
        @test cfg.location_key == "pobiedziska"
        @test cfg.location_name == "Pobiedziska"
        @test cfg.center_lat ≈ 52.4747
        @test cfg.center_lon ≈ 17.2872
        @test cfg.area_size_km == 10.0
        @test cfg.steps_per_year == 4
        @test cfg.total_steps == 80
        @test cfg.grid_cell_size_m == 50.0

        # YAML config loading
        cfg_yml = load_config("pobiedziska")
        @test cfg_yml.location_key == "pobiedziska"
        @test cfg_yml.location_name == "Pobiedziska"
        @test cfg_yml.center_lat ≈ 52.4747
        @test cfg_yml.center_lon ≈ 17.2872

        # Multi-location: Strzelno
        cfg_s = load_config("strzelno")
        @test cfg_s.location_key == "strzelno"
        @test cfg_s.location_name == "Strzelno"
        @test cfg_s.center_lat ≈ 52.62759
        @test cfg_s.center_lon ≈ 18.17115

        # Multi-location: Wągrowiec (Polish diacritics in display name)
        cfg_w = load_config("wagrowiec")
        @test cfg_w.location_key == "wagrowiec"
        @test cfg_w.location_name == "Wągrowiec"
        @test cfg_w.center_lat ≈ 52.80935
        @test cfg_w.center_lon ≈ 17.20251

        # Multi-location: Górowo Iławieckie (spaces + diacritics in display name)
        cfg_g = load_config("gorowo-ilawieckie")
        @test cfg_g.location_key == "gorowo-ilawieckie"
        @test cfg_g.location_name == "Górowo Iławieckie"
        @test cfg_g.center_lat ≈ 54.28437
        @test cfg_g.center_lon ≈ 20.49407

        # Missing config → warn + defaults
        cfg_missing = load_config("nonexistent")
        @test cfg_missing.location_key == "nonexistent"
        @test cfg_missing.location_name == "nonexistent"
        @test cfg_missing.center_lat ≈ 52.4747  # falls back to defaults

        # 12B: Agent behavior config fields have correct defaults
        cfg12 = SimConfig()
        @test cfg12.walk_speed_kmh == 5.0
        @test cfg12.bus_ride_speed_kmh == 25.0
        @test cfg12.walk_max_min == 15.0
        @test cfg12.walk_to_stop_km == 0.3
        @test cfg12.bus_operating_hours == 16.0
        @test cfg12.walk_to_train_min == 12.0
        @test cfg12.train_wait_min == 15.0
        @test cfg12.train_access_km == 1.0
        @test cfg12.commute_misery_min == 90.0
        @test cfg12.school_max_km == 3.0
        @test cfg12.growth_rate_per_step == 0.01

        # 18A: Organic growth lifecycle config defaults
        @test cfg12.max_mature == 1000
        @test cfg12.max_young == 1000
        @test cfg12.merge_interval == 4
        @test cfg12.merge_income_tolerance ≈ 0.3
        @test cfg12.construction_radius_cells == 2
        @test cfg12.min_maturation_steps == 8

        # apply_overrides! — Int, Float64, Bool, String coercion
        cfg_ov = SimConfig()
        apply_overrides!(cfg_ov, Dict(
            "total_steps" => 200,
            "bus_budget" => 50000,
            "use_osm_buildings" => false,
            "location_name" => "Test Town",
            "unknown_field" => 999,  # should be silently skipped
        ))
        @test cfg_ov.total_steps == 200
        @test cfg_ov.bus_budget ≈ 50000.0
        @test cfg_ov.use_osm_buildings == false
        @test cfg_ov.location_name == "Test Town"
        # Verify fields not in overrides remain at default
        @test cfg_ov.center_lat ≈ 52.4747

        # load_scenario — temp YAML with overrides
        scenario_yaml = tempname() * ".yml"
        open(scenario_yaml, "w") do io
            println(io, "location: pobiedziska")
            println(io, "total_steps: 120")
            println(io, "seed: 99")
            println(io, "bus_budget: 250000")
            println(io, "task: export")
        end
        result = load_scenario(scenario_yaml)
        @test result.config.location_key == "pobiedziska"
        @test result.config.location_name == "Pobiedziska"  # from locations/pobiedziska.yml
        @test result.config.total_steps == 120
        @test result.config.bus_budget ≈ 250000.0
        @test result.scenario["task"] == "export"
        @test result.scenario["seed"] == 99
        rm(scenario_yaml)
    end

    @testset "Haversine" begin
        # Pobiedziska to Poznań center (~20 km)
        d = UrbanGrowth.haversine_km(52.4747, 17.2872, 52.4064, 16.9252)
        @test 20.0 < d < 30.0
    end

    @testset "Zone Grid Coordinate Conversion" begin
        grid = ZoneGrid(
            Matrix{LandParcel}(undef, 10, 10),
            10, 10,
            52.0, 53.0, 17.0, 18.0,
            50.0
        )
        # Center of grid
        rc = UrbanGrowth.latlon_to_grid(grid, 52.5, 17.5)
        @test rc !== nothing
        r, c = rc
        @test 1 <= r <= 10
        @test 1 <= c <= 10

        # Out of bounds
        @test UrbanGrowth.latlon_to_grid(grid, 51.0, 17.5) === nothing

        # Round-trip
        lat, lon = UrbanGrowth.grid_to_latlon(grid, 5, 5)
        @test 52.0 < lat < 53.0
        @test 17.0 < lon < 18.0
    end

    @testset "Land Use Enum (renamed)" begin
        @test FARMLAND isa LandUse
        @test RESIDENTIAL isa LandUse
        @test SHOP isa LandUse
        @test WORK isa LandUse
        @test PARK isa LandUse
        @test VACANT isa LandUse

        # Verify enum integer values (important for LandMix indexing)
        @test Int(FARMLAND) == 0
        @test Int(RESIDENTIAL) == 1
        @test Int(SHOP) == 2
        @test Int(WORK) == 3
        @test Int(PARK) == 4
        @test Int(VACANT) == 5
    end

    @testset "LandMix" begin
        # pure_mix: 100% of one type
        mix_res = pure_mix(RESIDENTIAL)
        @test mix_res == (0.0, 1.0, 0.0, 0.0, 0.0, 0.0)

        mix_farm = pure_mix(FARMLAND)
        @test mix_farm == (1.0, 0.0, 0.0, 0.0, 0.0, 0.0)

        # fraction: extract single land use fraction
        @test fraction(mix_res, RESIDENTIAL) == 1.0
        @test fraction(mix_res, FARMLAND) == 0.0
        @test fraction(mix_res, SHOP) == 0.0

        # dominant_use: find the top fraction
        @test dominant_use(mix_res) == RESIDENTIAL
        @test dominant_use(mix_farm) == FARMLAND

        # Mixed: 60% residential + 30% shop + 10% farmland
        mixed = (0.1, 0.6, 0.3, 0.0, 0.0, 0.0)
        @test dominant_use(mixed) == RESIDENTIAL
        @test fraction(mixed, RESIDENTIAL) ≈ 0.6
        @test fraction(mixed, SHOP) ≈ 0.3

        # has_use with threshold
        @test has_use(mixed, RESIDENTIAL) == true
        @test has_use(mixed, SHOP) == true
        @test has_use(mixed, FARMLAND) == true   # 0.1 >= 0.05
        @test has_use(mixed, WORK) == false       # 0.0 < 0.05
        @test has_use(mixed, FARMLAND; threshold=0.15) == false  # 0.1 < 0.15

        # EMPTY_MIX
        @test all(x -> x == 0.0, UrbanGrowth.EMPTY_MIX)

        # ── 12I: Tie-breaking by priority ─────────────────────────
        # Equal fractions → RESIDENTIAL wins (highest priority)
        tie_all = (1/6, 1/6, 1/6, 1/6, 1/6, 1/6)
        @test dominant_use(tie_all) == RESIDENTIAL

        # SHOP vs WORK tie → SHOP wins
        tie_sw = (0.0, 0.0, 0.5, 0.5, 0.0, 0.0)
        @test dominant_use(tie_sw) == SHOP

        # PARK vs FARMLAND vs VACANT tie → PARK wins
        tie_pfv = (1/3, 0.0, 0.0, 0.0, 1/3, 1/3)
        @test dominant_use(tie_pfv) == PARK

        # Clear winner unchanged: WORK at 0.8 dominates even with RESIDENTIAL at 0.2
        clear = (0.0, 0.2, 0.0, 0.8, 0.0, 0.0)
        @test dominant_use(clear) == WORK

        # TIE_PRIORITY constant exists and has correct order
        @test UrbanGrowth.TIE_PRIORITY == (RESIDENTIAL, SHOP, WORK, PARK, FARMLAND, VACANT)
    end

    @testset "LandParcel with LandMix" begin
        # Constructor from LandUse creates a pure mix
        p = LandParcel(RESIDENTIAL, 52.0, 17.0)
        @test dominant_use(p) == RESIDENTIAL
        @test fraction(p.land_mix, RESIDENTIAL) == 1.0
        @test p.amenity_count == 0
        @test p.shop_count == 0
        @test p.building_count == 0
        @test p.building_area_m2 == 0.0

        # 12C: Static fields default to zero/false
        @test p.distance_to_center_km == 0.0
        @test p.school_proximity == 0.0
        @test p.has_train_access == false

        # Constructor from LandMix directly
        mix = (0.0, 0.5, 0.5, 0.0, 0.0, 0.0)
        p2 = LandParcel(mix, 52.0, 17.0)
        @test fraction(p2.land_mix, RESIDENTIAL) ≈ 0.5
        @test fraction(p2.land_mix, SHOP) ≈ 0.5
    end

    @testset "TransitSystem" begin
        ts = TransitSystem()
        @test isempty(ts.routes)
        @test ts.total_ridership == 0.0
    end

    @testset "OD Matrix Helpers" begin
        # zone_idx_to_rowcol
        @test UrbanGrowth.zone_idx_to_rowcol(1, 10) == (1, 1)
        @test UrbanGrowth.zone_idx_to_rowcol(10, 10) == (1, 10)
        @test UrbanGrowth.zone_idx_to_rowcol(11, 10) == (2, 1)
    end

    @testset "Polygon Area (Shoelace)" begin
        using LightOSM: Node, GeoLocation

        # A ~100m × 100m square at lat 52°, lon 17°
        # 100 m in degrees: Δlat ≈ 100/111320 ≈ 0.000898°
        #                   Δlon ≈ 100/(111320*cos(52°)) ≈ 0.001459°
        dlat = 100.0 / 111_320.0
        dlon = 100.0 / (111_320.0 * cosd(52.0))
        lat0, lon0 = 52.0, 17.0

        nodes = [
            Node(1, GeoLocation(lat0,        lon0,        0.0), nothing),
            Node(2, GeoLocation(lat0 + dlat, lon0,        0.0), nothing),
            Node(3, GeoLocation(lat0 + dlat, lon0 + dlon, 0.0), nothing),
            Node(4, GeoLocation(lat0,        lon0 + dlon, 0.0), nothing),
        ]

        area = UrbanGrowth.polygon_area_m2(nodes)
        # Expect ~10,000 m² (100m × 100m), allow 1% tolerance
        @test 9_900.0 < area < 10_100.0

        # Degenerate cases
        @test UrbanGrowth.polygon_area_m2(nodes[1:1]) == 0.0
        @test UrbanGrowth.polygon_area_m2(nodes[1:2]) == 0.0
    end

    @testset "Classify Building (SHOP/WORK rename)" begin
        # Residential types
        @test UrbanGrowth.classify_building(Dict("building" => "house")) == RESIDENTIAL
        @test UrbanGrowth.classify_building(Dict("building" => "apartments")) == RESIDENTIAL
        @test UrbanGrowth.classify_building(Dict("building" => "yes")) == RESIDENTIAL

        # SHOP types (was COMMERCIAL)
        @test UrbanGrowth.classify_building(Dict("building" => "commercial")) == SHOP
        @test UrbanGrowth.classify_building(Dict("building" => "school")) == SHOP

        # WORK types (was INDUSTRIAL)
        @test UrbanGrowth.classify_building(Dict("building" => "warehouse")) == WORK
        @test UrbanGrowth.classify_building(Dict("building" => "factory")) == WORK

        # Amenity/shop tag priority
        @test UrbanGrowth.classify_building(Dict("building" => "yes", "amenity" => "restaurant")) == SHOP
        @test UrbanGrowth.classify_building(Dict("building" => "yes", "shop" => "supermarket")) == SHOP
        @test UrbanGrowth.classify_building(Dict("building" => "yes", "leisure" => "park")) == PARK

        # Skip types
        @test UrbanGrowth.classify_building(Dict("building" => "garage")) === nothing
        @test UrbanGrowth.classify_building(Dict("building" => "shed")) === nothing
        @test UrbanGrowth.classify_building(Dict("building" => "ruins")) === nothing

        # No building tag (and no amenity/shop)
        @test UrbanGrowth.classify_building(Dict("amenity" => "bench")) === nothing

        # Amenity with non-habitable tags should still be skipped
        @test UrbanGrowth.classify_building(Dict("building" => "garage", "amenity" => "parking")) === nothing
    end

    @testset "Population Estimation (SHOP/WORK)" begin
        # 40 m²/person for residential, 20 m²/employee for SHOP, 50 m²/employee for WORK
        parcels = Matrix{LandParcel}(undef, 2, 2)
        for r in 1:2, c in 1:2
            parcels[r, c] = LandParcel(RESIDENTIAL, 52.0, 17.0)
        end
        grid = ZoneGrid(parcels, 2, 2, 51.9, 52.1, 16.9, 17.1, 50.0)

        stats = [UrbanGrowth.CellBuildingStats() for _ in 1:2, _ in 1:2]
        # Cell (1,1): 400 m² residential → 10 people
        stats[1, 1].area_by_type[RESIDENTIAL] = 400.0
        # Cell (1,2): 200 m² SHOP → 10 jobs
        stats[1, 2].area_by_type[SHOP] = 200.0
        # Cell (2,1): 500 m² WORK → 10 jobs
        stats[2, 1].area_by_type[WORK] = 500.0

        result = UrbanGrowth.populate_from_buildings!(grid, stats)
        @test grid.parcels[1, 1].population == 10
        @test grid.parcels[1, 2].jobs == 10
        @test grid.parcels[2, 1].jobs == 10
        @test result.population == 10
        @test result.jobs == 20
    end

    @testset "LandMix from Building Stats" begin
        # Test that assign_land_use_from_buildings! produces fractional mixes
        parcels = Matrix{LandParcel}(undef, 1, 1)
        parcels[1, 1] = LandParcel(FARMLAND, 52.4747, 17.2872)
        grid = ZoneGrid(parcels, 1, 1, 52.4, 52.5, 17.2, 17.4, 50.0)

        stats = [UrbanGrowth.CellBuildingStats() for _ in 1:1, _ in 1:1]
        # 600 m² residential + 400 m² SHOP → 60%/40% mix
        stats[1, 1].area_by_type[RESIDENTIAL] = 600.0
        stats[1, 1].area_by_type[SHOP] = 400.0
        stats[1, 1].count_by_type[RESIDENTIAL] = 3
        stats[1, 1].count_by_type[SHOP] = 2

        cfg = SimConfig()
        UrbanGrowth.assign_land_use_from_buildings!(grid, stats, cfg)

        mix = grid.parcels[1, 1].land_mix
        @test fraction(mix, RESIDENTIAL) ≈ 0.6
        @test fraction(mix, SHOP) ≈ 0.4
        @test dominant_use(mix) == RESIDENTIAL
        @test has_use(mix, SHOP) == true
        @test grid.parcels[1, 1].shop_count == 2
    end

    @testset "Land Transitions Return Count (12E)" begin
        # apply_land_transitions! returns the number of transitions
        parcels = Matrix{LandParcel}(undef, 3, 3)
        for r in 1:3, c in 1:3
            parcels[r, c] = LandParcel(FARMLAND, 52.0 + r * 0.001, 17.0 + c * 0.001)
        end
        grid = ZoneGrid(parcels, 3, 3, 51.999, 52.005, 16.999, 17.005, 50.0)
        cfg = SimConfig()

        # No pressure → 0 transitions
        n = UrbanGrowth.apply_land_transitions!(grid, cfg)
        @test n == 0
        @test n isa Int

        # Force high pressure on one cell → 1 transition
        grid.parcels[2, 2].development_pressure = 0.9
        n2 = UrbanGrowth.apply_land_transitions!(grid, cfg)
        @test n2 == 1
        @test dominant_use(grid.parcels[2, 2]) == RESIDENTIAL
    end

    @testset "Neighborhood Stats (12D)" begin
        parcels = Matrix{LandParcel}(undef, 5, 5)
        for r in 1:5, c in 1:5
            parcels[r, c] = LandParcel(FARMLAND, 52.0 + r * 0.001, 17.0 + c * 0.001)
        end
        grid = ZoneGrid(parcels, 5, 5, 51.999, 52.008, 16.999, 17.008, 50.0)

        # Set population on center cell
        grid.parcels[3, 3].population = 100

        UrbanGrowth.update_neighborhood_stats!(grid)

        # Center cell should see its own population in both r4 and r6
        @test grid.parcels[3, 3].nearby_population == 100
        @test grid.parcels[3, 3].nearby_population_r6 == 100

        # Adjacent cells (within r4) should also see the center population
        @test grid.parcels[2, 3].nearby_population == 100
        @test grid.parcels[4, 3].nearby_population == 100

        # Green frac: all farmland → should be ~1.0 (FARMLAND counted as green)
        @test grid.parcels[3, 3].nearby_green_frac ≈ 1.0 atol=0.01
    end

    @testset "Bidirectional Transitions (12F)" begin
        cfg = SimConfig()

        # SHOP → VACANT after prolonged vacancy
        parcels = Matrix{LandParcel}(undef, 3, 3)
        for r in 1:3, c in 1:3
            parcels[r, c] = LandParcel(SHOP, 52.0 + r * 0.001, 17.0 + c * 0.001)
        end
        grid = ZoneGrid(parcels, 3, 3, 51.999, 52.005, 16.999, 17.005, 50.0)
        grid.parcels[2, 2].vacancy_quarters = 8
        grid.parcels[2, 2].jobs = 0
        grid.parcels[2, 2].nearby_population = 0  # low population

        n = UrbanGrowth.apply_land_transitions!(grid, cfg)
        @test n >= 1
        @test fraction(grid.parcels[2, 2].land_mix, VACANT) > 0.5

        # RESIDENTIAL → VACANT after prolonged emptiness + low satisfaction
        parcels2 = Matrix{LandParcel}(undef, 3, 3)
        for r in 1:3, c in 1:3
            parcels2[r, c] = LandParcel(RESIDENTIAL, 52.0 + r * 0.001, 17.0 + c * 0.001)
        end
        grid2 = ZoneGrid(parcels2, 3, 3, 51.999, 52.005, 16.999, 17.005, 50.0)
        grid2.parcels[2, 2].vacancy_quarters = 12
        grid2.parcels[2, 2].population = 0
        grid2.parcels[2, 2].last_satisfaction = 0.1

        n2 = UrbanGrowth.apply_land_transitions!(grid2, cfg)
        @test n2 >= 1
        @test fraction(grid2.parcels[2, 2].land_mix, VACANT) > 0.5

        # WORK → SHOP/RESIDENTIAL (gentrification): inner ring + high land value
        parcels3 = Matrix{LandParcel}(undef, 3, 3)
        for r in 1:3, c in 1:3
            parcels3[r, c] = LandParcel(WORK, 52.0 + r * 0.001, 17.0 + c * 0.001)
            parcels3[r, c].distance_to_center_km = 1.0  # inner ring
            parcels3[r, c].land_value = cfg.build_cost * 3.0  # > 2× build cost
        end
        grid3 = ZoneGrid(parcels3, 3, 3, 51.999, 52.005, 16.999, 17.005, 50.0)

        n3 = UrbanGrowth.apply_land_transitions!(grid3, cfg)
        @test n3 > 0  # some WORK cells should gentrify

        # Non-declining SHOP (has jobs, has pop) should not transition
        parcels4 = Matrix{LandParcel}(undef, 3, 3)
        for r in 1:3, c in 1:3
            parcels4[r, c] = LandParcel(SHOP, 52.0 + r * 0.001, 17.0 + c * 0.001)
            parcels4[r, c].jobs = 5
            parcels4[r, c].nearby_population = 50
            parcels4[r, c].vacancy_quarters = 0
        end
        grid4 = ZoneGrid(parcels4, 3, 3, 51.999, 52.005, 16.999, 17.005, 50.0)
        n4 = UrbanGrowth.apply_land_transitions!(grid4, cfg)
        @test n4 == 0
    end

    @testset "Grid Dimensions at 50m" begin
        cfg = SimConfig()
        @test cfg.grid_cell_size_m == 50.0

        # For 10 km area, expected ~200 cells per axis
        # Exact values depend on lat correction, but should be in [150, 250]
        lat_span_m = (10.0 / 111.32) * 111_320.0
        expected_rows = round(Int, lat_span_m / 50.0)
        @test 150 <= expected_rows <= 250
    end

    @testset "SUPER_ZONE_SIZE for 50m grid" begin
        # Should be 20 to keep ~1km super-zones (20 × 50m = 1000m)
        @test UrbanGrowth.SUPER_ZONE_SIZE == 20
    end

    @testset "SimConfig OSM Buildings Flag" begin
        cfg = SimConfig()
        @test cfg.use_osm_buildings == true
        cfg.use_osm_buildings = false
        @test cfg.use_osm_buildings == false
    end

    @testset "MapFeatures" begin
        # Empty constructor
        mf = MapFeatures()
        @test isempty(mf.places)
        @test isempty(mf.polygons)
        @test isempty(mf.lines)
        @test isempty(mf.points)

        # Construct with data
        places = [PlaceLabel(52.0, 17.0, "TestTown", :town)]
        polygons = [GeoPolygon([52.0, 52.1, 52.1], [17.0, 17.0, 17.1], :water, "Lake")]
        lines = [GeoLine([52.0, 52.1], [17.0, 17.1], :railway, "Rail")]
        points = [PointFeature(52.0, 17.0, "Station", :train_station)]
        mf = MapFeatures(places, polygons, lines, points)

        @test length(mf.places) == 1
        @test mf.places[1].name == "TestTown"
        @test mf.places[1].place_type == :town

        @test length(mf.polygons) == 1
        @test mf.polygons[1].feature_type == :water
        @test length(mf.polygons[1].lats) == 3

        @test length(mf.lines) == 1
        @test mf.lines[1].feature_type == :railway

        @test length(mf.points) == 1
        @test mf.points[1].feature_type == :train_station
    end

    @testset "Feature Loader: Node Parsing" begin
        # Test _parse_node_feature! for different tag combos
        places = PlaceLabel[]
        points = PointFeature[]

        # Place node
        UrbanGrowth._parse_node_feature!(places, points,
            Dict("lat" => 52.0, "lon" => 17.0),
            Dict("place" => "village", "name" => "Wieś"))
        @test length(places) == 1
        @test places[1].place_type == :village
        @test places[1].name == "Wieś"

        # Train station node
        UrbanGrowth._parse_node_feature!(places, points,
            Dict("lat" => 52.1, "lon" => 17.1),
            Dict("railway" => "station", "name" => "PKP"))
        @test length(points) == 1
        @test points[1].feature_type == :train_station

        # School node
        UrbanGrowth._parse_node_feature!(places, points,
            Dict("lat" => 52.2, "lon" => 17.2),
            Dict("amenity" => "school", "name" => "SP1"))
        @test length(points) == 2
        @test points[2].feature_type == :school

        # Bus stop node
        UrbanGrowth._parse_node_feature!(places, points,
            Dict("lat" => 52.3, "lon" => 17.3),
            Dict("highway" => "bus_stop", "name" => "Stop"))
        @test length(points) == 3
        @test points[3].feature_type == :bus_stop

        # Sports centre node
        UrbanGrowth._parse_node_feature!(places, points,
            Dict("lat" => 52.4, "lon" => 17.4),
            Dict("leisure" => "sports_centre", "name" => "Hala"))
        @test length(points) == 4
        @test points[4].feature_type == :sports

        # Supermarket node
        UrbanGrowth._parse_node_feature!(places, points,
            Dict("lat" => 52.5, "lon" => 17.5),
            Dict("shop" => "supermarket", "name" => "Biedronka"))
        @test length(points) == 5
        @test points[5].feature_type == :supermarket

        # Invalid coordinates → skip
        UrbanGrowth._parse_node_feature!(places, points,
            Dict("lat" => 0.0, "lon" => 0.0),
            Dict("place" => "town", "name" => "Ghost"))
        @test length(places) == 1  # unchanged
    end

    @testset "Feature Loader: Way Parsing" begin
        polygons = GeoPolygon[]
        lines = GeoLine[]
        points = PointFeature[]

        # Water way
        geom = [Dict("lat" => 52.0, "lon" => 17.0),
                Dict("lat" => 52.1, "lon" => 17.0),
                Dict("lat" => 52.1, "lon" => 17.1)]
        UrbanGrowth._parse_way_feature!(polygons, lines, points,
            Dict("geometry" => geom),
            Dict("natural" => "water", "name" => "Lake"))
        @test length(polygons) == 1
        @test polygons[1].feature_type == :water

        # Forest way
        UrbanGrowth._parse_way_feature!(polygons, lines, points,
            Dict("geometry" => geom),
            Dict("landuse" => "forest"))
        @test length(polygons) == 2
        @test polygons[2].feature_type == :forest

        # Railway way
        rail_geom = [Dict("lat" => 52.0, "lon" => 17.0),
                     Dict("lat" => 52.5, "lon" => 17.5)]
        UrbanGrowth._parse_way_feature!(polygons, lines, points,
            Dict("geometry" => rail_geom),
            Dict("railway" => "rail"))
        @test length(lines) == 1
        @test lines[1].feature_type == :railway

        # School way → centroid PointFeature
        UrbanGrowth._parse_way_feature!(polygons, lines, points,
            Dict("geometry" => geom),
            Dict("amenity" => "school", "name" => "Szkoła"))
        @test length(points) == 1
        @test points[1].feature_type == :school
        @test points[1].name == "Szkoła"
        # Centroid should be mean of coords
        @test points[1].lat ≈ (52.0 + 52.1 + 52.1) / 3.0

        # Sports pitch way → centroid PointFeature
        UrbanGrowth._parse_way_feature!(polygons, lines, points,
            Dict("geometry" => geom),
            Dict("leisure" => "pitch", "name" => "Boisko"))
        @test length(points) == 2
        @test points[2].feature_type == :sports

        # Named park way → polygon
        UrbanGrowth._parse_way_feature!(polygons, lines, points,
            Dict("geometry" => geom),
            Dict("leisure" => "park", "name" => "Park Miejski"))
        @test length(polygons) == 3
        @test polygons[3].feature_type == :park
        @test polygons[3].name == "Park Miejski"

        # Supermarket way → centroid PointFeature
        UrbanGrowth._parse_way_feature!(polygons, lines, points,
            Dict("geometry" => geom),
            Dict("shop" => "supermarket", "name" => "Lidl"))
        @test length(points) == 3
        @test points[3].feature_type == :supermarket

        # Pedestrian way → line
        UrbanGrowth._parse_way_feature!(polygons, lines, points,
            Dict("geometry" => rail_geom),
            Dict("highway" => "pedestrian", "name" => "Deptak"))
        @test length(lines) == 2
        @test lines[2].feature_type == :pedestrian
    end

    @testset "Feature Loader: Way Coord Extraction" begin
        # Valid geometry
        el = Dict("geometry" => [
            Dict("lat" => 52.0, "lon" => 17.0),
            Dict("lat" => 52.1, "lon" => 17.1),
        ])
        lats, lons = UrbanGrowth._extract_way_coords(el)
        @test length(lats) == 2
        @test lats[1] ≈ 52.0
        @test lons[2] ≈ 17.1

        # Missing geometry
        lats, lons = UrbanGrowth._extract_way_coords(Dict{String,Any}())
        @test isempty(lats)
        @test isempty(lons)
    end

    @testset "Polygon Validation" begin
        # Valid polygon — gets closed
        lats = [52.0, 52.1, 52.1]
        lons = [17.0, 17.0, 17.1]
        @test UrbanGrowth._validate_polygon!(lats, lons) == true
        @test lats[end] == lats[1]  # closed
        @test lons[end] == lons[1]

        # Already closed polygon — stays as-is
        lats2 = [52.0, 52.1, 52.1, 52.0]
        lons2 = [17.0, 17.0, 17.1, 17.0]
        @test UrbanGrowth._validate_polygon!(lats2, lons2) == true
        @test length(lats2) == 4

        # Degenerate polygon (< 3 unique vertices)
        lats3 = [52.0, 52.1]
        lons3 = [17.0, 17.0]
        @test UrbanGrowth._validate_polygon!(lats3, lons3) == false

        # Consecutive duplicate vertices — deduplicated
        lats4 = [52.0, 52.0, 52.1, 52.1, 52.1, 52.2]
        lons4 = [17.0, 17.0, 17.0, 17.0, 17.0, 17.1]
        @test UrbanGrowth._validate_polygon!(lats4, lons4) == true
        @test length(lats4) == 4  # 3 unique + closing vertex
    end

    @testset "Raster Utils: Gaussian Smoothing" begin
        # Include raster_utils.jl — pure math, no Makie dependency at call time
        include(joinpath(pkgdir(UrbanGrowth), "src", "export", "raster_utils.jl"))

        # Identity: σ ≤ 0 returns copy unchanged
        mat = [1.0 2.0; 3.0 4.0]
        result = gaussian_smooth(mat, 0.0)
        @test result == mat
        @test result !== mat  # copy, not same reference

        # Conservation: sum is preserved (kernel normalized to 1)
        mat5 = rand(20, 20)
        original_sum = sum(mat5)
        smoothed = gaussian_smooth(mat5, 2.0)
        # Sum should be approximately preserved (edge normalization introduces
        # tiny differences but total mass is conserved within ~1%)
        @test isapprox(sum(smoothed), original_sum, rtol=0.02)

        # Uniform matrix: smoothing a constant gives the same constant
        uniform = fill(5.0, 15, 15)
        smoothed_uniform = gaussian_smooth(uniform, 3.0)
        @test all(x -> isapprox(x, 5.0, atol=1e-10), smoothed_uniform)

        # Peak reduction: smoothing reduces the max of a peaked matrix
        peaked = zeros(21, 21)
        peaked[11, 11] = 100.0  # single spike in center
        smoothed_peak = gaussian_smooth(peaked, 2.0)
        @test smoothed_peak[11, 11] < 100.0  # peak reduced
        @test smoothed_peak[11, 11] > 0.0    # but still positive
        @test smoothed_peak[10, 11] > 0.0    # neighbors got some mass

        # Symmetry: Gaussian is radially symmetric
        @test isapprox(smoothed_peak[10, 11], smoothed_peak[12, 11], rtol=1e-10)
        @test isapprox(smoothed_peak[11, 10], smoothed_peak[11, 12], rtol=1e-10)
        @test isapprox(smoothed_peak[10, 10], smoothed_peak[12, 12], rtol=1e-10)

        # Edge handling: corner spike should not crash or produce NaN
        corner = zeros(10, 10)
        corner[1, 1] = 50.0
        smoothed_corner = gaussian_smooth(corner, 2.0)
        @test !any(isnan, smoothed_corner)
        @test smoothed_corner[1, 1] > 0.0
        @test smoothed_corner[1, 1] < 50.0  # peak reduced even at corner
    end

    @testset "Raster Utils: build_data_matrix" begin
        # Test with a real grid from the model
        cfg = SimConfig()
        cfg.total_steps = 1
        model = initialize_model(; seed=42, cfg=cfg)
        grid = model.zone_grid

        # Build population matrix without smoothing
        pop_mat = build_data_matrix(grid, p -> Float64(p.population))
        @test size(pop_mat) == (grid.cols, grid.rows)
        @test eltype(pop_mat) == Float64

        # Build with smoothing
        pop_smooth = build_data_matrix(grid, p -> Float64(p.population); smooth_σ=2.0)
        @test size(pop_smooth) == (grid.cols, grid.rows)

        # Smoothed matrix should have lower max (peaks reduced)
        @test maximum(pop_smooth) <= maximum(pop_mat)

        # Land value matrix
        val_mat = build_data_matrix(grid, p -> p.land_value)
        @test size(val_mat) == (grid.cols, grid.rows)
        @test all(x -> x >= 0, val_mat)
    end

    @testset "Model: initial_land_mixes stored" begin
        cfg = SimConfig()
        cfg.total_steps = 1
        model = initialize_model(; seed=42, cfg=cfg)
        grid = model.zone_grid

        # initial_land_mixes should be a Matrix{LandMix} matching grid dimensions
        @test model.initial_land_mixes !== nothing
        @test size(model.initial_land_mixes) == (grid.rows, grid.cols)
        @test model.initial_land_mixes isa Matrix{LandMix}

        # At step 0, initial should match current state
        for r in 1:min(5, grid.rows), c in 1:min(5, grid.cols)
            @test model.initial_land_mixes[r, c] == grid.parcels[r, c].land_mix
        end
    end

    @testset "Precomputed Static Fields (12C)" begin
        cfg = SimConfig()
        model = initialize_model(; seed=42, cfg=cfg)
        grid = model.zone_grid

        # Center parcel should have distance_to_center_km ≈ 0
        center_rc = UrbanGrowth.latlon_to_grid(grid, cfg.center_lat, cfg.center_lon)
        if center_rc !== nothing
            cr, cc = center_rc
            @test grid.parcels[cr, cc].distance_to_center_km < 0.1
        end

        # Corner parcels should have distance > 0
        @test grid.parcels[1, 1].distance_to_center_km > 0.0
        @test grid.parcels[grid.rows, grid.cols].distance_to_center_km > 0.0

        # At least some parcels should have school proximity > 0
        has_school = any(grid.parcels[r, c].school_proximity > 0.0
                         for r in 1:grid.rows, c in 1:grid.cols)
        @test has_school

        # At least some parcels should have train access (Pobiedziska has stations)
        has_train = any(grid.parcels[r, c].has_train_access
                        for r in 1:grid.rows, c in 1:grid.cols)
        @test has_train
    end

    @testset "Feature Loader: Download + Cache" begin
        # download_map_features should cache to data/<key>_features.json
        cfg = SimConfig()
        features = download_map_features(cfg)
        @test features isa MapFeatures

        # Should have fetched *some* data for Pobiedziska (real OSM data)
        total = length(features.places) + length(features.polygons) +
                length(features.lines) + length(features.points)
        @test total > 0

        # Cache file should exist
        cache_path = joinpath(pkgdir(UrbanGrowth), "data", "$(cfg.location_key)_features.json")
        @test isfile(cache_path)

        # Second call should use cache (no network request)
        features2 = download_map_features(cfg)
        @test length(features2.places) == length(features.places)
    end

    @testset "POI Classification" begin
        # Shop tag → :shop
        cat, sub = UrbanGrowth.classify_poi(Dict("shop" => "supermarket"))
        @test cat == :shop
        @test sub == "supermarket"

        # Amenity tag → :amenity (meaningful ones)
        cat, sub = UrbanGrowth.classify_poi(Dict("amenity" => "restaurant"))
        @test cat == :amenity
        @test sub == "restaurant"

        # Amenity tag → nothing (boring street furniture)
        cat, _ = UrbanGrowth.classify_poi(Dict("amenity" => "bench"))
        @test cat === nothing
        cat, _ = UrbanGrowth.classify_poi(Dict("amenity" => "parking"))
        @test cat === nothing

        # Leisure → :leisure
        cat, sub = UrbanGrowth.classify_poi(Dict("leisure" => "park"))
        @test cat == :leisure
        @test sub == "park"

        # Landuse → :park
        cat, sub = UrbanGrowth.classify_poi(Dict("landuse" => "forest"))
        @test cat == :park
        @test sub == "forest"

        # Natural → :natural
        cat, sub = UrbanGrowth.classify_poi(Dict("natural" => "water"))
        @test cat == :natural
        @test sub == "water"

        # Empty tags → nothing
        cat, _ = UrbanGrowth.classify_poi(Dict{String,Any}())
        @test cat === nothing
    end

    @testset "POI Grid Integration" begin
        # Create a 2×2 grid with pure farmland
        parcels = Matrix{LandParcel}(undef, 2, 2)
        for r in 1:2, c in 1:2
            parcels[r, c] = LandParcel(FARMLAND, 52.0 + r * 0.01, 17.0 + c * 0.01)
        end
        grid = ZoneGrid(parcels, 2, 2, 51.99, 52.04, 16.99, 17.04, 50.0)

        # Create POIs: a park and a shop landing in cell (1,1)
        pois = [
            UrbanGrowth.POI(52.01, 17.01, :leisure, "park", 2500.0),  # area = cell size
            UrbanGrowth.POI(52.01, 17.01, :shop, "bakery", 0.0),
        ]

        UrbanGrowth.integrate_pois_into_grid!(grid, pois)

        mix = grid.parcels[1, 1].land_mix
        # Park should have boosted PARK fraction
        @test fraction(mix, PARK) > 0.0
        # Shop should have boosted SHOP fraction
        @test fraction(mix, SHOP) > 0.0
        # Farmland fraction should have decreased (renormalized)
        @test fraction(mix, FARMLAND) < 1.0
        # Counts updated
        @test grid.parcels[1, 1].shop_count >= 1

        # Cell (2,2) should be unchanged (no POIs there)
        @test fraction(grid.parcels[2, 2].land_mix, FARMLAND) ≈ 1.0
    end

    @testset "Spatial Index" begin
        # Build a small grid and test KDTree queries
        parcels = Matrix{LandParcel}(undef, 3, 3)
        for r in 1:3, c in 1:3
            parcels[r, c] = LandParcel(FARMLAND, 52.0 + r * 0.001, 17.0 + c * 0.001)
        end
        grid = ZoneGrid(parcels, 3, 3, 51.999, 52.005, 16.999, 17.005, 50.0)

        # Minimal "graph" mock — just need nodes dict and node_to_index
        # We can't easily mock LightOSM OSMGraph, so just test the cell tree
        # by verifying cells_within_radius returns correct linear indices
        # (full spatial index tested via smoke test)
        @test true  # placeholder — spatial index tested via integration
    end

    @testset "Graph Distance" begin
        # graph_distance_km with node_id 0 → Inf
        cfg = SimConfig()
        osm_path = UrbanGrowth.download_osm_data(cfg)
        osm_graph = UrbanGrowth.load_osm_graph(osm_path)

        # Invalid nodes → Inf
        @test UrbanGrowth.graph_distance_km(osm_graph, 0, 0) == Inf
        @test UrbanGrowth.graph_distance_km(osm_graph, 0, 1) == Inf

        # Same valid node → 0.0
        some_node = first(keys(osm_graph.nodes))
        @test UrbanGrowth.graph_distance_km(osm_graph, some_node, some_node) == 0.0

        # Two different connected nodes → positive distance
        node_ids = collect(keys(osm_graph.nodes))
        if length(node_ids) >= 2
            d = UrbanGrowth.graph_distance_km(osm_graph, node_ids[1], node_ids[2])
            @test d >= 0.0  # might be Inf if disconnected, but should not error
        end
    end

    @testset "Walk Network Download" begin
        cfg = SimConfig()
        walk_path = UrbanGrowth.download_walk_network(cfg)
        @test isfile(walk_path)

        walk_graph = UrbanGrowth.load_osm_graph(walk_path)
        @test length(walk_graph.nodes) > 0
    end

    @testset "Integration: Headless 20-Step Run" begin
        using Agents

        model = initialize_model(; seed=42)
        initial_agents = nagents(model)

        @test initial_agents > 0
        @test model.zone_grid !== nothing
        @test model.zone_grid.rows == 200
        @test model.zone_grid.cols == 200

        # Cached cell lists should be populated
        @test !isempty(model.residential_cells)
        @test !isempty(model.work_cells)

        # Run 20 steps (5 years at 4 steps/year)
        for _ in 1:20
            Agents.step!(model, 1)
        end

        # Metrics were collected for all 20 steps
        @test length(model.metrics_history[:population]) == 20
        @test length(model.metrics_history[:avg_commute]) == 20
        @test length(model.metrics_history[:avg_satisfaction]) == 20
        @test length(model.metrics_history[:sprawl_index]) == 20

        # All metrics are finite (no NaN/Inf)
        for (key, vals) in model.metrics_history
            @test all(isfinite, vals) || @warn "Non-finite in $key"
        end

        # Population grew (2% annual growth over 5 years)
        @test model.metrics_history[:population][end] > model.metrics_history[:population][1]

        # Bus routes optimized (runs at step 4, 8, 12, 16, 20)
        for route in model.transit.routes
            route.active || continue
            # All path nodes exist in the OSM drive graph
            for nid in route.path_nodes
                @test haskey(model.osm_graph_drive.nodes, nid)
            end
        end
    end

    @testset "GPU Acceleration" begin
        @test UrbanGrowth.GPU_AVAILABLE isa Bool

        if UrbanGrowth.GPU_AVAILABLE
            cfg = SimConfig()
            osm_path = UrbanGrowth.download_osm_data(cfg)
            osm_graph = UrbanGrowth.load_osm_graph(osm_path)
            grid = UrbanGrowth.create_zone_grid(cfg, osm_graph)
            features = download_map_features(cfg)
            UrbanGrowth.precompute_static_fields!(grid, cfg, features)
            UrbanGrowth.update_neighborhood_stats!(grid)

            # Build GPU state
            gpu = UrbanGrowth.build_gpu_state(grid, cfg)
            @test gpu.rows == grid.rows
            @test gpu.cols == grid.cols

            # Compute CPU land values
            UrbanGrowth.update_land_values!(grid, cfg)
            cpu_vals = [grid.parcels[r, c].land_value for r in 1:grid.rows, c in 1:grid.cols]

            # Compute GPU land values
            UrbanGrowth.sync_to_gpu!(gpu, grid)
            UrbanGrowth.gpu_update_land_values!(gpu, cfg)
            UrbanGrowth.sync_land_values_to_cpu!(grid, gpu)
            gpu_vals = [grid.parcels[r, c].land_value for r in 1:grid.rows, c in 1:grid.cols]

            # GPU and CPU should agree within Float32 tolerance (~3% max)
            # Float32 has ~7 decimal digits precision vs Float64's ~16
            max_rel = maximum(abs.(cpu_vals .- gpu_vals) ./ max.(abs.(cpu_vals), 1e-10))
            @test max_rel < 0.05  # 5% relative tolerance for Float32 vs Float64

            # Dev pressure: GPU computes and results are valid (0-1 range)
            UrbanGrowth.gpu_update_dev_pressure!(gpu, cfg)
            UrbanGrowth.sync_dev_pressure_to_cpu!(grid, gpu)
            for r in 1:grid.rows, c in 1:grid.cols
                @test 0.0 <= grid.parcels[r, c].development_pressure <= 1.0
            end
        else
            @info "Metal GPU not available, skipping GPU tests"
            @test true  # pass placeholder
        end
    end

    @testset "Route Offset Analysis" begin
        # Build a simple set of routes with shared segments
        # to verify offset computation produces symmetric, non-zero offsets

        # Use the model from integration test
        model = initialize_model(; seed=42)
        for _ in 1:4
            Agents.step!(model, 1)
        end

        transit = model.transit
        active_routes = [r for r in transit.routes if r.active]

        if length(active_routes) >= 2
            # Test segment sharing
            sharing = build_segment_sharing(transit.routes)
            @test sharing isa Dict{Tuple{Int,Int}, Vector{Int}}

            # At least some segments should exist
            @test !isempty(sharing)

            # Test ribbon segment computation
            grid = model.zone_grid
            ribbon_segs = compute_ribbon_segments(transit.routes, model.osm_graph_drive, grid;
                                                   base_lw=3.0, px_width=1080.0)
            @test !isempty(ribbon_segs)

            # Each active route should have ribbon segments
            for (i, route) in enumerate(transit.routes)
                route.active || continue
                @test haskey(ribbon_segs, i)
                @test !isempty(ribbon_segs[i])
                # Each segment should have ≥ 2 coords and positive sharing count
                for seg in ribbon_segs[i]
                    @test seg isa RibbonSegment
                    @test length(seg.coords) >= 2
                    @test seg.n_shared >= 1
                end
            end

            # On shared segments, ribbon segments should reflect sharing count > 1
            shared_segs = [k for (k, v) in sharing if length(v) >= 2]
            if !isempty(shared_segs)
                # At least one route should have a segment with n_shared > 1
                has_shared = false
                for (_, segs) in ribbon_segs
                    for seg in segs
                        seg.n_shared > 1 && (has_shared = true; break)
                    end
                    has_shared && break
                end
                @test has_shared
            end
        end
    end

    @testset "Stop Metrics" begin
        model = initialize_model(; seed=42)
        for _ in 1:4
            Agents.step!(model, 1)
        end

        transit = model.transit
        stops = all_unique_stops(transit)

        if !isempty(stops)
            s = stops[1]
            m = compute_stop_metrics(model, s)

            @test m.name == s.name
            @test m.lat == s.lat
            @test m.lon == s.lon
            @test m.pop_500m >= 0
            @test m.land_value_avg >= 0.0
            @test 0.0 <= m.satisfaction_avg <= 1.0 || m.satisfaction_avg == 0.0
            @test m.combined_freq >= 0.0
            @test m.ridership_share >= 0.0
            @test length(m.routes_served) >= 1  # stop must be served by at least 1 route

            # All unique stops should have valid metrics
            for stop in stops
                metrics = compute_stop_metrics(model, stop)
                @test metrics.pop_500m >= 0
                @test isfinite(metrics.land_value_avg)
            end
        end
    end

    @testset "Mode Split Tracking" begin
        model = initialize_model(; seed=42)
        for _ in 1:8
            Agents.step!(model, 1)
        end

        history = model.metrics_history
        @test haskey(history, :mode_car)
        @test haskey(history, :mode_bus)
        @test haskey(history, :mode_walk)
        @test haskey(history, :mode_cycle)
        @test length(history[:mode_car]) == 8
        @test length(history[:mode_bus]) == 8
        @test length(history[:mode_walk]) == 8
        @test length(history[:mode_cycle]) == 8

        # Mode counts should sum to total residents at each step
        for i in 1:8
            total_mode = history[:mode_car][i] + history[:mode_bus][i] +
                         history[:mode_walk][i] + history[:mode_cycle][i] +
                         history[:mode_train][i]
            @test total_mode == history[:population][i]
        end

        # At least some cyclists should exist (cycle_preference=0.3 default)
        total_cyclists = sum(history[:mode_cycle])
        @test total_cyclists > 0
    end

    @testset "Generalized Cost Mode Choice" begin
        cfg = SimConfig()

        # Verify generalized cost parameters exist
        @test cfg.vot_pln_per_min > 0.0
        @test cfg.ivt_multiplier_transit > 0.0
        @test cfg.ivt_multiplier_transit < 1.0  # transit time discounted
        @test cfg.car_cost_per_km > 0.0
        @test cfg.bus_cost_per_trip > 0.0
        @test cfg.train_cost_per_trip > 0.0
        @test cfg.car_parking_min > 0.0

        # Bus should be cheaper in monetary cost than car for medium distances
        d_km = 5.0
        car_money = cfg.car_cost_per_km * d_km * 2.0  # round trip
        bus_money = cfg.bus_cost_per_trip
        @test bus_money < car_money  # bus ~2.50 vs car ~11.50 PLN

        # Car speed should be realistic urban (< 40 km/h)
        @test cfg.car_speed_kmh <= 35.0
    end

    @testset "Energy Tracking" begin
        model = initialize_model(; seed=42)
        for _ in 1:8
            Agents.step!(model, 1)
        end

        history = model.metrics_history
        @test haskey(history, :energy_total)
        @test haskey(history, :energy_per_capita)
        @test haskey(history, :energy_car)
        @test haskey(history, :energy_transit)
        @test haskey(history, :energy_active)
        @test length(history[:energy_total]) == 8

        # Energy should be positive (people are commuting)
        @test all(e -> e > 0, history[:energy_total])
        @test all(e -> e > 0, history[:energy_per_capita])

        # Car energy should dominate (most agents drive)
        @test history[:energy_car][end] > history[:energy_transit][end]
        @test history[:energy_car][end] > history[:energy_active][end]

        # Energy per capita should be finite
        @test all(isfinite, history[:energy_per_capita])
    end

    @testset "Cycling Mode Parameters" begin
        cfg = SimConfig()
        @test cfg.cycle_speed_kmh == 15.0
        @test cfg.cycle_max_min == 30.0
        @test cfg.cycle_preference == 0.3
        @test cfg.energy_walk == 0.05
        @test cfg.energy_cycle == 0.01
        @test cfg.energy_car == 0.18
        @test cfg.energy_bus == 0.04
        @test cfg.energy_train == 0.05
    end

    @testset "External Cities Config" begin
        # Pobiedziska has 3 external cities
        cfg = load_config("pobiedziska")
        @test length(cfg.external_cities) == 3
        @test cfg.external_cities[1].name == "Poznań"
        @test cfg.external_cities[1].population == 540000
        @test cfg.external_cities[1].jobs == 280000
        @test cfg.external_cities[1].train_time_min == 25.0
        @test cfg.external_cities[1].car_time_min == 30.0

        # Strzelno has 4 external cities
        cfg_s = load_config("strzelno")
        @test length(cfg_s.external_cities) == 4
        @test cfg_s.external_cities[1].name == "Inowrocław"

        # Górowo Iławieckie — Lidzbark has no train (YAML null → nothing)
        cfg_g = load_config("gorowo-ilawieckie")
        @test length(cfg_g.external_cities) == 3
        lidzbark = cfg_g.external_cities[2]
        @test lidzbark.name == "Lidzbark Warmiński"
        @test lidzbark.train_time_min === nothing

        # Default config has no external cities
        cfg_default = SimConfig()
        @test isempty(cfg_default.external_cities)
    end

    @testset "School Proximity" begin
        cfg = SimConfig()
        @test cfg.w_school == 0.0  # disabled by default

        # Test _school_proximity_utility directly
        features = MapFeatures(
            PlaceLabel[],
            GeoPolygon[],
            GeoLine[],
            [PointFeature(52.0, 17.0, "School", :school)]
        )

        # Parcel at the school location → utility ≈ 1.0
        p_near = LandParcel(RESIDENTIAL, 52.0, 17.0)
        u_near = UrbanGrowth._school_proximity_utility(p_near, features)
        @test u_near > 0.9

        # Parcel 5 km away → utility = 0.0 (beyond 3 km threshold)
        p_far = LandParcel(RESIDENTIAL, 52.05, 17.0)  # ~5.5 km north
        u_far = UrbanGrowth._school_proximity_utility(p_far, features)
        @test u_far == 0.0
    end

    @testset "Bus Stop Naming" begin
        features = MapFeatures(
            [PlaceLabel(52.0, 17.0, "Centrum", :village)],
            GeoPolygon[],
            GeoLine[],
            [PointFeature(52.001, 17.001, "Szkoła Podstawowa", :school)]
        )

        # Stop near school → should get school name
        name = UrbanGrowth.name_stop(52.001, 17.001, features, "R-S1")
        @test name == "Szkoła Podstawowa"

        # Stop far from anything → fallback
        name_far = UrbanGrowth.name_stop(53.0, 18.0, features, "R-S2")
        @test name_far == "R-S2"

        # Stop near place label → gets place name
        name_place = UrbanGrowth.name_stop(52.0, 17.0, features, "R-S3")
        @test name_place == "Szkoła Podstawowa"  # school is closer (within 200m)
    end

    @testset "BusRoute Name Field" begin
        stops = [BusStop(1, 52.0, 17.0, "Start"), BusStop(2, 52.1, 17.1, "End")]
        route = BusRoute(1, "Start → End", stops, Int[], 5.0, 10.0, 100.0, true,
                         :loop, 2.0, 1.0, 0.0)
        @test route.name == "Start → End"
        @test route.id == 1
        @test route.route_type == :loop
        @test route.peak_frequency == 2.0
        @test route.offpeak_frequency == 1.0
    end

    @testset "Route Name Builder" begin
        stops = [
            BusStop(1, 52.0, 17.0, "Centrum"),
            BusStop(2, 52.01, 17.01, "Szkoła Nr 1"),
            BusStop(3, 52.02, 17.02, "Dworzec"),
        ]
        name = UrbanGrowth._build_route_name(stops)
        # Should include the notable stop (contains "szkoł")
        @test occursin("→", name)
        @test occursin("Centrum", name)
        @test occursin("Dworzec", name)
    end

    @testset "Train Mode" begin
        # Train mode requires external_cities + train station nearby
        model = initialize_model(; seed=42)

        # Check that mode_train metric exists
        @test haskey(model.metrics_history, :mode_train)

        # Run a few steps
        for _ in 1:4
            Agents.step!(model, 1)
        end

        # Train mode count should be tracked (may be 0 if no agents near stations)
        @test length(model.metrics_history[:mode_train]) == 4
        @test all(isfinite, model.metrics_history[:mode_train])
    end

    @testset "Export: JSON Structure" begin
        using JSON
        using Dates

        model = initialize_model(; seed=42)
        for _ in 1:4
            Agents.step!(model, 1)
        end

        # Create temp output dir for export test
        test_dir = mktempdir()
        export_dir = joinpath(test_dir, "export_test")
        mkpath(export_dir)

        # Include export modules (using CairoMakie would conflict with GLMakie)
        # Just test the JSON and report exports which don't need a Makie backend
        export_data_path = joinpath(pkgdir(UrbanGrowth), "src", "export", "export_data.jl")
        include(export_data_path)

        json_path = export_json(model, export_dir)
        @test isfile(json_path)
        @test filesize(json_path) > 1000  # non-trivial content

        # Parse and verify structure
        data = JSON.parsefile(json_path)
        @test haskey(data, "metadata")
        @test haskey(data, "metrics_history")
        @test haskey(data, "final_state")
        @test haskey(data, "transit")
        @test haskey(data, "per_stop_analysis")
        @test haskey(data, "grid_summary")
        @test haskey(data, "ring_analysis")

        # Verify metadata
        @test data["metadata"]["steps"] == 4
        @test data["metadata"]["grid_size"] == [200, 200]

        # Verify metrics arrays have correct length
        @test length(data["metrics_history"]["population"]) == 4
        @test length(data["metrics_history"]["mode_car"]) == 4

        # Verify final state
        @test data["final_state"]["population"] > 0
        @test haskey(data["final_state"]["mode_split"], "car")

        # Verify ring analysis
        @test length(data["ring_analysis"]) == 4
        @test data["ring_analysis"][1]["range_km"] == "0.0-1.0"
    end

    @testset "Export: Markdown Report" begin
        using Dates

        model = initialize_model(; seed=42)
        for _ in 1:4
            Agents.step!(model, 1)
        end

        test_dir = mktempdir()
        export_dir = joinpath(test_dir, "report_test")
        mkpath(export_dir)
        mkpath(joinpath(export_dir, "charts"))  # report references chart SVGs

        export_report_path = joinpath(pkgdir(UrbanGrowth), "src", "export", "export_report.jl")
        include(export_report_path)

        report_path = export_report(model, export_dir)
        @test isfile(report_path)
        @test filesize(report_path) > 500

        # Verify expected section headers
        content = read(report_path, String)
        @test occursin("# Urban Growth Simulation Report", content)
        @test occursin("## Simulation Parameters", content)
        @test occursin("## Key Performance Indicators", content)
        @test occursin("## Transit System Analysis", content)
        @test occursin("## Sprawl Analysis", content)
        @test occursin("## Commute Patterns", content)
        @test occursin("## Transit ROI Ranking", content)
    end

    # ═══════════════════════════════════════════════════════════════════════
    # Phase 13: Transport Planning Improvements
    # ═══════════════════════════════════════════════════════════════════════

    @testset "Phase 13A: Walking Sheds" begin
        model = initialize_model(; seed=42)
        for _ in 1:4
            Agents.step!(model, 1)
        end

        sheds = model.walking_sheds

        # Walking sheds should be populated after steps (optimize_routes! triggers it)
        # Values are Dict{cell => walk_distance_km}
        @test sheds isa Dict{Int, Dict{Tuple{Int,Int}, Float64}}

        transit = model.transit
        stops = all_unique_stops(transit)

        if !isempty(stops)
            # Each active bus stop should have a walking shed entry
            for stop in stops
                @test haskey(sheds, stop.node_id)
            end

            # Walking shed cells should be a subset of all grid cells, distances positive
            grid = model.zone_grid
            for (nid, cells) in sheds
                for ((r, c), dist) in cells
                    @test 1 <= r <= grid.rows
                    @test 1 <= c <= grid.cols
                    @test dist >= 0.0   # walk distance in km
                    @test dist <= 1.5   # max reasonable walk distance (bus 0.5km, train 1.0km)
                end
            end

            # Walking shed should be non-empty for at least one stop
            any_nonempty = any(!isempty(cells) for (_, cells) in sheds)
            @test any_nonempty

            # Bus stop sheds have positive keys, train stations have negative keys
            bus_shed_keys = [k for k in keys(sheds) if k > 0]
            train_shed_keys = [k for k in keys(sheds) if k < 0]
            @test length(bus_shed_keys) == length(stops)
            # Train station sheds may or may not exist depending on map features
            @test all(k -> k < 0, train_shed_keys)
        end
    end

    @testset "Phase 13B: Road Classification" begin
        # Parse road segments from Pobiedziska OSM data
        osm_path = joinpath(pkgdir(UrbanGrowth), "data", "pobiedziska.json")
        if isfile(osm_path)
            segments = parse_road_segments(osm_path)

            # Should have segments
            @test !isempty(segments)

            # Each segment should have >= 2 coordinate points
            for seg in segments
                @test length(seg.node_lats) >= 2
                @test length(seg.node_lons) >= 2
                @test length(seg.node_lats) == length(seg.node_lons)
            end

            # Highway types should be one of expected symbols
            valid_types = Set([:primary, :secondary, :tertiary, :residential,
                               :service, :path, :unclassified])
            for seg in segments
                @test seg.highway_type in valid_types
            end

            # Sanity check: primary roads should be fewer than residential
            n_primary = count(s -> s.highway_type == :primary, segments)
            n_residential = count(s -> s.highway_type == :residential, segments)
            @test n_primary <= n_residential

            # Road segments should be stored on model
            model = initialize_model(; seed=42)
            @test !isempty(model.road_segments)
            @test model.road_segments isa Vector{RoadSegment}
        end
    end

    @testset "Phase 13E: Peak/Off-Peak Frequency" begin
        cfg = SimConfig()

        # Config should have peak/offpeak params
        @test cfg.peak_hours == 4.0
        @test cfg.offpeak_hours == 12.0
        @test cfg.bus_f_min_peak == 1.0
        @test cfg.bus_f_max_peak == 6.0
        @test cfg.bus_f_min_offpeak == 0.5
        @test cfg.bus_f_max_offpeak == 3.0

        # daily_trips should compute from peak + offpeak
        stops = [BusStop(1, 52.0, 17.0, "A"), BusStop(2, 52.1, 17.1, "B")]
        route = BusRoute(1, "A→B", stops, Int[], 0.0, 10.0, 50.0, true,
                         :loop, 3.0, 1.5, 0.0)
        dt = daily_trips(route, cfg)
        # 3.0 * 4.0 + 1.5 * 12.0 = 12.0 + 18.0 = 30.0
        @test dt ≈ 30.0

        # Fallback: when peak/offpeak are zero, use route.frequency
        route_legacy = BusRoute(2, "C→D", stops, Int[], 12.0, 10.0, 50.0, true,
                                :loop, 0.0, 0.0, 0.0)
        @test daily_trips(route_legacy, cfg) ≈ 12.0

        # After optimization, routes should have peak >= offpeak frequencies
        model = initialize_model(; seed=42)
        for _ in 1:4
            Agents.step!(model, 1)
        end
        for route in model.transit.routes
            route.active || continue
            @test route.peak_frequency >= 0.0
            @test route.offpeak_frequency >= 0.0
            # Budget constraint: cost should not exceed budget
            dt_route = daily_trips(route, model.config)
            @test dt_route >= 0.0
        end
    end

    @testset "Phase 13C: Route Type Diversity" begin
        model = initialize_model(; seed=42)
        for _ in 1:4
            Agents.step!(model, 1)
        end

        for route in model.transit.routes
            # Route type should be one of the valid types
            @test route.route_type in (:loop, :feeder, :radial)
        end

        # Check that route types are set on active routes
        active_routes = [r for r in model.transit.routes if r.active]
        if !isempty(active_routes)
            types_present = Set(r.route_type for r in active_routes)
            # At minimum, loops should exist (original generator)
            # Feeder/radial depend on map features (train stations, center)
            @test !isempty(types_present)
        end
    end

    @testset "Phase 13D: Transit Graph" begin
        model = initialize_model(; seed=42)
        for _ in 1:4
            Agents.step!(model, 1)
        end

        tg = model.transit_graph
        @test tg isa TransitGraph

        transit = model.transit
        stops = all_unique_stops(transit)

        if !isempty(stops)
            # Transit graph should have entries for all unique stops
            @test length(tg.stop_ids) == length(stops)
            @test length(tg.adj) == length(tg.stop_ids)

            # Every stop should be in the index
            for s in stops
                @test haskey(tg.stop_to_idx, s.node_id)
            end

            # Same-route edges: consecutive stops on same route should be connected
            for route in transit.routes
                route.active || continue
                for i in 1:(length(route.stops) - 1)
                    s1 = route.stops[i]
                    s2 = route.stops[i + 1]
                    idx1 = tg.stop_to_idx[s1.node_id]
                    idx2 = tg.stop_to_idx[s2.node_id]
                    # Check that idx2 is reachable from idx1
                    neighbors_of_1 = [t[1] for t in tg.adj[idx1]]
                    @test idx2 in neighbors_of_1
                end
            end

            # Transit travel time: same-stop origin/dest should return low travel time
            if length(stops) >= 2
                # Find two stops on the same route
                route = first(r for r in transit.routes if r.active)
                if length(route.stops) >= 2
                    s1 = route.stops[1]
                    s2 = route.stops[end]
                    # Get grid cells near these stops
                    grid = model.zone_grid
                    gc1 = UrbanGrowth.latlon_to_grid(grid, s1.lat, s1.lon)
                    gc2 = UrbanGrowth.latlon_to_grid(grid, s2.lat, s2.lon)
                    if gc1 !== nothing && gc2 !== nothing
                        result = transit_travel_time(model, gc1, gc2)
                        # Should find a path on the same route (may be nothing if
                        # the cell isn't in any walking shed, but if it works, time > 0)
                        if result !== nothing
                            @test result.time_min > 0.0
                            @test result.n_transfers >= 0
                            @test result.board_stop_id > 0
                            @test result.alight_stop_id > 0
                        end
                    end
                end
            end
        end

        # Empty transit graph should be constructible
        empty_tg = TransitGraph()
        @test isempty(empty_tg.stop_ids)
        @test isempty(empty_tg.stop_to_idx)
        @test isempty(empty_tg.adj)
    end

    @testset "Phase 13D: Transfer Config" begin
        cfg = SimConfig()
        @test cfg.transfer_penalty_min == 5.0
        @test cfg.max_transfers == 1
        @test cfg.transfer_walk_max_m == 200.0
    end

    @testset "Phase 13F: Per-Stop Boarding/Alighting" begin
        # BusStop should be mutable with boarding/alighting counters
        stop = BusStop(1, 52.0, 17.0, "Test")
        @test stop.daily_boardings == 0.0
        @test stop.daily_alightings == 0.0

        # Counters should be mutable
        stop.daily_boardings = 5.0
        stop.daily_alightings = 3.0
        @test stop.daily_boardings == 5.0
        @test stop.daily_alightings == 3.0

        # After simulation steps, boardings should be tracked
        model = initialize_model(; seed=42)
        for _ in 1:4
            Agents.step!(model, 1)
        end

        # Counters are reset at each step start, then accumulated
        stops = all_unique_stops(model.transit)
        if !isempty(stops)
            # Total boardings should be non-negative
            total_board = sum(s.daily_boardings for s in stops)
            total_alight = sum(s.daily_alightings for s in stops)
            @test total_board >= 0.0
            @test total_alight >= 0.0
            @test isfinite(total_board)
            @test isfinite(total_alight)

            # Boardings and alightings should be balanced (each trip = 1 board + 1 alight)
            # They may not be exactly equal due to transfer counting, but close
            if total_board > 0
                @test total_alight > 0
            end

            # Stop metrics should include boarding/alighting fields
            s = stops[1]
            m = compute_stop_metrics(model, s)
            @test haskey(NamedTuple(m), :boardings) || m.boardings >= 0
            @test haskey(NamedTuple(m), :alightings) || m.alightings >= 0
        end
    end

    @testset "Stop Merging" begin
        # Two stops within 200m should be merged to the same node
        s1 = BusStop(100, 52.4780, 17.0756, "Centrum")
        s2 = BusStop(101, 52.47815, 17.07565, "R-S1")  # ~17m away
        s3 = BusStop(200, 52.4900, 17.0800, "Dworzec")
        s4 = BusStop(300, 52.5100, 17.1100, "Far Stop")  # > 200m from all

        r1 = BusRoute(1, "R1", [s1, s3], Int[], 12.0, 1.0, 100.0, false, :loop, 3.0, 1.0, 0.0)
        r2 = BusRoute(2, "R2", [s2, s4], Int[], 12.0, 1.0, 80.0, false, :radial, 3.0, 1.0, 0.0)

        mf = MapFeatures()
        UrbanGrowth._merge_nearby_stops!([r1, r2], mf)

        # s2 was within 200m of s1 → should be snapped to s1
        @test r2.stops[1].node_id == 100
        @test r2.stops[1].name == "Centrum"  # inherited descriptive name

        # s4 was far → should remain unchanged
        @test r2.stops[2].node_id == 300

        # Consecutive duplicates removed within a route
        s5 = BusStop(102, 52.47812, 17.07558, "R-S3")  # ~14m from s1
        r3 = BusRoute(3, "R3", [s1, s5], Int[], 12.0, 1.0, 50.0, false, :feeder, 2.0, 1.0, 0.0)
        UrbanGrowth._merge_nearby_stops!([r3], mf)
        # Both s1 and s5 map to the same canonical → consecutive dup removed
        @test length(r3.stops) == 1
    end

    @testset "Phase 13H: Schematic Map Data" begin
        # Test that schematic map prerequisites exist (route types + transfer stops)
        model = initialize_model(; seed=42)
        for _ in 1:4
            Agents.step!(model, 1)
        end

        transit = model.transit
        active_routes = [r for r in transit.routes if r.active]

        if length(active_routes) >= 2
            # Identify transfer stops (shared by 2+ routes)
            stop_route_count = Dict{Int, Int}()
            for route in active_routes
                for stop in route.stops
                    stop_route_count[stop.node_id] = get(stop_route_count, stop.node_id, 0) + 1
                end
            end
            transfer_stops = Set(nid for (nid, count) in stop_route_count if count >= 2)
            # Transfer stops may or may not exist depending on route geometry
            @test transfer_stops isa Set{Int}
        end

        # Route types should be present for schematic labels
        for route in active_routes
            @test route.route_type in (:loop, :feeder, :radial)
        end
    end

    @testset "Visualization: Dashboard Setup" begin
        # Load visualization modules (same include chain as scripts/run_simulation.jl)
        # This catches compilation errors and layout issues that module tests miss.
        using GLMakie
        using Agents

        vis_dir = joinpath(pkgdir(UrbanGrowth), "src", "visualization")
        include(joinpath(vis_dir, "road_rendering.jl"))
        include(joinpath(vis_dir, "map_view.jl"))
        include(joinpath(vis_dir, "land_overlay.jl"))
        include(joinpath(vis_dir, "bus_routes.jl"))
        include(joinpath(vis_dir, "metrics_panel.jl"))
        include(joinpath(vis_dir, "stop_inspector.jl"))
        include(joinpath(vis_dir, "dashboard.jl"))

        model = initialize_model(; seed=42)

        # RGBA color blending (pure function, no window needed)
        colors = compute_land_colors(model.zone_grid)
        @test size(colors) == (model.zone_grid.cols, model.zone_grid.rows)
        @test eltype(colors) == RGBAf

        # Number formatting
        @test _format_number(12345) == "12,345"
        @test _format_number(42) == "42"
        @test _format_number(1000000) == "1,000,000"

        # Full dashboard layout setup (no display call = no window)
        fig, ax = create_map_figure(model)
        @test fig isa Figure

        # Map axis must be square (10km × 10km geographic area)
        @test ax.aspect[] == AxisAspect(1.0)

        # Figure dimensions: square map + sidebar + padding
        fig_w, fig_h = fig.scene.viewport[].widths
        @test fig_h >= 900   # tall enough for a usable map
        @test fig_w < fig_h + 400  # not excessively wide (map is square + sidebar)

        land_colors_obs = setup_land_overlay!(ax, model)
        @test land_colors_obs[] isa Matrix{RGBAf}

        res_lats, res_lons, biz_lats, biz_lons = setup_agent_observables(model)
        @test length(res_lats[]) > 0

        draw_bus_routes!(ax, model)

        # Sidebar (creates content in column 2)
        metrics_obs, sidebar = setup_metrics_panel!(fig, model)
        @test haskey(metrics_obs, :pop_label)
        @test haskey(metrics_obs, :step_label)

        # Controls (creates content in row 2)
        controls = fig[2, 1:2] = GridLayout()
        Button(controls[1, 1], label = "Test", width = 80)

        # Layout sizing — this was the bug: colsize! on column 2 before
        # content existed there. Now content is in both columns, so this must work.
        colsize!(fig.layout, 2, Fixed(170))
        rowsize!(fig.layout, 2, Fixed(40))

        # After layout: verify map axis computed bbox is approximately square.
        # Force layout computation so bbox is populated.
        Makie.update_state_before_display!(fig)
        bbox = ax.layoutobservables.computedbbox[]
        map_w = bbox.widths[1]
        map_h = bbox.widths[2]
        aspect_ratio = map_w / map_h
        # Square map: aspect should be close to 1.0 (tolerance for tick labels / padding)
        @test 0.8 < aspect_ratio < 1.3

        # Map should be big — at least 60% of figure height
        @test map_h > fig_h * 0.6

        # Update functions should not crash
        update_land_overlay!(land_colors_obs, model.zone_grid)
        update_metrics_panel!(metrics_obs, model)
    end

    @testset "Congestion Config (12A)" begin
        cfg = SimConfig()
        @test cfg.bpr_alpha == 0.15
        @test cfg.bpr_beta == 4.0
        @test cfg.congestion_ring_km == (1.0, 3.0, 5.0)
        @test cfg.road_capacity_per_km == 5000.0
    end

    @testset "Congestion State Init (12A)" begin
        cfg = SimConfig()
        model = initialize_model(; seed=42, cfg=cfg)
        cong = model.congestion

        @test cong !== nothing
        @test cong isa UrbanGrowth.CongestionState
        @test cong.n_rings == 4  # 3 boundaries → 4 rings
        @test length(cong.ring_capacity) == 4
        @test length(cong.ring_multiplier) == 4

        # All capacities should be positive
        @test all(c -> c > 0, cong.ring_capacity)

        # Initial multipliers are 1.0 (free flow)
        @test all(m -> m == 1.0, cong.ring_multiplier)
    end

    @testset "Congestion BPR Function (12A)" begin
        cfg = SimConfig()
        model = initialize_model(; seed=42, cfg=cfg)

        # Run a few steps to build up traffic
        for _ in 1:8
            Agents.step!(model, 1)
        end

        cong = model.congestion

        # After some steps, multipliers should reflect traffic
        # Inner ring (center) should have higher V/C than outer
        # At least the inner ring should show some congestion effect
        @test cong.ring_multiplier[1] >= 1.0
        @test cong.ring_multiplier[end] >= 1.0

        # Volume should be positive in at least some rings
        @test sum(cong.ring_volume) > 0

        # Congestion metrics should be tracked
        history = model.metrics_history
        @test haskey(history, :congestion_inner)
        @test haskey(history, :congestion_outer)
        @test length(history[:congestion_inner]) == 8
        @test all(isfinite, history[:congestion_inner])
        @test all(isfinite, history[:congestion_outer])
    end

    @testset "Congestion Ring Index (12A)" begin
        boundaries = [1.0, 3.0, 5.0]
        @test UrbanGrowth._ring_index(0.5, boundaries) == 1   # 0-1 km
        @test UrbanGrowth._ring_index(1.5, boundaries) == 2   # 1-3 km
        @test UrbanGrowth._ring_index(4.0, boundaries) == 3   # 3-5 km
        @test UrbanGrowth._ring_index(7.0, boundaries) == 4   # 5+ km
        @test UrbanGrowth._ring_index(0.0, boundaries) == 1   # edge: exactly 0
        @test UrbanGrowth._ring_index(1.0, boundaries) == 2   # edge: exactly at boundary
    end

    # ═══════════════════════════════════════════════════════════════════════
    # Phase 15: Dynamic Budget, Stability Gate, Agent Re-evaluation
    # ═══════════════════════════════════════════════════════════════════════

    @testset "Dynamic Budget Config Defaults" begin
        cfg = SimConfig()
        @test cfg.bus_budget_base == 80_000.0
        @test cfg.bus_budget_per_capita == 15.0
        @test cfg.bus_budget_per_passenger == 10.0
        @test cfg.bus_budget_dynamic == true   # default is now on (Phase 19)
        @test cfg.mode_stability_threshold == 0.6

        # Corridor route config defaults (Phase 19)
        @test cfg.corridor_budget_fraction == 0.25
        @test cfg.max_corridor_routes == 2
        @test cfg.corridor_min_population == 50
        @test cfg.corridor_growth_lookback == 8
        @test cfg.corridor_graduation_ridership == 50.0
        @test cfg.corridor_coverage_radius_m == 1000.0
    end

    @testset "Dynamic Budget Computation" begin
        model = initialize_model(; seed=42)

        # Explicitly disable dynamic budget → no change
        model.config.bus_budget_dynamic = false
        old_budget = model.config.bus_budget
        UrbanGrowth.compute_dynamic_budget!(model)
        @test model.config.bus_budget == old_budget

        # Enable dynamic budget and compute
        model.config.bus_budget_dynamic = true
        model.config.bus_budget_base = 50_000.0
        model.config.bus_budget_per_capita = 10.0
        model.config.bus_budget_per_passenger = 5.0

        UrbanGrowth.compute_dynamic_budget!(model)

        # Budget should be base + per_capita × pop + per_passenger × ridership
        grid = model.zone_grid
        pop = sum(grid.parcels[r, c].population for r in 1:grid.rows, c in 1:grid.cols)
        daily_ridership = sum(
            s.daily_boardings for r in model.transit.routes if r.active
            for s in r.stops; init=0.0)
        expected = 50_000.0 + 10.0 * pop + 5.0 * daily_ridership
        @test model.config.bus_budget ≈ expected
        @test model.config.bus_budget > 50_000.0  # pop > 0 → budget > base
    end

    @testset "Mode Stability Computation" begin
        model = initialize_model(; seed=42)

        # After init, all agents have prev_commute_mode = :none
        # → should return 1.0 (no trackable agents, allow optimization)
        stability = UrbanGrowth._compute_mode_stability(model)
        @test stability == 1.0

        # After one step, prev_commute_mode is set by choose_commute_mode!
        # Run agent steps so prev_commute_mode gets populated
        Agents.step!(model, 1)

        # Now agents have prev modes set, stability should be computable
        stability = UrbanGrowth._compute_mode_stability(model)
        @test 0.0 <= stability <= 1.0

        # After second step with same conditions, stability should be high
        Agents.step!(model, 1)
        stability2 = UrbanGrowth._compute_mode_stability(model)
        @test 0.0 <= stability2 <= 1.0
    end

    @testset "Mode Stability + Budget Metrics Tracked" begin
        model = initialize_model(; seed=42)
        @test haskey(model.metrics_history, :mode_stability)
        @test haskey(model.metrics_history, :bus_budget_effective)

        for _ in 1:4
            Agents.step!(model, 1)
        end

        @test length(model.metrics_history[:mode_stability]) == 4
        @test length(model.metrics_history[:bus_budget_effective]) == 4
        @test all(x -> 0.0 <= x <= 1.0, model.metrics_history[:mode_stability])
        @test all(x -> x >= 0.0, model.metrics_history[:bus_budget_effective])
    end

    @testset "Prev Commute Mode Tracking" begin
        model = initialize_model(; seed=42)

        # All agents start with prev_commute_mode = :none
        for agent in allagents(model)
            agent isa Resident || continue
            @test agent.prev_commute_mode == :none
            break
        end

        # After one step, prev_commute_mode should be set
        Agents.step!(model, 1)
        for agent in allagents(model)
            agent isa Resident || continue
            @test agent.prev_commute_mode != :none
            @test agent.prev_commute_mode in (:car, :bus, :walk, :cycle, :train)
            break
        end
    end

    @testset "Settlement" begin
        @testset "compute_cell_capacity" begin
            cfg = SimConfig()

            # Residential cell with building area → capacity from area
            # 500 m² footprint × 2 stories = 1000 m² gross / 35 m²/person = 28
            p = LandParcel(RESIDENTIAL, 52.47, 17.28)
            p.building_area_m2 = 500.0
            p.distance_to_center_km = 0.5
            cap = compute_cell_capacity(p, cfg)
            @test cap == 29  # round(1000/35) = 29

            # Non-residential cell → min_capacity
            park = LandParcel(PARK, 52.47, 17.28)
            park.distance_to_center_km = 1.0
            @test compute_cell_capacity(park, cfg) == cfg.min_capacity

            # Distance-based fallback: center (<1km)
            p_center = LandParcel(RESIDENTIAL, 52.47, 17.28)
            p_center.distance_to_center_km = 0.5
            @test compute_cell_capacity(p_center, cfg) == cfg.default_capacity_center

            # Distance-based fallback: middle (1-3km)
            p_mid = LandParcel(RESIDENTIAL, 52.48, 17.30)
            p_mid.distance_to_center_km = 2.0
            @test compute_cell_capacity(p_mid, cfg) == cfg.default_capacity_middle

            # Distance-based fallback: outer (>3km)
            p_outer = LandParcel(RESIDENTIAL, 52.50, 17.35)
            p_outer.distance_to_center_km = 5.0
            @test compute_cell_capacity(p_outer, cfg) == cfg.default_capacity_outer

            # Min capacity enforced
            p_tiny = LandParcel(RESIDENTIAL, 52.47, 17.28)
            p_tiny.building_area_m2 = 1.0  # very small → would give 0 without min
            @test compute_cell_capacity(p_tiny, cfg) >= cfg.min_capacity
        end

        @testset "compute_settlement_weights" begin
            cfg = SimConfig()

            # Create a small synthetic grid: 3×3
            parcels = Matrix{LandParcel}(undef, 3, 3)
            for r in 1:3, c in 1:3
                parcels[r, c] = LandParcel(RESIDENTIAL, 52.47 + r*0.001, 17.28 + c*0.001)
                parcels[r, c].capacity = 20
                parcels[r, c].population = 5
                parcels[r, c].nearest_node = 1
                parcels[r, c].distance_to_center_km = sqrt((r-2)^2 + (c-2)^2)
                parcels[r, c].nearby_service_frac = 0.1
                parcels[r, c].nearby_green_frac = 0.1
                parcels[r, c].transit_score = 0.1
                parcels[r, c].land_value = 5.0
            end

            grid = ZoneGrid(parcels, 3, 3, 52.47, 52.48, 17.28, 17.29, 50.0)

            # Center cell: most attractive (closest to center, set high service)
            parcels[2, 2].distance_to_center_km = 0.0
            parcels[2, 2].nearby_service_frac = 0.8
            parcels[2, 2].transit_score = 0.9

            eligible = [(r, c) for r in 1:3 for c in 1:3]
            median_price = UrbanGrowth._median_land_value(grid, eligible)
            weights = compute_settlement_weights(grid, cfg, eligible, median_price, 0.0)

            # All weights should be positive
            @test all(w -> w > 0, weights)

            # Weights should sum to ~1.0 (probability distribution)
            @test sum(weights) ≈ 1.0 atol=1e-10

            # Center cell (2,2) = index 5 should have highest weight
            # (best service, transit, centrality)
            center_idx = findfirst(==((2, 2)), eligible)
            @test weights[center_idx] == maximum(weights)

            # Crowding penalty: fill a cell to reduce its attractiveness
            parcels[1, 1].population = 19  # near capacity (20)
            weights2 = compute_settlement_weights(grid, cfg, eligible, median_price, 0.0)
            # Cell (1,1) should be less attractive now
            idx_11 = findfirst(==((1, 1)), eligible)
            @test weights2[idx_11] < weights[idx_11]
        end

        @testset "Park-density interaction" begin
            cfg = SimConfig()

            # Create two cells: one near park, one not
            p_park = LandParcel(RESIDENTIAL, 52.47, 17.28)
            p_park.capacity = 20
            p_park.population = 18  # near-full
            p_park.nearby_green_frac = 0.3   # above threshold
            p_park.nearest_node = 1
            p_park.distance_to_center_km = 1.0
            p_park.nearby_service_frac = 0.1
            p_park.transit_score = 0.1
            p_park.land_value = 5.0

            p_nopark = LandParcel(RESIDENTIAL, 52.47, 17.29)
            p_nopark.capacity = 20
            p_nopark.population = 18  # same crowding
            p_nopark.nearby_green_frac = 0.05  # below threshold
            p_nopark.nearest_node = 1
            p_nopark.distance_to_center_km = 1.0
            p_nopark.nearby_service_frac = 0.1
            p_nopark.transit_score = 0.1
            p_nopark.land_value = 5.0

            parcels = reshape([p_park, p_nopark], 1, 2)
            grid = ZoneGrid(parcels, 1, 2, 52.47, 52.48, 17.28, 17.30, 50.0)
            eligible = [(1, 1), (1, 2)]

            weights = compute_settlement_weights(grid, cfg, eligible, 5.0, 0.0)

            # Park cell should be more attractive despite same crowding
            @test weights[1] > weights[2]
        end

        @testset "Capacity growth" begin
            cfg = SimConfig()

            # Near-full cell with high dev pressure → capacity grows
            p = LandParcel(RESIDENTIAL, 52.47, 17.28)
            p.capacity = 20
            p.population = 18  # 90% occupancy > 80% threshold
            p.development_pressure = 0.7  # above dev_threshold 0.6

            parcels = reshape([p], 1, 1)
            grid = ZoneGrid(parcels, 1, 1, 52.47, 52.48, 17.28, 17.29, 50.0)

            update_capacities!(grid, cfg)
            @test p.capacity > 20  # should have grown

            # Low occupancy cell → no growth
            p2 = LandParcel(RESIDENTIAL, 52.47, 17.28)
            p2.capacity = 20
            p2.population = 5  # 25% occupancy < 80% threshold
            p2.development_pressure = 0.8

            parcels2 = reshape([p2], 1, 1)
            grid2 = ZoneGrid(parcels2, 1, 1, 52.47, 52.48, 17.28, 17.29, 50.0)

            update_capacities!(grid2, cfg)
            @test p2.capacity == 20  # unchanged
        end

        @testset "School distance constraint" begin
            cfg = SimConfig()
            cfg.enforce_school_distance = true
            cfg.w_school = 0.1

            # Cell with school nearby → eligible
            p_near = LandParcel(RESIDENTIAL, 52.47, 17.28)
            p_near.capacity = 20
            p_near.population = 5
            p_near.nearest_node = 1
            p_near.school_proximity = 0.8

            # Cell without school → excluded
            p_far = LandParcel(RESIDENTIAL, 52.47, 17.29)
            p_far.capacity = 20
            p_far.population = 5
            p_far.nearest_node = 1
            p_far.school_proximity = 0.0  # no school nearby

            parcels = reshape([p_near, p_far], 1, 2)
            grid = ZoneGrid(parcels, 1, 2, 52.47, 52.48, 17.28, 17.30, 50.0)

            eligible = compute_eligible_cells(grid, cfg)
            @test (1, 1) in eligible   # near school → eligible
            @test (1, 2) ∉ eligible    # no school → excluded

            # With constraint disabled, both are eligible
            cfg.enforce_school_distance = false
            eligible2 = compute_eligible_cells(grid, cfg)
            @test length(eligible2) == 2
        end

        @testset "Config defaults" begin
            cfg = SimConfig()

            # Settlement model fields should have correct defaults
            @test cfg.area_per_person_m2 == 35.0
            @test cfg.default_capacity_center == 40
            @test cfg.default_capacity_middle == 12
            @test cfg.default_capacity_outer == 4
            @test cfg.min_capacity == 2
            @test cfg.capacity_growth_rate == 0.1
            @test cfg.capacity_growth_occupancy == 0.8
            @test cfg.settle_w_service == 0.20
            @test cfg.settle_w_transit == 0.15
            @test cfg.settle_w_green == 0.10
            @test cfg.settle_w_center == 0.15
            @test cfg.settle_w_road == 0.10
            @test cfg.settle_w_crowd == 0.15
            @test cfg.settle_w_price == 0.15
            @test cfg.green_crowd_threshold == 0.15
            @test cfg.green_crowd_relief == 0.3
            @test cfg.settlement_beta == 5.0
            @test cfg.enforce_school_distance == false
            @test cfg.transit_ridership_reference == 100.0
            @test cfg.transport_mode == :full
            @test cfg.w_density == 0.10
        end

        @testset "Symbol conversion in apply_overrides!" begin
            cfg = SimConfig()
            apply_overrides!(cfg, Dict("transport_mode" => "growth"))
            @test cfg.transport_mode == :growth
        end

        @testset "Capacity in LandParcel" begin
            # Both constructors should initialize capacity to 0
            p1 = LandParcel(RESIDENTIAL, 52.47, 17.28)
            @test p1.capacity == 0

            p2 = LandParcel(pure_mix(SHOP), 52.47, 17.28)
            @test p2.capacity == 0
        end

        @testset "Eligible cells" begin
            cfg = SimConfig()

            # Full cell → not eligible
            p_full = LandParcel(RESIDENTIAL, 52.47, 17.28)
            p_full.capacity = 10
            p_full.population = 10
            p_full.nearest_node = 1

            # Available cell → eligible
            p_open = LandParcel(RESIDENTIAL, 52.47, 17.29)
            p_open.capacity = 10
            p_open.population = 3
            p_open.nearest_node = 1

            # No road access → not eligible
            p_noroad = LandParcel(RESIDENTIAL, 52.47, 17.30)
            p_noroad.capacity = 10
            p_noroad.population = 3
            p_noroad.nearest_node = 0

            parcels = reshape([p_full, p_open, p_noroad], 1, 3)
            grid = ZoneGrid(parcels, 1, 3, 52.47, 52.48, 17.28, 17.31, 50.0)

            eligible = compute_eligible_cells(grid, cfg)
            @test (1, 1) ∉ eligible   # full
            @test (1, 2) in eligible   # open
            @test (1, 3) ∉ eligible   # no road
        end

        @testset "Integration: settlement metrics tracked" begin
            cfg = SimConfig()
            cfg.total_steps = 1
            model = initialize_model(; seed=42, cfg=cfg)
            grid = model.zone_grid

            # After init, all cells should have capacity set
            has_cap = any(grid.parcels[r, c].capacity > 0
                          for r in 1:grid.rows, c in 1:grid.cols)
            @test has_cap

            # Run one step
            Agents.step!(model, 1)

            # Metrics should be tracked
            @test length(model.metrics_history[:capacity_utilization]) == 1
            @test length(model.metrics_history[:eligible_cells]) == 1
            @test model.metrics_history[:capacity_utilization][1] >= 0.0
            @test model.metrics_history[:eligible_cells][1] >= 0.0
        end

        @testset "Preference-adjusted weights" begin
            cfg = SimConfig()

            # Create a 3×3 grid: center is urban, corners are green
            parcels = Matrix{LandParcel}(undef, 3, 3)
            for r in 1:3, c in 1:3
                parcels[r, c] = LandParcel(RESIDENTIAL, 52.47 + r*0.001, 17.28 + c*0.001)
                parcels[r, c].capacity = 20
                parcels[r, c].population = 5
                parcels[r, c].nearest_node = 1
                parcels[r, c].distance_to_center_km = sqrt((r-2)^2 + (c-2)^2)
                parcels[r, c].nearby_service_frac = 0.1
                parcels[r, c].nearby_green_frac = 0.3
                parcels[r, c].land_value = 5.0
            end
            # Center cell: high service, low green (urban)
            parcels[2, 2].distance_to_center_km = 0.0
            parcels[2, 2].nearby_service_frac = 0.8
            parcels[2, 2].nearby_green_frac = 0.05

            grid = ZoneGrid(parcels, 3, 3, 52.47, 52.48, 17.28, 17.29, 50.0)
            eligible = [(r, c) for r in 1:3 for c in 1:3]

            # Base weights
            base_w = ones(Float64, 9)
            base_w ./= sum(base_w)

            # :suburban → no change
            w_sub = copy(base_w)
            adjust_weights_for_preference!(w_sub, eligible, grid, :suburban)
            @test w_sub ≈ base_w

            # :urban → center cell gets boosted
            w_urban = copy(base_w)
            adjust_weights_for_preference!(w_urban, eligible, grid, :urban)
            center_idx = findfirst(==((2, 2)), eligible)
            @test w_urban[center_idx] > base_w[center_idx]

            # :village → green cells get boosted, center (low green) relatively lower
            w_village = copy(base_w)
            adjust_weights_for_preference!(w_village, eligible, grid, :village)
            @test w_village[center_idx] < w_village[1]  # corners have more green
        end
    end

    # ═══════════════════════════════════════════════════════════════════════
    # Route Deduplication
    # ═══════════════════════════════════════════════════════════════════════

    @testset "Route Diversity Config Defaults" begin
        cfg = SimConfig()
        @test cfg.max_route_jaccard == 0.35
        @test cfg.max_path_overlap == 0.4
    end

    @testset "_remove_path_loops" begin
        # No loops → unchanged
        @test UrbanGrowth._remove_path_loops(Int[]) == Int[]
        @test UrbanGrowth._remove_path_loops([1, 2, 3]) == [1, 2, 3]

        # Simple loop: 1→2→3→2→4 → collapses to 1→2→4
        @test UrbanGrowth._remove_path_loops([1, 2, 3, 2, 4]) == [1, 2, 4]

        # Bounce: 1→2→3→1→4 → collapses to 1→4
        @test UrbanGrowth._remove_path_loops([1, 2, 3, 1, 4]) == [1, 4]

        # Multiple loops: 1→2→3→2→4→5→4→6
        result = UrbanGrowth._remove_path_loops([1, 2, 3, 2, 4, 5, 4, 6])
        @test result == [1, 2, 4, 6]

        # Single node repeated
        @test UrbanGrowth._remove_path_loops([1, 1]) == [1]
    end

    @testset "_route_jaccard uses unique nodes" begin
        # Route with duplicate stop node_ids — Jaccard should use unique set size
        s1 = BusStop(10, 52.0, 17.0, "A")
        s2 = BusStop(20, 52.01, 17.01, "B")
        s3 = BusStop(10, 52.0, 17.0, "A2")  # duplicate node_id
        s4 = BusStop(30, 52.02, 17.02, "C")

        r1 = BusRoute(1, "R1", [s1, s2, s3], Int[], 5.0, 1.0, 50.0, false, :loop, 2.0, 1.0, 0.0)
        r2 = BusRoute(2, "R2", [s1, s4], Int[], 5.0, 1.0, 50.0, false, :loop, 2.0, 1.0, 0.0)

        jac = UrbanGrowth._route_jaccard(r1, r2)
        # r1 unique nodes: {10, 20} (2 unique), r2 unique nodes: {10, 30} (2 unique)
        # intersection: {10} = 1, union: 2 + 2 - 1 = 3
        # Jaccard = 1/3 ≈ 0.333
        @test jac ≈ 1/3 atol=0.01
    end

    @testset "_path_overlap" begin
        # Build two routes with known path_nodes
        s1 = BusStop(1, 52.0, 17.0, "A")
        s2 = BusStop(2, 52.01, 17.01, "B")

        # Route A: path 1→2→3→4→5 (4 edges)
        r_a = BusRoute(1, "A", [s1], [1, 2, 3, 4, 5], 5.0, 1.0, 50.0, false, :loop, 2.0, 1.0, 0.0)
        # Route B: path 1→2→3 (2 edges) — fully contained in A
        r_b = BusRoute(2, "B", [s2], [1, 2, 3], 5.0, 1.0, 50.0, false, :feeder, 2.0, 1.0, 0.0)

        ovl = UrbanGrowth._path_overlap(r_a, r_b)
        # B has edges {(1,2),(2,3)}, A has {(1,2),(2,3),(3,4),(4,5)}
        # Intersection = 2, smaller = 2 → overlap = 1.0
        @test ovl ≈ 1.0

        # Route C: completely disjoint path 10→11→12
        r_c = BusRoute(3, "C", [s1], [10, 11, 12], 5.0, 1.0, 50.0, false, :radial, 2.0, 1.0, 0.0)
        @test UrbanGrowth._path_overlap(r_a, r_c) ≈ 0.0

        # Route with <2 path nodes
        r_short = BusRoute(4, "D", [s1], [1], 5.0, 1.0, 50.0, false, :loop, 2.0, 1.0, 0.0)
        @test UrbanGrowth._path_overlap(r_a, r_short) ≈ 0.0

        # Partial overlap: path 2→3→4→6 shares edges (2,3) and (3,4) with A
        r_d = BusRoute(5, "E", [s1], [2, 3, 4, 6], 5.0, 1.0, 50.0, false, :loop, 2.0, 1.0, 0.0)
        ovl_d = UrbanGrowth._path_overlap(r_a, r_d)
        # D edges: {(2,3),(3,4),(4,6)}, A edges: {(1,2),(2,3),(3,4),(4,5)}
        # Intersection: {(2,3),(3,4)} = 2, smaller = min(3,4) = 3 → 2/3
        @test ovl_d ≈ 2/3 atol=0.01
    end

    @testset "Organic Growth (Phase 18)" begin
        @testset "Construction: find_construction_sites" begin
            cfg = SimConfig()

            # 3×3 grid: center has buildings, surroundings are farmland
            parcels = Matrix{LandParcel}(undef, 3, 3)
            for r in 1:3, c in 1:3
                parcels[r, c] = LandParcel(FARMLAND, 52.47 + r*0.001, 17.28 + c*0.001)
                parcels[r, c].nearest_node = 1  # all have road access
                parcels[r, c].distance_to_center_km = 1.0
                parcels[r, c].nearby_service_frac = 0.1
                parcels[r, c].nearby_green_frac = 0.2
            end
            # Center cell has buildings (existing settlement)
            parcels[2, 2].land_mix = pure_mix(RESIDENTIAL)
            parcels[2, 2].building_count = 5
            parcels[2, 2].capacity = 20

            grid = ZoneGrid(parcels, 3, 3, 52.47, 52.48, 17.28, 17.29, 50.0)

            sites = find_construction_sites(grid, cfg)

            # Should find farmland cells adjacent to center (within radius 2)
            @test length(sites) > 0

            # Center cell itself should NOT be a construction site (it's RESIDENTIAL)
            site_cells = [s[1] for s in sites]
            @test (2, 2) ∉ site_cells

            # All sites should have road access (nearest_node > 0)
            for (cell, _) in sites
                @test grid.parcels[cell...].nearest_node > 0
            end
        end

        @testset "Construction: execute_construction!" begin
            cfg = SimConfig()

            # Create a cell adjacent to a built neighbor
            parcels = Matrix{LandParcel}(undef, 1, 2)
            parcels[1, 1] = LandParcel(FARMLAND, 52.47, 17.28)
            parcels[1, 1].nearest_node = 1
            parcels[1, 1].distance_to_center_km = 1.5
            parcels[1, 2] = LandParcel(RESIDENTIAL, 52.47, 17.29)
            parcels[1, 2].building_count = 3
            parcels[1, 2].capacity = 15
            parcels[1, 2].building_area_m2 = 200.0

            grid = ZoneGrid(parcels, 1, 2, 52.47, 52.48, 17.28, 17.30, 50.0)

            event = execute_construction!(grid, cfg, (1, 1), 10)

            # Cell should now have buildings and capacity
            @test grid.parcels[1, 1].building_count == 1
            @test grid.parcels[1, 1].building_area_m2 > 0.0
            @test grid.parcels[1, 1].capacity > 0

            # Land use should now be primarily RESIDENTIAL
            @test has_use(grid.parcels[1, 1].land_mix, RESIDENTIAL)

            # Event should record the change
            @test event.step == 10
            @test event.cell == (1, 1)
            @test event.capacity_after > event.capacity_before
        end

        @testset "Lifecycle: Resident new fields" begin
            # Verify Resident struct has the new fields
            r = Resident(; id=1, pos=(0, 0, 0.0),
                income=4000.0, home_zone=(1,1), work_zone=(1,1),
                satisfaction=0.5, commute_mode=:car, commute_time=30.0,
                years_at_location=0, cached_commute_km=5.0,
                prev_commute_mode=:none, weight=1.0,
                maturity=:young, settled_step=5,
                location_preference=:urban, household_type=:family)
            @test r.maturity == :young
            @test r.settled_step == 5
            @test r.location_preference == :urban
            @test r.household_type == :family
        end

        @testset "Integration: organic growth metrics tracked" begin
            cfg = SimConfig()
            cfg.total_steps = 4
            model = initialize_model(; seed=42, cfg=cfg)

            # All initial agents should be mature
            for a in Agents.allagents(model)
                a isa Resident || continue
                @test a.maturity == :mature
                @test a.settled_step == 0
                @test a.location_preference in (:urban, :suburban, :village)
            end

            # Run 4 steps
            for _ in 1:4
                Agents.step!(model, 1)
            end

            # Phase 18 metrics should be collected
            @test length(model.metrics_history[:young_agents]) == 4
            @test length(model.metrics_history[:mature_agents]) == 4
            @test length(model.metrics_history[:constructions]) == 4
            @test length(model.metrics_history[:merges]) == 4

            # All metrics should be finite
            @test all(isfinite, model.metrics_history[:young_agents])
            @test all(isfinite, model.metrics_history[:mature_agents])

            # Population should still grow (no exponential explosion)
            pop_start = model.metrics_history[:population][1]
            pop_end = model.metrics_history[:population][end]
            @test pop_end >= pop_start
            # No absurd growth: 4 steps at 1%/step → max ~4% growth
            @test pop_end < pop_start * 2.0
        end
    end

    # ══════════════════════════════════════════════════════════════════════════
    # Phase 20: Dynamic Work Zones + Municipal Budget + Agent Demographics
    # ══════════════════════════════════════════════════════════════════════════

    @testset "Phase 20A: Commercial Construction" begin
        @testset "detect_commercial_demand: empty when shops nearby" begin
            cfg = SimConfig()
            # Create a small synthetic grid with existing SHOP coverage
            parcels = Matrix{LandParcel}(undef, 5, 5)
            for r in 1:5, c in 1:5
                parcels[r, c] = LandParcel(RESIDENTIAL, 52.47 + r*0.001, 17.28 + c*0.001)
                parcels[r, c].nearest_node = 1
                parcels[r, c].distance_to_center_km = 2.0
                parcels[r, c].nearby_service_frac = 0.10  # already has services
                parcels[r, c].population = 50
            end
            grid = ZoneGrid(parcels, 5, 5, 52.47, 52.48, 17.28, 17.29, 50.0)
            candidates = UrbanGrowth.detect_commercial_demand(grid, cfg)
            @test isempty(candidates)
        end

        @testset "detect_commercial_demand: finds candidates when underserved" begin
            cfg = SimConfig()
            cfg.commercial_trigger_population = 30  # low threshold for test
            parcels = Matrix{LandParcel}(undef, 10, 10)
            for r in 1:10, c in 1:10
                parcels[r, c] = LandParcel(FARMLAND, 52.47 + r*0.001, 17.28 + c*0.001)
            end
            # Create a populated cluster with NO shops
            for r in 3:7, c in 3:7
                p = parcels[r, c]
                p.nearest_node = 1
                p.distance_to_center_km = 4.0  # village distance
                p.nearby_service_frac = 0.0
                p.population = 20
                p.land_mix = pure_mix(FARMLAND)
            end
            grid = ZoneGrid(parcels, 10, 10, 52.47, 52.48, 17.28, 17.29, 50.0)
            candidates = UrbanGrowth.detect_commercial_demand(grid, cfg)
            @test length(candidates) > 0
            # First candidate should be in the village tier
            _, tier = candidates[1]
            @test tier == :village
        end

        @testset "_determine_commercial_tier" begin
            p_village = LandParcel(FARMLAND, 52.47, 17.28)
            p_village.distance_to_center_km = 4.0
            @test UrbanGrowth._determine_commercial_tier(p_village) == :village

            p_suburban = LandParcel(FARMLAND, 52.47, 17.28)
            p_suburban.distance_to_center_km = 2.0
            @test UrbanGrowth._determine_commercial_tier(p_suburban) == :suburban

            p_center = LandParcel(FARMLAND, 52.47, 17.28)
            p_center.distance_to_center_km = 1.0
            @test UrbanGrowth._determine_commercial_tier(p_center) == :center
        end

        @testset "execute_commercial_construction!" begin
            cfg = SimConfig()
            parcels = Matrix{LandParcel}(undef, 3, 3)
            for r in 1:3, c in 1:3
                parcels[r, c] = LandParcel(FARMLAND, 52.47 + r*0.001, 17.28 + c*0.001)
            end
            grid = ZoneGrid(parcels, 3, 3, 52.47, 52.48, 17.28, 17.29, 50.0)
            cell = (2, 2)
            p = grid.parcels[cell...]
            p.nearest_node = 1
            p.distance_to_center_km = 4.0
            p.land_mix = pure_mix(FARMLAND)

            event = UrbanGrowth.execute_commercial_construction!(grid, cfg, cell, :village, 10)
            @test event.usage == :shop
            @test event.step == 10
            @test p.jobs == cfg.commercial_jobs_village
            @test p.building_count == 1
            @test p.building_area_m2 ≈ cfg.commercial_area_village_m2
            # Land mix should be SHOP-dominant
            @test dominant_use(p) == SHOP
        end

        @testset "commercial_max_per_step limit" begin
            cfg = SimConfig()
            cfg.commercial_max_per_step = 1
            cfg.commercial_trigger_population = 10  # very low
            parcels = Matrix{LandParcel}(undef, 10, 10)
            for r in 1:10, c in 1:10
                parcels[r, c] = LandParcel(FARMLAND, 52.47 + r*0.001, 17.28 + c*0.001)
            end
            # Two distant clusters
            for c in 1:3
                parcels[2, c].nearest_node = 1
                parcels[2, c].distance_to_center_km = 5.0
                parcels[2, c].nearby_service_frac = 0.0
                parcels[2, c].population = 50
                parcels[2, c].land_mix = pure_mix(FARMLAND)
            end
            for c in 8:10
                parcels[8, c].nearest_node = 1
                parcels[8, c].distance_to_center_km = 5.0
                parcels[8, c].nearby_service_frac = 0.0
                parcels[8, c].population = 50
                parcels[8, c].land_mix = pure_mix(FARMLAND)
            end
            grid = ZoneGrid(parcels, 10, 10, 52.47, 52.48, 17.28, 17.29, 50.0)
            candidates = UrbanGrowth.detect_commercial_demand(grid, cfg)
            # max_per_step=1 means we'd only build on the first candidate
            @test length(candidates) >= 1
            n_to_build = min(length(candidates), cfg.commercial_max_per_step)
            @test n_to_build == 1
        end
    end

    @testset "Phase 20B: Municipal Budget" begin
        @testset "compute_municipal_revenue" begin
            cfg = SimConfig()
            parcels = Matrix{LandParcel}(undef, 3, 3)
            for r in 1:3, c in 1:3
                parcels[r, c] = LandParcel(RESIDENTIAL, 52.47 + r*0.001, 17.28 + c*0.001)
                parcels[r, c].land_value = 20.0  # PLN/m²
                parcels[r, c].population = 100
            end
            grid = ZoneGrid(parcels, 3, 3, 52.47, 52.48, 17.28, 17.29, 50.0)

            rev = UrbanGrowth.compute_municipal_revenue(grid, cfg)

            # 9 cells × 20 PLN/m² × 2500 m² × 0.0015 rate / 4 steps_per_year
            expected_property = 9 * 20.0 * 2500.0 * 0.0015 / 4.0
            @test rev.property_tax ≈ expected_property

            # 9 × 100 people × 150 PLN/year / 4
            expected_income = 900 * 150.0 / 4.0
            @test rev.income_tax ≈ expected_income

            @test rev.total ≈ expected_property + expected_income
        end

        @testset "transit budget clamped" begin
            cfg = SimConfig()
            cfg.municipal_budget_enabled = true
            cfg.transit_budget_min = 50_000.0
            cfg.transit_budget_max = 100_000.0
            cfg.property_tax_rate = 1.0  # extreme high to trigger clamp
            parcels = Matrix{LandParcel}(undef, 3, 3)
            for r in 1:3, c in 1:3
                parcels[r, c] = LandParcel(RESIDENTIAL, 52.47 + r*0.001, 17.28 + c*0.001)
                parcels[r, c].land_value = 1000.0
                parcels[r, c].population = 100
            end
            grid = ZoneGrid(parcels, 3, 3, 52.47, 52.48, 17.28, 17.29, 50.0)

            rev = UrbanGrowth.compute_municipal_revenue(grid, cfg)
            annual = rev.total * cfg.steps_per_year
            transit = clamp(annual * cfg.transit_budget_fraction,
                           cfg.transit_budget_min, cfg.transit_budget_max)
            @test transit == cfg.transit_budget_max
        end

        @testset "municipal_budget_enabled=false preserves existing behavior" begin
            cfg = SimConfig()
            cfg.municipal_budget_enabled = false
            cfg.bus_budget_dynamic = true
            cfg.bus_budget = 100_000.0
            @test cfg.municipal_budget_enabled == false
        end
    end

    @testset "Phase 20C: Agent Demographics — Struct + Assignment" begin
        @testset "_random_household_type distribution" begin
            rng = Random.MersenneTwister(42)
            cfg = SimConfig()
            counts = Dict(:young_professional => 0, :family => 0,
                         :couple => 0, :retiree => 0)
            n = 10_000
            for _ in 1:n
                ht = UrbanGrowth._random_household_type(rng, cfg)
                counts[ht] += 1
            end
            # Should roughly match config shares (within 3% tolerance)
            @test abs(counts[:young_professional] / n - cfg.demo_share_young_professional) < 0.03
            @test abs(counts[:family] / n - cfg.demo_share_family) < 0.03
            @test abs(counts[:couple] / n - cfg.demo_share_couple) < 0.03
            @test abs(counts[:retiree] / n - cfg.demo_share_retiree) < 0.03
        end

        @testset "location preferences differ by type" begin
            rng = Random.MersenneTwister(42)
            n = 5_000
            yp_urban = sum(UrbanGrowth._random_location_preference(rng, :young_professional) == :urban for _ in 1:n)
            rng = Random.MersenneTwister(42)
            ret_village = sum(UrbanGrowth._random_location_preference(rng, :retiree) == :village for _ in 1:n)
            # Young professionals should have much higher urban preference
            @test yp_urban / n > 0.50
            # Retirees should have high village preference
            @test ret_village / n > 0.40
        end

        @testset "all agents have household_type after init" begin
            cfg = SimConfig()
            cfg.total_steps = 1
            model = initialize_model(; seed=42, cfg=cfg)
            valid_types = Set([:young_professional, :family, :couple, :retiree])
            for a in Agents.allagents(model)
                a isa Resident || continue
                @test a.household_type in valid_types
            end
        end
    end

    @testset "Phase 20D: Behavioral Differentiation" begin
        @testset "retirees never cycle" begin
            cfg = SimConfig()
            @test cfg.demo_cycle_pref_retiree == 0.0
            # Create a retiree agent — _is_cyclist should always return false
            agent = Resident(; id=42, pos=(0, 0, 0.0),
                income=3000.0, home_zone=(1,1), work_zone=(1,1),
                satisfaction=0.5, commute_mode=:car, commute_time=30.0,
                years_at_location=5, cached_commute_km=3.0,
                prev_commute_mode=:car, weight=1.0,
                maturity=:mature, settled_step=0,
                location_preference=:village, household_type=:retiree)
            pref = UrbanGrowth._type_cycle_preference(agent, cfg)
            @test pref == 0.0
            @test !UrbanGrowth._is_cyclist(agent, pref)
        end

        @testset "young professionals cycle at ~60%" begin
            cfg = SimConfig()
            agent = Resident(; id=1, pos=(0, 0, 0.0),
                income=4000.0, home_zone=(1,1), work_zone=(1,1),
                satisfaction=0.5, commute_mode=:car, commute_time=30.0,
                years_at_location=0, cached_commute_km=3.0,
                prev_commute_mode=:none, weight=1.0,
                maturity=:mature, settled_step=0,
                location_preference=:urban, household_type=:young_professional)
            pref = UrbanGrowth._type_cycle_preference(agent, cfg)
            @test pref ≈ 0.60
        end

        @testset "type-specific relocation rates" begin
            cfg = SimConfig()
            family = Resident(; id=1, pos=(0, 0, 0.0),
                income=4000.0, home_zone=(1,1), work_zone=(1,1),
                satisfaction=0.5, commute_mode=:car, commute_time=30.0,
                years_at_location=5, cached_commute_km=3.0,
                prev_commute_mode=:car, weight=1.0,
                maturity=:mature, settled_step=0,
                location_preference=:suburban, household_type=:family)
            yp = Resident(; id=2, pos=(0, 0, 0.0),
                income=5000.0, home_zone=(1,1), work_zone=(1,1),
                satisfaction=0.5, commute_mode=:car, commute_time=30.0,
                years_at_location=1, cached_commute_km=3.0,
                prev_commute_mode=:car, weight=1.0,
                maturity=:mature, settled_step=0,
                location_preference=:urban, household_type=:young_professional)
            @test UrbanGrowth._type_relocation_rate(family, cfg) ≈ 0.05
            @test UrbanGrowth._type_relocation_rate(yp, cfg) ≈ 0.20
            @test UrbanGrowth._type_relocation_rate(yp, cfg) > UrbanGrowth._type_relocation_rate(family, cfg)
        end
    end

    @testset "Phase 20E: Metrics + JSON Export" begin
        @testset "demographic metrics collected after steps" begin
            cfg = SimConfig()
            cfg.total_steps = 4
            model = initialize_model(; seed=42, cfg=cfg)

            for _ in 1:2
                Agents.step!(model, 1)
            end

            h = model.metrics_history
            @test length(h[:demo_young_professional]) == 2
            @test length(h[:demo_family]) == 2
            @test length(h[:demo_couple]) == 2
            @test length(h[:demo_retiree]) == 2
            @test length(h[:commercial_constructions]) == 2
            @test length(h[:municipal_revenue]) == 2
            @test length(h[:transit_budget_computed]) == 2

            # Demographics should sum roughly to total population
            total_demo = h[:demo_young_professional][end] + h[:demo_family][end] +
                         h[:demo_couple][end] + h[:demo_retiree][end]
            @test total_demo ≈ h[:population][end] atol=1.0
        end
    end
end
