# Pipeline ELT en géomatique (Extract → Load → Transform)

Pipeline **ELT** complet et exécutable, sur vos vraies données locales (Sénégal / Dakar) :

```
SOURCES (GeoPackage/GDAL ou FME)            ENTREPÔT                       PUBLICATION
──────────────────────────────    ─────────────────────    ──────────────────────────────
limites_administratives.gpkg  ┐
communes_dakar.gpkg           ├─ EXTRACT+LOAD brut ─►  raw.*  ─►  TRANSFORM SQL  ─►  marts.*
routes_dakar.gpkg             │   (ST_Read, batch_id)   staging.*    (nettoyage, géométrie
hotels_dakar.gpkg             ┘                                      valide, jointure spatiale)
                                                                    │
                                                exports GeoPackage/GeoJSON (+ GeoServer/PostGIS)
```

**ELT vs ETL** : on charge d’abord les données brutes (schéma `raw`, aucune retouche), puis on transforme **dans l’entrepôt** en SQL — traçable, rejouable, auditable (chaque ligne garde son `_batch_id`).

## Sources utilisées (déjà sur votre machine)
Répertoire `../qgis_stage/gpkg_par_couche/` : limites administratives (5 polygones), communes de Dakar (19), routes de Dakar (1 281 segments), hôtels de Dakar (195 points) — tous en EPSG:4326.

## Étapes
1. **LOAD** (`sql/01_load_raw.sql`) : `ST_Read` de chaque GeoPackage dans les tables brutes `raw.*` (+ `_batch_id`, `_loaded_at`).
2. **TRANSFORM** (`sql/02_transform_publish.sql`) :
   - nettoyage : trim des textes, cast types, géométries réparées (`ST_Buffer(geom,0)` si invalide) ;
   - routes : longueur en mètres (reprojection 3857 pour le calcul) ;
   - hôtels : contrôle de cohérence coordonnées déclarées vs géométrie, **jointure spatiale vers la commune** (`ST_Within`) ;
   - marts publiés : limites, longueurs de routes par classe, hôtels par commune, couche hôtels enrichie ;
   - rapport qualité `marts.dq_report` (null/invalid géométries, écarts de coordonnées > 100 m).
3. **PUBLISH** : export des marts en GeoPackage (fallback GeoJSON) dans `outputs/`, prêts pour QGIS ou GeoServer.

## Lancer le pipeline
```powershell
py -3.12 -m venv .venv
.venv\Scripts\pip install duckdb
.venv\Scripts\python scripts\run_elt.py
# résumé : outputs/elt_run_summary.json + journal elt_log dans elt.duckdb
```

## Preset Ouagadougou (données en ligne)

Sources téléchargées dans `data/ouaga_raw/` (gitignorées) :
- **HDX COD** — limites administratives du Burkina Faso : 47 provinces (ADM2), 351 communes (ADM3), GeoJSON officiel humanitaire.
- **HOTOSM / OpenStreetMap** — routes (260 580 segments pays) et bâtiments (1 058 523 emprises) du Burkina Faso en GeoPackage. © contributeurs OpenStreetMap, licence ODbL.

```powershell
.venv\Scripts\python scripts\run_elt.py --preset ouaga
```

Le LOAD brut charge le pays entier, le TRANSFORM filtre l’emprise du grand Ouagadougou (lon −1,72…−1,28, lat 12,22…12,52), répare les géométries, calcule les longueurs/surfaces (reprojection 3857) et rattache chaque bâtiment à sa commune (jointure spatiale `ST_Within` sur centroïde).

Résultat du run de référence (batch `elt_20261211_235518`, 137 s) : **381 591 bâtiments** (dont Ouagadougou-ville : 319 384), **74 177 segments de routes** (résidentielles : 45 666 segments, 9 292 km), 12 communes, 4 provinces, **0 géométrie invalide** restante. Exports : `outputs/batiments_ouaga.gpkg`, `outputs/routes_ouaga.gpkg`, `outputs/communes_ouaga.gpkg` (conversion `ogr2ogr` des GeoJSON intermédiaires, intégrée au script).

## Variante PostGIS (votre PostgreSQL 18 local)
Même logique, dialecte PostgreSQL/PostGIS : `sql/postgis_transform_publish.sql`
(chargement brut par `ogr2ogr -f PostgreSQL`, `ST_MakeValid`, `ST_Length(geography)`, index GIST).
Authentification : définissez un `pgpass.conf` (`%APPDATA%\postgresql\pgpass.conf`) — aucun mot de passe en clair dans le code.

## Rôle de FME dans ce pipeline
FME (headless : `C:\Program Files\FME\fme.exe`) peut remplacer l’étape EXTRACT pour les formats que GDAL ne lit pas/lis mal (CAO, MapInfo, formats spécialisés…) : le workspace FME produit un GeoPackage d’atterrissage dans le même format, puis `01_load_raw.sql` le charge à l’identique. Le reste (Load/Transform SQL) ne change pas.
