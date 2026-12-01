model kirk_inondation_2024

// Agents people, voitures et points de sortie.
// Responsable : Jules
//
// Deux stratégies d'évacuation comparées (même inondation, même chronologie de consignes) :
//   "Naturel"  — comportement spontané non-optimal : détour par l'école pour récupérer les enfants,
//                puis évacuation vers la sortie LA PLUS PROCHE, routage panique sur les grands axes,
//                traversée imprudente des zones inondées → convergence et congestion.
//   "Optimise" — population entraînée suivant les CONSIGNES OPTIMALES :
//                1. Évacuer dès l'alerte, sans détour (enfants pris en charge par l'école,
//                   aînés évacués par les secours).
//                2. Fuir à l'OPPOSÉ du cours d'eau le plus proche (ne jamais longer/traverser la rivière).
//                3. Rejoindre la sortie de SECTEUR assignée sur les hauteurs (bordure sèche), pas la plus proche.
//                4. Secteurs → flux divergents, aucune convergence vers un même axe.
//                5. Itinéraire par le réseau NORMAL (pas de ruée sur les grands axes).
//                6. Pas de traversée de zone inondée (comportement « reckless » désactivé).

// =============================================================================
// VOITURES
// =============================================================================
species car {
	people owner;
	bool   active <- false;

	reflex sync { location <- owner.location; active <- owner.transport_mode = "car" and not owner.arrived; }

	// Carré = voiture ; couleur = statut du conducteur (même code couleur que les piétons)
	aspect base {
		if active {
			rgb car_col <- owner.in_normal_life ? rgb(255, 182, 193)
				: (owner.arrived       ? #green
				: (owner.is_road_blocked ? #red : #yellow));
			draw square(22) color: car_col border: #black;
		}
	}
}

// =============================================================================
// VÉHICULES ABANDONNÉS
// =============================================================================
species abandoned_car {
	aspect base {
		draw square(10) color: rgb(60, 60, 60) border: #black;
		draw "A" at: location color: #white font: font("Helvetica", 7, #bold);
	}
}

// =============================================================================
// POINTS DE SORTIE / ÉVACUATION
// =============================================================================
species exit_point {
	aspect base {
		draw circle(12) color: #red border: #black;
		draw "S" at: location color: #white font: font("Helvetica", 9, #bold);
	}
}

// =============================================================================
// AGENTS PEOPLE — comportements Kirk
// =============================================================================
species people skills: [moving] {
	building home;
	building work;
	string   starting_place <- "home";

	// --- Mobilité ---
	bool   has_car              <- false;
	string car_state            <- "none";   // "with_me" | "home" | "work" | "none"
	string transport_mode       <- "none";
	float  desired_speed        <- 0.0;
	float  effective_walk_speed <- walking_speed;

	// --- Catégorie et état de vie quotidienne ---
	string person_category <- "worker";   // "worker" | "student" | "retired" | "tourist"
	bool   in_normal_life  <- true;       // rose = vie normale avant l'alerte/fin de journée
	bool   is_road_blocked <- false;      // rouge = bloqué par l'inondation

	// --- Objectif ---
	string preferred_objective   <- "daily_life";  // démarre en vie normale, pas "undecided"
	string objective             <- "undecided";
	point  target_location;
	bool   decision_taken        <- false;
	bool   arrived               <- false;
	int    known_exit_points_version  <- -1;
	int    known_network_version      <- -1;
	int    known_crisis_state_version <- -1;
	bool   waiting_for_exit_point <- false;

	// --- Vitesses ---
	float current_speed     <- 0.0;
	float actual_speed      <- 0.0;
	road  last_counted_road;

	// --- Profil Kirk ---
	bool     is_parent              <- false;
	building school                 <- nil;
	bool     has_children_at_school <- false;
	bool     fetch_children_done    <- false;
	bool     known_schools_closed   <- false;
	bool     is_vulnerable          <- false;
	bool     is_risk_taker          <- false;
	// Délai de réaction avant de décider d'évacuer (heures simulées depuis t=0).
	// Naturel : 0–2h (hésitation spontanée). Optimise : 0–0.5h (population entraînée, réagit vite).
	float    evac_reaction_hours    <- 0.0;
	bool     vehicle_abandoned      <- false;
	bool     flood_reckless_active  <- false;
	int      flood_blocked_cycles   <- 0;
	int      flood_reckless_max_cycles <- 30;
	bool     confined_vertical      <- false;

	// --- Séance 3 Jules : comportements avancés ---
	bool needs_neighbor_help <- false;  // cherche aide voisin (coupure électricité)
	bool seeking_help_done   <- false;  // aide reçue → peut rentrer chez soi
	// Délai (cycles) avant de percevoir un changement de réseau ; risk_takers réagissent plus tard.
	int  info_update_delay   <- 0;
	int  last_decision_cycle <- 0;
	// Si vrai, l'agent utilise road_graph_panic (grands axes favorisés) au pic de crue.
	bool uses_panic_routing  <- false;
	building daily_life_intended_building <- nil;
	point    daily_life_target            <- nil;

	rgb color <- rgb(255, 182, 193);  // rose = vie normale au départ

	// --- Fonctions utilitaires ---

	bool has_accessible_route_to(point dest) {
		if dest = nil { return false; }
		if (location distance_to dest) <= arrival_distance { return true; }
		path p <- path_between(road_graph, location, dest);
		return p != nil and not empty(p.edges);
	}

	float graph_distance_to(point dest) {
		if dest = nil { return 1.0e12; }
		path p <- path_between(road_graph, location, dest);
		if p != nil and not empty(p.edges) { return max([1.0, sum(p.edges collect (road_graph weight_of each))]); }
		if (location distance_to dest) <= arrival_distance { return location distance_to dest; }
		return 1.0e12;
	}

	point closest_exit {
		if empty(exit_point) { return nil; }
		point best <- nil; float best_d <- 1.0e12;
		loop ep over: exit_point {
			float d <- graph_distance_to(ep.location);
			if d < best_d { best_d <- d; best <- ep.location; }
		}
		return best;
	}

	// Sortie « anti-fleuve » (mode Optimise) : parmi les sorties accessibles, celle dont la direction
	// est la mieux alignée avec le vecteur de fuite (s'éloigner du cours d'eau le plus proche),
	// légèrement pénalisée par la distance. Deux agents sur des berges opposées fuient en sens opposés.
	point sector_exit {
		if empty(exit_point) { return nil; }
		if empty(waterway)   { return closest_exit(); }
		waterway nw <- waterway closest_to location;
		if nw = nil { return closest_exit(); }
		point rp <- nw.shape.points with_min_of (each distance_to location);
		if rp = nil { return closest_exit(); }
		float fx <- location.x - rp.x;
		float fy <- location.y - rp.y;
		float fl <- sqrt(fx * fx + fy * fy);
		if fl < 1.0 { return closest_exit(); }

		// Normalise la distance par la diagonale de la carte pour que la pénalité soit adimensionnelle.
		float map_diag <- sqrt(world.shape.width ^ 2 + world.shape.height ^ 2);
		if map_diag < 1.0 { map_diag <- 1.0; }

		point best <- nil; float best_score <- -1.0e12;
		loop ep over: exit_point {
			float d <- graph_distance_to(ep.location);
			if d < 1.0e12 {
				float dx <- ep.location.x - location.x;
				float dy <- ep.location.y - location.y;
				float dl <- sqrt(dx * dx + dy * dy);
				float align <- dl < 1.0 ? 1.0 : (dx * fx + dy * fy) / (dl * fl);
				// Pénalité normalisée : 0 si la sortie est au centre, 1 si à la diagonale entière.
				// Alignement ([-1,1]) pèse 70 %, distance pèse 30 %.
				float score <- 0.7 * align - 0.3 * (d / map_diag);
				if score > best_score { best_score <- score; best <- ep.location; }
			}
		}
		return best = nil ? closest_exit() : best;
	}

	// --- Abandon de véhicule ---

	action abandon_vehicle {
		create abandoned_car { location <- myself.location; }
		vehicle_abandoned      <- true;
		flood_reckless_active  <- false;
		flood_blocked_cycles   <- 0;
		transport_mode         <- "walk";
		current_speed          <- effective_walk_speed;
		actual_speed           <- 0.0;
		abandoned_vehicle_count <- abandoned_vehicle_count + 1;
	}

	// --- Réaction au confinement vertical ---

	reflex react_to_confinement when: confined_vertical and not arrived {
		arrived        <- true;
		decision_taken <- true;
		current_speed  <- 0.0;
		actual_speed   <- 0.0;
	}

	// --- Réaction à la fermeture des écoles ---

	// En mode Optimise, les agents entraînés ne font pas le détour école (enfants pris en charge sur place).
	reflex react_to_school_closure
		when: schools_closed and not known_schools_closed and selected_scenario != "Optimise"
		      and is_parent and has_children_at_school and not fetch_children_done
		      and not in_normal_life {
		known_schools_closed <- true;
		preferred_objective  <- "fetch_children";
		decision_taken       <- false;
		arrived              <- false;
	}

	// --- Coupure d'électricité : aide auprès des voisins (séance 3 Jules) ---
	// Documenté Kirk : voisins s'entraident lors des coupures survenues au pic de crue.

	reflex react_to_power_outage
		when: power_outage_active and not needs_neighbor_help and not seeking_help_done
		      and selected_scenario != "Optimise"
		      and is_vulnerable and not confined_vertical and not arrived
		      and not in_normal_life {
		if flip(0.40) {
			needs_neighbor_help <- true;
			preferred_objective  <- "seek_neighbor";
			decision_taken       <- false;
		}
	}

	// --- Fin de la vie normale : transition vers l'objectif réel ---
	// Déclenché quand le délai de réaction est atteint (16h pour alerte, 17h pour fin de journée).

	reflex end_daily_life when: preferred_objective = "daily_life"
		and sim_hours_elapsed >= evac_reaction_hours {
		in_normal_life      <- false;
		preferred_objective <- "undecided";
	}

	// --- Déplacement en vie normale ---
	// Doit être déclaré APRÈS end_daily_life : quand les deux conditions sont vraies au même cycle,
	// end_daily_life passe in_normal_life à false en premier → live_daily_life ne s'exécute pas.
	reflex live_daily_life when: in_normal_life and preferred_objective = "daily_life" {
		float real_hour <- float(start_hour) + float(start_minute) / 60.0 + sim_hours_elapsed;
		building new_intended <- nil;

		if person_category = "worker" {
			new_intended <- (real_hour >= 9.0 and real_hour < 17.0) ? work : home;
		} else if person_category = "student" {
			new_intended <- (real_hour >= 8.5 and real_hour < 17.5) ? ((school != nil) ? school : work) : home;
		} else if person_category = "retired" {
			new_intended <- home;
		} else { // tourist : balade aléatoire en ville de 9h à 17h, puis rentre chez soi
			if real_hour >= 9.0 and real_hour < 17.0 {
				if daily_life_target = nil or (location distance_to daily_life_target) <= arrival_distance {
					building wander <- one_of(building);
					if wander != nil { daily_life_target <- any_location_in(wander); }
				}
			} else {
				if daily_life_intended_building != home {
					daily_life_intended_building <- home;
					daily_life_target <- any_location_in(home);
				}
			}
		}

		if new_intended != nil and new_intended != daily_life_intended_building {
			daily_life_intended_building <- new_intended;
			daily_life_target <- any_location_in(new_intended);
		}

		if daily_life_target != nil and (location distance_to daily_life_target) > arrival_distance {
			do goto target: daily_life_target on: road_graph speed: effective_walk_speed;
		}
	}

	// --- Choix de l'objectif de base ---

	reflex choose_preferred_objective when: preferred_objective = "undecided"
		and sim_hours_elapsed >= evac_reaction_hours {
		if selected_scenario = "Base" {
			preferred_objective <- "go_home";
		} else if selected_scenario = "Naturel" {
			// Vie normale → retour à la maison sans consigne → inondation en face
			preferred_objective <- "go_home";
		} else if selected_scenario = "Optimise" {
			// Population entraînée → évacuation organisée
			preferred_objective <- "evacuate";
		} else {
			float r <- rnd(1.0);
			preferred_objective <- r <= 0.65 ? "go_home" : "evacuate";
		}
	}

	// --- Choix de la cible ---
	// Incertitude informationnelle : les changements de réseau ne sont perçus
	// qu'après info_update_delay cycles (risk_takers ignorent plus longtemps les alertes).

	reflex choose_target
		when: preferred_objective != "undecided"
		      and preferred_objective != "daily_life"
		      and (not decision_taken
		           or known_exit_points_version != exit_points_version
		           or (known_network_version != network_version
		               and (cycle - last_decision_cycle) >= info_update_delay)
		           or (known_crisis_state_version != crisis_state_version
		               and (cycle - last_decision_cycle) >= info_update_delay)) {
		last_decision_cycle <- cycle;

		point home_target <- any_location_in(home);
		point exit_target <- nil;

		if preferred_objective = "fetch_children" {
			if school != nil {
				objective       <- "fetch_children";
				target_location <- any_location_in(school);
			} else {
				objective       <- "go_home";
				target_location <- home_target;
			}
			waiting_for_exit_point <- false;

		} else if preferred_objective = "seek_neighbor" {
			if seeking_help_done {
				preferred_objective <- "go_home";
				needs_neighbor_help <- false;
				objective           <- "go_home";
				target_location     <- home_target;
			} else {
				building neighbor <- (building where (each.type_bat = "home" and each != home)) closest_to location;
				if neighbor != nil {
					objective       <- "seek_neighbor";
					target_location <- any_location_in(neighbor);
				} else {
					preferred_objective <- "go_home";
					objective           <- "go_home";
					target_location     <- home_target;
				}
			}
			waiting_for_exit_point <- false;

		} else if preferred_objective = "go_home" {
			objective              <- "go_home";
			target_location        <- home_target;
			waiting_for_exit_point <- false;

		} else {
			known_exit_points_version <- exit_points_version;
			// Optimise : sortie de secteur (anti-fleuve, hauteurs). Sinon : sortie la plus proche.
			exit_target <- (selected_scenario = "Optimise") ? sector_exit() : closest_exit();
			if exit_target = nil {
				waiting_for_exit_point <- true;
				objective              <- "go_home";
				target_location        <- home_target;
			} else {
				waiting_for_exit_point <- false;
				objective              <- "evacuate";
				target_location        <- exit_target;
				if arrived { arrived <- false; }
			}
		}

		bool car_available <- has_car and
			(car_state = "with_me"
			 or (car_state = "home" and starting_place = "home")
			 or (car_state = "work" and starting_place = "work"));

		float walk_d <- graph_distance_to(target_location);
		float car_d  <- walk_d;

		if target_location = nil {
			transport_mode <- "none";
		} else if car_available and car_d / car_free_speed < walk_d / effective_walk_speed {
			transport_mode <- "car";
			car_state      <- "with_me";
			current_speed  <- car_free_speed;
		} else {
			transport_mode <- "walk";
			current_speed  <- effective_walk_speed;
		}

		if vehicle_abandoned { transport_mode <- "walk"; current_speed <- effective_walk_speed; }

		decision_taken            <- true;
		known_exit_points_version  <- exit_points_version;
		known_network_version      <- network_version;
		known_crisis_state_version <- crisis_state_version;

		if target_location != nil and (location distance_to target_location) <= arrival_distance {
			arrived <- true; location <- target_location;
		}
	}

	// --- Déplacement ---

	reflex move_to_target when: decision_taken and not arrived and not confined_vertical {
		if target_location = nil {
			current_speed <- 0.0; actual_speed <- 0.0;

		} else if not has_accessible_route_to(target_location) {
			// Route bloquée (inondation)
			is_road_blocked <- true;
			// Optimise : consigne « ne traversez pas les zones inondées » → pas de traversée imprudente.
			if transport_mode = "car" and is_risk_taker and not vehicle_abandoned and not flood_reckless_active
			   and selected_scenario != "Optimise" {
				flood_blocked_cycles <- flood_blocked_cycles + 1;
				if flood_blocked_cycles >= 5 and flip(flood_crossing_attempt_probability) {
					flood_reckless_active <- true;
				}
			}
			if flood_reckless_active and not vehicle_abandoned {
				// Traversée hors graphe à 5 km/h
				point prev <- location;
				current_speed <- 5.0 #km / #h;
				do goto target: target_location speed: current_speed;
				actual_speed         <- (prev distance_to location) / step;
				flood_blocked_cycles <- flood_blocked_cycles + 1;
				if flood_blocked_cycles >= flood_reckless_max_cycles { do abandon_vehicle; }
			} else {
				// Confinement implicite : l'agent attend
				current_speed <- 0.0; actual_speed <- 0.0;
			}

		} else {
			// Route accessible
			is_road_blocked       <- false;
			flood_blocked_cycles  <- 0;
			flood_reckless_active <- false;
			point prev <- location;

			if transport_mode = "car" {
				// IDM — Intelligent Driver Model
				float remaining <- location distance_to target_location;
				list<people> leaders <- people where (
					each != self and each.transport_mode = "car"
					and each.decision_taken and not each.arrived
					and (each.location distance_to location) <= car_detection_radius
					and (each.location distance_to target_location) < remaining
				);
				road cur_road <- road closest_to(location);
				float v0 <- desired_speed;
				if cur_road != nil { v0 <- min([desired_speed, cur_road.road_speed_limit]); }

				float a_idm;
				if empty(leaders) {
					float ratio <- v0 > 0.0 ? (current_speed / v0) : 1.0;
					a_idm <- idm_max_acceleration * (1.0 - ratio ^ 4);
				} else {
					people leader <- first(leaders sort_by (each.location distance_to target_location));
					float gap     <- max([0.1, (location distance_to leader.location) - car_length]);
					float delta_v <- current_speed - leader.current_speed;
					float s_star  <- min_car_gap + max([0.0,
						current_speed * idm_time_headway +
						current_speed * delta_v / (2.0 * sqrt(idm_max_acceleration * idm_comfort_deceleration))
					]);
					float ratio <- v0 > 0.0 ? (current_speed / v0) : 1.0;
					a_idm <- idm_max_acceleration * (1.0 - ratio ^ 4 - (s_star / gap) ^ 2);
				}
				current_speed <- max([0.0, min([v0, current_speed + a_idm * step])]);

			} else {
				current_speed <- effective_walk_speed;
			}

			// Choix du graphe de routage selon la stratégie :
			// Optimise → temps de trajet minimal (grands axes naturellement préférés via vitesse_limite).
			// Naturel  → panique au pic de crue (grands axes fortement préférés par les stressés).
			// Autres   → graphe normal (distance).
			graph active_graph <- (selected_scenario = "Optimise" and road_graph_optimise != nil)
				? road_graph_optimise
				: (uses_panic_routing and pic_de_crue_atteint and road_graph_panic != nil
					? road_graph_panic : road_graph);

			do goto target: target_location on: active_graph speed: current_speed;
			actual_speed <- (prev distance_to location) / step;

			if (location distance_to target_location) <= arrival_distance {
				arrived  <- true;
				location <- target_location;
				actual_speed <- (prev distance_to location) / step;
				if transport_mode = "car" and objective = "go_home" { car_state <- "home"; }
				// Après récupération des enfants → rentrer chez soi
				if objective = "fetch_children" {
					has_children_at_school <- false;
					fetch_children_done    <- true;
					arrived                <- false;
					// Naturel : après avoir récupéré les enfants, on évacue. Autres modes : retour à la maison.
					preferred_objective    <- selected_scenario = "Naturel" ? "evacuate" : "go_home";
					decision_taken         <- false;
				}
				// Après aide voisin → rentrer chez soi
				if objective = "seek_neighbor" {
					seeking_help_done   <- true;
					needs_neighbor_help <- false;
					arrived             <- false;
					preferred_objective <- "go_home";
					decision_taken      <- false;
				}
			}
		}
	}

	// --- Couleur visuelle (statut) ---
	// Rose   = vie normale (travail, école, balade)
	// Jaune  = réaction à l'inondation (en transit)
	// Vert   = objectif atteint (évacué ou rentré chez soi)
	// Rouge  = bloqué par l'inondation
	// Violet = confinement vertical

	reflex update_color {
		if in_normal_life                    { color <- rgb(255, 182, 193); } // rose = vie normale
		else if confined_vertical            { color <- rgb(100, 60, 180); }  // violet = confinement vertical
		else if arrived                      { color <- #green; }              // vert = objectif atteint
		else if is_road_blocked              { color <- #red; }                // rouge = bloqué
		else if objective = "seek_neighbor"  { color <- rgb(255, 140, 30); }  // orange = aide voisin
		else if objective = "fetch_children" { color <- rgb(52, 152, 219); }  // bleu = va chercher enfants
		else                                 { color <- #yellow; }             // jaune = en transit / réaction
	}

	// --- Aspect piéton (cercle) — taille et bordure selon catégorie ---
	// Travailleurs : cercle moyen noir
	// Étudiants/enfants : petit cercle bleu
	// Retraités : grand cercle violet
	// Touristes : cercle orange

	aspect base {
		if transport_mode != "car" or arrived or not decision_taken or in_normal_life {
			int sz;
			rgb border_col;
			switch person_category {
				match "worker"  { sz <- 15; border_col <- #darkgray; }
				match "student" { sz <- 10; border_col <- #blue; }
				match "retired" { sz <- 20; border_col <- rgb(120, 0, 120); }
				match "tourist" { sz <- 12; border_col <- rgb(255, 140, 0); }
				default         { sz <- 15; border_col <- #darkgray; }
			}
			draw circle(sz) color: color border: border_col;
		}
	}
}

// =============================================================================
// VOITURES DE TRANSIT — traversent la ville d'un bout à l'autre sur les
// corridors D906 (primary) et D938 (secondary).
// Chaque voiture spawne à un point de bord, roule jusqu'à l'autre bout, puis
// disparaît (do die). Le reflex spawn_transit_cars la remplace immédiatement
// si le corridor est encore praticable — sinon le compteur baisse.
// Modèle IDM partagé avec les agents people ; interagissent mutuellement.
// =============================================================================
species traffic_car skills: [moving] {
	float current_speed    <- 0.0;
	float desired_speed    <- car_free_speed;
	point target_location  <- nil;
	bool  arrived          <- false;
	// Version du réseau connue : permet de ne revalider le chemin que lors
	// d'un changement de graphe (inondation nouvelle section), pas à chaque cycle.
	int   known_net_ver    <- -1;
	bool  path_valid       <- true;

	reflex move when: continuous_traffic_active and target_location != nil and not arrived {
		road cur_road <- road closest_to(location);

		// Revalidation du chemin uniquement quand le réseau a changé.
		if known_net_ver != network_version {
			known_net_ver <- network_version;
			if cur_road != nil and cur_road.is_blocked {
				path_valid <- false;
			} else if road_graph_corridors = nil {
				path_valid <- false;
			} else {
				path p <- path_between(road_graph_corridors, location, target_location);
				path_valid <- (p != nil and not empty(p.edges))
				              or (location distance_to target_location) <= arrival_distance;
			}
		}

		// Inondation ou chemin coupé → la voiture fait demi-tour (disparaît).
		if not path_valid or (cur_road != nil and cur_road.is_blocked) {
			active_traffic_car_count <- active_traffic_car_count - 1;
			do die;
		} else {
			// --- IDM (Intelligent Driver Model) ---
			float remaining <- location distance_to target_location;
			list<traffic_car> tc_leaders <- traffic_car where (
				each != self
				and (each.location distance_to location) <= car_detection_radius
				and (each.location distance_to target_location) < remaining
			);
			list<people> p_leaders <- people where (
				each.transport_mode = "car" and each.decision_taken and not each.arrived
				and (each.location distance_to location) <= car_detection_radius
				and (each.location distance_to target_location) < remaining
			);

			float v0 <- desired_speed;
			if cur_road != nil { v0 <- min([desired_speed, cur_road.road_speed_limit]); }

			float a_idm;
			if empty(tc_leaders) and empty(p_leaders) {
				float ratio <- v0 > 0.0 ? (current_speed / v0) : 1.0;
				a_idm <- idm_max_acceleration * (1.0 - ratio ^ 4);
			} else {
				float best_gap <- 1.0e12;
				float ls        <- 0.0;
				if not empty(tc_leaders) {
					traffic_car tc <- tc_leaders with_min_of (each.location distance_to location);
					float g <- max([0.1, (location distance_to tc.location) - car_length]);
					if g < best_gap { best_gap <- g; ls <- tc.current_speed; }
				}
				if not empty(p_leaders) {
					people pp <- p_leaders with_min_of (each.location distance_to location);
					float g <- max([0.1, (location distance_to pp.location) - car_length]);
					if g < best_gap { best_gap <- g; ls <- pp.current_speed; }
				}
				float delta_v <- current_speed - ls;
				float s_star  <- min_car_gap + max([0.0,
					current_speed * idm_time_headway
					+ current_speed * delta_v / (2.0 * sqrt(idm_max_acceleration * idm_comfort_deceleration))
				]);
				float ratio <- v0 > 0.0 ? (current_speed / v0) : 1.0;
				a_idm <- idm_max_acceleration * (1.0 - ratio ^ 4 - (s_star / best_gap) ^ 2);
			}

			current_speed <- max([0.0, min([v0, current_speed + a_idm * step])]);
			do goto target: target_location on: road_graph_corridors speed: current_speed;

			// Arrivée : traversée terminée → la voiture sort de la carte.
			if (location distance_to target_location) <= arrival_distance {
				active_traffic_car_count <- active_traffic_car_count - 1;
				do die;
			}
		}
	}

	aspect base {
		draw square(16) color: rgb(30, 80, 180) border: #black;
	}
}
