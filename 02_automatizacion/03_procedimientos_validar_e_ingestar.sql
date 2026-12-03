/* ============================================================================
   Modulo 03: procedimientos de validacion e ingesta del corte 2021.
   Estado: ejecutado en SQL Server (18/11/2026); evidencia en informe, Figuras 1.2-3 y 1.2-4.
   02/12/2026: corregido el tramo del SAVE TRANSACTION y agregada la prueba T9 que lo fuerza. Dependencias: 01 y 02.
   Reglas (derivadas del perfilado, informe 1.1.4):
     FILA_MALFORMADA     FECHA_CORTE no convertible (AAAAMMDD)       PC-01
     FECHA_MUESTRA       no convertible o posterior al corte          PC-06
     EDAD_INVALIDA       no entera o fuera de 0-120 (fn_EdadValida)
     UBIGEO_INVALIDO     longitud distinta de 6 o no numerico         PC-03
   Advertencia sin rechazo: UUID nulo ('NULL' o vacio), 109 filas (PC-02): se conserva el registro.
   ============================================================================ */
USE DataSaludPeru;
GO
/* usp_ValidarGenoma2021: diagnostica Genoma2021_Raw SIN modificarla. Devuelve una fila por problema. */
CREATE OR ALTER PROCEDURE dbo.usp_ValidarGenoma2021
AS
BEGIN
    SET NOCOUNT ON;
    BEGIN TRY
        ;WITH x AS (
            SELECT *,
                   TRY_CONVERT(DATE, FECHA_CORTE, 112)   AS fc,
                   TRY_CONVERT(DATE, FECHA_MUESTRA, 112) AS fm
            FROM dbo.Genoma2021_Raw)
        SELECT Problema, COUNT(*) AS Filas
        FROM (
            SELECT 'FILA_MALFORMADA' AS Problema FROM x WHERE fc IS NULL
            UNION ALL SELECT 'FECHA_MUESTRA_INVALIDA' FROM x WHERE fc IS NOT NULL AND (fm IS NULL OR fm > fc)
            UNION ALL SELECT 'EDAD_INVALIDA' FROM x WHERE fc IS NOT NULL AND dbo.fn_EdadValida(EDAD) = 0
            UNION ALL SELECT 'UBIGEO_INVALIDO' FROM x WHERE fc IS NOT NULL
                       AND (LEN(LTRIM(RTRIM(UBIGEO_PACIENTE))) <> 6 OR UBIGEO_PACIENTE LIKE '%[^0-9]%')
            UNION ALL SELECT 'ADVERTENCIA_UUID_NULO' FROM x WHERE fc IS NOT NULL
                       AND (UUID IS NULL OR LTRIM(RTRIM(UUID)) IN (N'', N'NULL'))
        ) p
        GROUP BY Problema;
    END TRY
    BEGIN CATCH
        THROW;
    END CATCH
END;
GO
/* usp_IngestarGenoma2021: copia a Genoma2021_Validado solo las filas validas y registra el resto
   en Genoma2021_Rechazado. XACT_ABORT + TRY/CATCH + SAVE TRANSACTION:
   el savepoint permite deshacer solo el registro de rechazos si este paso falla, sin perder la validacion previa.
   Control de segunda carga: THROW 50001 si el destino ya tiene filas. */
CREATE OR ALTER PROCEDURE dbo.usp_IngestarGenoma2021
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @ins INT = 0, @rech INT = 0;
    BEGIN TRY
        BEGIN TRANSACTION;
        IF EXISTS (SELECT 1 FROM dbo.Genoma2021_Validado)
            THROW 50001, 'La ingesta ya fue realizada: Genoma2021_Validado contiene filas.', 1;

        INSERT INTO dbo.Genoma2021_Validado
        SELECT r.*
        FROM dbo.Genoma2021_Raw r
        WHERE TRY_CONVERT(DATE, r.FECHA_CORTE, 112) IS NOT NULL
          AND TRY_CONVERT(DATE, r.FECHA_MUESTRA, 112) IS NOT NULL
          AND TRY_CONVERT(DATE, r.FECHA_MUESTRA, 112) <= TRY_CONVERT(DATE, r.FECHA_CORTE, 112)
          AND dbo.fn_EdadValida(r.EDAD) = 1
          AND LEN(LTRIM(RTRIM(r.UBIGEO_PACIENTE))) = 6 AND r.UBIGEO_PACIENTE NOT LIKE '%[^0-9]%';
        SET @ins = @@ROWCOUNT;

        SAVE TRANSACTION sp_antes_de_rechazos;
        /* CORRECCION EF (02/12/2026): con XACT_ABORT ON cualquier error de ejecucion condena la
           transaccion (XACT_STATE() = -1) y el ROLLBACK al savepoint resulta imposible: el savepoint
           era codigo muerto. En el tramo protegido se desactiva XACT_ABORT, de modo que un error del
           INSERT de rechazos solo termina la sentencia, la transaccion sigue confirmable
           (XACT_STATE() = 1) y se deshace unicamente hasta sp_antes_de_rechazos. Prueba: T9. */
        SET XACT_ABORT OFF;
        BEGIN TRY
            INSERT INTO dbo.Genoma2021_Rechazado (Motivo, FECHA_CORTE, FECHA_MUESTRA, EDAD, UBIGEO_PACIENTE)
            SELECT CASE WHEN TRY_CONVERT(DATE, r.FECHA_CORTE, 112) IS NULL THEN 'FILA_MALFORMADA'
                        WHEN TRY_CONVERT(DATE, r.FECHA_MUESTRA, 112) IS NULL
                          OR TRY_CONVERT(DATE, r.FECHA_MUESTRA, 112) > TRY_CONVERT(DATE, r.FECHA_CORTE, 112) THEN 'FECHA_MUESTRA_INVALIDA'
                        WHEN dbo.fn_EdadValida(r.EDAD) = 0 THEN 'EDAD_INVALIDA'
                        ELSE 'UBIGEO_INVALIDO' END,
                   r.FECHA_CORTE, r.FECHA_MUESTRA, r.EDAD, r.UBIGEO_PACIENTE
            FROM dbo.Genoma2021_Raw r
            WHERE NOT (TRY_CONVERT(DATE, r.FECHA_CORTE, 112) IS NOT NULL
                  AND TRY_CONVERT(DATE, r.FECHA_MUESTRA, 112) IS NOT NULL
                  AND TRY_CONVERT(DATE, r.FECHA_MUESTRA, 112) <= TRY_CONVERT(DATE, r.FECHA_CORTE, 112)
                  AND dbo.fn_EdadValida(r.EDAD) = 1
                  AND LEN(LTRIM(RTRIM(r.UBIGEO_PACIENTE))) = 6 AND r.UBIGEO_PACIENTE NOT LIKE '%[^0-9]%');
            SET @rech = @@ROWCOUNT;
        END TRY
        BEGIN CATCH
            -- Falla el registro de rechazos: se deshace solo ese paso y la ingesta valida se conserva.
            IF XACT_STATE() = 1 ROLLBACK TRANSACTION sp_antes_de_rechazos;
            ELSE THROW;   -- transaccion no confirmable: se propaga al CATCH externo (ROLLBACK total)
            SET @rech = -1;
        END CATCH
        SET XACT_ABORT ON;
        COMMIT TRANSACTION;

        SELECT @ins AS RegistrosInsertados, @rech AS RegistrosRechazados,
               (SELECT COUNT(*) FROM dbo.Genoma2021_Validado) AS TotalValidados;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO
