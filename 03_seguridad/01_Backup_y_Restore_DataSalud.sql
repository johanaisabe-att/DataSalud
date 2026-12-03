/* ============================================================================
   DataSalud Peru - Backup y Restore de SQL Server (T-SQL)
   Bases respaldadas (nombres reales segun los scripts del proyecto):
     DataSaludPeru     -> base relacional: dimensiones/hechos, tablas de calidad y objetos de automatizacion
     DW_DataSaludPeru  -> Data Warehouse (esquemas dw, etl y stg)
   Estrategia aprobada: backup COMPLETO de ambas bases (CHECKSUM, STATS = 10) + un backup
   DIFERENCIAL de DataSaludPeru. Sin backups de log: no se justifican con datos estaticos.
   Modelo de recuperacion: SIMPLE (ver seccion 2).
   Ejecucion: SSMS, conectado a la instancia, abrir este archivo y ejecutarlo completo (F5).
   Estado: ejecutado y probado en SQL Server (18/11/2026); evidencia en informe, seccion 1.3. Revisar la salida de cada seccion.
   Seguridad: la restauracion crea bases NUEVAS (*_Restaurada); nunca sobrescribe las originales.
   ============================================================================ */
USE master;
SET NOCOUNT ON;

/* ---------------------------------------------------------------------------
   0. PARAMETROS
   @RutaBackup: carpeta donde se escriben los .bak. Por defecto, la carpeta del repositorio del equipo.
   IMPORTANTE: el servicio de SQL Server debe tener permiso de escritura en esa carpeta. Si aparece el
   error del sistema operativo 5 (acceso denegado), ponga @RutaBackup = NULL: se usara la carpeta de backups
   por defecto de la instancia y luego copie los .bak a 03_seguridad\backup.
   --------------------------------------------------------------------------- */
DECLARE @RutaBackup      NVARCHAR(260) = N'C:\Users\johan\OneDrive\Desktop\DataSalud_CIIN1021P_EF_REPO\03_seguridad\backup\';
DECLARE @CambiarASimple  BIT = 1;   -- 1 = poner SIMPLE si la base esta en FULL (ver seccion 2)
DECLARE @HacerRestauracionDePrueba BIT = 1;  -- 1 = restaura copias *_Restaurada para comprobar los backups

DECLARE @Db1 SYSNAME = N'DataSaludPeru';
DECLARE @Db2 SYSNAME = N'DW_DataSaludPeru';

IF @RutaBackup IS NULL SET @RutaBackup = CAST(SERVERPROPERTY('InstanceDefaultBackupPath') AS NVARCHAR(260));
IF RIGHT(@RutaBackup, 1) <> N'\' SET @RutaBackup += N'\';

DECLARE @Sello NVARCHAR(13) = FORMAT(SYSDATETIME(), 'yyyyMMdd_HHmm');   -- evita sobrescribir backups anteriores
DECLARE @Full1 NVARCHAR(400) = @RutaBackup + @Db1 + N'_FULL_' + @Sello + N'.bak';
DECLARE @Full2 NVARCHAR(400) = @RutaBackup + @Db2 + N'_FULL_' + @Sello + N'.bak';
DECLARE @Diff1 NVARCHAR(400) = @RutaBackup + @Db1 + N'_DIFF_' + @Sello + N'.bak';
DECLARE @Nombre NVARCHAR(128);

/* Comprobacion previa: ambas bases deben existir. No se inventa nada. */
IF DB_ID(@Db1) IS NULL OR DB_ID(@Db2) IS NULL
    THROW 50010, 'Falta DataSaludPeru o DW_DataSaludPeru en esta instancia. Verifique los nombres con sys.databases.', 1;

/* ---------------------------------------------------------------------------
   1. BACKUP: MODELO DE RECUPERACION ACTUAL
   --------------------------------------------------------------------------- */
SELECT name AS BaseDeDatos, recovery_model_desc AS ModeloDeRecuperacion
FROM sys.databases WHERE name IN (@Db1, @Db2);

/* ---------------------------------------------------------------------------
   2. BACKUP: CONFIGURAR EL MODELO DE RECUPERACION (solo si corresponde)
   Una base nueva hereda FULL de la base model. En FULL el log solo se libera con backups de log;
   como este proyecto no los hace (datos estaticos, sin transacciones continuas), FULL haria crecer el
   log sin beneficio. SIMPLE conserva todo lo necesario: backups completos y diferenciales.
   Si desea recuperacion a un punto en el tiempo, ponga @CambiarASimple = 0 y programe backups de log.
   --------------------------------------------------------------------------- */
IF @CambiarASimple = 1
BEGIN
    IF EXISTS (SELECT 1 FROM sys.databases WHERE name = @Db1 AND recovery_model_desc = 'FULL')
        ALTER DATABASE DataSaludPeru SET RECOVERY SIMPLE;
    IF EXISTS (SELECT 1 FROM sys.databases WHERE name = @Db2 AND recovery_model_desc = 'FULL')
        ALTER DATABASE DW_DataSaludPeru SET RECOVERY SIMPLE;
END;

/* ---------------------------------------------------------------------------
   3. BACKUP COMPLETO de ambas bases. INIT sobrescribe solo el archivo de este sello de tiempo.
   --------------------------------------------------------------------------- */
SET @Nombre = N'Backup completo ' + @Db1;
BACKUP DATABASE @Db1 TO DISK = @Full1 WITH INIT, NAME = @Nombre, CHECKSUM, STATS = 10;

SET @Nombre = N'Backup completo ' + @Db2;
BACKUP DATABASE @Db2 TO DISK = @Full2 WITH INIT, NAME = @Nombre, CHECKSUM, STATS = 10;

/* ---------------------------------------------------------------------------
   4. BACKUP DIFERENCIAL de DataSaludPeru: guarda solo lo cambiado desde el ultimo completo.
   Requiere que el completo (seccion 3) ya exista. Para restaurar se necesita el completo + el diferencial.
   --------------------------------------------------------------------------- */
SET @Nombre = N'Backup diferencial ' + @Db1;
BACKUP DATABASE @Db1 TO DISK = @Diff1 WITH DIFFERENTIAL, INIT, NAME = @Nombre, CHECKSUM, STATS = 10;

/* ---------------------------------------------------------------------------
   5. VERIFICACION de los tres archivos y consulta de su estructura (nombres logicos y rutas)
   --------------------------------------------------------------------------- */
RESTORE VERIFYONLY FROM DISK = @Full1 WITH CHECKSUM;
RESTORE VERIFYONLY FROM DISK = @Full2 WITH CHECKSUM;
RESTORE VERIFYONLY FROM DISK = @Diff1 WITH CHECKSUM;
RESTORE FILELISTONLY FROM DISK = @Full1;
RESTORE FILELISTONLY FROM DISK = @Full2;

/* Registro de lo ejecutado (msdb guarda el historial de backups) */
SELECT TOP (10) database_name AS BaseDeDatos, type AS Tipo, backup_finish_date AS Fin,
       CAST(backup_size / 1048576.0 AS DECIMAL(10,2)) AS TamanoMB, has_backup_checksums AS ConChecksum
FROM msdb.dbo.backupset
WHERE database_name IN (@Db1, @Db2)
ORDER BY backup_finish_date DESC;   -- Tipo: D = completo, I = diferencial

/* ---------------------------------------------------------------------------
   6. RESTORE DE PRUEBA (no toca las bases originales)
   Crea DataSaludPeru_Restaurada y DW_DataSaludPeru_Restaurada. Los archivos MDF y LDF se ubican en las
   carpetas de datos y log por defecto de la instancia (no se inventan rutas). MOVE usa los nombres
   logicos reales leidos de sys.master_files; coinciden con los de RESTORE FILELISTONLY.
   Si una base *_Restaurada ya existe, el script se detiene y no la sobrescribe.
   --------------------------------------------------------------------------- */
IF @HacerRestauracionDePrueba = 1
BEGIN
    DECLARE @RutaDatos NVARCHAR(260) = CAST(SERVERPROPERTY('InstanceDefaultDataPath') AS NVARCHAR(260));
    DECLARE @RutaLog   NVARCHAR(260) = CAST(SERVERPROPERTY('InstanceDefaultLogPath')  AS NVARCHAR(260));
    DECLARE @R1 SYSNAME = @Db1 + N'_Restaurada';
    DECLARE @R2 SYSNAME = @Db2 + N'_Restaurada';
    DECLARE @LnDatos SYSNAME, @LnLog SYSNAME, @Mdf NVARCHAR(400), @Ldf NVARCHAR(400);

    IF DB_ID(@R1) IS NOT NULL OR DB_ID(@R2) IS NOT NULL
        THROW 50011, 'Ya existe una base *_Restaurada. Elimine o renombre la copia de prueba antes de repetir; no se sobrescribe.', 1;

    /* --- DataSaludPeru: completo (NORECOVERY) + diferencial (RECOVERY) --- */
    IF (SELECT COUNT(*) FROM sys.master_files WHERE database_id = DB_ID(@Db1) AND type IN (0, 1)) <> 2
        THROW 50012, 'DataSaludPeru tiene mas de un archivo de datos o de log: ajuste los MOVE segun RESTORE FILELISTONLY.', 1;
    SELECT @LnDatos = MAX(CASE WHEN type = 0 THEN name END), @LnLog = MAX(CASE WHEN type = 1 THEN name END)
    FROM sys.master_files WHERE database_id = DB_ID(@Db1);
    SET @Mdf = @RutaDatos + @R1 + N'.mdf';
    SET @Ldf = @RutaLog   + @R1 + N'_log.ldf';
    RESTORE DATABASE @R1 FROM DISK = @Full1
        WITH FILE = 1, MOVE @LnDatos TO @Mdf, MOVE @LnLog TO @Ldf, NORECOVERY, CHECKSUM, STATS = 10;
    RESTORE DATABASE @R1 FROM DISK = @Diff1
        WITH FILE = 1, RECOVERY, CHECKSUM, STATS = 10;

    /* --- DW_DataSaludPeru: solo completo --- */
    IF (SELECT COUNT(*) FROM sys.master_files WHERE database_id = DB_ID(@Db2) AND type IN (0, 1)) <> 2
        THROW 50013, 'DW_DataSaludPeru tiene mas de un archivo de datos o de log: ajuste los MOVE segun RESTORE FILELISTONLY.', 1;
    SELECT @LnDatos = MAX(CASE WHEN type = 0 THEN name END), @LnLog = MAX(CASE WHEN type = 1 THEN name END)
    FROM sys.master_files WHERE database_id = DB_ID(@Db2);
    SET @Mdf = @RutaDatos + @R2 + N'.mdf';
    SET @Ldf = @RutaLog   + @R2 + N'_log.ldf';
    RESTORE DATABASE @R2 FROM DISK = @Full2
        WITH FILE = 1, MOVE @LnDatos TO @Mdf, MOVE @LnLog TO @Ldf, RECOVERY, CHECKSUM, STATS = 10;

    /* -----------------------------------------------------------------------
       7. COMPROBACION: mismas tablas y filas en la original y en la copia restaurada
       ----------------------------------------------------------------------- */
    DECLARE @sql NVARCHAR(MAX) = N'';
    SELECT @sql += N'SELECT N''' + d.n + N''' AS BaseDeDatos, COUNT(DISTINCT t.object_id) AS Tablas, SUM(p.rows) AS Filas FROM '
                 + QUOTENAME(d.n) + N'.sys.tables t JOIN ' + QUOTENAME(d.n) + N'.sys.partitions p ON p.object_id = t.object_id AND p.index_id IN (0,1) UNION ALL '
    FROM (VALUES (@Db1), (@R1), (@Db2), (@R2)) d(n);
    SET @sql = LEFT(@sql, LEN(@sql) - 10);   -- quita el ultimo UNION ALL
    EXEC sys.sp_executesql @sql;

    DBCC CHECKDB (@R1) WITH NO_INFOMSGS;
    DBCC CHECKDB (@R2) WITH NO_INFOMSGS;
END;

/* ---------------------------------------------------------------------------
   8. LIMPIEZA DE LA PRUEBA (destructivo: ejecutar solo con autorizacion y a mano)
   DROP DATABASE DataSaludPeru_Restaurada;
   DROP DATABASE DW_DataSaludPeru_Restaurada;
   --------------------------------------------------------------------------- */
