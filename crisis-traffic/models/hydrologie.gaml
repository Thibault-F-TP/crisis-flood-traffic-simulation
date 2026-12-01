model kirk_inondation_2024

// Grille MNT et dynamique de l'eau : ruissellement, remontée de nappe,
// propagation gravitaire, exutoire et infiltration/décrue.
// Responsable : Gravier

// =============================================================================
// TERRAIN MNT — relief de Saint-Rémy-lès-Chevreuse (IGN RGE ALTI 1m)
// Chargé depuis mnt_file (GeoTIFF, 400×300 cellules à 10 m, Lambert-93).
// Palette : bleu-vert (fond de vallée ~70 m) → vert (pentes) → brun (plateaux ~170 m).
// =============================================================================
grid mnt_cell file: mnt_file neighbors: 8 {

	float altitude    <- grid_value;   // altitude réelle (m), issue du raster
	float water_depth <- 0.0;          // hauteur d'eau au-dessus du sol (m)
	float water_level -> { altitude + water_depth };  // surface libre, pilote l'écoulement

	bool is_border <- false;  // cellule de bord = exutoire potentiel
	bool is_nodata <- false;  // cellule hors emprise TIF (altitude aberrante ≈ 0 m)

	init {
		is_border <- length(neighbors) < 8;
		// Les cellules incomplètes du TIF (coin bas-droit) ont altitude ≈ 0 m,
		// bien en-dessous du fond de vallée réel (~70 m). On les élève à 250 m
		// pour qu'elles n'agissent pas comme puits de gravité.
		is_nodata <- altitude < 10.0;
		if is_nodata { altitude <- 250.0; }
	}

	// -------------------------------------------------------------------------
	// 1. PLUIE / RUISSELLEMENT
	// -------------------------------------------------------------------------
	reflex rainfall when: rain_intensity > 0.0 and not is_nodata {
		float net_mm <- (rain_intensity * coef_ruissellement) * (step / 3600.0);
		water_depth  <- water_depth + net_mm / 1000.0;
	}

	// Vidange de sécurité : si de l'eau atterrit malgré tout sur une cellule nodata, on la supprime.
	reflex nodata_drain when: is_nodata and water_depth > 0.0 {
		water_depth <- 0.0;
	}

	// -------------------------------------------------------------------------
	// 1bis. REMONTÉE DE NAPPE PHRÉATIQUE
	// Résurgence dans le fond de vallée proportionnelle à la pluie cumulée.
	// -------------------------------------------------------------------------
	reflex nappe_seepage when: not decrue_amorcee and altitude < (valley_floor_alt + nappe_band) {
		float ramp         <- min(1.0, current_precipitation / total_precipitation_target);
		float depth_factor <- 1.0 - (altitude - valley_floor_alt) / nappe_band;
		float seep_mm_h    <- nappe_rate_peak * ramp * depth_factor;
		water_depth <- water_depth + (seep_mm_h / 1000.0) * (step / 3600.0);
	}

	// -------------------------------------------------------------------------
	// 2. PROPAGATION GRAVITAIRE — automate cellulaire conservatif
	// L'eau s'écoule vers les voisins de surface libre plus basse.
	// -------------------------------------------------------------------------
	reflex water_propagation when: water_depth > 0.001 {
		float my_level <- water_level;
		list<mnt_cell> lowers <- neighbors where (each.water_level < my_level);
		if not empty(lowers) {
			float total_head <- sum(lowers collect (my_level - each.water_level));
			float transfer   <- min(water_depth, total_head) * flow_damping;
			loop nb over: lowers {
				nb.water_depth <- nb.water_depth + transfer * ((my_level - nb.water_level) / total_head);
			}
			water_depth <- water_depth - transfer;
		}
	}

	// -------------------------------------------------------------------------
	// 3. EXUTOIRE — l'eau de bord quitte la carte (Yvette ressort à l'est)
	// -------------------------------------------------------------------------
	reflex outflow when: is_border and water_depth > 0.0 {
		water_depth <- max(0.0, water_depth - water_depth * boundary_drain_rate);
	}

	// -------------------------------------------------------------------------
	// 4. INFILTRATION RÉSIDUELLE + DÉCRUE
	// -------------------------------------------------------------------------
	reflex infiltration when: water_depth > 0.0 {
		float loss_mm_h <- infiltration_rate_mm_h + (decrue_amorcee ? decrue_rate : 0.0);
		water_depth <- max(0.0, water_depth - (loss_mm_h / 1000.0) * (step / 3600.0));
	}

	// Lame d'eau — bleu, opacité croissante avec la profondeur (seuil 2 cm).
	aspect water_aspect {
		if water_depth > 0.02 {
			int alpha <- min(250, 110 + int(water_depth * 160.0));
			draw shape color: rgb(10, 90, 255, alpha);
		}
	}

	// Relief en niveaux de gris (vue optionnelle dans carte_inspecteur).
	// Bornes calculées dynamiquement depuis mnt_alt_min / mnt_alt_max (global init).
	aspect relief_aspect {
		if not is_nodata {
			float range <- max(1.0, mnt_alt_max - mnt_alt_min);
			int g <- min(255, max(0, int(255 * (altitude - mnt_alt_min) / range)));
			draw shape color: rgb(g, g, g);
		}
	}
}
