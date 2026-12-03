/* ============================================================================
   Modulo 05: pruebas. Estado: ejecutado en SQL Server (18/11/2026); T0 a T8 coinciden con lo esperado (Figuras 1.2-2 a 1.2-4). Antes: cargar Genoma2021_Raw (modulo 01).
   Resultados ESPERADOS calculados con python/03_resultados_esperados_automatizacion.py sobre el CSV real.
   Despues de ejecutar, capture cada salida y compare con la columna "esperado".
   ============================================================================ */
USE DataSaludPeru;
GO
-- T0. Carga: esperado Genoma2021_Raw = 6371
SELECT COUNT(*) AS FilasRaw FROM dbo.Genoma2021_Raw;
-- T1. Funcion: esperado 1, 0, 0, 0
SELECT dbo.fn_EdadValida(N'25') AS edad_25, dbo.fn_EdadValida(N'-5') AS edad_menos5,
       dbo.fn_EdadValida(NULL) AS edad_null, dbo.fn_EdadValida(N'121') AS edad_121;
-- T2. Diagnostico: esperado SOLO ADVERTENCIA_UUID_NULO = 109 (el CSV sin pie no tiene otros problemas)
EXEC dbo.usp_ValidarGenoma2021;
-- T2b. Diagnostico con fila de pie: insertar el pie de la exportacion y repetir. Esperado: FILA_MALFORMADA = 1
INSERT INTO dbo.Genoma2021_Raw (FECHA_CORTE) VALUES (N'(6371 row(s) affected)');
EXEC dbo.usp_ValidarGenoma2021;
DELETE FROM dbo.Genoma2021_Raw WHERE FECHA_CORTE LIKE N'%affected%';
-- T3. Ingesta: esperado RegistrosInsertados = 6371, RegistrosRechazados = 0, TotalValidados = 6371
EXEC dbo.usp_IngestarGenoma2021;
-- T4. Segunda ingesta: esperado error 50001 y ROLLBACK (total sigue en 6371)
BEGIN TRY EXEC dbo.usp_IngestarGenoma2021; END TRY
BEGIN CATCH SELECT ERROR_NUMBER() AS Numero, ERROR_MESSAGE() AS Mensaje; END CATCH;
SELECT COUNT(*) AS TotalValidados FROM dbo.Genoma2021_Validado;
-- T5. Auditoria: UPDATE sin cambio de valor; esperado 1 fila UPDATE con FilasAfectadas = 1
UPDATE TOP (1) dbo.Genoma2021_Validado SET RESULTADO = RESULTADO;
SELECT TOP (3) * FROM dbo.LogAuditoriaGenoma ORDER BY IdLog DESC;
-- T6. Integridad (edad): esperado error 50002 y total = 6371
BEGIN TRY
    BEGIN TRAN; UPDATE TOP (1) dbo.Genoma2021_Validado SET EDAD = N'-5'; COMMIT;
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK;
    SELECT ERROR_NUMBER() AS Numero, ERROR_MESSAGE() AS Mensaje;
END CATCH;
-- T7. Integridad (fecha): muestra posterior al corte; esperado error 50002
BEGIN TRY
    BEGIN TRAN; UPDATE TOP (1) dbo.Genoma2021_Validado SET FECHA_MUESTRA = N'20211231'; COMMIT;
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK;
    SELECT ERROR_NUMBER() AS Numero, ERROR_MESSAGE() AS Mensaje;
END CATCH;
-- T8. Recuento final: esperado 6371 (ninguna prueba debe alterar el conjunto validado).
SELECT COUNT(*) AS TotalRegistros FROM dbo.Genoma2021_Validado;
GO
/* T9. SAVEPOINT (agregada 02/12/2026). Fuerza un error SOLO en el registro de rechazos y comprueba que
   se deshace unicamente hasta sp_antes_de_rechazos, conservando la ingesta valida.
   Todo ocurre dentro de una transaccion de prueba que se revierte al final: no deja rastro.
   Esperado: RegistrosInsertados = 6371, RegistrosRechazados = -1 (paso revertido),
             Validado dentro de la prueba = 6371, Rechazado dentro de la prueba = 0,
             y despues del ROLLBACK de la prueba: Validado = 6371, sin restriccion temporal. */
SET XACT_ABORT OFF;
BEGIN TRANSACTION prueba_t9;
    DELETE FROM dbo.Genoma2021_Validado;                                     -- destino vacio para reingestar
    INSERT INTO dbo.Genoma2021_Raw (FECHA_CORTE) VALUES (N'(6371 row(s) affected)'); -- genera 1 rechazo
    ALTER TABLE dbo.Genoma2021_Rechazado WITH NOCHECK
        ADD CONSTRAINT CK_T9_ForzarError CHECK (Motivo <> 'FILA_MALFORMADA'); -- el INSERT de rechazos fallara
    EXEC dbo.usp_IngestarGenoma2021;
    SELECT 'T9 dentro de la prueba' AS Prueba,
           (SELECT COUNT(*) FROM dbo.Genoma2021_Validado) AS Validado,
           (SELECT COUNT(*) FROM dbo.Genoma2021_Rechazado) AS Rechazado,
           @@TRANCOUNT AS TransaccionesAbiertas;
ROLLBACK TRANSACTION prueba_t9;
SELECT 'T9 despues del ROLLBACK' AS Prueba,
       (SELECT COUNT(*) FROM dbo.Genoma2021_Validado) AS Validado,
       (SELECT COUNT(*) FROM sys.check_constraints WHERE name = 'CK_T9_ForzarError') AS RestriccionTemporal;
GO
