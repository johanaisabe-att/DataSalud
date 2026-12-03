/* ============================================================================
   Modulo 04: triggers sobre dbo.Genoma2021_Validado. Estado: ejecutado en SQL Server (18/11/2026); evidencia en informe, Figura 1.2-4.
   Dependencias: 01, 02. Ejecutar despues de la ingesta (03) para no auditar la carga masiva
   o, si se desea auditarla, antes (generara una sola fila de log con 6 371 filas afectadas).
   ============================================================================ */
USE DataSaludPeru;
GO
/* trg_AuditoriaGenoma: AFTER INSERT, UPDATE, DELETE. Registra operacion, fecha/hora, login y filas.
   Limite: corre dentro de la transaccion del DML; si esta se revierte, el log tambien. */
CREATE OR ALTER TRIGGER dbo.trg_AuditoriaGenoma
ON dbo.Genoma2021_Validado
AFTER INSERT, UPDATE, DELETE
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Operacion VARCHAR(10), @Filas INT;
    IF EXISTS (SELECT 1 FROM inserted) AND EXISTS (SELECT 1 FROM deleted)
        SELECT @Operacion = 'UPDATE', @Filas = COUNT(*) FROM inserted;
    ELSE IF EXISTS (SELECT 1 FROM inserted)
        SELECT @Operacion = 'INSERT', @Filas = COUNT(*) FROM inserted;
    ELSE IF EXISTS (SELECT 1 FROM deleted)
        SELECT @Operacion = 'DELETE', @Filas = COUNT(*) FROM deleted;
    ELSE
        RETURN;
    INSERT INTO dbo.LogAuditoriaGenoma (Operacion, FechaHora, UsuarioSQL, FilasAfectadas)
    VALUES (@Operacion, SYSDATETIME(), ORIGINAL_LOGIN(), @Filas);
END;
GO
/* trg_IntegridadGenoma: AFTER INSERT, UPDATE. Rechaza filas con FECHA_CORTE o FECHA_MUESTRA invalidas
   (muestra posterior al corte), edad fuera de 0-120 o UBIGEO que no tenga 6 digitos. */
CREATE OR ALTER TRIGGER dbo.trg_IntegridadGenoma
ON dbo.Genoma2021_Validado
AFTER INSERT, UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    IF EXISTS (SELECT 1 FROM inserted
               WHERE TRY_CONVERT(DATE, FECHA_CORTE, 112) IS NULL
                  OR TRY_CONVERT(DATE, FECHA_MUESTRA, 112) IS NULL
                  OR TRY_CONVERT(DATE, FECHA_MUESTRA, 112) > TRY_CONVERT(DATE, FECHA_CORTE, 112)
                  OR dbo.fn_EdadValida(EDAD) = 0
                  OR LEN(LTRIM(RTRIM(UBIGEO_PACIENTE))) <> 6 OR UBIGEO_PACIENTE LIKE '%[^0-9]%')
        THROW 50002, 'Error: el registro contiene datos invalidos.', 1;
END;
GO
