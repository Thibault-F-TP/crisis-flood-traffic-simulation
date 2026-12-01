model kirk_inondation_2024

// Espèces liées à la carte : bâtiments, routes, zones inondables, cours d'eau, terrain.
// Responsable : Tibo (shapefiles dans includes/chevreuse/)

// =============================================================================
// BÂTIMENTS
// =============================================================================
species building {
	string type_bat <- "other";

	aspect base {
		rgb col;
		if      type_bat = "home"            { col <- rgb(200, 190, 170); }
		else if type_bat = "work"            { col <- rgb(140, 160, 200); }
		else if type_bat = "school"          { col <- rgb(255, 220, 80);  }
		else if type_bat = "retirement_home" { col <- rgb(200, 120, 200); }
		else                                 { col <- rgb(180, 180, 180); }
		draw shape color: col border: rgb(120, 120, 120);
	}
}

// =============================================================================
// ROUTES
// =============================================================================
species road {
	float  road_length      <- 1.0;
	string highway          <- "unclassified";
	string oneway_value     <- "no";
	string full_id          <- "";
	float  road_speed_limit <- 50.0 #km / #h;

	bool blocked_by_admin <- false;
	bool blocked_by_flood <- false;
	bool is_blocked       <- false;
	bool is_valley_road   <- false;  // Tibo marquera les routes du fond de vallée

	int   current_load <- 0;
	float mean_speed   <- 0.0;

	float display_width        <- 4.0;
	rgb   road_color           <- rgb(120, 120, 120);
	list<point> display_points <- [];
	point label_location       <- {0.0, 0.0};

	init {
		int n <- max([4, int(round(road_length / 15.0))]);
		list<float> fracs <- [];
		loop i from: 0 to: n { fracs <- fracs + [float(i) / float(n)]; }
		display_points <- shape points_along fracs;
		if length(display_points) >= 2 {
			if oneway_value = "-1" { display_points <- reverse(display_points); }
		}
		label_location <- length(display_points) > 1 ? display_points[int(length(display_points) / 2)] : location;
		do update_style;
	}

	action update_style {
		if is_blocked {
			road_color    <- blocked_by_flood ? rgb(30, 100, 200) : rgb(100, 50, 10);
			display_width <- max([6.0, display_width]);
		} else {
			switch highway {
				match "motorway"    { road_color <- rgb(166, 34, 46);   display_width <- 16.0; road_speed_limit <- 90.0 #km/#h; }
				match "trunk"       { road_color <- rgb(212, 92, 38);   display_width <- 13.0; road_speed_limit <- 70.0 #km/#h; }
				match "primary"     { road_color <- rgb(232, 148, 42);  display_width <- 11.0; road_speed_limit <- 50.0 #km/#h; }
				match "secondary"   { road_color <- rgb(236, 190, 68);  display_width <- 9.0;  road_speed_limit <- 50.0 #km/#h; }
				match "tertiary"    { road_color <- rgb(173, 176, 74);  display_width <- 7.0;  road_speed_limit <- 50.0 #km/#h; }
				match "residential" { road_color <- rgb(125, 125, 125); display_width <- 5.0;  road_speed_limit <- 30.0 #km/#h; }
				default             { road_color <- rgb(95, 95, 95);    display_width <- 3.0;  road_speed_limit <- 30.0 #km/#h; }
			}
		}
	}

	reflex refresh_style { do update_style; }

	aspect importance_style {
		draw polyline(display_points, display_width / 2.0) color: road_color border: road_color;
		if blocked_by_admin {
			draw cross(display_width * 2.4, display_width * 0.55) at: label_location color: rgb(0, 255, 255);
		}
	}

	aspect traffic_style {
		rgb c;
		if is_blocked                               { c <- road_color; }
		else if current_load = 0                   { c <- rgb(200, 200, 200); }
		else if mean_speed <= 0.2 * car_free_speed { c <- rgb(192, 57, 43); }
		else if mean_speed <= 0.5 * car_free_speed { c <- rgb(230, 126, 34); }
		else                                        { c <- rgb(39, 174, 96); }
		draw polyline(display_points, display_width / 2.0) color: c border: c;
	}
}

// =============================================================================
// ZONES D'INONDATION (chargées depuis shapefile Louis/Gravier)
// =============================================================================
species flood_zone {
	int  flood_lvl <- 1;
	bool is_active <- false;

	aspect base {
		if is_active {
			rgb col;
			if      flood_lvl = 3 { col <- rgb(30,  80,  200, 130); }
			else if flood_lvl = 2 { col <- rgb(70,  130, 220, 100); }
			else                  { col <- rgb(140, 190, 240, 70);  }
			draw shape color: col border: rgb(30, 80, 200, 180);
		}
	}
}

// =============================================================================
// COURS D'EAU — Yvette, Rhodon, Montabé (OSM via osmnx)
// =============================================================================
species waterway {
	string waterway_type <- "stream";
	string wname         <- "";

	aspect base {
		rgb   col <- waterway_type = "river" ? rgb(30, 100, 200) : rgb(80, 150, 220);
		float w   <- waterway_type = "river" ? 4.5 : 2.0;
		draw shape color: col width: w;
	}
}

// =============================================================================
// TERRAIN — palette de couleur relief (optionnel)
// =============================================================================
species terrain_cell {
	float altitude    <- 0.0;
	rgb terrain_color <- #white;

	action compute_color {
		float ratio <- mnt_alt_max > mnt_alt_min
			? (altitude - mnt_alt_min) / (mnt_alt_max - mnt_alt_min)
			: 0.5;
		ratio <- max([0.0, min([1.0, ratio])]);
		if ratio < 0.4 {
			float t <- ratio / 0.4;
			terrain_color <- blend(rgb(120, 180, 80), rgb(100, 160, 210), t);
		} else {
			float t <- (ratio - 0.4) / 0.6;
			terrain_color <- blend(rgb(195, 165, 100), rgb(120, 180, 80), t);
		}
	}

	aspect base {
		draw shape color: terrain_color border: #transparent;
	}
}
