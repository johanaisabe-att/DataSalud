/* ============================================================================
   DataSalud Perú - Conciliación y medición en SQL Server frente a MongoDB
   Solo lectura (SELECT). No modifica ningún objeto del DW.
   Base: DW_DataSaludPeru (esquemas dw, etl). Ejecutar en SSMS con F5.
   Finalidad: (1) comprobar que SQL Server y MongoDB contienen los mismos conteos;
              (2) medir el tiempo de las mismas preguntas con SET STATISTICS TIME.
   Valores esperados de MongoDB: datos/esperados_mongodb.csv (cálculo en Python, no ejecución).
   ============================================================================ */
USE DW_DataSaludPeru;
SET NOCOUNT ON;
SET STATISTICS TIME ON;
SET STATISTICS IO ON;

-- S1. Total de muestras. Debe coincidir con el número de documentos de MongoDB (esperado 6371 si el DW cargó todos los registros válidos).
SELECT COUNT(*) AS Muestras FROM dw.FactMuestraGenomica;

-- S2. Registros por variante OMS (equivale a la agregación A1). Esperado: LAMBDA 3601, GAMMA 1520, DELTA 702, OTRO 348, MU 174, ALPHA 16, IOTA 8, ZETA 1, EPSILON 1.
SELECT l.VARIANTE_OMS, COUNT(*) AS Registros
FROM dw.FactMuestraGenomica f
JOIN dw.DimLinaje l ON l.SK_LINAJE = f.SK_LINAJE
GROUP BY l.VARIANTE_OMS
ORDER BY Registros DESC;

-- S3. Serie mensual por variante (equivale a la agregación A2). Esperado: 60 pares periodo-variante; GAMMA domina en 2021-08.
SELECT t.PERIODO, l.VARIANTE_OMS, COUNT(*) AS Registros
FROM dw.FactMuestraGenomica f
JOIN dw.DimTiempo t ON t.SK_TIEMPO = f.SK_TIEMPO_MUESTRA
JOIN dw.DimLinaje l ON l.SK_LINAJE = f.SK_LINAJE
GROUP BY t.PERIODO, l.VARIANTE_OMS
ORDER BY t.PERIODO, Registros DESC;

-- S4. La Libertad (atributo de negocio de la DIRESA). Esperado: 305 muestras (en MongoDB: departamento LA LIBERTAD = 305).
SELECT COUNT(*) AS Muestras_La_Libertad
FROM dw.FactMuestraGenomica f
JOIN dw.DimGeografia g ON g.SK_GEOGRAFIA = f.SK_GEOGRAFIA
WHERE g.ES_LA_LIBERTAD = 1;

-- S5. Lo que MongoDB NO hace y SQL Server sí: tasa de registros genómicos por 100 000 habitantes en 2021
--     (une el hecho genómico con la población INEI). Es una tasa de registros, no incidencia.
--     Esperado: 305 registros, población 2 048 492 y 14,89 registros por 100 000 habitantes.
SELECT g.DEPARTAMENTO,
       COUNT(*) AS Registros_2021,
       p.Poblacion,
       CAST(COUNT(*) * 100000.0 / p.Poblacion AS DECIMAL(10,2)) AS Registros_x_100mil
FROM dw.FactMuestraGenomica f
JOIN dw.DimTiempo t    ON t.SK_TIEMPO = f.SK_TIEMPO_MUESTRA AND t.ANIO = 2021
JOIN dw.DimGeografia g ON g.SK_GEOGRAFIA = f.SK_GEOGRAFIA
CROSS APPLY (SELECT SUM(fp.POBLACION_PROYECTADA) AS Poblacion
             FROM dw.FactPoblacion fp
             JOIN dw.DimGeografia gp ON gp.SK_GEOGRAFIA = fp.SK_GEOGRAFIA
             WHERE fp.ANIO = 2021 AND gp.DEPARTAMENTO = g.DEPARTAMENTO) p
WHERE g.ES_LA_LIBERTAD = 1
GROUP BY g.DEPARTAMENTO, p.Poblacion;
SET STATISTICS TIME OFF;
SET STATISTICS IO OFF;
