/* ============================================================================
   DataSalud Peru - Auditoria de acceso a datos personales con SQL Server Audit
   Ley N.° 29733 (art. 16, medidas de seguridad) y su reglamento (D.S. 003-2013-JUS, registro de accesos);
   ISO/IEC 27001:2022 A.8.15 (registro de eventos) y A.8.16 (monitoreo).

   Diferencia con dbo.LogAuditoriaGenoma (trigger del bloque de automatizacion):
     - el trigger registra solo INSERT/UPDATE/DELETE y corre dentro de la transaccion (si se revierte, se pierde);
     - SQL Server Audit registra tambien las LECTURAS (SELECT) de datos de pacientes y los cambios de permisos,
       fuera de la transaccion del usuario y en un archivo que un rol de base de datos no puede modificar.

   Destino: carpeta de logs de la instancia (el servicio de SQL Server ya tiene permiso de escritura).
   Idempotente. Reversion: ver seccion 4.
   ============================================================================ */
USE master;
GO
/* ---------- 1. Auditoria de servidor (archivo) ---------- */
IF NOT EXISTS (SELECT 1 FROM sys.server_audits WHERE name = 'Audit_DataSalud_Acceso')
BEGIN
    DECLARE @dir NVARCHAR(400) = LEFT(CAST(SERVERPROPERTY('ErrorLogFileName') AS NVARCHAR(400)),
                                      LEN(CAST(SERVERPROPERTY('ErrorLogFileName') AS NVARCHAR(400)))
                                      - CHARINDEX('\', REVERSE(CAST(SERVERPROPERTY('ErrorLogFileName') AS NVARCHAR(400)))) + 1);
    DECLARE @sql NVARCHAR(MAX) = N'CREATE SERVER AUDIT Audit_DataSalud_Acceso TO FILE (FILEPATH = N'''
        + @dir + N''', MAXSIZE = 50 MB, MAX_ROLLOVER_FILES = 10) WITH (QUEUE_DELAY = 1000, ON_FAILURE = CONTINUE);';
    EXEC (@sql);
END;
IF EXISTS (SELECT 1 FROM sys.server_audits WHERE name = 'Audit_DataSalud_Acceso' AND is_state_enabled = 0)
    ALTER SERVER AUDIT Audit_DataSalud_Acceso WITH (STATE = ON);
GO
/* ---------- 2. Especificacion en la base transaccional ---------- */
USE DataSaludPeru;
GO
IF NOT EXISTS (SELECT 1 FROM sys.database_audit_specifications WHERE name = 'AuditSpec_DataSaludPeru')
    CREATE DATABASE AUDIT SPECIFICATION AuditSpec_DataSaludPeru
    FOR SERVER AUDIT Audit_DataSalud_Acceso
        ADD (SELECT, INSERT, UPDATE, DELETE ON OBJECT::dbo.Genoma2021_Validado BY public),   -- datos de pacientes
        ADD (SELECT ON OBJECT::dbo.Genoma2021_Raw BY public),
        ADD (DATABASE_ROLE_MEMBER_CHANGE_GROUP),                                            -- altas/bajas en roles
        ADD (DATABASE_OBJECT_PERMISSION_CHANGE_GROUP),                                      -- GRANT/DENY/REVOKE
        ADD (SCHEMA_OBJECT_PERMISSION_CHANGE_GROUP)
    WITH (STATE = ON);
GO
/* ---------- 3. Especificacion en el Data Warehouse ---------- */
USE DW_DataSaludPeru;
GO
IF NOT EXISTS (SELECT 1 FROM sys.database_audit_specifications WHERE name = 'AuditSpec_DW_DataSaludPeru')
    CREATE DATABASE AUDIT SPECIFICATION AuditSpec_DW_DataSaludPeru
    FOR SERVER AUDIT Audit_DataSalud_Acceso
        ADD (SELECT ON OBJECT::etl.RegistroRechazado BY public),     -- contiene la linea original del paciente
        ADD (UPDATE, DELETE ON SCHEMA::dw BY public),                -- cambios fuera del ETL incremental
        ADD (DATABASE_ROLE_MEMBER_CHANGE_GROUP),
        ADD (DATABASE_OBJECT_PERMISSION_CHANGE_GROUP),
        ADD (SCHEMA_OBJECT_PERMISSION_CHANGE_GROUP)
    WITH (STATE = ON);
GO
/* ---------- Consulta de la traza (la usa 05_Pruebas_Seguridad.sql) ---------- */
SELECT TOP (20) event_time, action_id, succeeded, database_principal_name, server_principal_name,
       database_name, schema_name, object_name, LEFT(statement, 120) AS statement
FROM sys.fn_get_audit_file(
       (SELECT LEFT(log_file_path, LEN(log_file_path)) + N'Audit_DataSalud_Acceso*.sqlaudit'
          FROM sys.server_file_audits WHERE name = 'Audit_DataSalud_Acceso'), DEFAULT, DEFAULT)
ORDER BY event_time DESC;
GO
/* ---------- 4. Reversion (solo si se decide retirar la auditoria) ----------
USE DataSaludPeru;   ALTER DATABASE AUDIT SPECIFICATION AuditSpec_DataSaludPeru WITH (STATE = OFF);    DROP DATABASE AUDIT SPECIFICATION AuditSpec_DataSaludPeru;
USE DW_DataSaludPeru; ALTER DATABASE AUDIT SPECIFICATION AuditSpec_DW_DataSaludPeru WITH (STATE = OFF); DROP DATABASE AUDIT SPECIFICATION AuditSpec_DW_DataSaludPeru;
USE master;          ALTER SERVER AUDIT Audit_DataSalud_Acceso WITH (STATE = OFF);                      DROP SERVER AUDIT Audit_DataSalud_Acceso;
*/
