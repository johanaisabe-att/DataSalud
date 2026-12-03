/* ===================================================================
   DataSalud Peru - ETL INCREMENTAL (SSIS): EXTRACCION Y CONTROL
   Ubicacion: 05_dw_Etl\DW\DW\05_ETL_Procedimientos_Incremental.sql
   Ejecutar DESPUES de 04_ETL_Control_Incremental.sql. Idempotente (CREATE OR ALTER).

   REPARTO DE RESPONSABILIDADES (patron ETL de Northwind aplicado a DataSalud)
   ---------------------------------------------------------------------------
   Este script NO carga el Data Warehouse. Solo prepara:
     (E) Las vistas de extraccion que alimentan los origenes OLE DB del paquete SSIS.
         Equivalen a las consultas SELECT que Northwind escribe en cada "OLE DB Source":
         separan los campos del CSV, convierten tipos, estandarizan nombres y codigos
         geograficos y calculan la clave natural. No resuelven claves sustitutas.
     (C) Los procedimientos de control: apertura y cierre de la ejecucion, marca de agua
         por archivo, generacion de la dimension Tiempo y actualizacion auditada de hechos.

   (T) La transformacion dimensional y (L) la carga las hace el paquete Package.dtsx
       dentro de los flujos de datos, con Lookup, Conditional Split, Derived Column,
       Union All, Destino OLE DB y Comando OLE DB. Ningun procedimiento inserta en dw.*

   Requisitos: SQL Server 2017 o superior (OPENJSON, STRING_ESCAPE, CONCAT_WS, STRING_AGG).
   =================================================================== */
USE DW_DataSaludPeru;
GO
SET NOCOUNT ON;
GO

/* ===================================================================
   PARTE 1. FUNCIONES DE APOYO
   =================================================================== */

/* Ejecucion abierta. Permite que las vistas sellen cada fila con su ID_EJECUCION
   sin tener que pasar variables de SSIS a los componentes del flujo de datos. */
CREATE OR ALTER FUNCTION etl.fn_EjecucionActual()
RETURNS INT
AS
BEGIN
    RETURN (SELECT MAX(ID_EJECUCION) FROM etl.LogEjecucion WHERE ESTADO = 'EN_CURSO');
END;
GO

/* Normalizacion de nombres geograficos.
   Mayusculas, sin numeros de sufijo, sin signos de puntuacion, sin espacios repetidos
   y SIN TILDES. Quitar las tildes es indispensable: las busquedas (Lookup) de SSIS en
   memoria comparan byte a byte y no aplican la intercalacion del servidor, de modo que
   'JUNIN' y 'JUNIN con tilde' no coincidirian. Ambos lados del Lookup usan esta funcion. */
CREATE OR ALTER FUNCTION etl.fn_NormGeo2(@s NVARCHAR(300))
RETURNS NVARCHAR(150)
WITH SCHEMABINDING
AS
BEGIN
    DECLARE @t NVARCHAR(300) = LTRIM(RTRIM(ISNULL(@s, N'')));
    DECLARE @p INT = PATINDEX(N'%[0-9]%', @t);
    IF @p > 0 SET @t = LEFT(@t, @p - 1);
    SET @t = REPLACE(REPLACE(REPLACE(@t, N'.', N' '), N'-', N' '), N',', N' ');
    SET @t = REPLACE(REPLACE(REPLACE(@t, N'  ', N' '), N'  ', N' '), N'  ', N' ');
    -- el CAST a VARCHAR con una intercalacion acento-insensible elimina las tildes
    SET @t = CAST(UPPER(LTRIM(RTRIM(@t))) COLLATE SQL_Latin1_General_CP1253_CI_AI AS VARCHAR(150));
    RETURN CAST(@t AS NVARCHAR(150));
END;
GO

/* Grupo etario. Definicion unica, usada por la vista de la dimension Demografia y por la
   vista de hechos, para que la clave de negocio de la dimension no pueda divergir. */
CREATE OR ALTER FUNCTION etl.fn_GrupoEtario(@edad INT)
RETURNS NVARCHAR(30)
WITH SCHEMABINDING
AS
BEGIN
    RETURN CASE WHEN @edad IS NULL THEN N'NO ESPECIFICADO'
                WHEN @edad <= 11 THEN N'00-11 NINEZ'
                WHEN @edad <= 17 THEN N'12-17 ADOLESCENTE'
                WHEN @edad <= 29 THEN N'18-29 JOVEN'
                WHEN @edad <= 59 THEN N'30-59 ADULTO'
                ELSE N'60+ ADULTO MAYOR' END;
END;
GO

/* ===================================================================
   PARTE 2. VISTAS DE EXTRACCION DEL CATALOGO INEI
   =================================================================== */

/* Filas utiles de la hoja del INEI, con el UBIGEO a 6 digitos. */
CREATE OR ALTER VIEW stg.vw_INEI
AS
SELECT U   = CAST(RIGHT(N'000000' + LTRIM(RTRIM(s.UBIGEO)), 6) AS CHAR(6)),
       NOM = etl.fn_NormGeo2(s.NOMBRE),
       s.A2018, s.A2019, s.A2020, s.A2021, s.A2022, s.A2023, s.A2024, s.A2025, s.A2026
FROM stg.PoblacionINEI s
WHERE LTRIM(RTRIM(ISNULL(s.UBIGEO, N''))) <> N''
  AND LTRIM(RTRIM(s.UBIGEO)) NOT LIKE N'%[^0-9]%'
  AND LEN(LTRIM(RTRIM(s.UBIGEO))) <= 6
  AND s.NOMBRE IS NOT NULL;
GO

CREATE OR ALTER VIEW stg.vw_ProvinciaINEI
AS
SELECT U, NOM FROM stg.vw_INEI WHERE U LIKE '____00' AND U NOT LIKE '__0000';
GO

/* Jerarquia departamento - provincia - distrito. Alimenta las tablas materializadas
   stg.DepartamentoINEI y stg.DistritoINEI, que son las que consultan las demas vistas. */
CREATE OR ALTER VIEW stg.vw_DepartamentoINEI_Origen
AS
SELECT COD = CAST(LEFT(U, 2) AS CHAR(2)), NOM = CAST(NOM AS NVARCHAR(150)), U
FROM stg.vw_INEI WHERE U LIKE '__0000' AND U <> '000000';
GO

CREATE OR ALTER VIEW stg.vw_DistritoINEI_Origen
AS
SELECT i.U, DEP = CAST(d.NOM AS NVARCHAR(150)), PRO = CAST(p.NOM AS NVARCHAR(150)),
       DIS = CAST(i.NOM AS NVARCHAR(150)),
       i.A2018, i.A2019, i.A2020, i.A2021, i.A2022, i.A2023, i.A2024, i.A2025, i.A2026
FROM stg.vw_INEI i
JOIN stg.vw_DepartamentoINEI_Origen d ON d.COD = LEFT(i.U, 2)
JOIN stg.vw_ProvinciaINEI          p ON p.U   = LEFT(i.U, 4) + '00'
WHERE i.U NOT LIKE '%00';
GO

/* ORIGEN del flujo DFT_Dim_Geografia. Tipos identicos a los de dw.DimGeografia
   para que el destino OLE DB no necesite conversiones. */
CREATE OR ALTER VIEW stg.vw_GeografiaINEI
AS
SELECT UBIGEO_INEI    = CAST(U AS CHAR(6)),
       NIVEL          = CAST('DISTRITO' AS VARCHAR(12)),
       DEPARTAMENTO   = CAST(DEP AS NVARCHAR(150)),
       PROVINCIA      = CAST(PRO AS NVARCHAR(150)),
       DISTRITO       = CAST(DIS AS NVARCHAR(150)),
       ES_LA_LIBERTAD = CAST(CASE WHEN DEP = N'LA LIBERTAD' THEN 1 ELSE 0 END AS BIT)
FROM stg.DistritoINEI
UNION ALL
SELECT CAST(U AS CHAR(6)), CAST('DEPARTAMENTO' AS VARCHAR(12)),
       CAST(NOM AS NVARCHAR(150)), CAST(N'SIN PROVINCIA' AS NVARCHAR(150)),
       CAST(N'SIN DISTRITO (NIVEL DEPARTAMENTO)' AS NVARCHAR(150)),
       CAST(CASE WHEN NOM = N'LA LIBERTAD' THEN 1 ELSE 0 END AS BIT)
FROM stg.DepartamentoINEI;
GO

/* ORIGEN del flujo DFT_Hechos_Poblacion. Solo distritos: evita el doble conteo. */
CREATE OR ALTER VIEW stg.vw_PoblacionINEI
AS
SELECT UBIGEO_INEI = CAST(d.U AS CHAR(6)),
       ANIO        = CAST(v.ANIO AS SMALLINT),
       POBLACION   = CAST(TRY_CAST(REPLACE(v.TXT, N' ', N'') AS DECIMAL(18,0)) AS BIGINT)
FROM stg.DistritoINEI d
CROSS APPLY (VALUES (2018,d.A2018),(2019,d.A2019),(2020,d.A2020),(2021,d.A2021),(2022,d.A2022),
                    (2023,d.A2023),(2024,d.A2024),(2025,d.A2025),(2026,d.A2026)) v(ANIO, TXT)
WHERE TRY_CAST(REPLACE(v.TXT, N' ', N'') AS DECIMAL(18,0)) IS NOT NULL;
GO

/* ===================================================================
   PARTE 3. VISTAS DE EXTRACCION DEL CSV DE MUESTRAS GENOMICAS
   Reglas T01 a T11 del proceso original, reescritas en forma declarativa.
   =================================================================== */

/* T01: numerar las lineas por archivo y contar separadores (la fila 1 es el encabezado). */
CREATE OR ALTER VIEW stg.vw_LineaNumerada
AS
SELECT ID_LINEA, ARCHIVO, LINEA,
       NRO_FILA = ROW_NUMBER() OVER (PARTITION BY ARCHIVO ORDER BY ID_LINEA),
       N_SEP    = LEN(LINEA) - LEN(REPLACE(LINEA, N'|', N''))
FROM stg.LineaCruda
WHERE LTRIM(RTRIM(ISNULL(LINEA, N''))) <> N'';
GO

/* T02-T03: separar los 15 campos con OPENJSON; vacio y 'NULL' se tratan como nulo. */
CREATE OR ALTER VIEW stg.vw_MuestraCampos
AS
SELECT l.ID_LINEA, l.ARCHIVO, l.NRO_FILA, l.LINEA, l.N_SEP,
       FECHA_CORTE_T   = MAX(CASE WHEN j.k = 0  THEN j.v END),
       UUID            = MAX(CASE WHEN j.k = 1  THEN j.v END),
       FECHA_MUESTRA_T = MAX(CASE WHEN j.k = 2  THEN j.v END),
       EDAD_T          = MAX(CASE WHEN j.k = 3  THEN j.v END),
       SEXO_T          = MAX(CASE WHEN j.k = 4  THEN j.v END),
       INSTITUCION_T   = MAX(CASE WHEN j.k = 5  THEN j.v END),
       UBIGEO_T        = MAX(CASE WHEN j.k = 6  THEN j.v END),
       DEP_T           = MAX(CASE WHEN j.k = 7  THEN j.v END),
       PRO_T           = MAX(CASE WHEN j.k = 8  THEN j.v END),
       DIS_T           = MAX(CASE WHEN j.k = 9  THEN j.v END),
       TIPO_MUESTRA_T  = MAX(CASE WHEN j.k = 13 THEN j.v END),
       RESULTADO_T     = MAX(CASE WHEN j.k = 14 THEN j.v END)
FROM stg.vw_LineaNumerada l
CROSS APPLY (
    SELECT CAST(o.[key] AS INT) AS k,
           CASE WHEN UPPER(LTRIM(RTRIM(o.[value]))) IN (N'', N'NULL') THEN NULL
                ELSE LTRIM(RTRIM(o.[value])) END AS v
    FROM OPENJSON(CONCAT(N'["', REPLACE(STRING_ESCAPE(l.LINEA, 'json'), N'|', N'","'), N'"]')) o
) j
WHERE l.NRO_FILA > 1
GROUP BY l.ID_LINEA, l.ARCHIVO, l.NRO_FILA, l.LINEA, l.N_SEP;
GO

/* T04-T08: conversion de tipos, estandarizacion de textos y normalizacion del linaje Pango. */
CREATE OR ALTER VIEW stg.vw_MuestraTipada
AS
SELECT c.ID_LINEA, c.ARCHIVO, c.NRO_FILA, c.LINEA, c.N_SEP, c.UUID,
       FC = CASE WHEN c.FECHA_CORTE_T   LIKE N'[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]'
                 THEN TRY_CONVERT(DATE, c.FECHA_CORTE_T, 112) END,
       FM = CASE WHEN c.FECHA_MUESTRA_T LIKE N'[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]'
                 THEN TRY_CONVERT(DATE, c.FECHA_MUESTRA_T, 112) END,
       ED       = TRY_CONVERT(INT, c.EDAD_T),
       EDAD_NULA = CASE WHEN c.EDAD_T IS NULL THEN 1 ELSE 0 END,
       SEXO         = ISNULL(UPPER(c.SEXO_T),         N'NO ESPECIFICADO'),
       INSTITUCION  = ISNULL(UPPER(c.INSTITUCION_T),  N'NO ESPECIFICADO'),
       TIPO_MUESTRA = ISNULL(UPPER(c.TIPO_MUESTRA_T), N'NO ESPECIFICADO'),
       -- T09: el UBIGEO del CSV pierde el cero inicial
       UBIGEO6 = CASE WHEN c.UBIGEO_T NOT LIKE N'%[^0-9]%'
                      THEN RIGHT(N'000000' + c.UBIGEO_T, 6) ELSE c.UBIGEO_T END,
       DEP_T = c.DEP_T, PRO_T = c.PRO_T, DIS_T = c.DIS_T,
       -- T08: 'SUBLINAJE C 37' -> 'C.37'
       LINAJE_PANGO = CASE WHEN c.RESULTADO_T IS NULL THEN N'NO ESPECIFICADO'
                           ELSE REPLACE(x.L3, N' ', N'') END
FROM stg.vw_MuestraCampos c
CROSS APPLY (SELECT L1 = UPPER(LTRIM(RTRIM(c.RESULTADO_T)))) a
CROSS APPLY (SELECT L2 = LTRIM(CASE WHEN a.L1 LIKE N'SUBLINAJE %' THEN SUBSTRING(a.L1, 11, 300)
                                    WHEN a.L1 LIKE N'LINAJE %'    THEN SUBSTRING(a.L1, 8, 300)
                                    ELSE a.L1 END)) b
CROSS APPLY (SELECT L3 = CASE WHEN b.L2 LIKE N'[A-Z] [0-9]%'           THEN STUFF(b.L2, 2, 1, N'.')
                              WHEN b.L2 LIKE N'[A-Z][A-Z] [0-9]%'      THEN STUFF(b.L2, 3, 1, N'.')
                              WHEN b.L2 LIKE N'[A-Z][A-Z][A-Z] [0-9]%' THEN STUFF(b.L2, 4, 1, N'.')
                              ELSE b.L2 END) x;
GO

/* T09 (continuacion): estandarizacion de los nombres geograficos y alias conocidos.
   El departamento se repara con el prefijo RENIEC del UBIGEO cuando el nombre no existe
   en el catalogo INEI (caso tipico: Callao, que en el CSV llega con el departamento vacio). */
CREATE OR ALTER VIEW stg.vw_MuestraGeoNombres
AS
SELECT t.*,
       DEP_N = CASE WHEN al.p0 = N'CALLAO' AND de.NOM IS NULL THEN N'CALLAO'
                    WHEN de.NOM IS NOT NULL THEN al.d0
                    ELSE etl.fn_NormGeo2(r.DEPARTAMENTO) END,
       PRO_N = CASE WHEN al.d0 = N'LIMA' AND al.p0 = N'LIMA' THEN N'LIMA METROPOLITANA' ELSE al.p0 END,
       DIS_N = CASE WHEN al.s0 = N'NAZCA' THEN N'NASCA' ELSE al.s0 END,
       SIN_DATOS = CASE WHEN al.d0 = N'SIN DATOS' OR t.UBIGEO6 LIKE N'33%' THEN 1 ELSE 0 END
FROM stg.vw_MuestraTipada t
CROSS APPLY (SELECT d0 = etl.fn_NormGeo2(t.DEP_T), p0 = etl.fn_NormGeo2(t.PRO_T),
                    s0 = etl.fn_NormGeo2(t.DIS_T)) al
LEFT JOIN etl.DepartamentoReniec r ON r.COD2 = LEFT(t.UBIGEO6, 2)
OUTER APPLY (SELECT TOP (1) NOM FROM stg.DepartamentoINEI x
              WHERE x.NOM = al.d0) de;
GO

/* T09 (cierre): UBIGEO INEI del paciente y metodo con que se resolvio.
   Cuatro reglas en cascada; la ultima asigna el miembro desconocido 999999. */
CREATE OR ALTER VIEW stg.vw_MuestraGeo
AS
SELECT g.*,
       U_INEI = CAST(CASE WHEN g.SIN_DATOS = 1 THEN '999999'
                          ELSE COALESCE(e1.U, e2.U, e3.U, e4.U, '999999') END AS CHAR(6)),
       METODO_GEO = CAST(CASE WHEN g.SIN_DATOS = 1 THEN 'DESCONOCIDO'
                              WHEN e1.U IS NOT NULL THEN 'NOMBRE_EXACTO'
                              WHEN e2.U IS NOT NULL THEN 'DISTRITO_EN_DPTO'
                              WHEN e3.U IS NOT NULL THEN 'APROXIMADO'
                              WHEN e4.U IS NOT NULL THEN 'DEPARTAMENTO'
                              ELSE 'DESCONOCIDO' END AS VARCHAR(20))
FROM stg.vw_MuestraGeoNombres g
-- 1) departamento + provincia + distrito exactos
OUTER APPLY (SELECT TOP (1) d.U FROM stg.DistritoINEI d
              WHERE d.DEP = g.DEP_N AND d.PRO = g.PRO_N AND d.DIS = g.DIS_N ORDER BY d.U) e1
-- 2) distrito unico dentro del departamento
OUTER APPLY (SELECT U = MIN(d.U) FROM stg.DistritoINEI d
              WHERE d.DEP = g.DEP_N AND d.DIS = g.DIS_N HAVING COUNT(*) = 1) e2
-- 3) nombre truncado en el origen: coincidencia unica por prefijo dentro del departamento
OUTER APPLY (SELECT U = MIN(d.U) FROM stg.DistritoINEI d
              WHERE d.DEP = g.DEP_N AND LEN(g.DIS_N) >= 4
                AND (d.DIS LIKE g.DIS_N + N'%' OR g.DIS_N LIKE d.DIS + N'%')
             HAVING COUNT(*) = 1) e3
-- 4) sin resolver a distrito: se asigna al departamento
OUTER APPLY (SELECT TOP (1) d.U FROM stg.DepartamentoINEI d WHERE d.NOM = g.DEP_N ORDER BY d.U) e4;
GO

/* T04-T05 y T10-T11: motivo de rechazo, clave natural y deteccion de duplicados.
   ORIGEN de los flujos de dimensiones y de DFT_Hechos_Muestra.
   Entrega filas validas y rechazadas: el Conditional Split de SSIS las separa. */
CREATE OR ALTER VIEW stg.vw_Muestra
AS
WITH BASE AS (
    SELECT m.ARCHIVO, m.NRO_FILA, m.LINEA, m.UUID, m.FC, m.FM, m.ED, m.EDAD_NULA,
           m.SEXO, m.INSTITUCION, m.TIPO_MUESTRA, m.LINAJE_PANGO, m.U_INEI, m.METODO_GEO,
           MOTIVO_BASE = CASE
               WHEN m.N_SEP <> 14                 THEN 'FILA_MALFORMADA'
               WHEN m.FC IS NULL                  THEN 'FECHA_CORTE_INVALIDA'
               WHEN m.FM IS NULL                  THEN 'FECHA_MUESTRA_INVALIDA'
               WHEN m.FM < '2020-01-01' OR m.FM > m.FC THEN 'FECHA_MUESTRA_FUERA_DE_RANGO'
               WHEN m.EDAD_NULA = 1               THEN 'EDAD_NULA'
               WHEN m.ED IS NULL OR m.ED NOT BETWEEN 0 AND 120 THEN 'EDAD_INVALIDA'
           END,
           -- clave natural identica a la del proceso original: no invalida lo ya cargado
           CLAVE = CONVERT(CHAR(64), HASHBYTES('SHA2_256',
                   CONCAT_WS(N'|', ISNULL(m.UUID, N''), CONVERT(CHAR(8), m.FM, 112),
                                   CAST(m.ED AS NVARCHAR(10)), m.SEXO, m.U_INEI,
                                   m.INSTITUCION, m.TIPO_MUESTRA)), 2)
    FROM stg.vw_MuestraGeo m
),
DUP1 AS (
    -- T10: dentro del mismo corte se conserva la primera fila
    SELECT b.*,
           RN_ARCHIVO = CASE WHEN b.MOTIVO_BASE IS NULL
                             THEN ROW_NUMBER() OVER (PARTITION BY b.ARCHIVO, b.CLAVE ORDER BY b.NRO_FILA) END
    FROM BASE b
),
DUP AS (
    -- T11: entre cortes se conserva el corte mas reciente, numerando SOLO las filas que sobrevivieron a T10.
    -- CORRECCION (prueba P3, 2026-12-02): antes RN_GLOBAL numeraba tambien la copia intra-corte y la
    -- primera fila quedaba marcada como DUPLICADO_ENTRE_CORTES: se perdian las dos copias.
    SELECT d.*,
           RN_GLOBAL = CASE WHEN d.MOTIVO_BASE IS NULL AND d.RN_ARCHIVO = 1
                            THEN ROW_NUMBER() OVER (
                                     PARTITION BY d.CLAVE,
                                                  CASE WHEN d.MOTIVO_BASE IS NULL AND d.RN_ARCHIVO = 1 THEN 1 ELSE 0 END
                                     ORDER BY d.FC DESC, d.ARCHIVO DESC, d.NRO_FILA DESC) END
    FROM DUP1 d
)
SELECT ARCHIVO       = CAST(d.ARCHIVO AS NVARCHAR(255)),
       NRO_FILA      = CAST(d.NRO_FILA AS INT),
       LINEA         = CAST(d.LINEA AS NVARCHAR(4000)),
       -- Filtro de marca de agua. Es la fecha de corte DEL ARCHIVO, no la de la fila: asi,
       -- cuando un archivo cambia, se reprocesan todas sus filas, incluidas las de fecha invalida.
       FECHA_FILTRO  = CAST(ISNULL(MAX(d.FC) OVER (PARTITION BY d.ARCHIVO), '1900-01-01') AS DATE),
       FECHA_CORTE   = CAST(ISNULL(d.FC, '1900-01-01') AS DATE),
       SK_TIEMPO     = CAST(ISNULL(CONVERT(INT, CONVERT(CHAR(8), d.FM, 112)), 19000101) AS INT),
       UUID          = CAST(d.UUID AS NVARCHAR(100)),
       EDAD          = CAST(ISNULL(d.ED, 0) AS SMALLINT),
       SEXO          = CAST(d.SEXO AS NVARCHAR(30)),
       GRUPO_ETARIO  = CAST(etl.fn_GrupoEtario(d.ED) AS NVARCHAR(30)),
       INSTITUCION   = CAST(d.INSTITUCION AS NVARCHAR(200)),
       TIPO_MUESTRA  = CAST(d.TIPO_MUESTRA AS NVARCHAR(200)),
       LINAJE_PANGO  = CAST(d.LINAJE_PANGO AS NVARCHAR(60)),
       UBIGEO_INEI   = CAST(d.U_INEI AS CHAR(6)),
       METODO_GEO    = CAST(d.METODO_GEO AS VARCHAR(20)),
       CLAVE_NATURAL = CAST(d.CLAVE AS CHAR(64)),
       -- huella del atributo corregible: detecta registros modificados en el origen
       HASH_ATRIBUTOS = CAST(CONVERT(CHAR(64), HASHBYTES('SHA2_256',
                             CAST(d.LINAJE_PANGO AS NVARCHAR(100))), 2) AS CHAR(64)),
       MOTIVO = CAST(COALESCE(d.MOTIVO_BASE,
                     CASE WHEN d.RN_ARCHIVO > 1 THEN 'DUPLICADO_INTRA_CORTE'
                          WHEN d.RN_GLOBAL  > 1 THEN 'DUPLICADO_ENTRE_CORTES' END,
                     '') AS VARCHAR(60))
FROM DUP d;
GO

/* ===================================================================
   PARTE 4. PROCEDIMIENTOS DE CONTROL
   =================================================================== */

/* ---------- 4.1 Apertura de la ejecucion ----------
   Devuelve ID_EJECUCION en una fila; la tarea SQL_Marcar_Inicio_ETL lo guarda en
   la variable User::IdEjecucion. Tambien fotografia el numero de filas de cada tabla
   para poder medir despues cuantas insertaron los destinos de SSIS. */
CREATE OR ALTER PROCEDURE etl.usp_ETL_Inicio
AS
BEGIN
    SET NOCOUNT ON;

    -- una ejecucion que quedo EN_CURSO (corte de energia, paquete detenido) se cierra como error:
    -- las cargas son idempotentes, de modo que la nueva ejecucion la reprocesa sin duplicar
    UPDATE etl.LogEjecucion
       SET ESTADO = 'ERROR', FIN = SYSDATETIME(),
           MENSAJE = N'Ejecucion interrumpida; reemplazada por una nueva ejecucion.'
     WHERE ESTADO = 'EN_CURSO';

    INSERT INTO etl.LogEjecucion (PROCESO, ESTADO) VALUES (N'ETL_DataSalud_Incremental', 'EN_CURSO');
    DECLARE @id INT = CAST(SCOPE_IDENTITY() AS INT);

    INSERT INTO etl.ConteoTabla (ID_EJECUCION, TABLA, FILAS_INICIO)
    SELECT @id, t.TABLA, t.N FROM (
        SELECT 'dw.DimGeografia' TABLA, COUNT(*) N FROM dw.DimGeografia UNION ALL
        SELECT 'dw.DimInstitucion', COUNT(*) FROM dw.DimInstitucion     UNION ALL
        SELECT 'dw.DimTipoMuestra', COUNT(*) FROM dw.DimTipoMuestra     UNION ALL
        SELECT 'dw.DimLinaje', COUNT(*) FROM dw.DimLinaje               UNION ALL
        SELECT 'dw.DimDemografia', COUNT(*) FROM dw.DimDemografia       UNION ALL
        SELECT 'dw.DimCorte', COUNT(*) FROM dw.DimCorte                 UNION ALL
        SELECT 'dw.DimTiempo', COUNT(*) FROM dw.DimTiempo               UNION ALL
        SELECT 'dw.FactMuestraGenomica', COUNT(*) FROM dw.FactMuestraGenomica UNION ALL
        SELECT 'dw.FactPoblacion', COUNT(*) FROM dw.FactPoblacion) t;

    SELECT @id AS ID_EJECUCION;
END;
GO

/* ---------- 4.2 Control de fuentes y marca de agua ----------
   Equivale a la tarea "Cargar Fecha Inicio" de Northwind, pero en vez de una sola fecha
   maneja el estado de cada archivo: compara el hash SHA-256 del contenido recien extraido
   con el de la ultima carga correcta.
   Devuelve FECHA_CORTE_MIN: la fecha mas antigua que hay que reprocesar.
     - Hay archivos nuevos o sin carga correcta previa -> 1900-01-01 (se procesa todo).
     - Solo cambio un corte ya cargado              -> la fecha de ese corte.
     - Nada cambio                                  -> 9999-12-31, con lo que los origenes
       del paquete no devuelven ninguna fila y la ejecucion no inserta nada. */
CREATE OR ALTER PROCEDURE etl.usp_ETL_ControlFuentes
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @id INT = etl.fn_EjecucionActual();
    IF @id IS NULL THROW 50020, 'No hay ejecucion en curso: falta ejecutar etl.usp_ETL_Inicio.', 1;

    IF NOT EXISTS (SELECT 1 FROM stg.LineaCruda)
        THROW 50001, 'stg.LineaCruda esta vacia: el flujo de datos del CSV no extrajo filas.', 1;
    IF NOT EXISTS (SELECT 1 FROM stg.PoblacionINEI)
        THROW 50002, 'stg.PoblacionINEI esta vacia: el flujo de datos del Excel no extrajo filas.', 1;
    IF NOT EXISTS (SELECT 1 FROM stg.vw_DistritoINEI_Origen)
        THROW 50003, 'No se pudo interpretar el catalogo INEI (revise stg.PoblacionINEI).', 1;

    -- materializacion del catalogo INEI: lo usan las busquedas por nombre de la vista stg.vw_MuestraGeo
    TRUNCATE TABLE stg.DistritoINEI;
    TRUNCATE TABLE stg.DepartamentoINEI;
    INSERT INTO stg.DepartamentoINEI (COD, NOM, U) SELECT COD, NOM, U FROM stg.vw_DepartamentoINEI_Origen;
    INSERT INTO stg.DistritoINEI (U, DEP, PRO, DIS, A2018, A2019, A2020, A2021, A2022, A2023, A2024, A2025, A2026)
    SELECT U, DEP, PRO, DIS, A2018, A2019, A2020, A2021, A2022, A2023, A2024, A2025, A2026
      FROM stg.vw_DistritoINEI_Origen;

    CREATE TABLE #S(ARCHIVO NVARCHAR(255) NOT NULL, HASH CHAR(64) NOT NULL, FILAS INT NOT NULL,
                    CORTE DATE NULL, ACCION VARCHAR(12) NULL);

    -- CSV: SHA-256 de la secuencia ordenada de huellas de linea.
    -- CORRECCION (prueba P1, 2026-12-02): sin el CAST a VARCHAR(MAX), STRING_AGG falla con el
    -- error 9829 (limite de 8000 bytes): 6375 lineas x 64 caracteres = ~408 000 bytes.
    INSERT INTO #S (ARCHIVO, HASH, FILAS, CORTE)
    SELECT ARCHIVO,
           CONVERT(CHAR(64), HASHBYTES('SHA2_256',
               STRING_AGG(CAST(CONVERT(VARCHAR(64), HASHBYTES('SHA2_256', ISNULL(LINEA, N'')), 2) AS VARCHAR(MAX)), '')
                   WITHIN GROUP (ORDER BY ID_LINEA)), 2),
           COUNT(*),
           MAX(CASE WHEN LEFT(LINEA, 8) LIKE N'[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]'
                    THEN TRY_CONVERT(DATE, LEFT(LINEA, 8), 112) END)
    FROM stg.LineaCruda GROUP BY ARCHIVO;

    -- hoja INEI: SHA-256 de las huellas de fila ordenadas (no tiene clave ni fecha de corte)
    INSERT INTO #S (ARCHIVO, HASH, FILAS, CORTE)
    SELECT N'INEI_POBLACION_PROYECTADA_2018_2026',
           CONVERT(CHAR(64), HASHBYTES('SHA2_256', STRING_AGG(CAST(x.h AS VARCHAR(MAX)), '') WITHIN GROUP (ORDER BY x.h)), 2),
           COUNT(*), NULL
    FROM (SELECT h = CONVERT(VARCHAR(64), HASHBYTES('SHA2_256',
                     CONCAT_WS(N'|', UBIGEO, NOMBRE, A2018, A2019, A2020, A2021, A2022, A2023, A2024, A2025, A2026)), 2)
          FROM stg.PoblacionINEI) x;

    UPDATE s SET ACCION = CASE WHEN a.ARCHIVO IS NULL              THEN 'NUEVO'
                               WHEN a.HASH_CONTENIDO <> s.HASH     THEN 'MODIFICADO'
                               WHEN a.CARGA_OK = 0                 THEN 'REPROCESO'
                               ELSE 'SIN_CAMBIOS' END
      FROM #S s LEFT JOIN etl.ArchivoProcesado a ON a.ARCHIVO = s.ARCHIVO;

    BEGIN TRANSACTION;

    UPDATE a SET HASH_CONTENIDO = s.HASH, FILAS = s.FILAS, ULTIMA_FECHA_CORTE = s.CORTE, ACCION = s.ACCION,
                 CARGA_OK = CASE WHEN s.ACCION = 'SIN_CAMBIOS' THEN a.CARGA_OK ELSE 0 END,
                 ID_EJECUCION_ULTIMA = @id, FECHA_ULTIMA = SYSDATETIME()
      FROM etl.ArchivoProcesado a JOIN #S s ON s.ARCHIVO = a.ARCHIVO;

    INSERT INTO etl.ArchivoProcesado (ARCHIVO, HASH_CONTENIDO, FILAS, ULTIMA_FECHA_CORTE, ACCION, CARGA_OK,
                                      ID_EJECUCION_PRIMERA, ID_EJECUCION_ULTIMA)
    SELECT s.ARCHIVO, s.HASH, s.FILAS, s.CORTE, s.ACCION, 0, @id, @id
      FROM #S s WHERE NOT EXISTS (SELECT 1 FROM etl.ArchivoProcesado a WHERE a.ARCHIVO = s.ARCHIVO);

    INSERT INTO etl.LogCarga (ID_EJECUCION, ARCHIVO, ETAPA, LEIDOS, CARGADOS, RECHAZADOS, DUPLICADOS, DETALLE)
    SELECT @id, s.ARCHIVO, 'EXTRACCION',
           CASE WHEN s.ARCHIVO LIKE N'%.csv' THEN s.FILAS - 1 ELSE s.FILAS END, 0, 0, 0,
           CONCAT(N'accion=', s.ACCION, N'; hash=', LEFT(s.HASH, 12),
                  N'; fecha_corte=', ISNULL(CONVERT(VARCHAR(10), s.CORTE, 23), N'n/a'))
      FROM #S s;

    COMMIT TRANSACTION;

    DECLARE @min DATE;
    SELECT @min = CASE WHEN COUNT(*) = 0 THEN '9999-12-31'
                       WHEN MIN(CASE WHEN CORTE IS NULL THEN 1 ELSE 0 END) = 1
                         OR MAX(CASE WHEN CORTE IS NULL THEN 1 ELSE 0 END) = 1 THEN '1900-01-01'
                       ELSE MIN(CORTE) END
      FROM #S WHERE ACCION <> 'SIN_CAMBIOS';

    SELECT ISNULL(@min, '9999-12-31') AS FECHA_CORTE_MIN;
END;
GO

/* ---------- 4.3 Dimension Tiempo ----------
   Dimension generada, no extraida: se construye el calendario continuo y se agregan
   solo las fechas que faltan. Nunca borra. */
CREATE OR ALTER PROCEDURE etl.usp_ETL_DimTiempo
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @anioMax INT = (SELECT ISNULL(MAX(YEAR(FECHA_CORTE)), 2023) FROM stg.vw_Muestra WHERE MOTIVO = '');
    -- la dimension Tiempo cubre desde 2020 hasta el ultimo anio con muestras validas
    DECLARE @fin DATE = DATEFROMPARTS(CASE WHEN @anioMax > 2023 THEN @anioMax ELSE 2023 END, 12, 31);

    WITH N AS (SELECT CAST('2020-01-01' AS DATE) AS d
               UNION ALL SELECT DATEADD(DAY, 1, d) FROM N WHERE d < @fin)
    INSERT INTO dw.DimTiempo (SK_TIEMPO, FECHA, ANIO, TRIMESTRE, MES, NOMBRE_MES, SEMANA_ISO,
                              DIA, DIA_SEMANA, NOMBRE_DIA, ES_FIN_SEMANA, PERIODO)
    SELECT CONVERT(INT, CONVERT(CHAR(8), d, 112)), d, YEAR(d), DATEPART(QUARTER, d), MONTH(d),
           CHOOSE(MONTH(d), N'ENERO',N'FEBRERO',N'MARZO',N'ABRIL',N'MAYO',N'JUNIO',
                            N'JULIO',N'AGOSTO',N'SETIEMBRE',N'OCTUBRE',N'NOVIEMBRE',N'DICIEMBRE'),
           DATEPART(ISO_WEEK, d), DAY(d), w.dsem,
           CHOOSE(w.dsem, N'LUNES',N'MARTES',N'MIERCOLES',N'JUEVES',N'VIERNES',N'SABADO',N'DOMINGO'),
           CASE WHEN w.dsem >= 6 THEN 1 ELSE 0 END, LEFT(CONVERT(CHAR(10), d, 23), 7)
    FROM N CROSS APPLY (SELECT dsem = (DATEPART(WEEKDAY, d) + @@DATEFIRST - 2) % 7 + 1) w
    WHERE NOT EXISTS (SELECT 1 FROM dw.DimTiempo x WHERE x.SK_TIEMPO = CONVERT(INT, CONVERT(CHAR(8), d, 112)))
    OPTION (MAXRECURSION 0);
END;
GO

/* ---------- 4.4 Actualizacion auditada de un hecho ----------
   Lo invoca el componente "Comando OLE DB" del flujo DFT_Hechos_Muestra, una vez por fila
   que el Conditional Split marco como modificada. Deja rastro en etl.HechoCambio. */
CREATE OR ALTER PROCEDURE etl.usp_Hecho_ActualizarLinaje
    @SK_MUESTRA BIGINT,
    @SK_LINAJE  INT,
    @HASH       CHAR(64),
    @ID_EJECUCION INT
AS
BEGIN
    SET NOCOUNT ON;
    UPDATE f
       SET SK_LINAJE = @SK_LINAJE, HASH_ATRIBUTOS = @HASH,
           FECHA_ACTUALIZACION = SYSDATETIME(), ID_EJECUCION_CARGA = @ID_EJECUCION
    OUTPUT @ID_EJECUCION, inserted.SK_MUESTRA, 'SK_LINAJE',
           CAST(deleted.SK_LINAJE AS NVARCHAR(100)), CAST(inserted.SK_LINAJE AS NVARCHAR(100))
      INTO etl.HechoCambio (ID_EJECUCION, SK_MUESTRA, CAMPO, VALOR_ANTERIOR, VALOR_NUEVO)
      FROM dw.FactMuestraGenomica f
     WHERE f.SK_MUESTRA = @SK_MUESTRA;
END;
GO

/* ---------- 4.5 Cierre correcto ----------
   Compara la fotografia inicial con la final para saber cuantas filas inserto cada destino
   de SSIS, registra el detalle por tabla y los totales de la ejecucion, y recien entonces
   marca las fuentes como cargadas (CARGA_OK = 1). Si el paquete fallo antes, esto no corre
   y la siguiente ejecucion las reprocesa. */
CREATE OR ALTER PROCEDURE etl.usp_ETL_Fin_OK
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @id INT = etl.fn_EjecucionActual();
    IF @id IS NULL RETURN;

    BEGIN TRANSACTION;

    UPDATE c SET FILAS_FIN = f.N
      FROM etl.ConteoTabla c
      JOIN (SELECT 'dw.DimGeografia' TABLA, COUNT(*) N FROM dw.DimGeografia UNION ALL
            SELECT 'dw.DimInstitucion', COUNT(*) FROM dw.DimInstitucion     UNION ALL
            SELECT 'dw.DimTipoMuestra', COUNT(*) FROM dw.DimTipoMuestra     UNION ALL
            SELECT 'dw.DimLinaje', COUNT(*) FROM dw.DimLinaje               UNION ALL
            SELECT 'dw.DimDemografia', COUNT(*) FROM dw.DimDemografia       UNION ALL
            SELECT 'dw.DimCorte', COUNT(*) FROM dw.DimCorte                 UNION ALL
            SELECT 'dw.DimTiempo', COUNT(*) FROM dw.DimTiempo               UNION ALL
            SELECT 'dw.FactMuestraGenomica', COUNT(*) FROM dw.FactMuestraGenomica UNION ALL
            SELECT 'dw.FactPoblacion', COUNT(*) FROM dw.FactPoblacion) f ON f.TABLA = c.TABLA
     WHERE c.ID_EJECUCION = @id;

    DECLARE @cambios INT = (SELECT COUNT(*) FROM etl.HechoCambio WHERE ID_EJECUCION = @id);
    DECLARE @rech    INT = (SELECT COUNT(*) FROM etl.RegistroRechazado WHERE ID_EJECUCION = @id);

    INSERT INTO etl.LogCarga (ID_EJECUCION, ARCHIVO, ETAPA, LEIDOS, CARGADOS, RECHAZADOS, DUPLICADOS, ACTUALIZADOS, DETALLE)
    SELECT @id, c.TABLA,
           CASE WHEN c.TABLA LIKE 'dw.Fact%' THEN 'FACT' ELSE 'DIM' END,
           c.FILAS_FIN, c.FILAS_FIN - c.FILAS_INICIO, 0, 0,
           CASE WHEN c.TABLA = 'dw.FactMuestraGenomica' THEN @cambios ELSE 0 END,
           N'LEIDOS = filas de la tabla al cerrar; CARGADOS = insertadas por el flujo de datos de SSIS'
      FROM etl.ConteoTabla c WHERE c.ID_EJECUCION = @id;

    INSERT INTO etl.LogCarga (ID_EJECUCION, ARCHIVO, ETAPA, LEIDOS, CARGADOS, RECHAZADOS, DUPLICADOS, ACTUALIZADOS, DETALLE)
    SELECT @id, r.MOTIVO, 'RECHAZO', COUNT(*), 0, COUNT(*),
           CASE WHEN r.MOTIVO LIKE 'DUPLICADO%' THEN COUNT(*) ELSE 0 END, 0,
           N'Filas desviadas por el Conditional Split CSP_Validar'
      FROM etl.RegistroRechazado r WHERE r.ID_EJECUCION = @id GROUP BY r.MOTIVO;

    DECLARE @ext INT = (SELECT ISNULL(SUM(LEIDOS), 0) FROM etl.LogCarga WHERE ID_EJECUCION = @id AND ETAPA = 'EXTRACCION');
    DECLARE @ins INT = (SELECT ISNULL(SUM(CARGADOS), 0) FROM etl.LogCarga WHERE ID_EJECUCION = @id AND ETAPA IN ('DIM','FACT'));
    DECLARE @trn INT = @ins + @cambios;

    UPDATE etl.LogEjecucion
       SET FIN = SYSDATETIME(), ESTADO = 'OK',
           EXTRAIDOS = @ext, TRANSFORMADOS = @trn, INSERTADOS = @ins,
           ACTUALIZADOS = @cambios, RECHAZADOS = @rech,
           MENSAJE = CONCAT(N'ETL incremental OK. extraidos=', @ext, N'; insertados=', @ins,
                            N'; actualizados=', @cambios, N'; rechazados=', @rech)
     WHERE ID_EJECUCION = @id;

    UPDATE etl.ArchivoProcesado SET CARGA_OK = 1 WHERE ID_EJECUCION_ULTIMA = @id;

    COMMIT TRANSACTION;
END;
GO

/* ---------- 4.6 Cierre con error ----------
   Lo invocan las tareas enlazadas por restricciones de precedencia de tipo "Error".
   Las fuentes quedan con CARGA_OK = 0, de modo que la proxima ejecucion las reprocesa
   sin duplicar: los hechos ya cargados coinciden por CLAVE_NATURAL en el Lookup. */
CREATE OR ALTER PROCEDURE etl.usp_ETL_Fin_Error
    @Etapa NVARCHAR(60) = N'DESCONOCIDA'
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @id INT = etl.fn_EjecucionActual();
    IF @id IS NULL RETURN;
    UPDATE etl.LogEjecucion
       SET FIN = SYSDATETIME(), ESTADO = 'ERROR',
           MENSAJE = CONCAT(N'Fallo el paquete SSIS en la etapa: ', @Etapa,
                            N'. Revise la salida de SSIS y etl.LogCarga. La carga es reanudable.')
     WHERE ID_EJECUCION = @id;
END;
GO
PRINT 'Vistas de extraccion y procedimientos de control creados.';
PRINT 'Siguiente: abrir DataSalud_ETL.slnx en Visual Studio 2022 y ejecutar Package.dtsx.';
