/* ============================================================================
   DataSalud Peru - Seguridad: roles con privilegios diferenciados, segregacion de funciones
   y enmascaramiento dinamico de datos personales (Ley N.° 29733, art. 9 y 16; ISO/IEC 27001:2022
   A.5.15 control de acceso, A.5.3 segregacion de funciones, A.8.3 restriccion de acceso a la
   informacion, A.8.11 enmascaramiento de datos, A.8.15 registro de eventos).

   Bases: DataSaludPeru (transaccional) y DW_DataSaludPeru (Data Warehouse).
   Idempotente: se puede ejecutar varias veces. No borra datos.

   ROLES (iguales en ambas bases)
     rol_administrador_datos  Mantiene datos y objetos y ejecuta procesos (ingesta, ETL).
                              NO es db_owner: db_owner ignora los DENY y anularia la segregacion.
                              No puede modificar ni borrar el registro de auditoria.
                              Unico rol con UNMASK (ve los datos personales completos).
     rol_analista_datos       Solo lectura de datos validados y del modelo dimensional.
                              Ve UUID, edad y UBIGEO enmascarados. Sin acceso a staging, rechazos ni logs.
     rol_auditor              Solo lectura de logs, rechazos y definiciones de objetos.
                              Sin acceso a los datos de pacientes; el texto de las filas rechazadas
                              se le muestra enmascarado.

   USUARIOS DE DEMOSTRACION: usuarios SIN LOGIN (no tienen contrasena ni pueden conectarse);
   solo sirven para probar los permisos con EXECUTE AS USER (script 05_Pruebas_Seguridad.sql).
   En produccion se asignan los roles a logins de Windows del personal de la DIRESA.
   ============================================================================ */

/* =========================== 1. DataSaludPeru ============================== */
USE DataSaludPeru;
GO
IF DATABASE_PRINCIPAL_ID('rol_administrador_datos') IS NULL CREATE ROLE rol_administrador_datos;
IF DATABASE_PRINCIPAL_ID('rol_analista_datos')      IS NULL CREATE ROLE rol_analista_datos;
IF DATABASE_PRINCIPAL_ID('rol_auditor')             IS NULL CREATE ROLE rol_auditor;
GO
/* --- Administrador: opera datos y objetos del esquema dbo --- */
GRANT SELECT, INSERT, UPDATE, DELETE, EXECUTE, ALTER, REFERENCES ON SCHEMA::dbo TO rol_administrador_datos;
GRANT CREATE TABLE, CREATE VIEW, CREATE PROCEDURE, CREATE FUNCTION TO rol_administrador_datos;
GRANT UNMASK TO rol_administrador_datos;
-- segregacion: el registro de auditoria es inmutable para quien opera los datos
DENY UPDATE, DELETE, ALTER ON OBJECT::dbo.LogAuditoriaGenoma TO rol_administrador_datos;

/* --- Analista: lectura de datos validados y del modelo relacional --- */
GRANT SELECT ON OBJECT::dbo.Genoma2021_Validado     TO rol_analista_datos;
GRANT SELECT ON OBJECT::dbo.FactVigilanciaGenomica  TO rol_analista_datos;
GRANT SELECT ON OBJECT::dbo.FactPoblacion           TO rol_analista_datos;
GRANT SELECT ON OBJECT::dbo.DimGeografia            TO rol_analista_datos;
GRANT SELECT ON OBJECT::dbo.DimInstitucion          TO rol_analista_datos;
GRANT SELECT ON OBJECT::dbo.DimResultado            TO rol_analista_datos;
GRANT SELECT ON OBJECT::dbo.DimTiempo               TO rol_analista_datos;
GRANT SELECT ON OBJECT::dbo.DimTipoMuestra          TO rol_analista_datos;
DENY  SELECT ON OBJECT::dbo.Genoma2021_Raw          TO rol_analista_datos;   -- datos sin validar
DENY  SELECT ON OBJECT::dbo.Genoma2021_Rechazado    TO rol_analista_datos;
DENY  SELECT ON OBJECT::dbo.LogAuditoriaGenoma      TO rol_analista_datos;
DENY  INSERT, UPDATE, DELETE, EXECUTE ON SCHEMA::dbo TO rol_analista_datos;

/* --- Auditor: lectura de la traza, sin datos de pacientes --- */
GRANT SELECT ON OBJECT::dbo.LogAuditoriaGenoma   TO rol_auditor;
GRANT SELECT ON OBJECT::dbo.Genoma2021_Rechazado TO rol_auditor;
GRANT VIEW DEFINITION ON SCHEMA::dbo TO rol_auditor;
GRANT VIEW DATABASE STATE TO rol_auditor;
DENY  SELECT ON OBJECT::dbo.Genoma2021_Validado TO rol_auditor;
DENY  SELECT ON OBJECT::dbo.Genoma2021_Raw      TO rol_auditor;
DENY  INSERT, UPDATE, DELETE, EXECUTE ON SCHEMA::dbo TO rol_auditor;
GO
/* --- Enmascaramiento dinamico (DDM) de identificadores y cuasi-identificadores del paciente ---
   UUID: identificador de muestra. EDAD + UBIGEO: combinados permiten reidentificar en distritos
   pequenos. El UBIGEO conserva los 2 primeros digitos (departamento) para el analisis regional. */
IF NOT EXISTS (SELECT 1 FROM sys.masked_columns WHERE object_id = OBJECT_ID('dbo.Genoma2021_Validado') AND name = 'UUID')
    ALTER TABLE dbo.Genoma2021_Validado ALTER COLUMN UUID ADD MASKED WITH (FUNCTION = 'default()');
IF NOT EXISTS (SELECT 1 FROM sys.masked_columns WHERE object_id = OBJECT_ID('dbo.Genoma2021_Validado') AND name = 'EDAD')
    ALTER TABLE dbo.Genoma2021_Validado ALTER COLUMN EDAD ADD MASKED WITH (FUNCTION = 'default()');
IF NOT EXISTS (SELECT 1 FROM sys.masked_columns WHERE object_id = OBJECT_ID('dbo.Genoma2021_Validado') AND name = 'UBIGEO_PACIENTE')
    ALTER TABLE dbo.Genoma2021_Validado ALTER COLUMN UBIGEO_PACIENTE ADD MASKED WITH (FUNCTION = 'partial(2,"XXXX",0)');
GO
/* --- Usuarios de demostracion (sin login) --- */
IF DATABASE_PRINCIPAL_ID('usr_demo_administrador') IS NULL CREATE USER usr_demo_administrador WITHOUT LOGIN;
IF DATABASE_PRINCIPAL_ID('usr_demo_analista')      IS NULL CREATE USER usr_demo_analista WITHOUT LOGIN;
IF DATABASE_PRINCIPAL_ID('usr_demo_auditor')       IS NULL CREATE USER usr_demo_auditor WITHOUT LOGIN;
IF IS_ROLEMEMBER('rol_administrador_datos', 'usr_demo_administrador') = 0 ALTER ROLE rol_administrador_datos ADD MEMBER usr_demo_administrador;
IF IS_ROLEMEMBER('rol_analista_datos', 'usr_demo_analista') = 0           ALTER ROLE rol_analista_datos ADD MEMBER usr_demo_analista;
IF IS_ROLEMEMBER('rol_auditor', 'usr_demo_auditor') = 0                   ALTER ROLE rol_auditor ADD MEMBER usr_demo_auditor;
GO

/* =========================== 2. DW_DataSaludPeru =========================== */
USE DW_DataSaludPeru;
GO
IF DATABASE_PRINCIPAL_ID('rol_administrador_datos') IS NULL CREATE ROLE rol_administrador_datos;
IF DATABASE_PRINCIPAL_ID('rol_analista_datos')      IS NULL CREATE ROLE rol_analista_datos;
IF DATABASE_PRINCIPAL_ID('rol_auditor')             IS NULL CREATE ROLE rol_auditor;
GO
/* --- Administrador: opera el DW y ejecuta el ETL; no altera la traza del ETL ---
   El ETL escribe en los logs a traves de procedimientos de dbo (encadenamiento de propiedad),
   por eso el DENY directo sobre los logs no impide ejecutar el ETL. */
GRANT SELECT, INSERT, UPDATE, DELETE, EXECUTE, ALTER ON SCHEMA::dw  TO rol_administrador_datos;
GRANT SELECT, INSERT, UPDATE, DELETE, EXECUTE, ALTER ON SCHEMA::stg TO rol_administrador_datos;
GRANT SELECT, EXECUTE ON SCHEMA::etl TO rol_administrador_datos;
GRANT UNMASK TO rol_administrador_datos;
DENY  UPDATE, DELETE ON OBJECT::etl.LogEjecucion      TO rol_administrador_datos;
DENY  UPDATE, DELETE ON OBJECT::etl.LogCarga          TO rol_administrador_datos;
DENY  UPDATE, DELETE ON OBJECT::etl.HechoCambio       TO rol_administrador_datos;
DENY  UPDATE, DELETE ON OBJECT::etl.RegistroRechazado TO rol_administrador_datos;

/* --- Analista: solo el modelo dimensional (esquema dw: hechos, dimensiones y vistas BI) --- */
GRANT SELECT ON SCHEMA::dw TO rol_analista_datos;
DENY  SELECT ON SCHEMA::stg TO rol_analista_datos;
DENY  SELECT ON SCHEMA::etl TO rol_analista_datos;
DENY  INSERT, UPDATE, DELETE, EXECUTE ON SCHEMA::dw TO rol_analista_datos;

/* --- Auditor: traza del ETL y definiciones; sin hechos ni dimensiones --- */
GRANT SELECT ON SCHEMA::etl TO rol_auditor;
GRANT VIEW DEFINITION ON DATABASE::DW_DataSaludPeru TO rol_auditor;
GRANT VIEW DATABASE STATE TO rol_auditor;
DENY  SELECT ON SCHEMA::dw  TO rol_auditor;
DENY  SELECT ON SCHEMA::stg TO rol_auditor;
DENY  EXECUTE ON SCHEMA::etl TO rol_auditor;
DENY  INSERT, UPDATE, DELETE ON SCHEMA::etl TO rol_auditor;
GO
/* --- DDM en el DW ---
   UUID: dimension degenerada (identificador de muestra), innecesaria para los KPIs.
   REGISTRO: linea original del CSV rechazada; contiene datos del paciente y el auditor solo necesita
   el motivo y el numero de fila. */
IF NOT EXISTS (SELECT 1 FROM sys.masked_columns WHERE object_id = OBJECT_ID('dw.FactMuestraGenomica') AND name = 'UUID')
    ALTER TABLE dw.FactMuestraGenomica ALTER COLUMN UUID ADD MASKED WITH (FUNCTION = 'default()');
IF NOT EXISTS (SELECT 1 FROM sys.masked_columns WHERE object_id = OBJECT_ID('etl.RegistroRechazado') AND name = 'REGISTRO')
    ALTER TABLE etl.RegistroRechazado ALTER COLUMN REGISTRO ADD MASKED WITH (FUNCTION = 'partial(0,"[REGISTRO ENMASCARADO]",0)');
GO
IF DATABASE_PRINCIPAL_ID('usr_demo_administrador') IS NULL CREATE USER usr_demo_administrador WITHOUT LOGIN;
IF DATABASE_PRINCIPAL_ID('usr_demo_analista')      IS NULL CREATE USER usr_demo_analista WITHOUT LOGIN;
IF DATABASE_PRINCIPAL_ID('usr_demo_auditor')       IS NULL CREATE USER usr_demo_auditor WITHOUT LOGIN;
IF IS_ROLEMEMBER('rol_administrador_datos', 'usr_demo_administrador') = 0 ALTER ROLE rol_administrador_datos ADD MEMBER usr_demo_administrador;
IF IS_ROLEMEMBER('rol_analista_datos', 'usr_demo_analista') = 0           ALTER ROLE rol_analista_datos ADD MEMBER usr_demo_analista;
IF IS_ROLEMEMBER('rol_auditor', 'usr_demo_auditor') = 0                   ALTER ROLE rol_auditor ADD MEMBER usr_demo_auditor;
GO

/* =========================== 3. Matriz de permisos efectivos =============== */
SELECT BaseDeDatos = 'DataSaludPeru', Rol = pr.name, Permiso = pe.permission_name, Estado = pe.state_desc,
       Objeto = COALESCE(OBJECT_SCHEMA_NAME(pe.major_id, DB_ID('DataSaludPeru')) + '.' + OBJECT_NAME(pe.major_id, DB_ID('DataSaludPeru')),
                         CASE pe.class WHEN 3 THEN 'SCHEMA::' + SCHEMA_NAME(pe.major_id) WHEN 0 THEN 'DATABASE' END)
FROM DataSaludPeru.sys.database_permissions pe JOIN DataSaludPeru.sys.database_principals pr ON pr.principal_id = pe.grantee_principal_id
WHERE pr.name LIKE 'rol[_]%'
UNION ALL
SELECT 'DW_DataSaludPeru', pr.name, pe.permission_name, pe.state_desc,
       COALESCE(s.name + '.' + o.name, CASE pe.class WHEN 3 THEN 'SCHEMA::' + sc.name WHEN 0 THEN 'DATABASE' END)
FROM DW_DataSaludPeru.sys.database_permissions pe
JOIN DW_DataSaludPeru.sys.database_principals pr ON pr.principal_id = pe.grantee_principal_id
LEFT JOIN DW_DataSaludPeru.sys.objects o ON pe.class = 1 AND o.object_id = pe.major_id
LEFT JOIN DW_DataSaludPeru.sys.schemas s ON s.schema_id = o.schema_id
LEFT JOIN DW_DataSaludPeru.sys.schemas sc ON pe.class = 3 AND sc.schema_id = pe.major_id
WHERE pr.name LIKE 'rol[_]%'
ORDER BY 1, 2, 4, 3;
