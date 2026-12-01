model kirk_inondation_2024

// Fonctions utilitaires et actions globales.
// Inclut la gestion du graphe routier et tous les événements Kirk (activer_*).

global {

	// -------------------------------------------------------------------------
	// FONCTIONS HYDROLOGIE
	// -------------------------------------------------------------------------

	// Hydrogramme triangulaire : montée linéaire jusqu'au pic puis récession.
	float hydrograph(float dt, float t_peak, float t_end, float q_peak) {
		if dt < 0.0    { return 0.0; }
		if dt < t_peak { return q_baseflow + (q_peak - q_baseflow) * (dt / t_peak); }
		if dt < t_end  { return q_baseflow + (q_peak - q_baseflow) * (1.0 - (dt - t_peak) / (t_end - t_peak)); }
		return q_baseflow;
	}

	// Conversion débit (m³/s) → hauteur d'eau ajoutée par pas de temps (m).
	float discharge_to_depth(float q_m3s) { return q_m3s * step / cell_area_m2; }

	// -------------------------------------------------------------------------
	// UTILITAIRES ROUTIERS
	// -------------------------------------------------------------------------

	road find_closest_road_to(point p) {
		if p = nil or empty(road) { return nil; }
		return first(road sort_by (each.shape distance_to p));
	}

	float border_distance_for(point p) {
		float dx1 <- abs(p.x - min(shape.points collect each.x));
		float dx2 <- abs(max(shape.points collect each.x) - p.x);
		float dy1 <- abs(p.y - min(shape.points collect each.y));
		float dy2 <- abs(max(shape.points collect each.y) - p.y);
		return min([dx1, dx2, dy1, dy2]);
	}

	float road_importance_score(road r) {
		if r = nil { return 0.0; }
		switch r.highway {
			match "motorway"    { return 7.0; }
			match "trunk"       { return 6.0; }
			match "primary"     { return 5.0; }
			match "secondary"   { return 4.0; }
			match "tertiary"    { return 3.0; }
			match "residential" { return 2.0; }
			default             { return 1.0; }
		}
	}

	// -------------------------------------------------------------------------
	// GESTION DU GRAPHE ROUTIER
	// -------------------------------------------------------------------------

	action rebuild_road_graph {
		list<road> open_roads <- road where (not each.is_blocked);
		road_weights   <- open_roads as_map (each :: each.road_length);
		road_graph     <- as_edge_graph(open_roads) with_weights road_weights;
		// Graphe panique : petites routes pénalisées (×4) → agents stressés préfèrent les grands axes.
		map<road, float> pw <- open_roads as_map (each ::
			each.road_length * (
				each.highway = "motorway" or each.highway = "trunk"
				or each.highway = "primary" or each.highway = "secondary"
				or each.highway = "tertiary"
				? 1.0 : float(panic_road_weight_factor)));
		road_graph_panic <- as_edge_graph(open_roads) with_weights pw;

		// Graphe Optimise : pondéré par le temps de trajet (distance / vitesse_limite).
		// Favorise naturellement les grands axes (plus rapides) sans bloquer l'accès aux petites routes.
		map<road, float> ow <- open_roads as_map (each ::
			each.road_length / (each.road_speed_limit / (1.0 #km / #h)));
		road_graph_optimise <- as_edge_graph(open_roads) with_weights ow;

		// Graphe corridors : uniquement primary (D906).
		// Mis à nil quand toutes les sections sont inondées.
		list<road> open_corridors <- open_roads where (each.highway = "primary");
		road_graph_corridors <- empty(open_corridors) ? nil
			: as_edge_graph(open_corridors) with_weights (open_corridors as_map (each :: each.road_length));

		network_version  <- network_version + 1;
	}

	// Une route est coupée si une cellule MNT qu'elle traverse dépasse le seuil d'eau.
	action refresh_road_accessibility {
		ask road {
			list<mnt_cell> under <- mnt_cell overlapping self.shape;
			blocked_by_flood <- not empty(under where (each.water_depth > flood_road_threshold));
			is_blocked <- blocked_by_admin or blocked_by_flood;
		}
		do rebuild_road_graph;
		crisis_state_version <- crisis_state_version + 1;
	}

	action block_road_at(point p) {
		road r <- find_closest_road_to(p);
		if r != nil and (r.shape distance_to p) <= admin_road_selection_radius {
			ask r { blocked_by_admin <- true; }
			do refresh_road_accessibility;
		}
	}

	action unblock_road_at(point p) {
		list<road> blocked <- road where each.blocked_by_admin;
		if not empty(blocked) {
			road r <- first(blocked sort_by (each.shape distance_to p));
			if r != nil and (r.shape distance_to p) <= admin_road_selection_radius {
				ask r { blocked_by_admin <- false; }
				do refresh_road_accessibility;
			}
		}
	}

	action add_exit_point_at(point p) {
		if p != nil {
			create exit_point { location <- p; }
			exit_points_version <- exit_points_version + 1;
		}
	}

	action remove_exit_point_near(point p) {
		if p != nil and not empty(exit_point) {
			ask first(exit_point sort_by (each.location distance_to p)) { do die; }
			exit_points_version <- exit_points_version + 1;
		}
	}

	// Distance entre un point et le cours d'eau le plus proche (0 si aucun cours d'eau).
	float distance_to_nearest_waterway(point p) {
		if p = nil or empty(waterway) { return 0.0; }
		waterway w <- waterway closest_to p;
		return w = nil ? 0.0 : (w.shape distance_to p);
	}

	// Score d'importance d'une route (grand axe = score élevé = sortie plus accessible).
	float exit_road_score(road r) {
		switch r.highway {
			match "motorway"    { return 7.0; }
			match "trunk"       { return 6.0; }
			match "primary"     { return 5.0; }
			match "secondary"   { return 4.0; }
			match "tertiary"    { return 3.0; }
			match "residential" { return 2.0; }
			default             { return 1.0; }
		}
	}

	// Crée automatiquement une sortie d'évacuation par secteur angulaire.
	// Les sorties sont placées sur les GRANDS AXES en bordure de carte (motorway/trunk/primary/secondary
	// en priorité) → accessibles rapidement, pas de congestion sur les petites routes de plateau.
	// Utilisée par les scénarios Naturel et Optimise.
	action create_sector_exits {
		if empty(road) { return; }

		// Routes proches du bord (priorité aux grands axes ; fallback progressif si vide).
		list<string> priorities <- ["motorway","trunk","primary","secondary","tertiary","residential","unclassified"];
		list<road> border_roads <- [];
		int i <- 0;
		loop while: empty(border_roads) and i < length(priorities) {
			border_roads <- road where (
				border_distance_for(each.location) <= exit_border_band
				and each.highway = priorities[i]
			);
			i <- i + 1;
		}
		if empty(border_roads) { border_roads <- list(road); }

		point c <- world.location;
		loop k from: 0 to: nb_evac_sectors - 1 {
			float a0 <- k       * 360.0 / nb_evac_sectors;
			float a1 <- (k + 1) * 360.0 / nb_evac_sectors;
			list<road> in_sector <- border_roads where (
				(c towards each.location) >= a0 and (c towards each.location) < a1
			);
			if empty(in_sector) { in_sector <- border_roads; }
			// Dans le secteur, préférer le grand axe le plus sec (grand axe + éloigné de l'eau).
			road r <- in_sector with_max_of (exit_road_score(each) * 10.0 + distance_to_nearest_waterway(each.location));
			if r != nil { create exit_point { location <- r.location; } }
		}
		exit_points_version <- exit_points_version + 1;
	}

	// -------------------------------------------------------------------------
	// ACTIVATION DES ÉVÉNEMENTS KIRK
	// -------------------------------------------------------------------------

	action activer_montabe {
		if not montabe_en_crue { montabe_t0 <- sim_hours_elapsed; }
		montabe_en_crue      <- true;
		alerte_orange_active <- true;
		alert_level          <- "orange";
		consigne_active <- "Vigilance ORANGE — Le Montabé déborde. Évitez les abords des cours d'eau.";
		if flood_level_active < 1 {
			flood_level_active <- 1;
			ask flood_zone where (each.flood_lvl <= 1) { is_active <- true; }
			do refresh_road_accessibility;
		}
	}

	action activer_rhodon {
		if not rhodon_en_crue { rhodon_t0 <- sim_hours_elapsed; }
		rhodon_en_crue <- true;
		consigne_active <- "Vigilance ORANGE — Le Rhodon monte rapidement et dépasse le débit de l'Yvette. Évitez le centre-ville. Surveillez la montée des eaux.";
		if flood_level_active < 2 {
			flood_level_active <- 2;
			ask flood_zone where (each.flood_lvl <= 2) { is_active <- true; }
			do refresh_road_accessibility;
		}
	}

	action activer_yvette {
		if not yvette_en_crue { yvette_t0 <- sim_hours_elapsed; }
		yvette_en_crue            <- true;
		routes_fond_vallee_closed <- true;
		consigne_active <- "Vigilance ORANGE — L'Yvette entre en crue. Routes du fond de vallée fermées. N'empruntez pas les axes du centre-ville. Évitez tout déplacement non indispensable.";
		ask road where each.is_valley_road { blocked_by_admin <- true; }
		do refresh_road_accessibility;
	}

	action activer_pic_de_crue {
		pic_de_crue_atteint <- true;
		alert_level         <- "rouge";
		power_outage_active <- true;   // coupures d'électricité → vulnérables cherchent aide voisin
		consigne_active <- "ALERTE ROUGE — Ne traversez pas les zones inondées. Montez à l'étage. Limitez vos déplacements. Appelez le 18 uniquement en danger vital.";
		if flood_level_active < 3 {
			flood_level_active <- 3;
			ask flood_zone { is_active <- flood_lvl <= 3; }
			do refresh_road_accessibility;
		}
		if not pcs_active { do activer_pcs; }
	}

	action activer_fermeture_ecoles {
		schools_closed  <- true;
		consigne_active <- "Écoles fermées — N'envoyez pas vos enfants à l'école. Transports scolaires suspendus. Gymnase et centre de loisirs fermés.";
	}

	action activer_suspension_rer {
		rer_b_suspended <- true;
		consigne_active <- "RER B suspendu — Section Saint-Rémy-lès-Chevreuse / Versailles-Vélizy interrompue (7h–9h). Des bus de substitution sont mis en place.";
	}

	action activer_confinement_vertical {
		confinement_vertical_on <- true;
		consigne_active <- "Consigne pompiers — Montez à l'étage. Ne descendez pas. Attendez les secours. N'appelez le 18 qu'en danger vital.";
		ask people where (each.is_vulnerable and not each.confined_vertical) {
			confined_vertical <- true;
		}
	}

	action activer_pcs {
		pcs_active      <- true;
		consigne_active <- "PLAN COMMUNAL DE SAUVEGARDE activé — Toutes les ressources de la commune sont mobilisées. Suivez les consignes des secours. Ne bloquez pas les lignes d'urgence.";
	}

	action activer_evacuation_maison_retraite {
		evacuation_maison_retraite_on <- true;
		consigne_active <- "ÉVACUATION — Maison de retraite : résidents en confinement vertical aux étages (nuit du 9 au 10). Pompiers SDIS 78 en intervention.";
		list<people> residents <- people where (each.is_vulnerable and each.home != nil and each.home.type_bat = "retirement_home");
		if not empty(residents) {
			ask residents { confined_vertical <- true; }
			nb_residents_evacues <- length(residents);
		} else {
			// Fallback : prendre ~20 agents vulnérables si pas de retirement_home typé
			list<people> fallback <- people where each.is_vulnerable;
			int target_n <- min([20, length(fallback)]);
			ask fallback[0::target_n] { confined_vertical <- true; }
			nb_residents_evacues <- target_n;
		}
	}

	action activer_pompiers {
		pompiers_actifs <- true;
		consigne_active <- "POMPIERS déployés — SDIS 78 (~700 interventions) et SDIS 91 (~879 interventions) en cours de déploiement sur Saint-Rémy-lès-Chevreuse.";
		create firefighter number: 5 { sdis <- "78"; location <- any_location_in(world); }
		create firefighter number: 6 { sdis <- "91"; location <- any_location_in(world); }
	}

	action activer_decrue {
		decrue_amorcee  <- true;
		alert_level     <- "jaune";
		consigne_active <- "Vigilance JAUNE — Amorce de décrue. Évitez les routes du fond de vallée. Restez prudents.";
		if flood_level_active > 1 {
			flood_level_active <- 1;
			ask flood_zone { is_active <- flood_lvl <= 1; }
			do refresh_road_accessibility;
		}
	}
}
