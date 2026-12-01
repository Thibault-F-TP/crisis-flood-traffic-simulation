model kirk_inondation_2024

// Agents pompiers (SDIS 78 et SDIS 91).
// ~700 interventions SDIS 78 + ~879 interventions SDIS 91 pendant Kirk.
// Responsable : Louis

// =============================================================================
// POMPIERS — SDIS 78 et SDIS 91
// =============================================================================
species firefighter skills: [moving] {
	string sdis               <- "78";
	int    interventions_done <- 0;
	point  target_intervention <- nil;
	int    intervention_cycles   <- 0;
	int    intervention_duration <- 60;

	reflex choose_next_intervention
		when: target_intervention = nil
		   or (location distance_to target_intervention <= 15 and intervention_cycles >= intervention_duration) {
		list<flood_zone> active_zones <- flood_zone where each.is_active;
		if not empty(active_zones) {
			target_intervention <- any_location_in(one_of(active_zones));
		} else {
			if target_intervention = nil { target_intervention <- any_location_in(world); }
		}
		intervention_duration <- 30 + rnd(90);
		intervention_cycles   <- 0;
	}

	reflex move_to_intervention
		when: target_intervention != nil and (location distance_to target_intervention) > 15 {
		do goto target: target_intervention speed: 40.0 #km / #h;
	}

	reflex do_intervention
		when: target_intervention != nil and (location distance_to target_intervention) <= 15 {
		intervention_cycles <- intervention_cycles + 1;
		if intervention_cycles = 1 {
			interventions_done <- interventions_done + 1;
			if sdis = "78" { nb_interventions_sdis78 <- nb_interventions_sdis78 + 1; }
			else            { nb_interventions_sdis91 <- nb_interventions_sdis91 + 1; }
		}
	}

	aspect base {
		rgb col <- sdis = "78" ? rgb(220, 50, 50) : rgb(50, 100, 220);
		draw square(28) color: col border: #white;
		draw sdis at: location color: #white font: font("Helvetica", 6, #bold);
	}
}
