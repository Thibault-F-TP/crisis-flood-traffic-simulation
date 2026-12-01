model kirk_inondation_2024

// Modélisation de l'inondation Kirk à Saint-Rémy-lès-Chevreuse (9–10 octobre 2024).
// Responsables : Jules (people), Tibo (carte), Gravier (hydrologie), Louis (services d'urgence)
//
// Architecture modulaire :
//   parametres.gaml      — toutes les variables globales
//   actions.gaml         — fonctions + actions (activer_*, gestion graphe)
//   especes_carte.gaml   — building, road, flood_zone, waterway, terrain_cell  (Tibo)
//   hydrologie.gaml      — grid mnt_cell, dynamique de l'eau                   (Gravier)
//   people.gaml          — people, car, abandoned_car, exit_point               (Jules)
//   pompiers.gaml        — firefighter SDIS 78/91                               (Louis)

import "parametres.gaml"
import "actions.gaml"
import "especes_carte.gaml"
import "hydrologie.gaml"
import "people.gaml"
import "pompiers.gaml"

global {

	// -------------------------------------------------------------------------
	// HORLOGE — doit s'exécuter avant tous les reflexes qui lisent sim_hours_elapsed
	// -------------------------------------------------------------------------

	// Scénario Base uniquement : pas réduit au démarrage pour que les déplacements
	// des agents soient visibles. Passé 0.1 h simulées, retour au pas normal.
	reflex adapt_step_base when: selected_scenario = "Base" {
		step <- (sim_hours_elapsed < 0.1 ? 5 : 60) * speed_factor #s;
	}

	// Vie normale (15h–16h, t<1h) en accéléré à 5 min/cycle,
	// puis 1 min/cycle dès que l'inondation démarre à 16h.
	// speed_factor permet d'accélérer/ralentir à la volée via les boutons de l'expérience.
	reflex adapt_step when: selected_scenario != "Base" {
		step <- (sim_hours_elapsed < 1.0 ? 300 : 60) * speed_factor #s;
	}

	reflex tick_time {
		sim_hours_elapsed          <- sim_hours_elapsed + step / 3600.0;
		elapsed_simulation_seconds <- elapsed_simulation_seconds + step / 1.0 #s;
	}

	// Injection du débit amont de chaque rivière en crue à sa cellule d'entrée.
	reflex river_inflow {
		if montabe_en_crue and inlet_montabe != nil {
			float d <- discharge_to_depth(hydrograph(sim_hours_elapsed - montabe_t0, 2.0, 10.0, q_montabe_peak));
			ask inlet_montabe { water_depth <- water_depth + d; }
		}
		if rhodon_en_crue and inlet_rhodon != nil {
			float d <- discharge_to_depth(hydrograph(sim_hours_elapsed - rhodon_t0, 4.0, 14.0, q_rhodon_peak));
			ask inlet_rhodon { water_depth <- water_depth + d; }
		}
		if yvette_en_crue and inlet_yvette != nil {
			float d <- discharge_to_depth(hydrograph(sim_hours_elapsed - yvette_t0, 3.0, 16.0, q_yvette_peak));
			ask inlet_yvette { water_depth <- water_depth + d; }
		}
	}

	// Réévaluation périodique de l'accessibilité routière au fil de la montée des eaux.
	reflex flood_road_update when: (selected_scenario != "Base" or montabe_en_crue) and every(10 #cycle) {
		do refresh_road_accessibility;
	}

	// -------------------------------------------------------------------------
	// INITIALISATION
	// -------------------------------------------------------------------------
	init {
		create building from: shape_file_buildings with: [type_bat :: string(read("type_bat"))];
		create road from: shape_file_roads with: [
			road_length  :: float(read("length")),
			highway      :: string(read("highway")),
			oneway_value :: string(read("oneway")),
			full_id      :: string(read("full_id"))
		];
		road_w227 <- road first_with (each.full_id = "w227399352");
		create flood_zone from: shape_file_flood_zones with: [flood_lvl :: int(read("flood_lvl"))];
		create waterway from: shape_file_waterways with: [
			waterway_type :: string(read("waterway")),
			wname         :: string(read("name"))
		];

		// Construction initiale des deux graphes (normal + panique)
		road_weights <- road as_map (each :: each.road_length);
		road_graph   <- as_edge_graph(road) with_weights road_weights;
		map<road, float> init_pw <- road as_map (each ::
			each.road_length * (
				each.highway = "motorway" or each.highway = "trunk"
				or each.highway = "primary" or each.highway = "secondary"
				or each.highway = "tertiary"
				? 1.0 : float(panic_road_weight_factor)));
		road_graph_panic <- as_edge_graph(road) with_weights init_pw;

		// Entrées des rivières dérivées du relief réel (point le plus bas de chaque bord).
		// On exclut les cellules is_nodata (altitude relevée à 250 m dans hydrologie.gaml)
		// pour que valley_floor_alt reflète le vrai fond de vallée (~70 m) et non les zones
		// incomplètes du TIF.
		int gy_max <- max(mnt_cell collect each.grid_y);
		valley_floor_alt <- (mnt_cell where (not each.is_nodata)) min_of each.altitude;
		mnt_alt_min      <- valley_floor_alt;
		mnt_alt_max      <- (mnt_cell where (not each.is_nodata)) max_of each.altitude;
		inlet_yvette  <- (mnt_cell where (each.grid_x = 0 and not each.is_nodata))      with_min_of (each.altitude);
		inlet_rhodon  <- (mnt_cell where (each.grid_y = 0 and not each.is_nodata))      with_min_of (each.altitude);
		inlet_montabe <- (mnt_cell where (each.grid_y = gy_max and not each.is_nodata)) with_min_of (each.altitude);

		create people number: nb_people {
			// -- Catégorie de personne (détermine position de départ et comportement) --
			float cat_r <- rnd(1.0);
			if      cat_r < share_workers                                { person_category <- "worker"; }
			else if cat_r < share_workers + share_students               { person_category <- "student"; }
			else if cat_r < share_workers + share_students + share_retired { person_category <- "retired"; }
			else                                                         { person_category <- "tourist"; }

			home <- one_of(building where (each.type_bat = "home"));
			work <- one_of(building where (each.type_bat = "work"));

			// -- Position de départ à 15h selon la catégorie --
			if person_category = "worker" {
				starting_place <- "work";
				location       <- any_location_in(work);
				has_car        <- flip(share_people_with_car);
				car_state      <- has_car ? (flip(share_cars_with_person) ? "with_me" : "work") : "none";

			} else if person_category = "student" {
				// Enfants/étudiants à l'école (pas de voiture)
				list<building> school_bldgs <- building where (each.type_bat = "school");
				if not empty(school_bldgs) {
					school   <- one_of(school_bldgs);
					location <- any_location_in(school);
				} else {
					location <- any_location_in(work); // fallback si pas d'école dans le shapefile
				}
				starting_place <- "home";
				has_car        <- false;
				car_state      <- "none";

			} else if person_category = "retired" {
				// Retraités chez eux ou en balade (vulnérables par défaut)
				starting_place <- "home";
				location       <- any_location_in(home);
				has_car        <- flip(share_people_with_car * 0.5);
				car_state      <- has_car ? (flip(share_cars_with_person) ? "with_me" : "home") : "none";

			} else { // tourist
				starting_place <- "home";
				location       <- any_location_in(one_of(building));
				has_car        <- flip(share_people_with_car * 0.7);
				car_state      <- has_car ? "with_me" : "none";
			}

			desired_speed <- gauss(car_free_speed, car_free_speed * 0.15);
			desired_speed <- max([30.0 #km / #h, min([car_free_speed * 1.3, desired_speed])]);

			// Retraités vulnérables par défaut
			is_vulnerable <- flip(share_vulnerable) or person_category = "retired";
			is_risk_taker <- (not is_vulnerable) and has_car and flip(share_risk_takers);
			is_parent     <- (not is_vulnerable) and person_category = "worker" and flip(share_parents);

			if is_vulnerable {
				effective_walk_speed <- 3.0 #km / #h;
				desired_speed <- min([desired_speed, 20.0 #km / #h]);
			}

			if is_parent {
				list<building> school_candidates <- building where (each.type_bat = "school");
				if empty(school_candidates) { school_candidates <- building where (each.type_bat = "work"); }
				if not empty(school_candidates) {
					school <- one_of(school_candidates);
				} else {
					is_parent <- false;
				}
			}
			has_children_at_school <- is_parent;

			// risk_takers réagissent beaucoup plus tard aux blocages réseau (comportement documenté Kirk)
			info_update_delay  <- is_risk_taker ? 40 + rnd(60) : (is_vulnerable ? 0 : 5 + rnd(25));
			// Optimise : itinéraire par le réseau normal (pas de ruée sur les grands axes).
			uses_panic_routing <- (selected_scenario != "Optimise") and (is_risk_taker or is_parent);

			// -- Délai de réaction avant de quitter la vie normale --
			// Sim. démarre à 15h. Inondation à 16h (t=1h). Fin de journée à 17h (t=2h).
			if selected_scenario = "Base" {
				evac_reaction_hours <- 0.0;  // Base : réaction immédiate, sans vie normale
			} else if selected_scenario = "Kirk_Manuel" {
				// Alerte info à 16h : certains réagissent dès 16h, d'autres attendent 17h
				if person_category = "student" or person_category = "retired" {
					evac_reaction_hours <- 1.0 + rnd(0.5);  // réagissent vite (école, domicile)
				} else if person_category = "tourist" {
					evac_reaction_hours <- 1.5 + rnd(0.5);  // touristes moins informés
				} else { // worker
					evac_reaction_hours <- flip(0.5) ? 1.0 + rnd(0.5) : 2.0 + rnd(0.3);
				}
			} else if selected_scenario = "Naturel" {
				// Pas de consigne : vie normale jusqu'à 17h puis retour à la maison (face à l'inondation)
				evac_reaction_hours <- 2.0 + (is_risk_taker ? rnd(1.0) : (is_vulnerable ? 0.0 : rnd(0.5)));
			} else if selected_scenario = "Optimise" {
				// Population entraînée : réagit dès l'alerte à 16h (t=1h)
				evac_reaction_hours <- 1.0 + rnd(0.3);
			} else if selected_scenario = "Kirk_Auto" {
				// Chronologie auto : alerte à 16h, réaction rapide mais étalée
				evac_reaction_hours <- 1.0 + rnd(0.5);
			} else {
				evac_reaction_hours <- 1.0 + rnd(1.0);
			}
		}

		ask people where each.has_car {
			create car { owner <- myself; location <- myself.location; }
		}

		// Transit D906 / D938 — voitures traversant la ville d'un bout à l'autre.
		// Les points d'entrée/sortie sont détectés automatiquement sur le bord de carte.
		if continuous_traffic_active {
			list<road> corridor_roads <- road where (each.highway = "primary");
			// Graphe corridors initial (toutes les routes sont encore ouvertes).
			road_graph_corridors <- empty(corridor_roads) ? nil
				: as_edge_graph(corridor_roads) with_weights (corridor_roads as_map (each :: each.road_length));

			// Points d'entrée/sortie : les 2 extrémités les plus éloignées de la D906.
			// 1) Collecter tous les endpoints uniques (tolérance 100 m).
			list<point> all_endpoints <- [];
			loop r over: corridor_roads {
				loop pt over: [first(r.shape.points), last(r.shape.points)] {
					if not (all_endpoints one_matches (each distance_to pt < 100.0)) {
						all_endpoints <- all_endpoints + [pt];
					}
				}
			}
			// 2) Trouver la paire la plus éloignée → les 2 bouts de la D906.
			if length(all_endpoints) >= 2 {
				float max_d <- 0.0;
				point pa <- first(all_endpoints);
				point pb <- last(all_endpoints);
				loop a over: all_endpoints {
					loop b over: all_endpoints {
						float d <- a distance_to b;
						if d > max_d { max_d <- d; pa <- a; pb <- b; }
					}
				}
				corridor_border_pts <- [pa, pb];
			}
			write "[Transit] Corridor roads (primary / D906) : " + length(corridor_roads);
			write "[Transit] Points de bord D906 détectés : " + length(corridor_border_pts);
			loop pt over: corridor_border_pts {
				write "[Transit] Border pt — dist bord: " + border_distance_for(pt) with_precision 1 + " m, coords: " + pt;
			}

			// Spawn initial : 50 voitures depuis les points de bord (nœuds valides du graphe).
			if length(corridor_border_pts) >= 2 and road_graph_corridors != nil {
				int attempts_init <- 0;
				loop while: active_traffic_car_count < nb_traffic_cars and attempts_init < nb_traffic_cars * 4 {
					attempts_init <- attempts_init + 1;
					point entry <- one_of(corridor_border_pts);
					list<point> exits <- corridor_border_pts where (each distance_to entry > 100.0);
					if empty(exits) { exits <- corridor_border_pts where (each != entry); }
					if empty(exits) { break; }
					point exit_pt <- one_of(exits);
					path p <- path_between(road_graph_corridors, entry, exit_pt);
					if p != nil and not empty(p.edges) {
						create traffic_car {
							location        <- entry;
							target_location <- exit_pt;
							desired_speed   <- max([30.0 #km / #h,
								min([car_free_speed * 1.3, gauss(car_free_speed, car_free_speed * 0.15)])]);
							known_net_ver   <- network_version;
							path_valid      <- true;
						}
						active_traffic_car_count <- active_traffic_car_count + 1;
					}
				}
			}
		}

		// Sorties d'évacuation automatiques par secteur (mêmes sorties pour les deux stratégies :
		// seule la façon de les choisir diffère — la plus proche en Naturel, la sortie de secteur en Optimise).
		if selected_scenario = "Naturel" or selected_scenario = "Optimise" {
			do create_sector_exits;
		}

		// Parkings souterrains déjà évacués (réel 9 oct. 16h–20h, avant t=0)
		if selected_scenario = "Kirk_Manuel" or selected_scenario = "Kirk_Auto" or selected_scenario = "Leslie"
		   or selected_scenario = "Naturel" or selected_scenario = "Optimise" {
			parkings_evacues <- true;
		}
	}

	// Maintient nb_traffic_cars voitures de transit sur les corridors D906/D938.
	// Dès qu'une voiture arrive ou est stoppée par l'inondation, elle disparaît (do die) ;
	// ce reflex tente de la remplacer en spawning un nouveau traversant depuis le bord de carte.
	// Si le corridor est coupé (path_between échoue), le spawn n'a pas lieu → active_traffic_car_count
	// baisse, visualisant directement l'impact de l'inondation sur le transit.
	reflex spawn_transit_cars when: continuous_traffic_active
		and length(corridor_border_pts) >= 2
		and road_graph_corridors != nil
		and active_traffic_car_count < nb_traffic_cars {
		int attempts  <- 0;
		loop while: active_traffic_car_count < nb_traffic_cars and attempts < nb_traffic_cars * 2 {
			attempts  <- attempts + 1;
			point entry <- one_of(corridor_border_pts);
			list<point> exits <- corridor_border_pts where (each distance_to entry > 100.0);
			if empty(exits) { exits <- corridor_border_pts where (each != entry); }
			if empty(exits) { break; }
			point exit_pt <- one_of(exits);
			path p <- path_between(road_graph_corridors, entry, exit_pt);
			if p != nil and not empty(p.edges) {
				create traffic_car {
					location        <- entry;
					target_location <- exit_pt;
					desired_speed   <- max([30.0 #km / #h,
						min([car_free_speed * 1.3, gauss(car_free_speed, car_free_speed * 0.15)])]);
					known_net_ver   <- network_version;
					path_valid      <- true;
				}
				active_traffic_car_count <- active_traffic_car_count + 1;
			}
		}
	}

	// -------------------------------------------------------------------------
	// CHRONOLOGIES AUTOMATIQUES
	// -------------------------------------------------------------------------

	// Hydrologie automatique — chronologie réelle Kirk 9–10 oct. 2024 :
	// • Montabé (bassin de plateau, temps de concentration court ~5h) : 20h00 (t=5h)
	// • Rhodon et Yvette (grands bassins, concentration longue ~9h) : 0h00 (t=9h/9h30)
	// L'erreur physique de l'ancienne version (t=1h/2h/4h → 16h/17h/19h) ignorait les
	// temps de concentration des bassins versants : un ruisseau de plateau réagit en 4-5h
	// de pluie intense, une grande rivière en 8-10h (concordance avec le dossier Kirk).
	reflex kirk_hydrologie when: selected_scenario = "Kirk_Manuel" or scenario_auto_timeline {
		if sim_hours_elapsed >= 5.0 and not montabe_en_crue { do activer_montabe; }
		if sim_hours_elapsed >= 9.0 and not rhodon_en_crue  { do activer_rhodon; }
		if sim_hours_elapsed >= 9.5 and not yvette_en_crue  { do activer_yvette; }
	}

	// Alerte d'information à 16h en mode Manuel — la pluie s'intensifie, l'inondation commence.
	// Message informatif (pas d'évacuation obligatoire) : les agents décident individuellement.
	reflex kirk_manuel_flood_alert when: selected_scenario = "Kirk_Manuel"
		and sim_hours_elapsed >= 1.0 and not flood_alert_active {
		flood_alert_active   <- true;
		alert_level          <- "information";
		consigne_active      <- "INFORMATION 16h — La pluie s'intensifie et les rivières montent rapidement. Rentrez chez vous ou quittez les zones basses dès que possible. Évitez les abords des cours d'eau.";
		crisis_state_version <- crisis_state_version + 1;
	}

	// Chronologie auto des consignes/services d'urgence — partagée par Kirk_Auto, Naturel et Optimise
	// (même contexte de crise → seul le comportement des agents diffère entre les deux stratégies).
	// Timings calés sur le dossier Kirk : pompiers déployés dans la nuit du 9 au 10 (0h30 → t=9.5h),
	// pic à 2h (t=11h), fermeture écoles à 6h (t=15h), RER à 7h (t=16h), décrue à 10h (t=19h).
	reflex kirk_auto_timeline when: scenario_auto_timeline {
		if sim_hours_elapsed >= 9.5  and not pompiers_actifs               { do activer_pompiers; }
		if sim_hours_elapsed >= 11.0 and not pic_de_crue_atteint           { do activer_pic_de_crue; }
		if sim_hours_elapsed >= 11.0 and not confinement_vertical_on       { do activer_confinement_vertical; }
		if sim_hours_elapsed >= 11.0 and not evacuation_maison_retraite_on { do activer_evacuation_maison_retraite; }
		if sim_hours_elapsed >= 15.0 and not schools_closed                { do activer_fermeture_ecoles; }
		if sim_hours_elapsed >= 16.0 and not rer_b_suspended               { do activer_suspension_rer; }
		if sim_hours_elapsed >= 19.0 and not decrue_amorcee                { do activer_decrue; }
	}

	// -------------------------------------------------------------------------
	// STATISTIQUES ET FIN DE SIMULATION
	// -------------------------------------------------------------------------

	reflex update_sim_time {
		float total_h  <- float(start_hour) + float(start_minute) / 60.0 + sim_hours_elapsed;
		int day_offset <- int(total_h / 24.0);
		float hod      <- total_h - day_offset * 24.0;
		int h <- int(hod);
		int m <- int((hod - float(h)) * 60.0);
		string ds <- day_offset = 0 ? "9 oct. " : "10 oct. ";
		string hs <- h < 10 ? "0" + string(h) : string(h);
		string ms <- m < 10 ? "0" + string(m) : string(m);
		sim_time_label <- ds + hs + "h" + ms;
	}

	reflex update_traffic_stats {
		list<people> moving_people_cars <- people where (
			each.transport_mode = "car" and each.decision_taken and not each.arrived and each.actual_speed > 0.0
		);
		list<traffic_car> moving_tcars <- traffic_car where (not each.arrived and each.current_speed > 0.0);
		moving_car_count <- length(moving_people_cars) + length(moving_tcars);
		float speed_sum  <- (empty(moving_people_cars) ? 0.0 : sum(moving_people_cars collect each.actual_speed))
		                  + (empty(moving_tcars)        ? 0.0 : sum(moving_tcars collect each.current_speed));
		average_moving_car_speed <- moving_car_count > 0 ? speed_sum / moving_car_count : 0.0;

		// Trafic de fond — vitesse moy. toutes traffic_car (arrêtées incluses pour mesurer l'impact réel)
		avg_traffic_car_speed <- empty(traffic_car) ? car_free_speed
			: mean(traffic_car collect each.current_speed);
		// Grands axes (motorway/trunk/primary/secondary) coupés par l'eau
		blocked_major_roads <- length(road where (
			each.blocked_by_flood and (
				each.highway = "motorway" or each.highway = "trunk"
				or each.highway = "primary" or each.highway = "secondary"
			)
		));
	}

	reflex update_flood_stats when: every(5 #cycle) {
		max_water_depth    <- mnt_cell max_of each.water_depth;
		list<mnt_cell> wet <- mnt_cell where (each.water_depth > 0.05);
		flooded_cell_count <- length(wet);
		mean_water_depth   <- empty(wet) ? 0.0 : mean(wet collect each.water_depth);
		if road_w227 != nil {
			list<mnt_cell> cells_w227 <- mnt_cell overlapping road_w227.shape;
			water_depth_road_w227 <- empty(cells_w227) ? 0.0 : max(cells_w227 collect each.water_depth);
		}
	}

	// KPI d'évacuation pour comparer Naturel vs Optimise (agents évacués vs encore en route).
	reflex update_evacuation_stats when: scenario_auto_timeline and every(5 #cycle) {
		evacuated_count <- length(people where (each.objective = "evacuate" and each.arrived));
		stuck_count     <- length(people where (each.transport_mode = "car" and not each.arrived));
		evac_percent    <- nb_people > 0 ? 100.0 * evacuated_count / nb_people : 0.0;
		// % alertés = agents sortis de vie normale (conscients de la crise : jaune + vert + rouge + violet)
		aware_percent   <- nb_people > 0 ? 100.0 * length(people where (not each.in_normal_life)) / nb_people : 0.0;
		if t50 < 0.0 and evac_percent >= 50.0 { t50 <- sim_hours_elapsed; }
		if t90 < 0.0 and evac_percent >= 90.0 { t90 <- sim_hours_elapsed; }
	}

	// Arrêt quand décrue amorcée ET eau résorbée, ou garde-fou 20h simulées.
	reflex fin_de_simulation when: cycle > 10 and (
		(decrue_amorcee and max_water_depth < 0.05) or sim_hours_elapsed >= 20.0
	) {
		string motif <- decrue_amorcee and max_water_depth < 0.05 ? "épisode terminé" : "garde-fou 20h";
		// Bilan chiffré comparable entre scénarios.
		write "[" + selected_scenario + "] Fin (" + motif + ") à " + sim_time_label
			+ " — évacués : " + evacuated_count + "/" + nb_people
			+ " (" + (evac_percent with_precision 1) + "%)"
			+ ", t50% : " + (t50 < 0.0 ? "n/a" : string(t50 with_precision 2) + "h")
			+ ", t90% : " + (t90 < 0.0 ? "n/a" : string(t90 with_precision 2) + "h")
			+ ", bloqués : " + stuck_count
			+ ", abandonnées : " + abandoned_vehicle_count
			+ ", eau max : " + (max_water_depth with_precision 2) + " m";
		if auto_pause_on_end { do pause; }
	}
}

// =============================================================================
// EXPÉRIENCE — SIMULATION KIRK
// =============================================================================
experiment kirk_simulation type: gui {

	// ---- Vitesse de simulation ------------------------------------------
	// Multiplie le pas de temps de base (60 s pendant la crise, 300 s pendant la vie normale).
	// ×5 = 5 min/cycle pendant la crise — confortable pour observer les flux.
	// ×10 = 10 min/cycle — passage rapide de la nuit (0h–10h).
	parameter "Vitesse (×)" var: speed_factor category: "Vitesse" among: [1, 2, 5, 10, 20];

	// ---- Scénario -------------------------------------------------------
	// Naturel / Optimise : même inondation et mêmes consignes auto ; seul le comportement des agents diffère.
	// L'heure de départ (15h00) est modifiable dans parametres.gaml (start_hour / start_minute).
	parameter "Mode de scénario" var: selected_scenario category: "Scénario"
		among: ["Kirk_Manuel", "Kirk_Auto", "Naturel", "Optimise"];

	// ---- Consignes (actives en mode Manuel uniquement) -------------------
	// Points de sortie
	parameter "Clic = ajouter point de sortie"   var: add_exit_points_on_click    category: "Consignes";
	parameter "Clic = supprimer point de sortie" var: remove_exit_points_on_click category: "Consignes";
	// Routes
	parameter "Clic = bloquer route"             var: add_road_block_on_click     category: "Consignes";
	parameter "Clic = débloquer route admin"      var: remove_road_block_on_click  category: "Consignes";
	parameter "Rayon sélection route (m)"        var: admin_road_selection_radius  category: "Consignes" min: 5.0 #m max: 100.0 #m;
	// Événements Kirk (les rivières débordent automatiquement avec la pluie)
	parameter "Pic de crue — jusqu'à 1 m rue de la République (10 oct. 0h–2h)" var: pic_de_crue_atteint          category: "Consignes";
	parameter "Conseil confinement vertical (pompiers)"                        var: confinement_vertical_on       category: "Consignes";
	parameter "Fermeture écoles (10 oct. 6h–9h)"                               var: schools_closed               category: "Consignes";
	parameter "Suspension RER B Saint-Rémy / Versailles (10 oct. 7h–9h)"      var: rer_b_suspended               category: "Consignes";
	parameter "Amorce de décrue (10 oct. 10h–14h)"                             var: decrue_amorcee               category: "Consignes";
	// Services d'urgence
	parameter "Plan Communal de Sauvegarde activé"            var: pcs_active                    category: "Consignes";
	parameter "Évacuation maison de retraite (~20 résidents)" var: evacuation_maison_retraite_on  category: "Consignes";
	parameter "Pompiers déployés (SDIS 78/91)"                var: pompiers_actifs               category: "Consignes";

	// ---- Vitesse — boutons de changement rapide -------------------------
	user_command "Vitesse x1 (precision)"   { ask simulation { speed_factor <- 1;  } }
	user_command "Vitesse x5 (rapide)"      { ask simulation { speed_factor <- 5;  } }
	user_command "Vitesse x10 (tres rapide)" { ask simulation { speed_factor <- 10; } }

	// Commandes manuelles (sans activation des rivières)
	user_command "Déployer les pompiers SDIS (9 oct. 23h30)"  { ask simulation { do activer_pompiers; } }
	user_command "Pic de crue (10 oct. 0h)"                   { ask simulation { do activer_pic_de_crue; } }
	user_command "Confinement vertical (pompiers)"            { ask simulation { do activer_confinement_vertical; } }
	user_command "Évacuation maison de retraite (10 oct. 0h)" { ask simulation { do activer_evacuation_maison_retraite; } }
	user_command "Fermer les écoles"                          { ask simulation { do activer_fermeture_ecoles; } }
	user_command "Suspendre RER B"                            { ask simulation { do activer_suspension_rer; } }
	user_command "Amorcer la décrue"                          { ask simulation { do activer_decrue; } }
	user_command "Supprimer tous les points de sortie" {
		ask simulation { ask exit_point { do die; } exit_points_version <- exit_points_version + 1; }
	}
	user_command "Débloquer toutes les routes admin" {
		ask simulation { ask road where each.blocked_by_admin { blocked_by_admin <- false; } do refresh_road_accessibility; }
	}

	action handle_click {
		if add_exit_points_on_click and not remove_exit_points_on_click {
			ask simulation { do add_exit_point_at(#user_location); }
		} else if remove_exit_points_on_click and not add_exit_points_on_click {
			ask simulation { do remove_exit_point_near(#user_location); }
		} else if add_road_block_on_click and not remove_road_block_on_click {
			ask simulation { do block_road_at(#user_location); }
		} else if remove_road_block_on_click and not add_road_block_on_click {
			ask simulation { do unblock_road_at(#user_location); }
		}
	}

	output {

		display "Carte Kirk — Inondation 2024" type: 2d {
			species mnt_cell      aspect: water_aspect;
			species building      aspect: base;
			species flood_zone    aspect: base;
			species road          aspect: importance_style;
			species waterway      aspect: base;
			species exit_point    aspect: base;
			species abandoned_car aspect: base;
			species people        aspect: base;
			species car           aspect: base;
			species traffic_car   aspect: base;
			species firefighter   aspect: base;
			event #mouse_down action: handle_click;

			overlay position: { 10 #px, 10 #px } size: { 210 #px, 60 #px }
				background: rgb(0, 0, 0, 160) border: #white {
				draw "Heure simulée" at: { 10 #px, 22 #px }
					color: rgb(200, 200, 200) font: font("Arial", 11, #plain);
				draw sim_time_label   at: { 10 #px, 50 #px }
					color: #yellow font: font("Arial", 20, #bold);
			}
		}

		// ---- Moniteurs (état général, sans indicateurs agents) --------------
		monitor "Vitesse simulation (x)"       value: speed_factor;
		monitor "Pas de temps (min)"           value: (step / 60.0) with_precision 1;
		monitor "Heure simulée"                value: sim_time_label;
		monitor "Niveau d'alerte"              value: alert_level;
		monitor "Niveau inondation actif"      value: flood_level_active;
		monitor "Consigne officielle"          value: consigne_active;
		monitor "Hauteur d'eau max (m)"        value: max_water_depth with_precision 2;
		monitor "Routes bloquées (inondation)" value: length(road where each.blocked_by_flood);

		// ---- Météo (suivi pluviométrique) ---
		monitor "Pluie cumulée (mm)"           value: current_precipitation with_precision 1;
		monitor "Intensité pluie (mm/h)"       value: rain_intensity with_precision 1;

		// ---- Transit D906 / D938 ---
		monitor "Transit actif (/ 50)"         value: active_traffic_car_count;
		monitor "Vitesse transit (km/h)"       value: avg_traffic_car_speed / (1.0 #km / #h) with_precision 1;
		monitor "Grands axes inondés"          value: blocked_major_roads;

		// ---- Comparaison des stratégies d'évacuation (Naturel / Optimise) ---
		monitor "Évacués"                      value: evacuated_count;
		monitor "Voitures en route / bloquées" value: stuck_count;
		monitor "Vitesse moy. voitures (km/h)" value: average_moving_car_speed / (1.0 #km / #h);
		monitor "Voitures abandonnées"         value: abandoned_vehicle_count;
		monitor "Points de sortie"             value: length(exit_point);
	}
}

// =============================================================================
// EXPÉRIENCE — INSPECTEUR DE CARTE (Tibo)
// =============================================================================
experiment carte_inspecteur type: gui {
	parameter "Buildings shapefile"   var: shape_file_buildings  category: "GIS";
	parameter "Roads shapefile"       var: shape_file_roads       category: "GIS";
	parameter "Flood zones shapefile" var: shape_file_flood_zones category: "GIS";
	parameter "Waterways shapefile"   var: shape_file_waterways   category: "GIS";

	output {
		display "Inspecteur carte — Vue complète" type: 2d {
			species mnt_cell   aspect: relief_aspect;
			species flood_zone aspect: base;
			species building   aspect: base;
			species road       aspect: importance_style;
			species waterway   aspect: base;
			graphics "Points D906" {
				loop pt over: corridor_border_pts {
					draw circle(20) at: pt color: #blue border: #black;
					draw "D906" at: pt + {0, -28} color: #blue font: font("Arial", 9, #bold);
				}
			}
		}

		monitor "Nombre de routes"               value: length(road);
		monitor "Nombre de bâtiments"            value: length(building);
		monitor "Zones d'inondation"             value: length(flood_zone);
		monitor "Cours d'eau"                    value: length(waterway);
		monitor "Cellules MNT"                   value: length(mnt_cell);
		monitor "Altitude min (m)"               value: mnt_alt_min;
		monitor "Altitude max (m)"               value: mnt_alt_max;
		monitor "Routes fond de vallée marquées" value: length(road where each.is_valley_road);
		monitor "Entrée Yvette (alt m)"          value: inlet_yvette  = nil ? -1.0 : inlet_yvette.altitude;
		monitor "Entrée Rhodon (alt m)"          value: inlet_rhodon  = nil ? -1.0 : inlet_rhodon.altitude;
		monitor "Entrée Montabé (alt m)"         value: inlet_montabe = nil ? -1.0 : inlet_montabe.altitude;
	}
}

// =============================================================================
// EXPÉRIENCE — COMPARAISON DES STRATÉGIES D'ÉVACUATION
// Lance simultanément deux simulations (même inondation, même chronologie) :
//   simulations[0] = "Naturel"  (sortie la plus proche, détours, congestion)
//   simulations[1] = "Optimise" (secteurs anti-fleuve, consignes optimales)
// et superpose leurs courbes d'évacuation pour comparer l'efficacité.
// =============================================================================
experiment comparaison_evacuation type: gui {

	// La simulation auto (index 0) démarre en "Naturel" ; la seconde est créée en "Optimise".
	parameter "Scénario simulation 0" var: selected_scenario  init: "Naturel" category: "Comparaison";
	parameter "Pause auto en fin"     var: auto_pause_on_end   init: false     category: "Comparaison";

	init {
		create simulation with: [selected_scenario::"Optimise", auto_pause_on_end::false];
	}

	// Bloc PERMANENT : instancié au niveau de l'experiment (pas par simulation),
	// seul moyen d'accéder à simulations[0] et simulations[1] simultanément.
	// type: xy — permet de fixer l'axe X en heures réelles via {heure, valeur}.
	permanent {
		display "Population évacuée (%)" type: 2d {
			chart "Population évacuée au cours du temps (%)" type: xy x_label: "Heure simulée" y_label: "% évacués" {
				data "Naturel"  value: {
					float(simulations[0].start_hour) + simulations[0].sim_hours_elapsed,
					simulations[0].evac_percent
				} color: #orange marker: false thickness: 3.0;
				data "Optimisé" value: {
					float(simulations[1].start_hour) + simulations[1].sim_hours_elapsed,
					simulations[1].evac_percent
				} color: #green  marker: false thickness: 3.0;
			}
		}

		display "Bloqués / abandonnées" type: 2d {
			chart "Voitures bloquées et abandonnées" type: xy x_label: "Heure simulée" y_label: "nb voitures" {
				data "Naturel — bloqués"      value: {
					float(simulations[0].start_hour) + simulations[0].sim_hours_elapsed,
					float(simulations[0].stuck_count)
				} color: #orange marker: false thickness: 3.0;
				data "Optimisé — bloqués"     value: {
					float(simulations[1].start_hour) + simulations[1].sim_hours_elapsed,
					float(simulations[1].stuck_count)
				} color: #green  marker: false thickness: 3.0;
				data "Naturel — abandonnées"  value: {
					float(simulations[0].start_hour) + simulations[0].sim_hours_elapsed,
					float(simulations[0].abandoned_vehicle_count)
				} color: #red    marker: false thickness: 2.0;
				data "Optimisé — abandonnées" value: {
					float(simulations[1].start_hour) + simulations[1].sim_hours_elapsed,
					float(simulations[1].abandoned_vehicle_count)
				} color: #blue   marker: false thickness: 2.0;
			}
		}

		display "Population alertée (%)" type: 2d {
			chart "Population alertée de la crise (consciente)" type: xy x_label: "Heure simulée" y_label: "% alertés" {
				data "Naturel — alertés"  value: {
					float(simulations[0].start_hour) + simulations[0].sim_hours_elapsed,
					simulations[0].aware_percent
				} color: #orange marker: false thickness: 3.0;
				data "Optimisé — alertés" value: {
					float(simulations[1].start_hour) + simulations[1].sim_hours_elapsed,
					simulations[1].aware_percent
				} color: #green  marker: false thickness: 3.0;
			}
		}

		// ---- Impact de l'inondation sur le transit D906 / D938 ----
		// active_traffic_car_count : démarre à 50, chute quand les corridors sont inondés.
		// Les deux courbes se superposent (même inondation) — leur chute commune montre l'impact hydro.
		// avg_traffic_car_speed : en plus de la chute liée aux routes bloquées, la courbe Naturel
		// est plus basse que l'Optimisé car la congestion des évacuants ralentit le transit via IDM.
		display "Transit D906/D938 — voitures actives" type: 2d {
			chart "Voitures de transit actives (max 50)" type: xy
				x_label: "Heure simulée" y_label: "nb voitures" {
				data "Naturel — transit actif"  value: {
					float(simulations[0].start_hour) + simulations[0].sim_hours_elapsed,
					float(simulations[0].active_traffic_car_count)
				} color: #orange marker: false thickness: 3.0;
				data "Optimisé — transit actif" value: {
					float(simulations[1].start_hour) + simulations[1].sim_hours_elapsed,
					float(simulations[1].active_traffic_car_count)
				} color: #green  marker: false thickness: 3.0;
				data "Grands axes bloqués" value: {
					float(simulations[0].start_hour) + simulations[0].sim_hours_elapsed,
					float(simulations[0].blocked_major_roads)
				} color: #red marker: false thickness: 2.0;
			}
		}

		display "Transit D906/D938 — vitesse moyenne" type: 2d {
			chart "Vitesse moy. trafic de transit (km/h)" type: xy
				x_label: "Heure simulée" y_label: "km/h" {
				data "Naturel — vitesse transit"  value: {
					float(simulations[0].start_hour) + simulations[0].sim_hours_elapsed,
					simulations[0].avg_traffic_car_speed / (1.0 #km / #h)
				} color: #orange marker: false thickness: 3.0;
				data "Optimisé — vitesse transit" value: {
					float(simulations[1].start_hour) + simulations[1].sim_hours_elapsed,
					simulations[1].avg_traffic_car_speed / (1.0 #km / #h)
				} color: #green  marker: false thickness: 3.0;
			}
		}

		display "Hauteur d'eau — route w227399352" type: 2d {
			chart "Hauteur d'eau (m) dans la route w227399352" type: xy
				x_label: "Heure simulée" y_label: "hauteur d'eau (m)" {
				data "Naturel"  value: {
					float(simulations[0].start_hour) + simulations[0].sim_hours_elapsed,
					simulations[0].water_depth_road_w227
				} color: #orange marker: false thickness: 3.0;
				data "Optimisé" value: {
					float(simulations[1].start_hour) + simulations[1].sim_hours_elapsed,
					simulations[1].water_depth_road_w227
				} color: #green  marker: false thickness: 3.0;
			}
		}
	}
}

