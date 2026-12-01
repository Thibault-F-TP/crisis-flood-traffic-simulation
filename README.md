# Adaptive Crisis Traffic & Flood Simulation (Storm Kirk)

Agent-based modeling (ABM) and hydrological simulation of the **Storm Kirk flash flood (October 9–10, 2024)** in Saint-Rémy-lès-Chevreuse, France, developed at **Télécom Paris (Institut Polytechnique de Paris)** using **GAMA Platform (GAML)**, **Python**, and **QGIS**.

[View Summary Poster (PDF)](poster.pdf)

## Overview

The simulation couples a 2D cellular-automata hydrological model with a multi-agent urban mobility model of **4,000 heterogeneous agents** (`workers`, `students`, `retired/vulnerable`, `tourists`) and background transit traffic (`D906`/`D938`) to evaluate crisis-response strategies:

* **`Kirk_Manuel` & `Kirk_Auto`:** Replays the historical Storm Kirk timeline (94 mm/24h rainfall peak, sequential overflow of the Montabé, Rhodon, and Yvette rivers, vertical confinement, school closures, RER B suspension, and SDIS 78/91 firefighter deployments).
* **`Naturel` vs. `Optimise` (`comparaison_evacuation`):** Parallel side-by-side experiment comparing spontaneous uncoordinated homebound traffic (including panic routing and flooded-road crossing attempts) against coordinated anti-flood evacuation routing.

## Repository Structure

```text
crisis-flood-traffic-simulation/
├── crisis-traffic/
│   ├── models/
│   │   ├── kirk-inondation.gaml   # Main simulation, global reflexes & parallel experiments
│   │   ├── especes_carte.gaml     # GIS spatial agents (buildings, dynamic road graph, flood zones, rivers)
│   │   ├── hydrologie.gaml        # 20m DEM grid, rainfall runoff, groundwater seepage & river hydrographs
│   │   ├── people.gaml            # Multi-agent behavior, IDM car-following, perception delays & routing
│   │   ├── pompiers.gaml          # Emergency services (SDIS 78/91 firefighter units)
│   │   ├── actions.gaml           # Event API (activer_*) & dynamic graph rebuilding
│   │   └── parametres.gaml        # Global simulation, IDM & hydrological parameters
│   └── includes/chevreuse/        # Local GIS shapefiles & DEM directory
├── map-generator/
│   └── mnt_to_asc.py              # Python script resampling 1m IGN RGE ALTI DEM to 20m ASCII grid
├── carte_GIS/                     # QGIS project & GeoPackage layers (Lambert-93 / WGS84)
└── poster.pdf                     # Summary research & architecture poster
```

## Key Modeling Features

* **Dynamic Spatial & Road Graph (`especes_carte.gaml`):** Integrates OpenStreetMap road networks and categorized buildings (`home`, `work`, `school`, `retirement_home`). Dynamically removes road edges when intersecting terrain cells exceed `0.30 m` water depth (`blocked_by_flood`) or upon valley road closures (`blocked_by_admin`), restoring connectivity as water recedes.
* **Cellular-Automata Hydrology (`hydrologie.gaml`):** Conservative 8-neighbor gravity water propagation over a 20 m IGN Digital Elevation Model (`200x150` cells), calibrated for watershed concentration times (Montabé plateau vs. Rhodon/Yvette valley).
* **Microscopic & Behavioral Traffic (`people.gaml`):** Combines the **Intelligent Driver Model (IDM)** with profile-dependent information delays, parent school-pickup reflexes, vertical confinement for vulnerable populations, and vehicle abandonment.

## Running the Simulation

1. Install **GAMA Platform (v1.9+)**.
2. Place the local IGN DEM (`mnt_chevreuse_20m.asc`, generated via `python map-generator/mnt_to_asc.py`) and GIS shapefiles into `crisis-traffic/includes/chevreuse/`.
3. Open `crisis-traffic/models/kirk-inondation.gaml` and run `kirk_simulation` or `comparaison_evacuation`.

## Team & Contributions

Developed at **Télécom Paris** (2025–2026):
* **Thibault Fraigneau** — GIS data pipeline (QGIS/OSM), spatial agent modeling (`especes_carte.gaml`), building classification, and dynamic road-graph accessibility
* **Charles Gravier** — Cellular-automata hydrological model (`hydrologie.gaml`), DEM resampling (`mnt_to_asc.py`), and river hydrographs
* **Jules** — Citizen & vehicle agent behaviors (`people.gaml`), IDM traffic physics, and transit flow
* **Louis** — Crisis timeline orchestration, emergency response units (`pompiers.gaml`), and shelter evacuation
