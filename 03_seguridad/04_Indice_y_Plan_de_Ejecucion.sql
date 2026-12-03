/* ============================================================================
   DataSalud Peru - Consulta critica, plan de ejecucion e indice (antes / despues)
   Base: DataSaludPeru. Tabla: dbo.Genoma2021_Validado (6 371 filas; es un HEAP: no tiene indices).

   CONSULTA CRITICA (KPI de la DIRESA La Libertad): muestras secuenciadas por linaje en un periodo.
   Se ejecuta en cada actualizacion del tablero y filtra por departamento y rango de fechas.

   Como ejecutarlo en SSMS: activar "Incluir plan de ejecucion real" (Ctrl+M) y ejecutar todo.
   Medicion automatizada y repetida (30 ejecuciones por fase, resultados en 03_seguridad\resultados):
       powershell -ExecutionPolicy Bypass -File 03_seguridad\04_Medir_Indice.ps1
   ============================================================================ */
USE DataSaludPeru;
GO
/* ---------- FASE ANTES: sin indice (Table Scan sobre el heap) ---------- */
DROP INDEX IF EXISTS IX_Genoma2021_Validado_Depto_Fecha ON dbo.Genoma2021_Validado;
GO
SET STATISTICS IO, TIME ON;
SELECT RESULTADO, COUNT(*) AS Muestras
FROM dbo.Genoma2021_Validado
WHERE DEPARTAMENTO_PACIENTE = N'LA LIBERTAD'
  AND FECHA_MUESTRA BETWEEN N'20210101' AND N'20210630'
GROUP BY RESULTADO
ORDER BY Muestras DESC;
SET STATISTICS IO, TIME OFF;
GO
/* ---------- INDICE ----------
   Clave (DEPARTAMENTO_PACIENTE, FECHA_MUESTRA): igualdad primero y rango despues, de modo que el
   motor busca (Index Seek) solo el tramo de La Libertad del periodo.
   INCLUDE (RESULTADO): la consulta queda cubierta y no necesita volver al heap (sin RID Lookup).
   FECHA_MUESTRA es texto AAAAMMDD: el orden lexicografico coincide con el cronologico. */
CREATE NONCLUSTERED INDEX IX_Genoma2021_Validado_Depto_Fecha
    ON dbo.Genoma2021_Validado (DEPARTAMENTO_PACIENTE, FECHA_MUESTRA)
    INCLUDE (RESULTADO);
GO
/* ---------- FASE DESPUES: con indice (Index Seek) ---------- */
SET STATISTICS IO, TIME ON;
SELECT RESULTADO, COUNT(*) AS Muestras
FROM dbo.Genoma2021_Validado
WHERE DEPARTAMENTO_PACIENTE = N'LA LIBERTAD'
  AND FECHA_MUESTRA BETWEEN N'20210101' AND N'20210630'
GROUP BY RESULTADO
ORDER BY Muestras DESC;
SET STATISTICS IO, TIME OFF;
GO
/* ---------- Uso del indice segun el motor ---------- */
SELECT i.name AS Indice, s.user_seeks, s.user_scans, s.last_user_seek
FROM sys.indexes i
LEFT JOIN sys.dm_db_index_usage_stats s ON s.object_id = i.object_id AND s.index_id = i.index_id AND s.database_id = DB_ID()
WHERE i.object_id = OBJECT_ID('dbo.Genoma2021_Validado') AND i.name IS NOT NULL;
GO
