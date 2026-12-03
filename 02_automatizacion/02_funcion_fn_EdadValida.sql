/* ============================================================================
   Modulo 02: funcion escalar dbo.fn_EdadValida (unica definicion de "edad valida").
   Parametro : @Edad NVARCHAR(50), texto como llega del CSV (columna Edad).
   Retorno   : BIT. 1 si convierte a entero entre 0 y 120; 0 si es NULL, vacia, no numerica o fuera de rango.
   Excepciones: no lanza; TRY_CONVERT devuelve NULL ante dato sucio.
   Resultados esperados: 25 -> 1; -5 -> 0; NULL -> 0; 121 -> 0.
   Estado: ejecutado en SQL Server (18/11/2026); evidencia en informe, Figura 1.2-3. Dependencias: 01.
   ============================================================================ */
USE DataSaludPeru;
GO
CREATE OR ALTER FUNCTION dbo.fn_EdadValida(@Edad NVARCHAR(50))
RETURNS BIT
AS
BEGIN
    DECLARE @n INT = TRY_CONVERT(INT, @Edad);
    RETURN CASE WHEN @n IS NOT NULL AND @n BETWEEN 0 AND 120 THEN 1 ELSE 0 END;
END;
GO
