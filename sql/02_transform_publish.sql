-- ELT Geomatique - Etapes TRANSFORM + PUBLISH (SQL dans l'entrepot).
-- Sources deja en EPSG:4326 : pas de reprojection de conformite necessaire ;
-- on reprojette en 3857 uniquement pour calculer des longueurs en metres.

CREATE SCHEMA IF NOT EXISTS staging;
CREATE SCHEMA IF NOT EXISTS marts;

-- ---------- STAGING : nettoyage type, textes, geometries valides ----------
CREATE OR REPLACE TABLE staging.admin_boundaries AS
SELECT CAST(osm_id AS BIGINT) AS osm_id,
       NULLIF(TRIM(name), '') AS name,
       NULLIF(TRIM(admin_level), '') AS admin_level,
       CASE WHEN ST_IsValid(geom) THEN geom ELSE ST_Buffer(geom, 0) END AS geom_wgs84,
       _batch_id
FROM raw.limites_administratives
WHERE geom IS NOT NULL;

CREATE OR REPLACE TABLE staging.communes AS
SELECT CAST(osm_id AS BIGINT) AS osm_id,
       NULLIF(TRIM(name), '') AS name,
       CASE WHEN ST_IsValid(geom) THEN geom ELSE ST_Buffer(geom, 0) END AS geom_wgs84,
       _batch_id
FROM raw.communes_dakar
WHERE geom IS NOT NULL;

CREATE OR REPLACE TABLE staging.roads AS
SELECT CAST(osm_id AS BIGINT) AS osm_id,
       NULLIF(TRIM(name), '') AS name,
       COALESCE(NULLIF(TRIM(highway), ''), 'unknown') AS road_class,
       NULLIF(TRIM(ref), '') AS ref,
       CASE WHEN ST_IsValid(geom) THEN geom ELSE ST_Buffer(geom, 0) END AS geom_wgs84,
       ST_Length(ST_Transform(geom, 'EPSG:4326', 'EPSG:3857')) AS length_m,
       _batch_id
FROM raw.routes_dakar
WHERE geom IS NOT NULL;

CREATE OR REPLACE TABLE staging.hotels AS
SELECT ogr_fid,
       NULLIF(TRIM(DESCRIPTIF), '') AS nom,
       NULLIF(TRIM(REG), '') AS region,
       NULLIF(TRIM(DEPT), '') AS departement,
       NULLIF(TRIM(CAV), '') AS cav,
       NULLIF(TRIM(CCRCA), '') AS ccrca,
       TRY_CAST(LONGITUDE AS DOUBLE) AS lon_declared,
       TRY_CAST(LATITUDE AS DOUBLE) AS lat_declared,
       geom AS geom_wgs84,
       ST_IsValid(geom) AS geom_is_valid,
       CASE WHEN TRY_CAST(LONGITUDE AS DOUBLE) IS NOT NULL
             AND TRY_CAST(LATITUDE AS DOUBLE) IS NOT NULL
            THEN ST_Distance(ST_Transform(geom, 'EPSG:4326', 'EPSG:3857'),
                             ST_Transform(ST_Point(TRY_CAST(LONGITUDE AS DOUBLE),
                                                   TRY_CAST(LATITUDE AS DOUBLE)), 'EPSG:4326', 'EPSG:3857'))
       END AS coord_ecart_m,
       _batch_id
FROM raw.hotels_dakar
WHERE geom IS NOT NULL;

-- ---------- ENRICHISSEMENT SPATIAL : hotels rattaches a leur commune ----------
CREATE OR REPLACE TABLE staging.hotels_enrichis AS
SELECT h.*, c.name AS commune_nom, c.osm_id AS commune_osm_id
FROM staging.hotels h
LEFT JOIN LATERAL (
    SELECT name, osm_id FROM staging.communes c
    WHERE ST_Within(h.geom_wgs84, c.geom_wgs84)
    LIMIT 1
) c ON true;

-- ---------- MARTS PUBLIES ----------
CREATE OR REPLACE TABLE marts.mart_limites_administratives AS
SELECT * FROM staging.admin_boundaries ORDER BY admin_level, name;

CREATE OR REPLACE TABLE marts.mart_routes_longueur_par_classe AS
SELECT road_class,
       COUNT(*) AS nb_segments,
       ROUND(SUM(length_m) / 1000.0, 2) AS longueur_km
FROM staging.roads
GROUP BY road_class
ORDER BY longueur_km DESC;

CREATE OR REPLACE TABLE marts.mart_hotels_par_commune AS
SELECT COALESCE(commune_nom, 'hors commune') AS commune,
       COUNT(*) AS nb_hotels
FROM staging.hotels_enrichis
GROUP BY COALESCE(commune_nom, 'hors commune')
ORDER BY nb_hotels DESC;

CREATE OR REPLACE TABLE marts.mart_hotels_spatiaux AS
SELECT nom, region, departement, commune_nom,
       lon_declared, lat_declared, coord_ecart_m, geom_wgs84 AS geom
FROM staging.hotels_enrichis;

-- ---------- CONTROLE QUALITE ----------
CREATE OR REPLACE TABLE marts.dq_report AS
SELECT 'admin_boundaries' AS source, COUNT(*) AS total,
       SUM(CASE WHEN geom_wgs84 IS NULL THEN 1 ELSE 0 END) AS null_geom,
       SUM(CASE WHEN NOT ST_IsValid(geom_wgs84) THEN 1 ELSE 0 END) AS invalid_geom,
       'geometries invalides restantes' AS note
FROM staging.admin_boundaries
UNION ALL
SELECT 'communes', COUNT(*),
       SUM(CASE WHEN geom_wgs84 IS NULL THEN 1 ELSE 0 END),
       SUM(CASE WHEN NOT ST_IsValid(geom_wgs84) THEN 1 ELSE 0 END),
       'geometries invalides restantes'
FROM staging.communes
UNION ALL
SELECT 'roads', COUNT(*),
       SUM(CASE WHEN geom_wgs84 IS NULL THEN 1 ELSE 0 END),
       SUM(CASE WHEN NOT ST_IsValid(geom_wgs84) THEN 1 ELSE 0 END),
       'geometries invalides restantes'
FROM staging.roads
UNION ALL
SELECT 'hotels_coord_ecart_gt_100m', COUNT(*),
       SUM(CASE WHEN geom_wgs84 IS NULL THEN 1 ELSE 0 END),
       SUM(CASE WHEN coord_ecart_m > 100 THEN 1 ELSE 0 END),
       'ecart entre geom et LONGITUDE/LATITUDE declarees > 100 m'
FROM staging.hotels;
