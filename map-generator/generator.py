import os
import osmnx as ox
import geopandas as gpd

ox.settings.log_console = True
ox.settings.use_cache = True

def nettoyer_valeur(valeur):
    if isinstance(valeur, list):
        return str(valeur[0])
    return str(valeur)

def generer_routes(ville_nom, dossier_destination):
    print(f"\n--- Traitement des routes pour la commune : {ville_nom} ---")
    try:
        # Remplacement : on utilise graph_from_place pour avoir les frontières exactes
        graph = ox.graph_from_place(ville_nom, network_type='all')
        nodes, edges = ox.graph_to_gdfs(graph)
        
        edges['osm_id'] = edges['osmid'].apply(nettoyer_valeur)
        edges['full_id'] = 'w' + edges['osm_id']
        edges['highway'] = edges['highway'].apply(nettoyer_valeur)
        edges['oneway'] = edges['oneway'].apply(lambda x: 'yes' if x in [True, 'True', 'yes'] else '')
        edges['length'] = edges['length'].astype(float)
        
        colonnes_gama = ['full_id', 'osm_id', 'highway', 'oneway', 'length', 'geometry']
        edges_compatibles = edges[colonnes_gama].copy().reset_index(drop=True)
        
        chemin_export = os.path.join(dossier_destination, "roads-chevreuse.shp")
        edges_compatibles.to_file(chemin_export)
        print(f"Export terminé : {chemin_export}")
        
    except Exception as e:
        print(f"Erreur lors du traitement des routes : {e}")

def generer_batiments(ville_nom, dossier_destination):
    print(f"\n--- Traitement des bâtiments pour la commune : {ville_nom} ---")
    try:
        # Remplacement : on utilise features_from_place
        gdf_osm = ox.features_from_place(ville_nom, tags={'building': True})
        
        if gdf_osm.empty:
            print("Aucun bâtiment trouvé.")
            return

        gdf_poly = gdf_osm[gdf_osm.geometry.type.isin(['Polygon', 'MultiPolygon'])].copy()
        gdf_proj = gdf_poly.to_crs(epsg=3857)
        
        gdf_proj['area'] = gdf_proj.geometry.area
        # Différenciation sommaire entre lieu de travail et habitation
        gdf_proj['type_bat'] = gdf_proj['area'].apply(lambda s: 'work' if s > 350.0 else 'home')
        
        colonnes_gama = ['type_bat', 'area', 'geometry']
        batiments_compatibles = gdf_proj[colonnes_gama].copy().reset_index(drop=True)
        
        chemin_export = os.path.join(dossier_destination, "buildings-chevreuse.shp")
        batiments_compatibles.to_file(chemin_export)
        print(f"Export terminé : {chemin_export}")
        
    except Exception as e:
        print(f"Erreur lors du traitement des bâtiments : {e}")

if __name__ == "__main__":
    # Pour cette simulation, on cible directement Saint-Rémy-lès-Chevreuse
    ville_saisie = "Saint-Rémy-lès-Chevreuse, France"
    
    nom_dossier = "chevreuse_exact"
    dossier_final = os.path.join("map-generator", nom_dossier)
    
    # Création du dossier s'il n'existe pas
    if not os.path.exists(dossier_final):
        os.makedirs(dossier_final)
        
    print(f"\nDossier de destination créé/trouvé : {dossier_final}")
    
    # Exécution des deux traitements
    generer_routes(ville_saisie, dossier_final)
    generer_batiments(ville_saisie, dossier_final)
    
    print("\n--- Processus global terminé ---")