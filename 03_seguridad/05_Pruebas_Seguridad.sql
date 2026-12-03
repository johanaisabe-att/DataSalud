/* ============================================================================
   DataSalud Peru - Pruebas de seguridad (segregacion de funciones, enmascaramiento y auditoria)
   Requiere: 02_Roles_Privilegios_y_Enmascaramiento.sql y 03_Auditoria_Acceso_Datos.sql.
   Cada prueba suplanta a un usuario de demostracion (EXECUTE AS USER), intenta una accion y compara
   el resultado con lo esperado. Las acciones de escritura se hacen dentro de una transaccion que se
   revierte: ninguna prueba modifica datos.
   Resultado: una fila por prueba con PASA / FALLA.
   ============================================================================ */
SET NOCOUNT ON;
IF OBJECT_ID('tempdb..#R') IS NOT NULL DROP TABLE #R;
CREATE TABLE #R (Id INT IDENTITY, BaseDatos SYSNAME, Usuario SYSNAME, Accion NVARCHAR(150), Esperado VARCHAR(10), Obtenido VARCHAR(10), Detalle NVARCHAR(300));
GO
/* Procedimiento auxiliar de prueba (temporal): ejecuta @sql como @usuario en @bd y registra PERMITIDO/DENEGADO */
CREATE OR ALTER PROCEDURE #Probar @bd SYSNAME, @usuario SYSNAME, @accion NVARCHAR(150), @sql NVARCHAR(MAX), @esperado VARCHAR(10)
AS
BEGIN
    DECLARE @obt VARCHAR(10), @det NVARCHAR(300) = N'';
    DECLARE @cmd NVARCHAR(MAX) = N'USE ' + QUOTENAME(@bd) + N';
        EXECUTE AS USER = ''' + @usuario + N''';
        BEGIN TRY
            BEGIN TRANSACTION;
            ' + @sql + N';
            IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
            REVERT;
            SET @o = ''PERMITIDO'';
        END TRY
        BEGIN CATCH
            IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
            REVERT;
            SET @o = ''DENEGADO''; SET @d = LEFT(ERROR_MESSAGE(), 300);
        END CATCH';
    EXEC sp_executesql @cmd, N'@o VARCHAR(10) OUTPUT, @d NVARCHAR(300) OUTPUT', @o = @obt OUTPUT, @d = @det OUTPUT;
    INSERT INTO #R (BaseDatos, Usuario, Accion, Esperado, Obtenido, Detalle) VALUES (@bd, @usuario, @accion, @esperado, @obt, @det);
END;
GO
/* ------------------------------ DataSaludPeru ------------------------------ */
EXEC #Probar 'DataSaludPeru', 'usr_demo_analista', N'Leer datos validados',                     N'SELECT TOP 1 * FROM dbo.Genoma2021_Validado', 'PERMITIDO';
EXEC #Probar 'DataSaludPeru', 'usr_demo_analista', N'Leer staging sin validar (Raw)',           N'SELECT TOP 1 * FROM dbo.Genoma2021_Raw', 'DENEGADO';
EXEC #Probar 'DataSaludPeru', 'usr_demo_analista', N'Leer log de auditoria',                    N'SELECT TOP 1 * FROM dbo.LogAuditoriaGenoma', 'DENEGADO';
EXEC #Probar 'DataSaludPeru', 'usr_demo_analista', N'Modificar un registro',                    N'UPDATE TOP (1) dbo.Genoma2021_Validado SET RESULTADO = RESULTADO', 'DENEGADO';
EXEC #Probar 'DataSaludPeru', 'usr_demo_analista', N'Ejecutar la ingesta',                      N'EXEC dbo.usp_IngestarGenoma2021', 'DENEGADO';
EXEC #Probar 'DataSaludPeru', 'usr_demo_auditor',  N'Leer log de auditoria',                    N'SELECT TOP 1 * FROM dbo.LogAuditoriaGenoma', 'PERMITIDO';
EXEC #Probar 'DataSaludPeru', 'usr_demo_auditor',  N'Leer rechazos',                            N'SELECT TOP 1 * FROM dbo.Genoma2021_Rechazado', 'PERMITIDO';
EXEC #Probar 'DataSaludPeru', 'usr_demo_auditor',  N'Leer datos de pacientes',                  N'SELECT TOP 1 * FROM dbo.Genoma2021_Validado', 'DENEGADO';
EXEC #Probar 'DataSaludPeru', 'usr_demo_auditor',  N'Borrar el log de auditoria',               N'DELETE FROM dbo.LogAuditoriaGenoma', 'DENEGADO';
EXEC #Probar 'DataSaludPeru', 'usr_demo_administrador', N'Modificar un registro validado',      N'UPDATE TOP (1) dbo.Genoma2021_Validado SET RESULTADO = RESULTADO', 'PERMITIDO';
EXEC #Probar 'DataSaludPeru', 'usr_demo_administrador', N'Ejecutar el diagnostico de calidad',  N'EXEC dbo.usp_ValidarGenoma2021', 'PERMITIDO';
EXEC #Probar 'DataSaludPeru', 'usr_demo_administrador', N'Borrar el log de auditoria',          N'DELETE FROM dbo.LogAuditoriaGenoma', 'DENEGADO';
EXEC #Probar 'DataSaludPeru', 'usr_demo_administrador', N'Alterar el log de auditoria',         N'UPDATE dbo.LogAuditoriaGenoma SET FilasAfectadas = 0', 'DENEGADO';
/* ---------------------------- DW_DataSaludPeru ----------------------------- */
EXEC #Probar 'DW_DataSaludPeru', 'usr_demo_analista', N'Consultar hechos y dimensiones (KPI)',  N'SELECT COUNT(*) FROM dw.FactMuestraGenomica f JOIN dw.DimLinaje l ON l.SK_LINAJE = f.SK_LINAJE', 'PERMITIDO';
EXEC #Probar 'DW_DataSaludPeru', 'usr_demo_analista', N'Consultar vista plana BI',              N'SELECT TOP 1 * FROM dw.vw_MuestraGenomica_Plana', 'PERMITIDO';
EXEC #Probar 'DW_DataSaludPeru', 'usr_demo_analista', N'Leer staging del ETL',                  N'SELECT TOP 1 * FROM stg.LineaCruda', 'DENEGADO';
EXEC #Probar 'DW_DataSaludPeru', 'usr_demo_analista', N'Leer rechazos del ETL',                 N'SELECT TOP 1 * FROM etl.RegistroRechazado', 'DENEGADO';
EXEC #Probar 'DW_DataSaludPeru', 'usr_demo_analista', N'Insertar en una dimension',             N'INSERT INTO dw.DimInstitucion (INSTITUCION) VALUES (N''X'')', 'DENEGADO';
EXEC #Probar 'DW_DataSaludPeru', 'usr_demo_auditor',  N'Leer log del ETL',                      N'SELECT TOP 1 * FROM etl.LogEjecucion', 'PERMITIDO';
EXEC #Probar 'DW_DataSaludPeru', 'usr_demo_auditor',  N'Leer hechos del DW',                    N'SELECT TOP 1 * FROM dw.FactMuestraGenomica', 'DENEGADO';
EXEC #Probar 'DW_DataSaludPeru', 'usr_demo_auditor',  N'Ejecutar el ETL',                       N'EXEC etl.usp_ETL_DimTiempo', 'DENEGADO';
EXEC #Probar 'DW_DataSaludPeru', 'usr_demo_administrador', N'Ejecutar proceso ETL (DimTiempo)', N'EXEC etl.usp_ETL_DimTiempo', 'PERMITIDO';
EXEC #Probar 'DW_DataSaludPeru', 'usr_demo_administrador', N'Borrar el log del ETL',            N'DELETE FROM etl.LogEjecucion', 'DENEGADO';
EXEC #Probar 'DW_DataSaludPeru', 'usr_demo_administrador', N'Alterar auditoria de hechos',      N'UPDATE etl.HechoCambio SET VALOR_NUEVO = VALOR_NUEVO', 'DENEGADO';
GO
/* ------------------------- Enmascaramiento (DDM) --------------------------- */
DECLARE @uuid_an NVARCHAR(100), @edad_an NVARCHAR(50), @ubi_an NVARCHAR(50), @uuid_ad NVARCHAR(100), @edad_ad NVARCHAR(50), @ubi_ad NVARCHAR(50);
USE DataSaludPeru;
EXECUTE AS USER = 'usr_demo_analista';
SELECT TOP 1 @uuid_an = UUID, @edad_an = EDAD, @ubi_an = UBIGEO_PACIENTE FROM dbo.Genoma2021_Validado WHERE UUID <> N'NULL' ORDER BY UUID;
REVERT;
EXECUTE AS USER = 'usr_demo_administrador';
SELECT TOP 1 @uuid_ad = UUID, @edad_ad = EDAD, @ubi_ad = UBIGEO_PACIENTE FROM dbo.Genoma2021_Validado WHERE UUID <> N'NULL' ORDER BY UUID;
REVERT;
INSERT INTO #R (BaseDatos, Usuario, Accion, Esperado, Obtenido, Detalle)
VALUES ('DataSaludPeru', 'usr_demo_analista', N'Ve UUID/EDAD/UBIGEO enmascarados', 'MASCARA',
        CASE WHEN @uuid_an = N'xxxx' AND @edad_an = N'xxxx' AND @ubi_an LIKE N'__XXXX' THEN 'MASCARA' ELSE 'EXPUESTO' END,
        N'analista ve: UUID=' + @uuid_an + N' EDAD=' + @edad_an + N' UBIGEO=' + @ubi_an),
       ('DataSaludPeru', 'usr_demo_administrador', N'Ve los datos completos (UNMASK)', 'COMPLETO',
        CASE WHEN @uuid_ad NOT LIKE N'xxxx' AND @ubi_ad NOT LIKE N'%XXXX' THEN 'COMPLETO' ELSE 'MASCARA' END,
        N'administrador: valores reales visibles (no se imprimen en esta salida)');
GO
DECLARE @uuid_dw NVARCHAR(100), @reg NVARCHAR(4000);
USE DW_DataSaludPeru;
EXECUTE AS USER = 'usr_demo_analista';
SELECT TOP 1 @uuid_dw = UUID FROM dw.FactMuestraGenomica WHERE UUID IS NOT NULL;
REVERT;
EXECUTE AS USER = 'usr_demo_auditor';
SELECT TOP 1 @reg = REGISTRO FROM etl.RegistroRechazado;
REVERT;
INSERT INTO #R (BaseDatos, Usuario, Accion, Esperado, Obtenido, Detalle)
VALUES ('DW_DataSaludPeru', 'usr_demo_analista', N'Ve el UUID (dimension degenerada) enmascarado', 'MASCARA',
        CASE WHEN @uuid_dw = N'xxxx' THEN 'MASCARA' ELSE 'EXPUESTO' END, N'analista ve UUID=' + ISNULL(@uuid_dw, N'(sin filas)')),
       ('DW_DataSaludPeru', 'usr_demo_auditor', N'Ve la fila rechazada enmascarada', 'MASCARA',
        CASE WHEN @reg = N'[REGISTRO ENMASCARADO]' OR @reg IS NULL THEN 'MASCARA' ELSE 'EXPUESTO' END, N'auditor ve REGISTRO=' + ISNULL(@reg, N'(sin filas)'));
GO
/* ---------------------- Auditoria (SQL Server Audit) ----------------------- */
WAITFOR DELAY '00:00:02';   -- QUEUE_DELAY = 1 s: deja que se escriban los eventos de las pruebas
DECLARE @eventos INT = (
    SELECT COUNT(*) FROM sys.fn_get_audit_file(
        (SELECT log_file_path + N'Audit_DataSalud_Acceso*.sqlaudit' FROM sys.server_file_audits WHERE name = 'Audit_DataSalud_Acceso'), DEFAULT, DEFAULT)
    WHERE database_principal_name = 'usr_demo_analista' AND object_name = 'Genoma2021_Validado' AND action_id = 'SL'
      AND event_time >= DATEADD(MINUTE, -10, SYSUTCDATETIME()));
INSERT INTO #R (BaseDatos, Usuario, Accion, Esperado, Obtenido, Detalle)
VALUES ('DataSaludPeru', 'usr_demo_analista', N'Su lectura de datos de pacientes queda auditada', 'AUDITADO',
        CASE WHEN @eventos > 0 THEN 'AUDITADO' ELSE 'SIN_TRAZA' END, CONCAT(N'eventos SELECT registrados: ', @eventos));
GO
SELECT Id, BaseDatos, Usuario, Accion, Esperado, Obtenido, RESULTADO = CASE WHEN Esperado = Obtenido THEN 'PASA' ELSE 'FALLA' END, Detalle
FROM #R ORDER BY Id;
SELECT Total = COUNT(*), Pasan = SUM(CASE WHEN Esperado = Obtenido THEN 1 ELSE 0 END),
       Fallan = SUM(CASE WHEN Esperado <> Obtenido THEN 1 ELSE 0 END) FROM #R;
GO
