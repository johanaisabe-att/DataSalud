/* ============================================================================
   DataSalud Peru - Valores de control de los KPIs del dashboard (DataSalud_Dashboard.pbip)
   Calcula en SQL, sobre DW_DataSaludPeru, lo mismo que las medidas DAX del modelo semantico.
   Uso: al abrir el .pbip y actualizar los datos, cada tarjeta debe mostrar el valor de esta consulta.
   Solo lectura.
   ============================================================================ */
USE DW_DataSaludPeru;
GO
SET NOCOUNT ON;
/* Poblacion proyectada: promedio de la poblacion de los anios con muestras (igual que la medida DAX) */
WITH anios AS (SELECT DISTINCT t.ANIO FROM dw.FactMuestraGenomica f JOIN dw.DimTiempo t ON t.SK_TIEMPO = f.SK_TIEMPO_MUESTRA),
pob AS (SELECT AVG(CAST(x.p AS FLOAT)) AS POBLACION FROM (SELECT p.ANIO, SUM(p.POBLACION_PROYECTADA) AS p FROM dw.FactPoblacion p
        WHERE p.ANIO IN (SELECT ANIO FROM anios) GROUP BY p.ANIO) x)
SELECT KPI = 'Nacional',
       MUESTRAS_SECUENCIADAS = (SELECT SUM(CANTIDAD_MUESTRAS) FROM dw.FactMuestraGenomica),
       POBLACION_PROYECTADA  = CAST((SELECT POBLACION FROM pob) AS BIGINT),
       TASA_X_100MIL         = CAST((SELECT SUM(CANTIDAD_MUESTRAS) FROM dw.FactMuestraGenomica) * 100000.0 / (SELECT POBLACION FROM pob) AS DECIMAL(10,2)),
       LINAJES_DISTINTOS     = (SELECT COUNT(DISTINCT SK_LINAJE) FROM dw.FactMuestraGenomica),
       EDAD_PROMEDIO         = CAST((SELECT AVG(CAST(EDAD AS FLOAT)) FROM dw.FactMuestraGenomica) AS DECIMAL(6,1)),
       PCT_ADULTOS_MAYORES   = CAST(100.0 * (SELECT COUNT(*) FROM dw.FactMuestraGenomica f JOIN dw.DimDemografia d ON d.SK_DEMOGRAFIA = f.SK_DEMOGRAFIA
                                             WHERE d.GRUPO_ETARIO = N'60+ ADULTO MAYOR') / (SELECT COUNT(*) FROM dw.FactMuestraGenomica) AS DECIMAL(6,1)),
       PCT_LA_LIBERTAD       = CAST(100.0 * (SELECT COUNT(*) FROM dw.FactMuestraGenomica f JOIN dw.DimGeografia g ON g.SK_GEOGRAFIA = f.SK_GEOGRAFIA
                                             WHERE g.ES_LA_LIBERTAD = 1) / (SELECT COUNT(*) FROM dw.FactMuestraGenomica) AS DECIMAL(6,2)),
       PCT_GEO_DISTRITO      = CAST(100.0 * (SELECT COUNT(*) FROM dw.FactMuestraGenomica
                                             WHERE METODO_GEO IN ('NOMBRE_EXACTO', 'DISTRITO_EN_DPTO', 'APROXIMADO')) / (SELECT COUNT(*) FROM dw.FactMuestraGenomica) AS DECIMAL(6,2));

/* Slice La Libertad (filtro DEPARTAMENTO = LA LIBERTAD) */
WITH f AS (SELECT f.*, t.ANIO FROM dw.FactMuestraGenomica f JOIN dw.DimGeografia g ON g.SK_GEOGRAFIA = f.SK_GEOGRAFIA
           JOIN dw.DimTiempo t ON t.SK_TIEMPO = f.SK_TIEMPO_MUESTRA WHERE g.DEPARTAMENTO = N'LA LIBERTAD'),
pob AS (SELECT AVG(CAST(x.p AS FLOAT)) AS POBLACION FROM (SELECT p.ANIO, SUM(p.POBLACION_PROYECTADA) AS p FROM dw.FactPoblacion p
        JOIN dw.DimGeografia g ON g.SK_GEOGRAFIA = p.SK_GEOGRAFIA WHERE g.DEPARTAMENTO = N'LA LIBERTAD' AND p.ANIO IN (SELECT DISTINCT ANIO FROM f) GROUP BY p.ANIO) x)
SELECT KPI = 'La Libertad', MUESTRAS_SECUENCIADAS = (SELECT COUNT(*) FROM f), POBLACION_PROYECTADA = CAST((SELECT POBLACION FROM pob) AS BIGINT),
       TASA_X_100MIL = CAST((SELECT COUNT(*) FROM f) * 100000.0 / (SELECT POBLACION FROM pob) AS DECIMAL(10,2));

/* Composicion por variante (% del total) */
SELECT l.VARIANTE_OMS, MUESTRAS = COUNT(*), PCT_DEL_TOTAL = CAST(100.0 * COUNT(*) / SUM(COUNT(*)) OVER () AS DECIMAL(6,2)),
       EDAD_PROMEDIO = CAST(AVG(CAST(f.EDAD AS FLOAT)) AS DECIMAL(6,1))
FROM dw.FactMuestraGenomica f JOIN dw.DimLinaje l ON l.SK_LINAJE = f.SK_LINAJE
GROUP BY l.VARIANTE_OMS ORDER BY MUESTRAS DESC;

/* OLAP: roll-up departamento > provincia de La Libertad (equivale a la matriz con drill-down) */
SELECT g.DEPARTAMENTO, g.PROVINCIA, MUESTRAS = COUNT(*)
FROM dw.FactMuestraGenomica f JOIN dw.DimGeografia g ON g.SK_GEOGRAFIA = f.SK_GEOGRAFIA
WHERE g.DEPARTAMENTO = N'LA LIBERTAD'
GROUP BY ROLLUP (g.DEPARTAMENTO, g.PROVINCIA)
ORDER BY GROUPING(g.PROVINCIA), MUESTRAS DESC;
GO
