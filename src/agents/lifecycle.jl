"""
Agent lifecycle management for organic growth (Phase 18C).

Two operations keep the agent pools balanced:
- **Merge**: consolidate mature agents to free slots (tiered by pool pressure)
- **Promote**: move oldest eligible young agents to mature pool

Merging runs periodically (every merge_interval steps). Promotion runs every
step — young agents that have existed long enough AND have room in the mature
pool get promoted immediately.

## Merge tiers (by pool pressure = total_agents / total_capacity)

| Pressure | Tier | Search radius | Description |
|----------|------|---------------|-------------|
| < 80%    | Normal | 0 (same cell) | Income-based, no budget limit |
| ≥ 80%    | Neighborhood | 2 cells (~100m) | Budgeted, gradual |
| ≥ 90%    | Extended | 4 cells (~200m) | Budgeted, gradual |
| ≥ 95%    | Global | ∞ (prefer nearby) | Budgeted, gradual |

Escalated merge budget: starts at 4% of mature count, +1% per consecutive
step at high pressure, capped at 15%. Hard floor: mature pool never drops
below 75% of max_mature.
"""

using Agents

"""
    merge_similar_agents!(model) -> Int

Merge mature agents to free pool slots. Two phases:

1. **Normal merge** (always): same-cell, income-tolerant, no budget limit.
   Safe because no spatial distortion.

2. **Escalated merge** (pool pressure ≥ 80%): expands search radius based
   on tier, with a gradual budget that ramps up over consecutive steps.
   Cross-cell merges transfer population from merged-away cell to survivor.

Returns total agents removed across both phases.
"""
function merge_similar_agents!(model)::Int
    cfg = model.config
    base_tol = cfg.merge_income_tolerance

    # Count pools
    n_young = 0
    n_mature = 0
    for a in allagents(model)
        a isa Resident || continue
        if a.maturity == :young; n_young += 1; else; n_mature += 1; end
    end

    total_pool = cfg.max_young + cfg.max_mature
    pressure = total_pool > 0 ? (n_young + n_mature) / total_pool : 0.0
    pressure = clamp(pressure, 0.0, 1.0)

    # Adaptive income tolerance (ramps with pressure)
    effective_tol = base_tol + (1.0 - base_tol) * pressure^2

    # Group mature agents by home_zone
    by_zone = Dict{Tuple{Int,Int}, Vector{Int}}()
    for agent in allagents(model)
        agent isa Resident || continue
        agent.maturity == :mature || continue
        zone = agent.home_zone
        if haskey(by_zone, zone)
            push!(by_zone[zone], agent.id)
        else
            by_zone[zone] = [agent.id]
        end
    end

    # ── Phase 1: Normal same-cell merge (always, no budget) ──────────────
    to_remove = Int[]
    _merge_within_cells!(model, by_zone, effective_tol, to_remove, typemax(Int))

    # Remove phase 1 agents and update by_zone
    for aid in to_remove
        remove_agent!(aid, model)
    end
    normal_merged = length(to_remove)

    # Recount mature after normal merge
    n_mature -= normal_merged

    # Recompute pressure after normal merge
    pressure = total_pool > 0 ? (n_young + n_mature) / total_pool : 0.0
    pressure = clamp(pressure, 0.0, 1.0)

    # ── Phase 2: Escalated merge (if still above 80%) ────────────────────
    escalated_merged = 0

    if pressure >= 0.80
        # Track consecutive steps at high pressure for budget escalation
        model.merge_pressure_steps += 1
        steps_at_pressure = model.merge_pressure_steps

        # Budget: 4% first step, +1% per consecutive step, cap 15%
        merge_rate = clamp(0.04 + 0.01 * (steps_at_pressure - 1), 0.04, 0.15)
        merge_budget = max(1, floor(Int, merge_rate * n_mature))

        # Floor: never drop mature below 75% of max_mature
        floor_mature = ceil(Int, 0.75 * cfg.max_mature)
        max_removable = max(0, n_mature - floor_mature)
        merge_budget = min(merge_budget, max_removable)

        if merge_budget > 0
            # Determine search radius by tier
            search_radius = if pressure >= 0.95
                -1  # global (prefer nearby)
            elseif pressure >= 0.90
                4   # extended neighborhood (~200m)
            else
                2   # neighborhood (~100m)
            end

            # Rebuild by_zone after phase 1 removals
            by_zone_fresh = Dict{Tuple{Int,Int}, Vector{Int}}()
            for agent in allagents(model)
                agent isa Resident || continue
                agent.maturity == :mature || continue
                zone = agent.home_zone
                if haskey(by_zone_fresh, zone)
                    push!(by_zone_fresh[zone], agent.id)
                else
                    by_zone_fresh[zone] = [agent.id]
                end
            end

            grid = model.zone_grid
            to_remove_esc = Int[]

            if search_radius >= 0
                # Neighborhood/extended merge: expand search radius
                _merge_neighborhood!(model, grid, by_zone_fresh, effective_tol,
                                     search_radius, to_remove_esc, merge_budget)
            else
                # Global merge: any pair, prefer nearby
                _merge_global!(model, grid, by_zone_fresh, effective_tol,
                               to_remove_esc, merge_budget)
            end

            # Remove and update population for cross-cell merges
            for aid in to_remove_esc
                remove_agent!(aid, model)
            end
            escalated_merged = length(to_remove_esc)
        end
    else
        # Below threshold — reset escalation counter
        model.merge_pressure_steps = 0
    end

    return normal_merged + escalated_merged
end

"""
    _merge_within_cells!(model, by_zone, tol, to_remove, budget)

Merge agents within the same cell. No spatial distortion — safe to run
without budget limits. Chain merges allowed (one survivor absorbs multiple).
"""
function _merge_within_cells!(model, by_zone, tol, to_remove, budget)
    merged = Set{Int}()

    for (zone, ids) in by_zone
        length(ids) < 2 && continue
        length(to_remove) >= budget && break

        for i in 1:length(ids)
            length(to_remove) >= budget && break
            ids[i] in merged && continue
            a1 = model[ids[i]]

            for j in (i+1):length(ids)
                length(to_remove) >= budget && break
                ids[j] in merged && continue
                a2 = model[ids[j]]

                # Income tolerance check
                avg_inc = (a1.income + a2.income) / 2.0
                if avg_inc > 0.0
                    abs(a1.income - a2.income) / avg_inc <= tol || continue
                end

                # Merge a2 into a1
                _do_merge!(a1, a2)

                push!(merged, ids[j])
                push!(to_remove, ids[j])
            end
        end
    end
end

"""
    _merge_neighborhood!(model, grid, by_zone, tol, radius, to_remove, budget)

Merge agents across neighboring cells (within `radius` cells).
Transfers population from merged-away cell to survivor's cell.
"""
function _merge_neighborhood!(model, grid, by_zone, tol, radius,
                               to_remove, budget)
    merged = Set{Int}()
    # Track which zones we've already processed as "center" to avoid duplicates
    processed = Set{Tuple{Int,Int}}()

    for (zone, ids) in by_zone
        length(to_remove) >= budget && break
        zone in processed && continue
        push!(processed, zone)

        # Collect all agents in this zone + neighbors
        r0, c0 = zone
        candidates = Tuple{Int, Tuple{Int,Int}}[]  # (agent_id, home_zone)
        for (aid) in ids
            aid in merged || push!(candidates, (aid, zone))
        end
        for dr in -radius:radius, dc in -radius:radius
            (dr == 0 && dc == 0) && continue
            neighbor = (r0 + dr, c0 + dc)
            neighbor in processed && continue  # already handled as center
            if haskey(by_zone, neighbor)
                for aid in by_zone[neighbor]
                    aid in merged || push!(candidates, (aid, neighbor))
                end
            end
        end

        length(candidates) < 2 && continue

        # Greedy merge: try to pair agents from different cells first
        # (same-cell was already handled in phase 1)
        for i in 1:length(candidates)
            length(to_remove) >= budget && break
            aid_i, zone_i = candidates[i]
            aid_i in merged && continue
            a1 = model[aid_i]

            for j in (i+1):length(candidates)
                length(to_remove) >= budget && break
                aid_j, zone_j = candidates[j]
                aid_j in merged && continue
                zone_i == zone_j && continue  # same-cell already done in phase 1
                a2 = model[aid_j]

                # Income tolerance
                avg_inc = (a1.income + a2.income) / 2.0
                if avg_inc > 0.0
                    abs(a1.income - a2.income) / avg_inc <= tol || continue
                end

                # Cross-cell merge: transfer population
                pop_move = round(Int, a2.weight)
                grid.parcels[zone_j...].population = max(0, grid.parcels[zone_j...].population - pop_move)
                grid.parcels[zone_i...].population += pop_move

                _do_merge!(a1, a2)

                push!(merged, aid_j)
                push!(to_remove, aid_j)
                break  # one merge per survivor per pass (gradual)
            end
        end
    end
end

"""
    _merge_global!(model, grid, by_zone, tol, to_remove, budget)

Global merge: any two mature agents can merge, regardless of distance.
Agents are paired by proximity (closest cells first) to minimize spatial
distortion. Population transfers from merged-away cell to survivor.
"""
function _merge_global!(model, grid, by_zone, tol, to_remove, budget)
    # Collect all mature agents with cell coordinates
    agents_list = Tuple{Int, Tuple{Int,Int}}[]  # (agent_id, home_zone)
    for (zone, ids) in by_zone
        for aid in ids
            push!(agents_list, (aid, zone))
        end
    end

    length(agents_list) < 2 && return

    # Sort by distance to center of grid (puts nearby agents close in list)
    # This is a heuristic — not perfect spatial proximity, but cheap and
    # effective at grouping agents by location for nearby-first pairing.
    center_r = grid.rows ÷ 2
    center_c = grid.cols ÷ 2
    sort!(agents_list, by=x -> (x[2][1] - center_r)^2 + (x[2][2] - center_c)^2)

    merged = Set{Int}()

    for i in 1:length(agents_list)
        length(to_remove) >= budget && break
        aid_i, zone_i = agents_list[i]
        aid_i in merged && continue
        a1 = model[aid_i]

        # Search forward in the sorted list (nearby agents)
        for j in (i+1):min(i+50, length(agents_list))  # search window of 50
            length(to_remove) >= budget && break
            aid_j, zone_j = agents_list[j]
            aid_j in merged && continue
            a2 = model[aid_j]

            # Income tolerance
            avg_inc = (a1.income + a2.income) / 2.0
            if avg_inc > 0.0
                abs(a1.income - a2.income) / avg_inc <= tol || continue
            end

            # Cross-cell merge: transfer population
            if zone_i != zone_j
                pop_move = round(Int, a2.weight)
                grid.parcels[zone_j...].population = max(0, grid.parcels[zone_j...].population - pop_move)
                grid.parcels[zone_i...].population += pop_move
            end

            _do_merge!(a1, a2)

            push!(merged, aid_j)
            push!(to_remove, aid_j)
            break  # one merge per survivor per pass (gradual)
        end
    end
end

"""
    _do_merge!(survivor, consumed)

Transfer weight, income, satisfaction, and mode from consumed into survivor.
The consumed agent should be removed from the model after this call.
"""
function _do_merge!(a1::Resident, a2::Resident)
    w1, w2 = a1.weight, a2.weight
    total_w = w1 + w2

    a1.weight = total_w
    a1.income = (a1.income * w1 + a2.income * w2) / total_w
    a1.satisfaction = (a1.satisfaction * w1 + a2.satisfaction * w2) / total_w
    a1.years_at_location = max(a1.years_at_location, a2.years_at_location)

    # Survivor keeps the heavier agent's commute mode and household type
    if w2 > w1
        a1.commute_mode = a2.commute_mode
        a1.household_type = a2.household_type
    end
end

"""
    promote_young_agents!(model) -> Int

Promote eligible young agents to mature pool.

A young agent is eligible when:
  - `(model.step_count - agent.settled_step) >= cfg.min_maturation_steps`
  - There is room in the mature pool (`n_mature < max_mature`)

Oldest first (FIFO by settled_step).
Returns count of promotions.
"""
function promote_young_agents!(model)::Int
    cfg = model.config

    # Count current mature agents
    n_mature = 0
    for a in allagents(model)
        a isa Resident || continue
        a.maturity == :mature && (n_mature += 1)
    end

    room = cfg.max_mature - n_mature
    room <= 0 && return 0

    # Collect eligible young agents
    eligible = Tuple{Int, Int}[]  # (agent_id, settled_step)
    for a in allagents(model)
        a isa Resident || continue
        a.maturity == :young || continue
        (model.step_count - a.settled_step) >= cfg.min_maturation_steps || continue
        push!(eligible, (a.id, a.settled_step))
    end

    isempty(eligible) && return 0

    # Sort by settled_step ascending (oldest first = FIFO)
    sort!(eligible, by=x -> x[2])

    n_promote = min(room, length(eligible))
    for i in 1:n_promote
        aid = eligible[i][1]
        agent = model[aid]
        agent.maturity = :mature
    end

    return n_promote
end
