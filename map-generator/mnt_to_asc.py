#!/usr/bin/env python3
"""
Rééchantillonnage du MNT IGN pour GAMA (Gravier — modélisation de l'inondation).

Entrée  : includes/chevreuse/mnt/MNT_Chevreuse_1m.tif
          GeoTIFF float32, 4000 x 3000 px, résolution 1 m, CRS Lambert-93 (EPSG:2154),
          emprise Lambert-93 X 627999.5..631999.5 / Y 6844000.5..6847000.5
          (vallée de l'Yvette à Saint-Rémy-lès-Chevreuse : 71 m fond de vallée → 171 m plateaux).

Sortie  : includes/chevreuse/mnt/mnt_chevreuse_20m.asc  (ESRI ASCII grid, 200 x 150, 20 m)
          + .prj Lambert-93 (lu par GAMA pour reprojeter le grid sur la carte OSM).

Pourquoi rééchantillonner : le MNT 1 m fait 12 M de pixels → 12 M de cellules de grid
dans GAMA, impossible en pratique. 20 m → 200 x 150 = 30 000 cellules : fluide, et la
vallée (≈ 2 km) reste bien décrite. On garde le Lambert-93 ; GAMA reprojette
automatiquement bâtiments/routes (Web Mercator / WGS84) et le MNT dans un CRS commun.

Dépendance : Pillow (PIL) uniquement.  Usage : python3 map-generator/mnt_to_asc.py
"""
import os
from PIL import Image

Image.MAX_IMAGE_PIXELS = None

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
SRC  = os.path.join(ROOT, "crisis-traffic", "includes", "chevreuse", "mnt", "MNT_Chevreuse_1m.tif")
DST  = os.path.join(ROOT, "crisis-traffic", "includes", "chevreuse", "mnt", "mnt_chevreuse_20m.asc")

# Résolution cible
NCOLS, NROWS = 200, 150
CELL = 20.0
# Géoréférencement Lambert-93 (depuis le tiepoint du GeoTIFF source)
XLL = 627999.5                 # X coin gauche
YTOP = 6847000.5               # Y coin haut
YLL = YTOP - NROWS * CELL      # Y coin bas (yllcorner attendu par le format ASC)

LAMBERT93_WKT = (
    'PROJCS["RGF93_Lambert_93",GEOGCS["GCS_RGF93",DATUM["D_RGF_1993",'
    'SPHEROID["GRS_1980",6378137.0,298.257222101]],PRIMEM["Greenwich",0.0],'
    'UNIT["Degree",0.0174532925199433]],PROJECTION["Lambert_Conformal_Conic"],'
    'PARAMETER["False_Easting",700000.0],PARAMETER["False_Northing",6600000.0],'
    'PARAMETER["Central_Meridian",3.0],PARAMETER["Standard_Parallel_1",44.0],'
    'PARAMETER["Standard_Parallel_2",49.0],PARAMETER["Latitude_Of_Origin",46.5],'
    'UNIT["Meter",1.0]]'
)


def main():
    im = Image.open(SRC)                       # mode 'F' (float32)
    small = im.resize((NCOLS, NROWS), Image.BILINEAR)
    px = list(small.getdata())                 # row-major, ligne 0 = nord (haut)
    with open(DST, "w") as f:
        f.write(f"ncols {NCOLS}\n")
        f.write(f"nrows {NROWS}\n")
        f.write(f"xllcorner {XLL}\n")
        f.write(f"yllcorner {YLL}\n")
        f.write(f"cellsize {CELL}\n")
        f.write("NODATA_value -99999\n")
        for r in range(NROWS):
            row = px[r * NCOLS:(r + 1) * NCOLS]
            f.write(" ".join("%.2f" % v for v in row) + "\n")
    with open(os.path.splitext(DST)[0] + ".prj", "w") as f:
        f.write(LAMBERT93_WKT)
    print("MNT rééchantillonné :", DST)
    print("Altitude min/max : %.2f / %.2f m" % (min(px), max(px)))


if __name__ == "__main__":
    main()
