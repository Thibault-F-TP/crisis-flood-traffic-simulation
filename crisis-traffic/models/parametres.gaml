model kirk_inondation_2024

// Déclarations de toutes les variables globales du modèle.
// N'inclut aucun reflex, action ni bloc init — uniquement des variables.

global {

	// -------------------------------------------------------------------------
	// SHAPEFILES — carte de Saint-Rémy-lès-Chevreuse (Tibo)
	// -------------------------------------------------------------------------
	file shape_file_buildings   <- file("../includes/chevreuse/new_buldings/buildings-chevreuse.shp");
	file shape_file_roads       <- file("../includes/chevreuse/new_roads/roads-chevreuse.shp");
	file shape_file_flood_zones <- file("../includes/chevreuse/flood/flood-zones-chevreuse.shp");
	file shape_file_waterways   <- file("../includes/chevreuse/waterways/waterways-chevreuse.shp");

	// MNT réel — IGN RGE ALTI, carte globale (GeoTIFF 10 m, Lambert-93 EPSG:2154).
	file mnt_file <- grid_file("../includes/chevreuse/new_mntV3/MNT_Chevreuse_Global_V3.tif");

	geometry shape <- envelope(mnt_file);

	// -------------------------------------------------------------------------
	// TEMPS SIMULÉ — démarre le 9 octobre 2024 à 15h00 (modifiable dans le code)
	// -------------------------------------------------------------------------
	float step              <- 60 #s;
	float sim_hours_elapsed <- 0.0;
	string sim_time_label   <- "9 oct. 15h00";

	int start_hour   <- 15;  // heure de départ — modifiable ici dans le code
	int start_minute <- 0;   // minute de départ — modifiable ici dans le code

	// Multiplicateur de vitesse : appliqué au pas de temps de base (1=normal, 5=rapide, 10=très rapide).
	// Augmenter diminue la précision physique (eau, IDM) mais accélère le déroulement.
	int speed_factor <- 1;

	// -------------------------------------------------------------------------
	// MÉTÉO ET SOLS (Tempête Kirk)
	// -------------------------------------------------------------------------
	float total_precipitation_target <- 94.0;   // mm cumulés sur l'épisode
	float rain_peak_h                <- 9.0;    // pic d'intensité (h depuis t=0) — minuit le 10 oct.
	float rain_end_h                 <- 24.0;   // fin de l'épisode pluvieux — 15h le 10 oct.
	float rain_peak_intensity        <- 2.0 * total_precipitation_target / rain_end_h;

	float rain_intensity <- 0.0 update: (sim_hours_elapsed >= rain_end_h)
		? 0.0
		: (sim_hours_elapsed < rain_peak_h
			? rain_peak_intensity * (sim_hours_elapsed / rain_peak_h)
			: rain_peak_intensity * (1.0 - (sim_hours_elapsed - rain_peak_h) / (rain_end_h - rain_peak_h)));

	float current_precipitation <- 0.0 update: current_precipitation + rain_intensity * (step / 3600.0);

	float soil_saturation        <- 0.95;
	float coef_ruissellement     <- 0.85;
	float infiltration_rate_mm_h <- 0.5;

	// -------------------------------------------------------------------------
	// HYDROLOGIE SPATIALE (Gravier) — paramètres de propagation sur le MNT
	// -------------------------------------------------------------------------
	float cell_area_m2        <- 400.0;
	float flow_damping        <- 0.55;   // légèrement augmenté pour mieux répartir l'eau
	float boundary_drain_rate <- 0.55;
	float flood_road_threshold <- 0.30;

	// -------------------------------------------------------------------------
	// HYDROGRAMMES DES 3 RIVIÈRES
	// -------------------------------------------------------------------------
	// Débits de pointe réduits pour être compatibles avec le modèle CA (cellules 400 m²,
	// pas 60 s, flow_damping 0.55) : valeurs originales (8/28/26 m³/s) généraient +3.9 m/pas
	// que la propagation ne pouvait pas évacuer → accumulations de 95 m irréalistes.
	float q_montabe_peak <- 1.5;
	float q_rhodon_peak  <- 4.0;
	float q_yvette_peak  <- 4.0;
	float q_baseflow     <- 1.0;

	float montabe_t0 <- -1.0;
	float rhodon_t0  <- -1.0;
	float yvette_t0  <- -1.0;

	mnt_cell inlet_montabe;
	mnt_cell inlet_rhodon;
	mnt_cell inlet_yvette;

	float decrue_rate <- 2.0;

	// -------------------------------------------------------------------------
	// REMONTÉE DE NAPPE PHRÉATIQUE
	// -------------------------------------------------------------------------
	float nappe_rate_peak  <- 2.5;
	float nappe_band       <- 12.0;
	float valley_floor_alt <- 0.0;

	// -------------------------------------------------------------------------
	// POPULATION
	// -------------------------------------------------------------------------
	int   nb_people              <- 4000;
	float share_people_with_car  <- 0.65;
	float share_cars_with_person <- 0.40;

	float share_parents     <- 0.25;
	float share_vulnerable  <- 0.10;
	float share_risk_takers <- 0.20;

	// Catégories de population (doivent sommer à 1.0)
	float share_workers  <- 0.55;  // travailleurs actifs (au bureau à 15h)
	float share_students <- 0.20;  // enfants / étudiants (à l'école à 15h)
	float share_retired  <- 0.20;  // retraités / personnes âgées (à domicile)
	float share_tourists <- 0.05;  // touristes / visiteurs (en balade)

	// -------------------------------------------------------------------------
	// MOBILITÉ
	// -------------------------------------------------------------------------
	float walking_speed           <- 5.0 #km / #h;
	float car_free_speed          <- 50.0 #km / #h;
	float car_length              <- 1.0 #m;
	float min_car_gap             <- 1.0 #m;
	float car_detection_radius    <- 30.0 #m;
	float arrival_distance        <- 8.0;

	float idm_max_acceleration     <- 1.5;
	float idm_comfort_deceleration <- 2.0;
	float idm_time_headway         <- 1.5;

	// -------------------------------------------------------------------------
	// TRAFIC DE FOND — transit D906 / D938
	// Voitures traversant la ville d'un bout à l'autre sur les deux départementales.
	// Le flux reste à nb_traffic_cars tant que les routes sont praticables ;
	// il baisse dès qu'une section est inondée.
	// -------------------------------------------------------------------------
	bool continuous_traffic_active  <- true;
	int  nb_traffic_cars            <- 50;

	list<point> corridor_border_pts <- [];  // points d'entrée/sortie des corridors sur le bord de carte
	graph road_graph_corridors;             // sous-graphe primary + secondary uniquement
	int   active_traffic_car_count  <- 0;  // voitures de transit actuellement en route

	// -------------------------------------------------------------------------
	// SCÉNARIO
	// -------------------------------------------------------------------------
	string selected_scenario <- "Kirk_Manuel";
	// "Base"        — inondation seule, sans comportements agents
	// "Kirk_Manuel" — boutons d'activation manuels
	// "Kirk_Auto"   — chronologie déclenchée automatiquement
	// "Leslie"      — second épisode du 19 oct.
	// "Naturel"     — évacuation spontanée non-optimale (détour école, sortie la plus proche, congestion)
	// "Optimise"    — évacuation entraînée par secteurs (fuite à l'opposé du fleuve, sorties sur les hauteurs)

	// Hydrologie + chronologie de consignes auto (mêmes que Kirk_Auto) pour Naturel et Optimise,
	// afin que seul le comportement des agents diffère entre les deux stratégies.
	bool scenario_auto_timeline <- selected_scenario = "Kirk_Auto"
		or selected_scenario = "Naturel" or selected_scenario = "Optimise";

	// -------------------------------------------------------------------------
	// SECTEURS D'ÉVACUATION (Naturel / Optimise)
	// -------------------------------------------------------------------------
	int   nb_evac_sectors  <- 6;        // nombre de secteurs angulaires → 1 sortie auto par secteur
	float exit_border_band <- 200.0 #m; // bande en bordure de carte où placer les sorties

	// -------------------------------------------------------------------------
	// ÉTAT DES SERVICES KIRK
	// -------------------------------------------------------------------------
	bool alerte_orange_active       <- false;
	bool montabe_en_crue            <- false;
	bool rhodon_en_crue             <- false;
	bool yvette_en_crue             <- false;
	bool pic_de_crue_atteint        <- false;
	bool parkings_evacues           <- false;
	bool schools_closed             <- false;
	bool rer_b_suspended            <- false;
	bool routes_fond_vallee_closed  <- false;
	bool confinement_vertical_on    <- false;
	bool decrue_amorcee             <- false;

	// Alerte info 16h (Kirk_Manuel) — pluie s'intensifie, inondation imminente
	bool flood_alert_active <- false;

	// Services d'urgence (Louis)
	bool pcs_active                    <- false;
	bool evacuation_maison_retraite_on <- false;
	bool pompiers_actifs               <- false;
	int  nb_interventions_sdis78       <- 0;
	int  nb_interventions_sdis91       <- 0;
	int  nb_residents_evacues          <- 0;

	int flood_level_active <- 0;

	float mnt_alt_min <- 0.0;
	float mnt_alt_max <- 1.0;

	float flood_crossing_attempt_probability <- 0.30;
	int   abandoned_vehicle_count            <- 0;

	// -------------------------------------------------------------------------
	// SÉANCE 3 JULES — variables comportements avancés
	// -------------------------------------------------------------------------
	bool  power_outage_active      <- false;
	graph road_graph_panic;
	int   panic_road_weight_factor <- 4;
	// Graphe Optimise : pondéré par le temps de trajet (distance / vitesse_limite).
	// Favorise les grands axes sans pénaliser les petites routes de façon extrême.
	graph road_graph_optimise;

	// -------------------------------------------------------------------------
	// NIVEAU D'ALERTE ET CONSIGNES
	// -------------------------------------------------------------------------
	string alert_level     <- "normal";
	string consigne_active <- "";

	// -------------------------------------------------------------------------
	// GESTION DES EXITS / GRAPHE
	// -------------------------------------------------------------------------
	bool add_exit_points_on_click    <- false;
	bool remove_exit_points_on_click <- false;
	bool add_road_block_on_click     <- false;
	bool remove_road_block_on_click  <- false;
	float admin_road_selection_radius <- 30.0 #m;

	graph road_graph;
	map<road, float> road_weights;
	int exit_points_version  <- 0;
	int network_version      <- 0;
	int crisis_state_version <- 0;

	// -------------------------------------------------------------------------
	// STATS TRAFIC ET INONDATION
	// -------------------------------------------------------------------------
	float average_moving_car_speed   <- 0.0;
	int   moving_car_count           <- 0;
	float elapsed_simulation_seconds <- 0.0;

	// Trafic de fond — impact de l'inondation sur les grands axes
	float avg_traffic_car_speed <- 0.0;  // vitesse moy. des traffic_car (arrêtées incluses)
	int   blocked_major_roads   <- 0;    // grands axes (primary+) bloqués par inondation

	float max_water_depth    <- 0.0;
	float mean_water_depth   <- 0.0;
	int   flooded_cell_count <- 0;

	// Route cible w227399352 — hauteur d'eau mesurée au fil du temps
	road  road_w227              <- nil;
	float water_depth_road_w227  <- 0.0;

	// KPI d'évacuation (comparaison Naturel vs Optimise)
	int   evacuated_count <- 0;    // agents arrivés à une sortie
	int   stuck_count     <- 0;    // agents en voiture toujours en déplacement / bloqués
	float evac_percent    <- 0.0;  // % de la population évacuée
	float aware_percent   <- 0.0;  // % de la population sortie de vie normale (consciente de la crise)
	float t50             <- -1.0; // heure simulée où 50 % sont évacués (-1 = jamais atteint)
	float t90             <- -1.0; // heure simulée où 90 % sont évacués

	// Mettre à false pour les comparaisons multi-simulations (sinon la 1re fin met l'experiment en pause).
	bool auto_pause_on_end <- true;
}
