/* ============================================================================
   Automatizacion SQL Server - Modulo 01: tablas y carga del CSV
   Fuente unica: pmGenoma_25Septiembre2021.csv (separador "|", UTF-8 con BOM, 15 columnas).
   ============================================================================ */
IF DB_ID(N'DataSaludPeru') IS NULL CREATE DATABASE DataSaludPeru;
GO
USE DataSaludPeru;
GO
/* Tabla de paso: copia fiel del CSV, todo texto, para que la importacion no rechace nada.
   Anchos amplios: DISTRITO/PROVINCIA y RESULTADO pueden superar 50 caracteres. */
IF OBJECT_ID(N'dbo.Genoma2021_Raw') IS NULL
CREATE TABLE dbo.Genoma2021_Raw(
    FECHA_CORTE           NVARCHAR(100) NULL,
    UUID                  NVARCHAR(100) NULL,   -- el CSV trae el texto 'NULL' cuando falta
    FECHA_MUESTRA         NVARCHAR(50)  NULL,
    EDAD                  NVARCHAR(50)  NULL,
    SEXO                  NVARCHAR(50)  NULL,
    INSTITUCION           NVARCHAR(100) NULL,
    UBIGEO_PACIENTE       NVARCHAR(50)  NULL,
    DEPARTAMENTO_PACIENTE NVARCHAR(100) NULL,   -- 162 filas con espacios en blanco
    PROVINCIA_PACIENTE    NVARCHAR(100) NULL,
    DISTRITO_PACIENTE     NVARCHAR(100) NULL,
    DEPARTAMENTO_MUESTRA  NVARCHAR(100) NULL,
    PROVINCIA_MUESTRA     NVARCHAR(100) NULL,
    DISTRITO_MUESTRA      NVARCHAR(100) NULL,
    TIPO_MUESTRA          NVARCHAR(100) NULL,
    RESULTADO             NVARCHAR(100) NULL
);
GO
/* Destino: solo recibe filas validas (usp_IngestarGenoma2021) y esta protegido por triggers. */
IF OBJECT_ID(N'dbo.Genoma2021_Validado') IS NULL
CREATE TABLE dbo.Genoma2021_Validado(
    FECHA_CORTE           NVARCHAR(100) NULL,
    UUID                  NVARCHAR(100) NULL,
    FECHA_MUESTRA         NVARCHAR(50)  NULL,
    EDAD                  NVARCHAR(50)  NULL,
    SEXO                  NVARCHAR(50)  NULL,
    INSTITUCION           NVARCHAR(100) NULL,
    UBIGEO_PACIENTE       NVARCHAR(50)  NULL,
    DEPARTAMENTO_PACIENTE NVARCHAR(100) NULL,
    PROVINCIA_PACIENTE    NVARCHAR(100) NULL,
    DISTRITO_PACIENTE     NVARCHAR(100) NULL,
    DEPARTAMENTO_MUESTRA  NVARCHAR(100) NULL,
    PROVINCIA_MUESTRA     NVARCHAR(100) NULL,
    DISTRITO_MUESTRA      NVARCHAR(100) NULL,
    TIPO_MUESTRA          NVARCHAR(100) NULL,
    RESULTADO             NVARCHAR(100) NULL
);
GO
/* Rechazos conservados para trazabilidad (que fila y por que). */
IF OBJECT_ID(N'dbo.Genoma2021_Rechazado') IS NULL
CREATE TABLE dbo.Genoma2021_Rechazado(
    IdRechazo   INT IDENTITY(1,1) CONSTRAINT PK_Genoma2021_Rechazado PRIMARY KEY,
    Motivo      VARCHAR(30)   NOT NULL,
    FECHA_CORTE NVARCHAR(100) NULL,
    FECHA_MUESTRA NVARCHAR(50) NULL,
    EDAD        NVARCHAR(50)  NULL,
    UBIGEO_PACIENTE NVARCHAR(50) NULL,
    FechaHora   DATETIME2(0)  NOT NULL DEFAULT SYSDATETIME()
);
GO
/* Auditoria DML: metadatos de cada operacion (no guarda valores antes/despues). */
IF OBJECT_ID(N'dbo.LogAuditoriaGenoma') IS NULL
CREATE TABLE dbo.LogAuditoriaGenoma(
    IdLog          INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_LogAuditoriaGenoma PRIMARY KEY,
    Operacion      VARCHAR(10)   NOT NULL,   -- INSERT | UPDATE | DELETE
    FechaHora      DATETIME2(0)  NOT NULL,
    UsuarioSQL     NVARCHAR(128) NOT NULL,   -- ORIGINAL_LOGIN()
    FilasAfectadas INT           NOT NULL
);
GO
/* CARGA DEL CSV: usar el procedimiento del modulo 06 (06_carga_raw_idempotente.sql), que reemplaza en vez
   de anadir y no duplica aunque se ejecute varias veces:
     EXEC dbo.usp_CargarGenoma2021_Raw @RutaCsv = N'<ruta>\01_datos\pmGenoma_25Septiembre2021.csv';
   Resultado esperado: Genoma2021_Raw = 6 371 filas.
   NO ejecutar un BULK INSERT suelto sobre esta tabla: anade filas y, repetido, duplica la carga
   (asi quedo Raw con 12 742 filas antes del 02/12/2026). */
