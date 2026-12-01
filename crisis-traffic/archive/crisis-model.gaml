model crisis_traffic_v3

global {
	// Les couches GIS proviennent encore du dossier v2, mais le modele n'utilise plus
	// de nomenclature fonctionnelle du type V1/V2 pour decrire son comportement.
	//file shape_file_buildings <- file("../includes/v2/buildings/buildingsv2.shp");
	//file shape_file_roads <- file("../includes/v2/roads/roadsv2.shp");
	file shape_file_buildings <- file("../includes/v2/buildings/buildingsv2.shp");
	file shape_file_roads <- file("../includes/v2/roads/roadsv2.shp");
	geometry shape <- envelope(shape_file_buildings);
	float step <- 2 #s;

	int nb_people <- 300;
	float share_people_with_car <- 0.75;
	float share_cars_with_person <- 0.40;

	float walking_speed <- 8 #km / #h;
	float car_free_speed <- 50.0 #km / #h;
	float car_length <- 1.0 #m;
	float min_car_gap <- 1.0 #m;
	float desired_car_gap <- 5.0 #m;
	float car_detection_radius <- 30.0 #m;
	float arrival_distance <- 8.0;

	// Paramètres du modèle IDM (Intelligent Driver Model)
	float idm_max_acceleration <- 1.5;       // accélération confortable (m/s²)
	float idm_comfort_deceleration <- 2.0;   // freinage confortable (m/s²)
	float idm_time_headway <- 1.5;           // headway temporel désiré (s)

	bool add_exit_points_on_click <- false;
	bool remove_exit_points_on_click <- false;
	bool add_road_block_on_click <- false;
	bool remove_road_block_on_click <- false;
	bool visualization_only_mode <- false;
	bool use_road_importance_width <- true;
	string selected_crisis_scenario <- "Base";
	string active_crisis_scenario <- "Base";

	float admin_road_selection_radius <- 30.0 #m;
	float fire_initial_radius <- 60.0 #m;
	float fire_spread_rate <- 6.0 #m;
	float fire_max_radius <- 250.0 #m;
	float earthquake_damage_probability <- 0.08;
	int earthquake_trigger_cycle <- 1;
	bool earthquake_damage_applied <- false;
	bool road_accessibility_needs_refresh <- false;

	graph road_graph;
	map<road, float> road_weights;
	int exit_points_version <- 0;
	int network_version <- 0;
	int crisis_state_version <- 0;
	crisis active_crisis;

	float map_min_x <- min(shape.points collect each.x);
	float map_max_x <- max(shape.points collect each.x);
	float map_min_y <- min(shape.points collect each.y);
	float map_max_y <- max(shape.points collect each.y);
	int spatial_speed_bin_count <- 12;
	list<string> spatial_speed_bin_labels <- [];
	list<float> spatial_speed_sum_by_bin <- [];
	list<int> spatial_speed_count_by_bin <- [];
	list<float> spatial_speed_mean_by_bin <- [];
	list<string> road_type_labels <- ["motorway", "trunk", "primary", "secondary", "tertiary", "residential", "other"];
	list<float> road_type_usage_counts <- [0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0];
	list<float> road_type_usage_rates <- [0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0];
	list<float> cumulative_road_type_usage_counts <- [0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0];
	float average_moving_car_speed <- 0.0;
	int moving_car_count <- 0;
	string dominant_road_type <- "none";
	float max_observed_road_load <- 0.0;
	float max_cumulative_road_usage <- 0.0;
	float elapsed_simulation_seconds <- 0.0 update: cycle * (step / (1.0 #s));

	road find_closest_road_to(point target_location) {
		if target_location = nil or empty(road) {
			return nil;
		}
		return first(road sort_by (each.shape distance_to target_location));
	}

	float distance_from_click_to_road(road target_road, point target_location) {
		if target_road = nil or target_location = nil {
			return 1.0e12;
		}
		return target_road.shape distance_to target_location;
	}

	float road_importance_score(road candidate_road) {
		if candidate_road = nil {
			return 0.0;
		}

		switch candidate_road.highway {
			match "motorway" { return 7.0; }
			match "trunk" { return 6.0; }
			match "primary" { return 5.0; }
			match "secondary" { return 4.0; }
			match "tertiary" { return 3.0; }
			match "residential" { return 2.0; }
			default { return 1.0; }
		}
	}

	float border_distance_for(point candidate_point) {
		if candidate_point = nil {
			return 1.0e12;
		}

		float distance_left <- abs(candidate_point.x - map_min_x);
		float distance_right <- abs(map_max_x - candidate_point.x);
		float distance_bottom <- abs(candidate_point.y - map_min_y);
		float distance_top <- abs(map_max_y - candidate_point.y);
		return min([distance_left, distance_right, distance_bottom, distance_top]);
	}

	string normalize_road_type(string raw_highway) {
		if raw_highway = nil {
			return "other";
		}

		switch raw_highway {
			match "motorway" { return "motorway"; }
			match "trunk" { return "trunk"; }
			match "primary" { return "primary"; }
			match "secondary" { return "secondary"; }
			match "tertiary" { return "tertiary"; }
			match "residential" { return "residential"; }
			default { return "other"; }
		}
	}

	int road_type_index_for(string raw_highway) {
		string normalized_type <- normalize_road_type(raw_highway);

		switch normalized_type {
			match "motorway" { return 0; }
			match "trunk" { return 1; }
			match "primary" { return 2; }
			match "secondary" { return 3; }
			match "tertiary" { return 4; }
			match "residential" { return 5; }
			default { return 6; }
		}
	}

	int spatial_speed_bin_index_for(point candidate_location) {
		if candidate_location = nil {
			return 0;
		}

		float x_span <- max([1.0, map_max_x - map_min_x]);
		int bin_index <- int(((candidate_location.x - map_min_x) / x_span) * spatial_speed_bin_count);

		if bin_index < 0 {
			bin_index <- 0;
		} else if bin_index >= spatial_speed_bin_count {
			bin_index <- spatial_speed_bin_count - 1;
		}
		return bin_index;
	}

	action initialize_traffic_analysis {
		spatial_speed_bin_labels <- [];
		spatial_speed_sum_by_bin <- [];
		spatial_speed_count_by_bin <- [];
		spatial_speed_mean_by_bin <- [];

		float x_span <- max([1.0, map_max_x - map_min_x]);
		float bin_width <- x_span / spatial_speed_bin_count;

		loop i from: 0 to: spatial_speed_bin_count - 1 {
			float bin_start <- map_min_x + (i * bin_width);
			float bin_end <- bin_start + bin_width;
			add (string(int(round(bin_start))) + "m-" + string(int(round(bin_end))) + "m") to: spatial_speed_bin_labels;
			add 0.0 to: spatial_speed_sum_by_bin;
			add 0 to: spatial_speed_count_by_bin;
			add 0.0 to: spatial_speed_mean_by_bin;
		}
	}

	action reset_traffic_analysis_counters {
		average_moving_car_speed <- 0.0;
		moving_car_count <- 0;
		max_observed_road_load <- 0.0;
		max_cumulative_road_usage <- 0.0;
		dominant_road_type <- "none";
		road_type_usage_counts <- [0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0];
		road_type_usage_rates <- [0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0];
		cumulative_road_type_usage_counts <- [0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0];
		do initialize_traffic_analysis;

		ask road {
			current_load <- 0;
			speed_observation_sum <- 0.0;
			speed_observation_count <- 0;
			mean_observed_speed <- 0.0;
			current_usage_rate <- 0.0;
			cumulative_vehicle_entries <- 0;
		}

		ask people {
			actual_speed <- 0.0;
			last_counted_road <- nil;
		}
	}

	action update_traffic_statistics {
		average_moving_car_speed <- 0.0;
		moving_car_count <- 0;
		max_observed_road_load <- 0.0;
		road_type_usage_counts <- [0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0];
		road_type_usage_rates <- [0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0];
		spatial_speed_sum_by_bin <- [];
		spatial_speed_count_by_bin <- [];
		spatial_speed_mean_by_bin <- [];
		dominant_road_type <- "none";

		loop i from: 0 to: spatial_speed_bin_count - 1 {
			add 0.0 to: spatial_speed_sum_by_bin;
			add 0 to: spatial_speed_count_by_bin;
			add 0.0 to: spatial_speed_mean_by_bin;
		}

		ask road {
			current_load <- 0;
			speed_observation_sum <- 0.0;
			speed_observation_count <- 0;
			mean_observed_speed <- 0.0;
			current_usage_rate <- 0.0;
		}

		list<people> moving_cars <- people where (
			each.transport_mode = "car" and
			each.decision_taken and
			not each.arrived and
			each.actual_speed > 0.0
		);

		moving_car_count <- length(moving_cars);

		if moving_car_count > 0 {
			average_moving_car_speed <- mean(moving_cars collect each.actual_speed);
		}

		loop driver over: moving_cars {
			road current_road <- find_closest_road_to(driver.location);
			float observed_speed <- driver.actual_speed;
			int spatial_bin_index <- spatial_speed_bin_index_for(driver.location);

			spatial_speed_sum_by_bin[spatial_bin_index] <- spatial_speed_sum_by_bin[spatial_bin_index] + observed_speed;
			spatial_speed_count_by_bin[spatial_bin_index] <- spatial_speed_count_by_bin[spatial_bin_index] + 1;

			if current_road != nil {
				int road_type_index <- road_type_index_for(current_road.highway);
				road_type_usage_counts[road_type_index] <- road_type_usage_counts[road_type_index] + 1.0;

				ask current_road {
					current_load <- current_load + 1;
					speed_observation_sum <- speed_observation_sum + observed_speed;
					speed_observation_count <- speed_observation_count + 1;
				}

				if driver.last_counted_road != current_road {
					cumulative_road_type_usage_counts[road_type_index] <- cumulative_road_type_usage_counts[road_type_index] + 1.0;
					ask current_road {
						cumulative_vehicle_entries <- cumulative_vehicle_entries + 1;
					}
					ask driver {
						last_counted_road <- current_road;
					}
				}
			} else {
				ask driver {
					last_counted_road <- nil;
				}
			}
		}

		loop i from: 0 to: spatial_speed_bin_count - 1 {
			if spatial_speed_count_by_bin[i] > 0 {
				spatial_speed_mean_by_bin[i] <- spatial_speed_sum_by_bin[i] / spatial_speed_count_by_bin[i];
			}
		}

		if moving_car_count > 0 {
			loop i from: 0 to: length(road_type_labels) - 1 {
				road_type_usage_rates[i] <- road_type_usage_counts[i] / moving_car_count;
			}

			int dominant_type_index <- 0;
			float dominant_type_rate <- road_type_usage_rates[0];

			loop i from: 1 to: length(road_type_labels) - 1 {
				if road_type_usage_rates[i] > dominant_type_rate {
					dominant_type_rate <- road_type_usage_rates[i];
					dominant_type_index <- i;
				}
			}

			dominant_road_type <- road_type_labels[dominant_type_index];
		}

		max_observed_road_load <- max([1.0, max(road collect each.current_load)]);
		max_cumulative_road_usage <- max([1.0, max(road collect each.cumulative_vehicle_entries)]);

		ask road {
			if speed_observation_count > 0 {
				mean_observed_speed <- speed_observation_sum / speed_observation_count;
			}

			if moving_car_count > 0 {
				current_usage_rate <- current_load / moving_car_count;
			}
		}
	}

	float automatic_refuge_score(road candidate_road, point candidate_point, point fire_location) {
		if candidate_road = nil or candidate_point = nil {
			return -1.0e12;
		}

		float importance_component <- road_importance_score(candidate_road) * 1000000.0;
		float border_component <- (10000.0 - border_distance_for(candidate_point)) * 100.0;
		float fire_component <- fire_location = nil ? 0.0 : (candidate_point distance_to fire_location);
		return importance_component + border_component + fire_component;
	}

	point find_automatic_fire_refuge_location {
		if empty(fire_event) {
			return nil;
		}

		fire_event current_fire <- first(fire_event);
		point best_point <- nil;
		float best_score <- -1.0e12;

		loop candidate_road over: road where (not each.is_blocked) {
			list<point> candidate_points <- [candidate_road.display_start, candidate_road.display_end];

			loop candidate_point over: candidate_points {
				float candidate_score <- automatic_refuge_score(candidate_road, candidate_point, current_fire.location);
				if candidate_score > best_score {
					best_score <- candidate_score;
					best_point <- candidate_point;
				}
			}
		}

		return best_point;
	}

	action clear_automatic_target_points {
		ask auto_target_point {
			do die;
		}
	}

	action ensure_automatic_fire_target_point {
		if active_crisis_scenario = "Feu" and empty(exit_point) {
			point refuge_location <- find_automatic_fire_refuge_location();

			if refuge_location != nil {
				if empty(auto_target_point) {
					create auto_target_point number: 1 {
						location <- refuge_location;
					}
				} else {
					ask auto_target_point {
						location <- refuge_location;
					}
				}
			}
		} else {
			do clear_automatic_target_points;
		}
	}

	action rebuild_road_graph {
		list<road> open_roads <- road where (not each.is_blocked);
		road_weights <- open_roads as_map (each::each.road_length);
		road_graph <- as_edge_graph(open_roads) with_weights road_weights;
		network_version <- network_version + 1;
	}

	action refresh_road_accessibility {
		fire_event current_fire <- nil;
		if not empty(fire_event) {
			current_fire <- first(fire_event);
		}

		ask road {
			blocked_by_fire <- current_fire != nil and (location distance_to current_fire.location) <= current_fire.effect_radius;
			is_blocked <- blocked_by_admin or blocked_by_earthquake or blocked_by_fire;
		}

		do rebuild_road_graph;
	}

	action block_closest_road_by_admin_at(point target_location) {
		road target_road <- find_closest_road_to(target_location);
		if target_road != nil and distance_from_click_to_road(target_road, target_location) <= admin_road_selection_radius {
			ask target_road {
				blocked_by_admin <- true;
			}
			do refresh_road_accessibility;
		}
	}

	action unblock_closest_admin_road_at(point target_location) {
		if target_location != nil {
			list<road> admin_blocked_roads <- road where each.blocked_by_admin;
			if not empty(admin_blocked_roads) {
				road target_road <- first(admin_blocked_roads sort_by (each.shape distance_to target_location));
				if target_road != nil and distance_from_click_to_road(target_road, target_location) <= admin_road_selection_radius {
					ask target_road {
						blocked_by_admin <- false;
					}
					do refresh_road_accessibility;
				}
			}
		}
	}

	action clear_admin_road_blocks {
		ask road where each.blocked_by_admin {
			blocked_by_admin <- false;
		}
		do refresh_road_accessibility;
	}

	action configure_active_crisis {
		active_crisis_scenario <- selected_crisis_scenario;
		earthquake_damage_applied <- false;
		do clear_automatic_target_points;

		ask fire_event {
			do die;
		}
		ask earthquake_event {
			do die;
		}
		ask road {
			blocked_by_fire <- false;
			blocked_by_earthquake <- false;
			is_blocked <- blocked_by_admin;
		}
		do reset_traffic_analysis_counters;

		if not visualization_only_mode {
			if empty(crisis) {
				create crisis number: 1 {
					location <- centroid(shape);
				}
			}

			active_crisis <- first(crisis);
			ask active_crisis {
				location <- centroid(shape);

				if active_crisis_scenario = "Base" {
					crisis_name <- "Base";
					share_go_home <- rnd(0.30, 0.55);
					share_go_work <- rnd(0.10, 0.30);
					share_evacuate <- 1.0 - share_go_home - share_go_work;
				} else if active_crisis_scenario = "Feu" {
					crisis_name <- "Feu";
					share_go_home <- 0.0;
					share_go_work <- 0.0;
					share_evacuate <- 1.0;
				} else {
					crisis_name <- "Tremblement de terre";
					share_go_home <- rnd(0.30, 0.55);
					share_go_work <- rnd(0.10, 0.30);
					share_evacuate <- 1.0 - share_go_home - share_go_work;
				}
			}

			if active_crisis_scenario = "Feu" {
				create fire_event number: 1 {
					location <- centroid(shape);
					effect_radius <- fire_initial_radius;
					max_effect_radius <- fire_max_radius;
					spread_rate <- fire_spread_rate;
				}
			} else if active_crisis_scenario = "Tremblement de terre" {
				create earthquake_event number: 1 {
					location <- centroid(shape);
				}
			}
		}

		do refresh_road_accessibility;
		do ensure_automatic_fire_target_point;
		crisis_state_version <- crisis_state_version + 1;
	}

	// Ajoute un point d'evacuation editable par l'utilisateur.
	action add_exit_point_at(point new_location) {
		if new_location != nil {
			do clear_automatic_target_points;
			create exit_point number: 1 {
				location <- new_location;
			}
			exit_points_version <- exit_points_version + 1;
		}
	}

	action remove_closest_exit_point_to(point target_location) {
		if target_location != nil and not empty(exit_point) {
			ask first(exit_point sort_by (each.location distance_to target_location)) {
				do die;
			}
			exit_points_version <- exit_points_version + 1;
			do ensure_automatic_fire_target_point;
		}
	}

	action clear_exit_points {
		if not empty(exit_point) {
			ask exit_point {
				do die;
			}
			exit_points_version <- exit_points_version + 1;
			do ensure_automatic_fire_target_point;
		}
	}

	init {
		create building from: shape_file_buildings with: [type_bat::string(read("type_bat"))];

		// Le graphe routier reste construit a partir des routes, avec des poids egaux
		// a la longueur des arcs. Il sert a la fois au routage et au choix du meilleur exit point.
		create road from: shape_file_roads with: [
			road_length::float(read("length")),
			highway::string(read("highway")),
			oneway_value::string(read("oneway"))
		];
		road_weights <- road as_map (each::each.road_length);
		road_graph <- as_edge_graph(road) with_weights road_weights;
		do reset_traffic_analysis_counters;

		if not visualization_only_mode {
			do configure_active_crisis;

			create people number: nb_people {
				home <- one_of(building where (each.type_bat = "home"));
				work <- one_of(building where (each.type_bat = "work"));

				starting_place <- one_of(["home", "work"]);
				if starting_place = "home" {
					location <- any_location_in(home);
				} else {
					location <- any_location_in(work);
				}

				has_car <- flip(share_people_with_car);
				if has_car {
					if flip(share_cars_with_person) {
						car_state <- "with_me";
					} else {
						car_state <- one_of(["home", "work"]);
					}
				} else {
					car_state <- "none";
				}

				// Vitesse désirée individuelle : distribution gaussienne ±15% autour de la vitesse libre
				desired_speed <- gauss(car_free_speed, car_free_speed * 0.15);
				desired_speed <- max([30.0 #km / #h, min([car_free_speed * 1.3, desired_speed])]);
			}

			ask (people where each.has_car) {
				create car number: 1 {
					owner <- myself;
					location <- myself.location;
				}
			}
		}

		save ["cycle", "temps_s", "vitesse_moy_kmh", "voitures_en_mouvement",
		      "personnes_arrivees", "pietons_en_mouvement",
		      "charge_max_route", "passages_max_route", "type_route_dominant", "scenario"]
			to: "../results/resultats.csv" format: "csv" rewrite: true;
	}

	reflex sync_crisis_scenario when: not visualization_only_mode and active_crisis_scenario != selected_crisis_scenario {
		do configure_active_crisis;
	}

	reflex refresh_road_accessibility_when_needed when: road_accessibility_needs_refresh {
		road_accessibility_needs_refresh <- false;
		do refresh_road_accessibility;
		do ensure_automatic_fire_target_point;
	}

	reflex reset_road_load {
		do update_traffic_statistics;
	}

	reflex trigger_earthquake_damage when: not visualization_only_mode and active_crisis_scenario = "Tremblement de terre" and not earthquake_damage_applied and cycle >= earthquake_trigger_cycle and not empty(earthquake_event) {
		earthquake_damage_applied <- true;

		ask road where (
			not each.blocked_by_admin and
			not each.blocked_by_fire and
			flip(earthquake_damage_probability)
		) {
			blocked_by_earthquake <- true;
		}

		do refresh_road_accessibility;
		do ensure_automatic_fire_target_point;
		crisis_state_version <- crisis_state_version + 1;
	}

	reflex fin_de_simulation when: not visualization_only_mode and cycle > 5 { // On laisse 5 cycles de "chauffe" pour que les agents démarrent ( car on teste une vitesse nulle qui serait vérifié à 0 )
		if moving_car_count = 0 {
			int nb_voitures_bloquees <- length(people where (each.transport_mode = "car" and not each.arrived));
			int elapsed_seconds_int <- int(round(elapsed_simulation_seconds));

			if nb_voitures_bloquees = 0 {
				write "Fin de simulation a t = " + elapsed_seconds_int + " s : plus aucune voiture ne bouge et toutes les voitures sont arrivees.";
			} else {
				write "Fin de simulation a t = " + elapsed_seconds_int + " s : plus aucune voiture ne bouge, dont " + nb_voitures_bloquees + " voitures bloquees avant destination.";
			}

			do pause; // On arrête les cycles
		}
	}

	reflex export_results when: not visualization_only_mode {
		save [
			cycle,
			elapsed_simulation_seconds,
			average_moving_car_speed / (1.0 #km / #h),
			moving_car_count,
			length(people where each.arrived),
			length(people where (each.transport_mode = "walk" and not each.arrived)),
			max_observed_road_load,
			max_cumulative_road_usage,
			dominant_road_type,
			active_crisis_scenario
		]
		to: "../results/resultats.csv"
		format: "csv"
		rewrite: false;
	}
}

species building {
	string type_bat <- "other";
	rgb color <- #lightgray;

	aspect base {
		draw shape color: color border: #white;
	}
}

species road {
    float road_length <- 1.0;
    int current_load <- 0;
    float speed_observation_sum <- 0.0;
    int speed_observation_count <- 0;
    float mean_observed_speed <- 0.0;
    float current_usage_rate <- 0.0;
    int cumulative_vehicle_entries <- 0;
    bool blocked_by_admin <- false;
    bool blocked_by_fire <- false;
    bool blocked_by_earthquake <- false;
    bool is_blocked <- false;
    string highway <- "unclassified";
    float road_speed_limit <- 50.0 #km / #h;
    string oneway_value <- "no";
    rgb road_color <- rgb(120, 120, 120);
    rgb inspector_color <- rgb(120, 120, 120);
    rgb traffic_analysis_color <- rgb(160, 160, 160);
    rgb cumulative_usage_analysis_color <- rgb(200, 200, 200);
    float display_width <- 4.0;
    float display_radius <- 2.0;
    point display_start <- {0.0, 0.0};
    point display_end <- {0.0, 0.0};
    float arrow_width <- 1.0;
    float arrow_size <- 4.0;
    float endpoint_size <- 4.0;
    float endpoint_label_size <- 10.0;
    list<point> display_points <- [];
    list<geometry> direction_arrows <- [];
    point label_location <- {0.0, 0.0};
    point label_draw_location <- {0.0, 0.0};
    float label_angle <- 0.0;
    string road_length_label <- "";
    point start_marker_location <- {0.0, 0.0};
    point end_marker_location <- {0.0, 0.0};
    point start_label_location <- {0.0, 0.0};
    point end_label_location <- {0.0, 0.0};
    bool show_start_marker <- true;
    bool show_end_marker <- true;
    list<point> start_highlight_points <- [];
    list<point> end_highlight_points <- [];

	init {
		do initialize_display_data;
	}

		action initialize_display_data {
		int sample_count <- max([6, int(round(road_length / 15.0))]);
		list<float> sample_fractions <- [0.0];

		loop i from: 1 to: sample_count - 1 {
			sample_fractions <- sample_fractions + [float(i) / float(sample_count)];
		}
		sample_fractions <- sample_fractions + [1.0];
		display_points <- shape points_along sample_fractions;

		if length(display_points) >= 2 {
			display_start <- first(display_points);
			display_end <- last(display_points);
		} else {
			display_start <- location;
			display_end <- location;
			display_points <- [display_start, display_end];
		}

		if oneway_value = "-1" {
			display_points <- reverse(display_points);
		} else if not (oneway_value = "yes" or oneway_value = "1" or oneway_value = "true") {
			if flip(0.5) {
				display_points <- reverse(display_points);
			}
		}

			display_start <- first(display_points);
			display_end <- last(display_points);
			inspector_color <- rgb(60 + rnd(160), 60 + rnd(160), 60 + rnd(160));
			do update_direction_arrows;
			do update_endpoint_markers;
			do update_label_data;
			do update_display_style;
	}

		action update_display_style {
			if is_blocked {
				if blocked_by_earthquake {
					road_color <- rgb(140, 140, 140);
				} else if blocked_by_fire {
					road_color <- rgb(176, 39, 13);
				} else {
				road_color <- rgb(112, 57, 16);
			}
			display_width <- max([6.0, display_width]);
		} else {
			switch highway {
				match "motorway" {
					road_color <- rgb(166, 34, 46);
					display_width <- 18.0;
					road_speed_limit <- 90.0 #km / #h;
				}
				match "trunk" {
					road_color <- rgb(212, 92, 38);
					display_width <- 15.0;
					road_speed_limit <- 70.0 #km / #h;
				}
				match "primary" {
					road_color <- rgb(232, 148, 42);
					display_width <- 12.0;
					road_speed_limit <- 50.0 #km / #h;
				}
				match "secondary" {
					road_color <- rgb(236, 190, 68);
					display_width <- 10.0;
					road_speed_limit <- 50.0 #km / #h;
				}
				match "tertiary" {
					road_color <- rgb(173, 176, 74);
					display_width <- 8.0;
					road_speed_limit <- 50.0 #km / #h;
				}
				match "residential" {
					road_color <- rgb(125, 125, 125);
					display_width <- 6.0;
					road_speed_limit <- 30.0 #km / #h;
				}
				default {
					road_color <- rgb(95, 95, 95);
					display_width <- 4.0;
					road_speed_limit <- 30.0 #km / #h;
				}
			}
		}

		if not use_road_importance_width {
			display_width <- 5.0;
		}

		display_radius <- max([1.5, display_width / 2.0]);
		arrow_width <- max([2.0, display_width / 2.5]);
		arrow_size <- max([8.0, display_width * 1.6]);
			endpoint_size <- max([5.0, display_width * 0.9]);
			endpoint_label_size <- max([10.0, display_width + 4.0]);
			do update_direction_arrows;
			do update_endpoint_markers;
			do update_label_data;
		}

			action update_direction_arrows {
				direction_arrows <- [];

				if length(display_points) >= 2 {
					int arrow_stride <- max([4, int(ceil(length(display_points) / 3.0))]);

				loop i from: 0 to: length(display_points) - 2 {
					if (i mod arrow_stride) = 0 {
						point arrow_start <- display_points[i];
						point arrow_end <- display_points[i + 1];

						if arrow_start != arrow_end {
							direction_arrows <- direction_arrows + [line([arrow_start, arrow_end])];
						}
					}
				}
			}
		}

		action update_endpoint_markers {
			if length(display_points) < 2 {
				start_marker_location <- display_start;
				end_marker_location <- display_end;
				start_label_location <- display_start;
				end_label_location <- display_end;
				show_start_marker <- true;
				show_end_marker <- true;
				start_highlight_points <- [display_start, display_end];
				end_highlight_points <- [display_start, display_end];
			} else {
				point start_direction <- display_points[1] - display_points[0];
				point end_direction <- display_points[length(display_points) - 1] - display_points[length(display_points) - 2];
			float start_norm <- max([1.0, sqrt((start_direction.x * start_direction.x) + (start_direction.y * start_direction.y))]);
			float end_norm <- max([1.0, sqrt((end_direction.x * end_direction.x) + (end_direction.y * end_direction.y))]);
			point start_unit <- {start_direction.x / start_norm, start_direction.y / start_norm};
			point end_unit <- {end_direction.x / end_norm, end_direction.y / end_norm};
			point start_normal <- {-start_unit.y, start_unit.x};
			point end_normal <- {-end_unit.y, end_unit.x};
			float marker_offset <- display_width + 2.0;
			float label_offset <- display_width + 7.0;

				start_marker_location <- display_start + (start_normal * marker_offset);
				end_marker_location <- display_end + (end_normal * marker_offset);
				start_label_location <- display_start + (start_normal * label_offset);
				end_label_location <- display_end + (end_normal * label_offset);

				float endpoint_tolerance <- max([3.0, display_width]);
				show_start_marker <- empty(road where (
					each != self and
					((each.display_start distance_to display_start) <= endpoint_tolerance or
					(each.display_end distance_to display_start) <= endpoint_tolerance)
				));
				show_end_marker <- empty(road where (
					each != self and
					((each.display_start distance_to display_end) <= endpoint_tolerance or
					(each.display_end distance_to display_end) <= endpoint_tolerance)
				));

				int highlight_count <- min([4, length(display_points)]);
				start_highlight_points <- [];
				end_highlight_points <- [];

				loop i from: 0 to: highlight_count - 1 {
					start_highlight_points <- start_highlight_points + [display_points[i]];
					end_highlight_points <- [display_points[length(display_points) - 1 - i]] + end_highlight_points;
				}
			}
		}

	action update_label_data {
		if length(display_points) < 2 {
			label_location <- location;
			label_draw_location <- location;
			label_angle <- 0.0;
			road_length_label <- string(round(road_length)) + " m";
		} else {
			int middle_index <- max([0, int(length(display_points) / 2) - 1]);
			int next_index <- min([length(display_points) - 1, middle_index + 1]);
			point direction_vector <- display_points[next_index] - display_points[middle_index];
			label_location <- display_points[middle_index];
			label_draw_location <- label_location;
			label_angle <- atan2(direction_vector.y, direction_vector.x);
			road_length_label <- string(round(road_length)) + " m";
		}
	}

	reflex refresh_display_style {
		do update_display_style;
	}

	reflex refresh_traffic_analysis_style {
		if is_blocked {
			if blocked_by_earthquake {
				traffic_analysis_color <- rgb(120, 120, 120);
			} else if blocked_by_fire {
				traffic_analysis_color <- rgb(176, 39, 13);
			} else {
				traffic_analysis_color <- rgb(112, 57, 16);
			}
		} else if current_load <= 0 {
			traffic_analysis_color <- rgb(195, 195, 195);
		} else {
			float speed_ratio <- car_free_speed <= 0.0 ? 0.0 : (mean_observed_speed / car_free_speed);

			if speed_ratio <= 0.2 {
				traffic_analysis_color <- rgb(192, 57, 43);
			} else if speed_ratio <= 0.45 {
				traffic_analysis_color <- rgb(230, 126, 34);
			} else if speed_ratio <= 0.7 {
				traffic_analysis_color <- rgb(241, 196, 15);
			} else {
				traffic_analysis_color <- rgb(39, 174, 96);
			}
		}
	}

	reflex refresh_cumulative_usage_analysis_style {
		if is_blocked {
			cumulative_usage_analysis_color <- rgb(105, 105, 105);
		} else if cumulative_vehicle_entries <= 0 {
			cumulative_usage_analysis_color <- rgb(210, 210, 210);
		} else {
			float usage_ratio <- max_cumulative_road_usage <= 0.0 ? 0.0 : (cumulative_vehicle_entries / max_cumulative_road_usage);

			if usage_ratio <= 0.2 {
				cumulative_usage_analysis_color <- rgb(255, 244, 214);
			} else if usage_ratio <= 0.4 {
				cumulative_usage_analysis_color <- rgb(248, 196, 113);
			} else if usage_ratio <= 0.6 {
				cumulative_usage_analysis_color <- rgb(243, 156, 18);
			} else if usage_ratio <= 0.8 {
				cumulative_usage_analysis_color <- rgb(211, 84, 0);
			} else {
				cumulative_usage_analysis_color <- rgb(169, 50, 38);
			}
		}
	}

			    aspect importance_style {
			        draw polyline(display_points, display_radius) color: road_color border: road_color;
			        if blocked_by_admin {
			        	draw cross(display_width * 2.4, max([3.0, display_width * 0.55])) at: label_location color: rgb(0, 255, 255);
			        	draw cross(display_width * 1.9, max([1.5, display_width * 0.22])) at: label_location color: rgb(10, 40, 60);
			        } else if blocked_by_earthquake {
			        	draw cross(display_width * 2.1, max([2.8, display_width * 0.48])) at: label_location color: rgb(210, 210, 210);
			        	draw cross(display_width * 1.6, max([1.2, display_width * 0.18])) at: label_location color: rgb(90, 90, 90);
			        }
			    }

				aspect inspection_style {
					draw polyline(display_points, display_radius) color: inspector_color border: inspector_color;
					if length(start_highlight_points) >= 2 {
						draw polyline(start_highlight_points, max([1.0, display_radius * 0.45])) color: rgb(39, 174, 96) border: false;
					}
				if length(end_highlight_points) >= 2 {
					draw polyline(end_highlight_points, max([1.0, display_radius * 0.45])) color: rgb(231, 76, 60) border: false;
				}
				loop arrow_segment over: direction_arrows {
					draw arrow_segment color: rgb(20, 20, 20) width: arrow_width end_arrow: arrow_size;
				}
				if show_start_marker {
					draw square(endpoint_size * 1.6) at: start_marker_location color: rgb(39, 174, 96) border: rgb(17, 17, 17);
					draw "D" at: start_label_location color: rgb(24, 120, 70) font: font("Helvetica", endpoint_label_size, #bold);
				}
				if show_end_marker {
					draw circle(endpoint_size) at: end_marker_location color: rgb(231, 76, 60) border: rgb(17, 17, 17);
					draw "F" at: end_label_location color: rgb(180, 45, 35) font: font("Helvetica", endpoint_label_size, #bold);
				}
				draw road_length_label at: label_draw_location color: rgb(20, 20, 20) rotate: label_angle font: font("Helvetica", 10, #bold);
			}

			aspect traffic_analysis_style {
				draw polyline(display_points, display_radius) color: traffic_analysis_color border: traffic_analysis_color;
				if current_load > 0 {
					draw (string(current_load) + " | " + string(round(mean_observed_speed / (1.0 #km / #h))) + " km/h") at: label_draw_location color: rgb(25, 25, 25) rotate: label_angle font: font("Helvetica", 9, #bold);
				}
			}

			aspect cumulative_usage_analysis_style {
				draw polyline(display_points, display_radius) color: cumulative_usage_analysis_color border: cumulative_usage_analysis_color;
				if cumulative_vehicle_entries > 0 {
					draw (string(cumulative_vehicle_entries) + " passages") at: label_draw_location color: rgb(30, 30, 30) rotate: label_angle font: font("Helvetica", 9, #bold);
				}
			}
}

species car {
	people owner;
	bool active <- false;
	rgb color <- #red;

	// La voiture suit simplement la position de son proprietaire quand celui-ci conduit.
	reflex sync_with_owner when: owner != nil {
		location <- owner.location;
		active <- owner.transport_mode = "car" and owner.decision_taken and not owner.arrived;
	}

	aspect base {
		if active {
			draw square(12) color: color border: #black;
			draw (string(round(owner.current_speed / (1.0 #km / #h))) + " km/h") color: #black;
		}
	}
}

species exit_point {
	rgb color <- #red;

	aspect base {
		draw circle(12) color: color border: #black;
	}
}

species auto_target_point {
	rgb color <- rgb(52, 152, 219);

	aspect base {
		draw circle(14) color: color border: #black;
		draw "A" at: location color: #white font: font("Helvetica", 11, #bold);
	}
}

species crisis {
	string crisis_name <- "unknown crisis";
	float share_go_home <- 0.45;
	float share_go_work <- 0.20;
	float share_evacuate <- 0.35;

	aspect base {
		draw circle(18) color: #orange border: #black;
	}
}

species fire_event {
	float effect_radius <- 60.0 #m;
	float spread_rate <- 6.0 #m;
	float max_effect_radius <- 250.0 #m;

	reflex propagate_fire when: active_crisis_scenario = "Feu" {
		float previous_radius <- effect_radius;
		effect_radius <- min([max_effect_radius, effect_radius + spread_rate]);

		if effect_radius > previous_radius {
			road_accessibility_needs_refresh <- true;
			crisis_state_version <- crisis_state_version + 1;
		}
	}

	aspect base {
		draw circle(effect_radius) color: rgb(220, 42, 26, 90) border: rgb(200, 20, 20);
		draw "🔥" at: location color: #white size: max([18.0, effect_radius * 0.35]);
	}
}

species earthquake_event {
	aspect base {
		draw "⚠" at: location color: rgb(90, 90, 90) size: 20;
	}
}

species people skills: [moving] {
	building home;
	building work;
	string starting_place <- "home";

	bool has_car <- false;
	string car_state <- "none";

	string preferred_objective <- "undecided";
	string objective <- "undecided";
	string transport_mode <- "none";
	point target_location;
	path planned_path;
	int known_exit_points_version <- -1;
	int known_network_version <- -1;
	int known_crisis_state_version <- -1;
	bool waiting_for_exit_point <- false;

	float planned_distance <- 0.0;
	float planned_duration <- 0.0;
	float current_speed <- 0.0;
	float actual_speed <- 0.0;
	float desired_speed <- 0.0;   // vitesse désirée propre au conducteur (m/s), initialisée à la création
	bool decision_taken <- false;
	bool arrived <- false;
	road last_counted_road;

	rgb color <- #yellow;

	bool has_accessible_route_to(point destination) {
		if destination = nil {
			return false;
		}

		if (location distance_to destination) <= arrival_distance {
			return true;
		}

		path candidate_path <- path_between(road_graph, location, destination);
		return candidate_path != nil and not empty(candidate_path.edges);
	}

	// Distance de reference sur le graphe routier pondere par la longueur des routes.
	float compute_graph_distance_to(point destination) {
		if destination = nil {
			return 1.0e12;
		}

		path candidate_path <- path_between(road_graph, location, destination);
		if candidate_path != nil and not empty(candidate_path.edges) {
			return max([1.0, sum(candidate_path.edges collect (road_graph weight_of each))]);
		}
		if (location distance_to destination) <= arrival_distance {
			return max([1.0, location distance_to destination]);
		}
		return 1.0e12;
	}

	// Choisit la sortie d'evacuation minimisant la distance de plus court chemin.
	point find_closest_exit_location {
		if empty(exit_point) {
			return nil;
		}

		point closest_exit_location <- nil;
		float best_distance <- 1.0e12;

		loop candidate_exit over: exit_point {
			float candidate_distance <- compute_graph_distance_to(candidate_exit.location);
			if candidate_distance < best_distance {
				best_distance <- candidate_distance;
				closest_exit_location <- candidate_exit.location;
			}
		}

		return closest_exit_location;
	}

	point find_farthest_exit_from(point danger_location) {
		if danger_location = nil or empty(exit_point) {
			return nil;
		}

		point safest_exit_location <- nil;
		float best_safety_distance <- -1.0;

		loop candidate_exit over: exit_point {
			if has_accessible_route_to(candidate_exit.location) {
				float candidate_safety_distance <- candidate_exit.location distance_to danger_location;
				if candidate_safety_distance > best_safety_distance {
					best_safety_distance <- candidate_safety_distance;
					safest_exit_location <- candidate_exit.location;
				}
			}
		}

		return safest_exit_location;
	}

	point find_best_fire_target(point danger_location) {
		// Tant qu'aucune sortie admin n'existe, on utilise le point automatique.
		if not empty(exit_point) {
			return find_closest_exit_location();
		}

		point safest_target_location <- nil;
		float best_safety_distance <- -1.0;

		loop candidate_auto_target over: auto_target_point {
			if has_accessible_route_to(candidate_auto_target.location) {
				float candidate_safety_distance <- candidate_auto_target.location distance_to danger_location;
				if candidate_safety_distance > best_safety_distance {
					best_safety_distance <- candidate_safety_distance;
					safest_target_location <- candidate_auto_target.location;
				}
			}
		}

		return safest_target_location;
	}

	// On separe la preference initiale de l'objectif effectivement suivi :
	// un agent qui voulait evacuer peut etre reroute temporairement si aucune sortie n'existe encore.
	reflex choose_preferred_objective when: preferred_objective = "undecided" {
		float choice <- rnd(1.0);

		if choice <= active_crisis.share_go_home {
			preferred_objective <- "go_home";
		} else if choice <= active_crisis.share_go_home + active_crisis.share_go_work {
			preferred_objective <- "go_work";
		} else {
			preferred_objective <- "evacuate";
		}
	}

	reflex choose_target when: preferred_objective != "undecided" and
		(not decision_taken or
		(preferred_objective = "evacuate" and known_exit_points_version != exit_points_version and (not arrived or waiting_for_exit_point)) or
		known_network_version != network_version or
		known_crisis_state_version != crisis_state_version) {
		point home_target <- any_location_in(home);
		point work_target <- any_location_in(work);
		point exit_target <- nil;
		fire_event current_fire <- nil;

		if active_crisis_scenario = "Feu" and not empty(fire_event) {
			current_fire <- first(fire_event);
			known_exit_points_version <- exit_points_version;
			exit_target <- find_best_fire_target(current_fire.location);

			if exit_target = nil {
				waiting_for_exit_point <- true;
				objective <- "await_safe_exit";
				target_location <- nil;
				arrived <- false;
			} else {
				if arrived {
					arrived <- false;
				}
				waiting_for_exit_point <- false;
				objective <- "flee_fire";
				target_location <- exit_target;
			}
		} else if preferred_objective = "go_home" {
			objective <- "go_home";
			target_location <- home_target;
			waiting_for_exit_point <- false;
		} else if preferred_objective = "go_work" {
			objective <- "go_work";
			target_location <- work_target;
			waiting_for_exit_point <- false;
		} else {
			known_exit_points_version <- exit_points_version;
			exit_target <- find_closest_exit_location();

			if exit_target = nil {
				// Fallback temporaire : on bascule vers la destination la plus proche
				// jusqu'a ce qu'au moins un exit point soit defini.
				waiting_for_exit_point <- true;
				float home_distance <- compute_graph_distance_to(home_target);
				float work_distance <- compute_graph_distance_to(work_target);

				if home_distance <= work_distance {
					objective <- "go_home";
					target_location <- home_target;
				} else {
					objective <- "go_work";
					target_location <- work_target;
				}
			} else {
				if waiting_for_exit_point and arrived {
					arrived <- false;
				}
				waiting_for_exit_point <- false;
				objective <- "evacuate";
				target_location <- exit_target;
			}
		}

		bool car_available_now <- has_car and
			(car_state = "with_me" or
			(car_state = "home" and starting_place = "home") or
			(car_state = "work" and starting_place = "work"));

		planned_path <- nil;
		planned_distance <- compute_graph_distance_to(target_location);
		if has_accessible_route_to(target_location) {
			planned_path <- path_between(road_graph, location, target_location);
		}

		float estimated_walk_duration <- planned_distance / walking_speed;
		float estimated_car_duration <- planned_distance / car_free_speed;

		if target_location = nil {
			transport_mode <- "none";
			planned_duration <- 0.0;
			current_speed <- 0.0;
			actual_speed <- 0.0;
		} else if car_available_now and estimated_car_duration < estimated_walk_duration {
			transport_mode <- "car";
			car_state <- "with_me";
			planned_duration <- estimated_car_duration;
			current_speed <- car_free_speed;
			actual_speed <- 0.0;
		} else {
			transport_mode <- "walk";
			planned_duration <- estimated_walk_duration;
			current_speed <- walking_speed;
			actual_speed <- 0.0;
		}

		decision_taken <- true;
		known_network_version <- network_version;
		known_crisis_state_version <- crisis_state_version;

		if target_location != nil and objective != "await_safe_exit" and planned_distance <= arrival_distance {
			arrived <- true;
			location <- target_location;
		}
	}

	reflex move_to_target when: decision_taken and not arrived {
		if target_location = nil {
			current_speed <- 0.0;
			actual_speed <- 0.0;
		} else if not has_accessible_route_to(target_location) {
			planned_path <- nil;
			current_speed <- 0.0;
			actual_speed <- 0.0;
			} else {
			point previous_location <- location;

			if transport_mode = "car" {
				float remaining_distance <- location distance_to target_location;
				list<people> candidate_cars <- people where (
					each != self and
					each.transport_mode = "car" and
					each.decision_taken and
					not each.arrived and
					(each.location distance_to location) <= car_detection_radius and
					(each.location distance_to target_location) < remaining_distance
				);

				// Vitesse cible = minimum entre la vitesse désirée du conducteur et la limite de la route courante
				road current_road <- road closest_to(location);
				float v0 <- desired_speed;
				if current_road != nil {
					v0 <- min([desired_speed, current_road.road_speed_limit]);
				}

				// Modèle IDM : calcul de l'accélération à ce pas de temps
				float a_idm;
				if empty(candidate_cars) {
					// Route libre : accélération douce vers v0
					float ratio;
					if v0 > 0.0 {
						ratio <- current_speed / v0;
					} else {
						ratio <- 1.0;
					}
					a_idm <- idm_max_acceleration * (1.0 - ratio ^ 4);
				} else {
					// Suivi de véhicule IDM
					people leader <- first(candidate_cars sort_by (each.location distance_to target_location));
					float gap <- max([0.1, (location distance_to leader.location) - car_length]);
					float delta_v <- current_speed - leader.current_speed;
					float s_star <- min_car_gap + max([0.0,
						current_speed * idm_time_headway +
						current_speed * delta_v / (2.0 * sqrt(idm_max_acceleration * idm_comfort_deceleration))
					]);
					float ratio;
					if v0 > 0.0 {
						ratio <- current_speed / v0;
					} else {
						ratio <- 1.0;
					}
					a_idm <- idm_max_acceleration * (1.0 - ratio ^ 4 - (s_star / gap) ^ 2);
				}

				current_speed <- max([0.0, min([v0, current_speed + a_idm * step])]);
			} else {
				current_speed <- walking_speed;
			}

			planned_path <- path_between(road_graph, location, target_location);
			do goto target: target_location on: road_graph speed: current_speed;
			actual_speed <- (previous_location distance_to location) / step;

			if (location distance_to target_location) <= arrival_distance {
				arrived <- true;
				location <- target_location;
				actual_speed <- (previous_location distance_to location) / step;
				if transport_mode = "car" {
					if objective = "go_home" {
						car_state <- "home";
					} else if objective = "go_work" {
						car_state <- "work";
					}
				}
			}
		}
	}

	reflex update_color {
		if arrived {
			color <- #green;
		} else if objective = "await_safe_exit" {
			color <- rgb(255, 170, 0);
		} else if transport_mode = "car" {
			color <- #red;
		} else if transport_mode = "walk" {
			color <- #yellow;
		} else {
			color <- #white;
		}
	}

	aspect base {
		if transport_mode != "car" or arrived or not decision_taken {
			draw circle(7) color: color border: #black;
		}
	}
}

experiment crisis_response type: gui {
	parameter "Buildings shapefile" var: shape_file_buildings category: "GIS";
	parameter "Roads shapefile" var: shape_file_roads category: "GIS";
	parameter "Number of people" var: nb_people category: "Population" min: 10 max: 500;
	parameter "Share of people with a car" var: share_people_with_car category: "Population" min: 0.0 max: 1.0;
	parameter "Share of cars already with their owner" var: share_cars_with_person category: "Population" min: 0.0 max: 1.0;
	parameter "Walking speed" var: walking_speed category: "Mobility" min: 1.0 #km/#h max: 7.0 #km/#h;
	parameter "Free car speed" var: car_free_speed category: "Mobility" min: 10.0 #km/#h max: 60.0 #km/#h;
	parameter "Car length" var: car_length category: "Mobility" min: 0.5 #m max: 10.0 #m;
	parameter "Minimum car gap" var: min_car_gap category: "Mobility" min: 0.5 #m max: 5.0 #m;
	parameter "Desired car gap" var: desired_car_gap category: "Mobility" min: 1.0 #m max: 10.0 #m;
	parameter "Leader detection radius" var: car_detection_radius category: "Mobility" min: 5.0 #m max: 100.0 #m;
	parameter "Crisis scenario" var: selected_crisis_scenario category: "Crisis" among: ["Base", "Feu", "Tremblement de terre"];
	parameter "Enable click-to-add exit points" var: add_exit_points_on_click category: "Evacuation";
	parameter "Enable click-to-remove nearest exit point" var: remove_exit_points_on_click category: "Evacuation";
	parameter "Enable click-to-block a road" var: add_road_block_on_click category: "Road management";
	parameter "Enable click-to-unblock an admin road" var: remove_road_block_on_click category: "Road management";
	parameter "Road selection radius (m)" var: admin_road_selection_radius category: "Road management" min: 5.0 #m max: 100.0 #m;
	parameter "Initial fire radius (m)" var: fire_initial_radius category: "Fire" min: 20.0 #m max: 200.0 #m;
	parameter "Fire spread per cycle (m)" var: fire_spread_rate category: "Fire" min: 0.0 #m max: 40.0 #m;
	parameter "Maximum fire radius (m)" var: fire_max_radius category: "Fire" min: 30.0 #m max: 500.0 #m;
	parameter "Probability of destroying a road" var: earthquake_damage_probability category: "Earthquake" min: 0.0 max: 0.3;
	parameter "Earthquake trigger cycle" var: earthquake_trigger_cycle category: "Earthquake" min: 1 max: 200;
	parameter "Use road importance width" var: use_road_importance_width category: "Visualization" <- true;

	// Un clic sert soit a gerer les exits, soit a barrer/debarrer une route admin.
	action handle_exit_point_edition_click {
		if add_exit_points_on_click and not remove_exit_points_on_click {
			ask simulation {
				do add_exit_point_at(#user_location);
			}
		} else if remove_exit_points_on_click and not add_exit_points_on_click and not empty(exit_point) {
			ask simulation {
				do remove_closest_exit_point_to(#user_location);
			}
		} else if add_road_block_on_click and not remove_road_block_on_click {
			ask simulation {
				do block_closest_road_by_admin_at(#user_location);
			}
		} else if remove_road_block_on_click and not add_road_block_on_click {
			ask simulation {
				do unblock_closest_admin_road_at(#user_location);
			}
		}
	}

	user_command "Clear all exit points" {
		ask simulation {
			do clear_exit_points;
		}
	}

	user_command "Clear all admin road blocks" {
		ask simulation {
			do clear_admin_road_blocks;
		}
	}

	output {
			display crisis_map type: 2d {
				species building aspect: base;
				species road aspect: importance_style;
				species fire_event aspect: base;
				species earthquake_event aspect: base;
				species exit_point aspect: base;
				species auto_target_point aspect: base;
				species people aspect: base;
				species car aspect: base;
				event #mouse_down action: handle_exit_point_edition_click;
		}

			monitor "Crisis scenario" value: active_crisis_scenario;
			monitor "Number of exit points" value: length(exit_point);
			monitor "Automatic target points" value: length(auto_target_point);
			monitor "Admin-blocked roads" value: length(road where each.blocked_by_admin);
		monitor "Roads destroyed by earthquake" value: length(road where each.blocked_by_earthquake);
		monitor "Current fire radius (m)" value: length(fire_event) > 0 ? first(fire_event).effect_radius : 0.0;
		monitor "People moving by car" value: length(people where (each.transport_mode = "car" and not each.arrived));
		monitor "People moving on foot" value: length(people where (each.transport_mode = "walk" and not each.arrived));
		monitor "People arrived" value: length(people where each.arrived);

		display "Analyse trafic - carte" type: 2d {
			species building aspect: base;
			species road aspect: traffic_analysis_style;
			species fire_event aspect: base;
			species earthquake_event aspect: base;
			species exit_point aspect: base;
			species auto_target_point aspect: base;
		}

		display "Analyse trafic - routes empruntees" type: 2d {
			species building aspect: base;
			species road aspect: cumulative_usage_analysis_style;
			species fire_event aspect: base;
			species earthquake_event aspect: base;
			species exit_point aspect: base;
			species auto_target_point aspect: base;
		}

		display "Analyse trafic - graphes" type: 2d {
			chart "Vitesse moyenne des voitures" type: xy position: {0.0, 0.0} size: {1.0, 0.33} x_label: "Temps (s)" y_label: "Vitesse (km/h)" {
				data "Vitesse moyenne" value: [elapsed_simulation_seconds, average_moving_car_speed / (1.0 #km / #h)] color: rgb(52, 152, 219) style: spline;
			}

			chart "Evolution du nombre de voitures en circulation" type: xy position: {0.0, 0.34} size: {1.0, 0.33} x_label: "Temps (s)" y_label: "Nombre de voitures" {
				data "Voitures qui roulent" value: [elapsed_simulation_seconds, moving_car_count] color: rgb(231, 76, 60) style: step;
			}

			chart "Route la plus empruntee" type: xy position: {0.0, 0.68} size: {1.0, 0.32} x_label: "Temps (s)" y_label: "Passages cumules" {
				data "Max sur une route" value: [elapsed_simulation_seconds, max_cumulative_road_usage] color: rgb(211, 84, 0) style: spline;
			}
		}

		display "Analyse trafic - usages" type: 2d {
			chart "Part des voitures par type de route" type: pie position: {0.0, 0.0} size: {1.0, 0.48} style: ring x_label: "Type de route" y_label: "Part" {
				datalist legend: road_type_labels value: road_type_usage_rates color: [rgb(166, 34, 46), rgb(212, 92, 38), rgb(232, 148, 42), rgb(236, 190, 68), rgb(74, 135, 176), rgb(125, 125, 125), rgb(95, 95, 95)];
			}

			chart "Usage cumule par type de route" type: histogram position: {0.0, 0.52} size: {1.0, 0.48} x_label: "Type de route" y_label: "Nombre cumule de passages" {
				datalist legend: road_type_labels value: cumulative_road_type_usage_counts color: [rgb(166, 34, 46), rgb(212, 92, 38), rgb(232, 148, 42), rgb(236, 190, 68), rgb(74, 135, 176), rgb(125, 125, 125), rgb(95, 95, 95)];
			}
		}

		monitor "Vitesse moyenne actuelle (km/h)" value: average_moving_car_speed / (1.0 #km / #h);
		monitor "Voitures actuellement en mouvement" value: moving_car_count;
		monitor "Type de route dominant" value: dominant_road_type;
		monitor "Charge max observee sur une route" value: max_observed_road_load;
		monitor "Temps ecoule (s)" value: elapsed_simulation_seconds;
		monitor "Route la plus empruntee (passages)" value: max_cumulative_road_usage;
	}
}

experiment road_map_inspector type: gui {
	parameter "Buildings shapefile" var: shape_file_buildings category: "GIS";
	parameter "Roads shapefile" var: shape_file_roads category: "GIS";
	parameter "Visualization only mode" var: visualization_only_mode category: "Visualization" <- true;
	parameter "Use road importance width" var: use_road_importance_width category: "Visualization" <- true;

	output {
		display road_map_inspector type: 2d {
			species building aspect: base;
			species road aspect: inspection_style;
		}

		monitor "Number of roads" value: length(road);
		monitor "Number of buildings" value: length(building);
	}
}
