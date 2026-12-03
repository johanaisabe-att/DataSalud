/* ============================================================================
   Modulo 06: carga IDEMPOTENTE de dbo.Genoma2021_Raw (evita duplicar al recargar).

   Problema que corrige: la carga documentada en el modulo 01 era un BULK INSERT manual que AÑADE filas;
   el TRUNCATE previo era un paso aparte que habia que recordar. Ejecutado dos veces, Raw quedo con
   12 742 filas (6 371 x 2).

   Solucion: dbo.usp_CargarGenoma2021_Raw
     1. Calcula el SHA-256 del archivo. Si ese mismo archivo ya se cargo completo y Raw conserva sus filas,
        NO vuelve a cargar (registra OMITIDO_SIN_CAMBIOS). @Forzar = 1 obliga a recargar.
     2. Carga con reemplazo: TRUNCATE + BULK INSERT dentro de UNA transaccion. Si algo falla, ROLLBACK:
        Raw vuelve a su estado anterior (TRUNCATE es transaccional en SQL Server).
     3. Cuenta en el propio archivo las filas de datos (lineas que empiezan con una fecha AAAAMMDD) y deriva
        LASTROW: deja fuera la linea vacia y el pie "(6371 row(s) affected)" sin depender de un 6372 fijo.
        Despues verifica que Raw tenga exactamente esas filas.
     4. Registra cada intento en dbo.ControlCargaGenoma (archivo, hash, filas, resultado, usuario, fecha).

   Requisito: la cuenta del servicio de SQL Server (NT Service\MSSQLSERVER) debe poder leer el archivo.
   Dependencias: modulo 01.
   ============================================================================ */
USE DataSaludPeru;
GO
IF OBJECT_ID(N'dbo.ControlCargaGenoma') IS NULL
CREATE TABLE dbo.ControlCargaGenoma(
    IdCarga        INT IDENTITY(1,1) CONSTRAINT PK_ControlCargaGenoma PRIMARY KEY,
    Archivo        NVARCHAR(400) NOT NULL,
    HashSHA256     CHAR(64)      NULL,
    FilasEsperadas INT           NULL,
    FilasCargadas  INT           NULL,
    Resultado      VARCHAR(25)   NOT NULL,   -- CARGADO | OMITIDO_SIN_CAMBIOS | ERROR
    Mensaje        NVARCHAR(400) NULL,
    UsuarioSQL     NVARCHAR(128) NOT NULL CONSTRAINT DF_CCG_Usuario DEFAULT (ORIGINAL_LOGIN()),
    FechaHora      DATETIME2(0)  NOT NULL CONSTRAINT DF_CCG_Fecha DEFAULT (SYSDATETIME()),
    CONSTRAINT CK_CCG_Resultado CHECK (Resultado IN ('CARGADO', 'OMITIDO_SIN_CAMBIOS', 'ERROR'))
);
GO
CREATE OR ALTER PROCEDURE dbo.usp_CargarGenoma2021_Raw
    @RutaCsv NVARCHAR(400),
    @Forzar  BIT = 0
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @hash CHAR(64), @esperadas INT, @cargadas INT, @sql NVARCHAR(MAX), @msg NVARCHAR(400);

    -- la ruta se concatena en SQL dinamico (BULK INSERT no acepta variables): se rechaza cualquier comilla
    IF @RutaCsv IS NULL OR CHARINDEX('''', @RutaCsv) > 0
        THROW 50020, 'Ruta de archivo no valida.', 1;

    BEGIN TRY
        /* 1) Huella del archivo y filas de datos esperadas, leidas del propio archivo */
        SET @sql = N'SELECT @h = CONVERT(CHAR(64), HASHBYTES(''SHA2_256'', BulkColumn), 2)
                     FROM OPENROWSET(BULK N''' + @RutaCsv + N''', SINGLE_BLOB) AS a;
                     SELECT @e = COUNT(*)
                     FROM OPENROWSET(BULK N''' + @RutaCsv + N''', SINGLE_CLOB) AS a
                     CROSS APPLY STRING_SPLIT(REPLACE(a.BulkColumn, CHAR(13), ''''), CHAR(10)) s
                     WHERE s.value LIKE ''[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]|%'';';
        EXEC sp_executesql @sql, N'@h CHAR(64) OUTPUT, @e INT OUTPUT', @h = @hash OUTPUT, @e = @esperadas OUTPUT;
        IF @esperadas = 0 THROW 50022, 'El archivo no contiene filas de datos.', 1;

        /* 2) Control de recarga: mismo archivo ya cargado completo -> no se toca Raw */
        IF @Forzar = 0
           AND EXISTS (SELECT 1 FROM dbo.ControlCargaGenoma
                       WHERE IdCarga = (SELECT MAX(IdCarga) FROM dbo.ControlCargaGenoma WHERE Resultado = 'CARGADO')
                         AND HashSHA256 = @hash)
           AND (SELECT COUNT(*) FROM dbo.Genoma2021_Raw) = @esperadas
        BEGIN
            INSERT INTO dbo.ControlCargaGenoma (Archivo, HashSHA256, FilasEsperadas, FilasCargadas, Resultado, Mensaje)
            VALUES (@RutaCsv, @hash, @esperadas, @esperadas, 'OMITIDO_SIN_CAMBIOS', N'El archivo ya estaba cargado; Raw no se modifico.');
            SELECT Resultado = 'OMITIDO_SIN_CAMBIOS', FilasEnRaw = @esperadas, HashSHA256 = @hash;
            RETURN;
        END;

        /* 3) Carga con reemplazo, atomica. LASTROW = cabecera + filas de datos */
        BEGIN TRANSACTION;
            TRUNCATE TABLE dbo.Genoma2021_Raw;
            SET @sql = N'BULK INSERT dbo.Genoma2021_Raw FROM N''' + @RutaCsv + N'''
                         WITH (FIRSTROW = 2, LASTROW = ' + CAST(@esperadas + 1 AS NVARCHAR(10)) + N',
                               FIELDTERMINATOR = ''|'', ROWTERMINATOR = ''0x0d0a'', CODEPAGE = ''65001'', TABLOCK);';
            EXEC (@sql);
            SET @cargadas = (SELECT COUNT(*) FROM dbo.Genoma2021_Raw);
            IF @cargadas <> @esperadas
            BEGIN
                SET @msg = CONCAT(N'Conciliacion fallida: el archivo tiene ', @esperadas, N' filas de datos y se cargaron ', @cargadas, N'.');
                THROW 50021, @msg, 1;
            END;
            INSERT INTO dbo.ControlCargaGenoma (Archivo, HashSHA256, FilasEsperadas, FilasCargadas, Resultado, Mensaje)
            VALUES (@RutaCsv, @hash, @esperadas, @cargadas, 'CARGADO',
                    CASE WHEN @Forzar = 1 THEN N'Recarga forzada (reemplazo completo).' ELSE N'Carga con reemplazo completo.' END);
        COMMIT TRANSACTION;
        SELECT Resultado = 'CARGADO', FilasEnRaw = @cargadas, HashSHA256 = @hash;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;          -- Raw vuelve a como estaba antes de la llamada
        SET @msg = LEFT(ERROR_MESSAGE(), 400);
        INSERT INTO dbo.ControlCargaGenoma (Archivo, HashSHA256, FilasEsperadas, FilasCargadas, Resultado, Mensaje)
        VALUES (@RutaCsv, @hash, @esperadas, NULL, 'ERROR', @msg);
        THROW;
    END CATCH
END;
GO
/* ---------------------------------------------------------------------------
   USO (ajustar la ruta). Ejecutarlo varias veces NO duplica:
     EXEC dbo.usp_CargarGenoma2021_Raw @RutaCsv = N'C:\Users\johan\OneDrive\Desktop\DataSalud_CIIN1021P_EF_REPO\01_datos\pmGenoma_25Septiembre2021.csv';
   Recarga forzada (por ejemplo, si se sospecha que Raw fue alterada):
     EXEC dbo.usp_CargarGenoma2021_Raw @RutaCsv = N'...', @Forzar = 1;
   Historial:
     SELECT * FROM dbo.ControlCargaGenoma ORDER BY IdCarga DESC;
   --------------------------------------------------------------------------- */
