"""
Agent definitions for the urban growth ABM.
Uses Agents.jl @agent macro with OSMAgent base for movement on road networks.
"""

using Agents

@agent struct Resident(OSMAgent)
    income::Float64              # Monthly income (PLN)
    home_zone::Tuple{Int,Int}    # (row, col) in ZoneGrid
    work_zone::Tuple{Int,Int}    # (row, col) in ZoneGrid
    satisfaction::Float64        # 0-1, below threshold triggers relocation
    commute_mode::Symbol         # :car, :bus, :walk, :cycle, :train
    commute_time::Float64        # Minutes (computed from graph)
    years_at_location::Int       # Inertia factor — moving has cost
    cached_commute_km::Float64   # Graph shortest-path distance, recomputed on relocation
    prev_commute_mode::Symbol    # Previous step's mode, for stability tracking (:none = new agent)
    weight::Float64              # Population weight — 1.0 normally, >1.0 when agent cap active

    # ── Phase 18: Organic growth lifecycle fields ──────────────────────────
    maturity::Symbol             # :young (growth frontier) or :mature (stable population)
    settled_step::Int            # step when agent was created/placed (for FIFO promotion)
    location_preference::Symbol  # :urban, :suburban, :village — affects settlement weight

    # ── Phase 20C: Agent demographics ────────────────────────────────────
    household_type::Symbol       # :young_professional, :family, :couple, :retiree
end

@agent struct Business(OSMAgent)
    sector::Symbol               # :retail, :office, :industrial, :service
    employees::Int
    revenue::Float64
    zone::Tuple{Int,Int}         # (row, col) in ZoneGrid
end
