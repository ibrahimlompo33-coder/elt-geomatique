-- ELT Geomatique - Etape LOAD : chargement BRUT (landing) sans transformation.
-- Les sources sont lues telles quelles (ST_Read/GDAL) dans le schema raw,
-- avec batch_id + horodatage de chargement. Toute la transformation se fera
-- ensuite en SQL (02_transform_publish.sql) : c'est le principe ELT.

INSTALL spatial;
LOAD spatial;

CREATE SCHEMA IF NOT EXISTS raw;

CREATE OR REPLACE TABLE raw.limites_administratives AS
SELECT *, '{{BATCH_ID}}'::VARCHAR AS _batch_id, now() AS _loaded_at
FROM ST_Read('{{LIMITES}}', layer='limites_administratives');

CREATE OR REPLACE TABLE raw.communes_dakar AS
SELECT *, '{{BATCH_ID}}'::VARCHAR AS _batch_id, now() AS _loaded_at
FROM ST_Read('{{COMMUNES}}', layer='communes_dakar');

CREATE OR REPLACE TABLE raw.routes_dakar AS
SELECT *, '{{BATCH_ID}}'::VARCHAR AS _batch_id, now() AS _loaded_at
FROM ST_Read('{{ROUTES}}', layer='routes_dakar');

CREATE OR REPLACE TABLE raw.hotels_dakar AS
SELECT *, '{{BATCH_ID}}'::VARCHAR AS _batch_id, now() AS _loaded_at
FROM ST_Read('{{HOTELS}}', layer='hotels_dakar');
