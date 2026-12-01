"""
Génère mnt-wgs84-chevreuse.shp à partir du GeoTIFF IGN RGE ALTI 1m.

Le TIF (Lambert 93, 4km×3km) ne couvre pas toute l'emprise du réseau routier.
Ce script étend la grille jusqu'à l'emprise complète en extrapolant les altitudes
depuis le bord est du TIF pour combler le vide visuel.

Usage :
    .venv/bin/python3 map-generator/generate_mnt.py
"""

import numpy as np
import rasterio
from rasterio.transform import rowcol
from pyproj import Transformer
import shapefile  # pyshp

TIF_PATH   = "crisis-traffic/includes/chevreuse/mnt/MNT_Chevreuse_1m.tif"
OUT_PATH   = "crisis-traffic/includes/chevreuse/mnt_wgs84/mnt-wgs84-chevreuse"

# Résolution de la grille de sortie en degrés WGS84.
# ~0.00030° ≈ 22m en longitude, ~0.00027° ≈ 30m en latitude à lat 48.7°
CELL_LON = 0.00030
CELL_LAT = 0.00027

# Emprise cible WGS84 — couvre routes + bâtiments avec marge
LON_MIN, LON_MAX = 2.010, 2.120
LAT_MIN, LAT_MAX = 48.682, 48.725


def main():
    proj_to_lamb93 = Transformer.from_crs("EPSG:4326", "EPSG:2154", always_xy=True)

    with rasterio.open(TIF_PATH) as ds:
        data = ds.read(1).astype(float)
        nodata = ds.nodata if ds.nodata is not None else -9999.0
        data[data == nodata] = np.nan
        tif_transform = ds.transform
        tif_rows, tif_cols = data.shape
        tif_bounds = ds.bounds

    # Grille de centres de cellules en WGS84
    lons = np.arange(LON_MIN + CELL_LON / 2, LON_MAX, CELL_LON)
    lats = np.arange(LAT_MIN + CELL_LAT / 2, LAT_MAX, CELL_LAT)

    n_lon, n_lat = len(lons), len(lats)
    print(f"Grille : {n_lon} × {n_lat} = {n_lon * n_lat} cellules")

    writer = shapefile.Writer(OUT_PATH, shapeType=shapefile.POLYGON)
    writer.field("altitude", "N", 10, 2)

    cells_written = 0
    for lat in lats:
        for lon in lons:
            # Convertir le centre en Lambert 93 pour échantillonner le TIF
            x_l93, y_l93 = proj_to_lamb93.transform(lon, lat)

            # Obtenir la colonne/ligne dans le TIF
            col_f = (x_l93 - tif_bounds.left) / (tif_bounds.right - tif_bounds.left) * tif_cols
            row_f = (tif_bounds.top - y_l93) / (tif_bounds.top - tif_bounds.bottom) * tif_rows

            # Clamp : si en dehors du TIF, on utilise le pixel du bord le plus proche
            col_i = int(np.clip(np.round(col_f), 0, tif_cols - 1))
            row_i = int(np.clip(np.round(row_f), 0, tif_rows - 1))

            alt = data[row_i, col_i]
            if np.isnan(alt):
                # Chercher la valeur valide la plus proche sur la même ligne
                row_vals = data[row_i, :]
                valid = row_vals[~np.isnan(row_vals)]
                alt = float(valid[-1]) if len(valid) > 0 else 100.0

            # Polygone de la cellule en WGS84
            x0 = lon - CELL_LON / 2
            x1 = lon + CELL_LON / 2
            y0 = lat - CELL_LAT / 2
            y1 = lat + CELL_LAT / 2
            ring = [[x0, y0], [x1, y0], [x1, y1], [x0, y1], [x0, y0]]

            writer.poly([ring])
            writer.record(altitude=round(float(alt), 2))
            cells_written += 1

    writer.close()

    # Écrire le PRJ WGS84
    with open(OUT_PATH + ".prj", "w") as f:
        f.write(
            'GEOGCS["GCS_WGS_1984",'
            'DATUM["D_WGS_1984",SPHEROID["WGS_1984",6378137.0,298.257223563]],'
            'PRIMEM["Greenwich",0.0],'
            'UNIT["Degree",0.0174532925199433]]'
        )

    # Écrire le CPG
    with open(OUT_PATH + ".cpg", "w") as f:
        f.write("UTF-8")

    print(f"Terminé : {cells_written} cellules exportées → {OUT_PATH}.shp")
    print(f"Emprise WGS84 : lon {LON_MIN}→{LON_MAX}, lat {LAT_MIN}→{LAT_MAX}")


if __name__ == "__main__":
    main()
