"""
Agent lifecycle management for organic growth (Phase 18C).

Two operations keep the agent pools balanced:
- **Merge**: consolidate similar mature agents in the same cell → frees slots
- **Promote**: move oldest eligible young agents to mature pool

Merging runs periodically (every merge_interval steps). Promotion runs every
step — young agents that have existed long enough AND have room in the mature
pool get promoted immediately.
"""

using Agents

"""
    merge_similar_agents!(model) -> Int

Merge mature agents in the same home_zone to free pool slots.

**Adaptive tolerance**: merging gets more aggressive as pools fill up.
At low occupancy (pools < 50% full), only agents with income within 30%
merge. At high occupancy (pools > 90% full), ANY two agents in the same
cell merge regardless of income — the system prioritizes freeing slots
over demographic precision.

Formula: effective_tolerance = base_tolerance + (1.0 - base_tolerance) × pressure²
where pressure = (n_young + n_mature) / (max_young + max_mature)

At pressure=0.5: tol ≈ 0.30 (base)
At pressure=0.8: tol ≈ 0.75
At pressure=0.95: tol ≈ 0.93 (almost unconditional)

Multiple merges per cell per pass are allowed (chain merge). The survivor
gets combined weight, weighted-average income/satisfaction, and the
heavier agent's commute mode.

Returns count of agents removed (= slots freed for promotion).
"""
function merge_similar_agents!(model)::Int
    cfg = model.config
    base_tol = cfg.merge_income_tolerance

    # Compute pool pressure: how full are the pools?
    n_young = 0
    n_mature = 0
    for a in allagents(model)
        a isa Resident || continue
        if a.maturity == :young; n_young += 1; else; n_mature += 1; end
    end
    total_pool = cfg.max_young + cfg.max_mature
    pressure = total_pool > 0 ? (n_young + n_mature) / total_pool : 0.0
    pressure = clamp(pressure, 0.0, 1.0)

    # Adaptive tolerance: ramps from base_tol to ~1.0 as pools fill
    # Quadratic ramp → gentle at low pressure, aggressive near capacity
    effective_tol = base_tol + (1.0 - base_tol) * pressure^2

    # Group mature agents by home_zone for O(n) scan
    by_zone = Dict{Tuple{Int,Int}, Vector{Int}}()  # zone → agent ids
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

    to_remove = Int[]

    for (zone, ids) in by_zone
        length(ids) < 2 && continue

        # Greedy pairwise merge — chain merges allowed within a cell
        merged = Set{Int}()
        for i in 1:length(ids)
            ids[i] in merged && continue
            a1 = model[ids[i]]

            for j in (i+1):length(ids)
                ids[j] in merged && continue
                a2 = model[ids[j]]

                # Check similarity: income within adaptive tolerance
                avg_inc = (a1.income + a2.income) / 2.0
                if avg_inc > 0.0
                    abs(a1.income - a2.income) / avg_inc <= effective_tol || continue
                end

                # Merge a2 into a1 (a1 survives)
                w1, w2 = a1.weight, a2.weight
                total_w = w1 + w2

                a1.weight = total_w
                a1.income = (a1.income * w1 + a2.income * w2) / total_w
                a1.satisfaction = (a1.satisfaction * w1 + a2.satisfaction * w2) / total_w
                a1.years_at_location = max(a1.years_at_location, a2.years_at_location)

                # Survivor keeps the heavier agent's commute mode
                if w2 > w1
                    a1.commute_mode = a2.commute_mode
                end

                push!(merged, ids[j])
                push!(to_remove, ids[j])
                # No break — a1 can absorb more agents in this pass
            end
        end
    end

    # Remove merged-away agents (safe — not iterating agents collection)
    for aid in to_remove
        remove_agent!(aid, model)
    end

    return length(to_remove)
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
