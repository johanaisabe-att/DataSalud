# -*- coding: utf-8 -*-
"""
DataSalud Perú - Resultados ESPERADOS de los objetos SQL de automatización (sql/automatizacion).
Aplica en pandas las mismas reglas de usp_ValidarGenoma2021 y usp_IngestarGenoma2021 (ver sql/automatizacion/03)
sobre pmGenoma_25Septiembre2021.csv. No sustituye la ejecución en SQL Server: sirve para comparar y detectar diferencias.
Uso: python 03_resultados_esperados_automatizacion.py --genoma <csv> [--salida esperados.csv]
"""
import argparse, os, glob
import pandas as pd


def main(genoma, salida):
    g = pd.read_csv(genoma, sep="|", dtype=str, encoding="utf-8-sig", keep_default_na=False)
    g.columns = [c.upper() for c in g.columns]
    pie = ~g["FECHA_CORTE"].str.fullmatch(r"\d{8}")
    raw_sin_pie = g[~pie]                                  # BULK INSERT con LASTROW = 6372
    fc = pd.to_datetime(raw_sin_pie["FECHA_CORTE"], format="%Y%m%d", errors="coerce")
    fm = pd.to_datetime(raw_sin_pie["FECHA_MUESTRA"], format="%Y%m%d", errors="coerce")
    e = pd.to_numeric(raw_sin_pie["EDAD"], errors="coerce")
    edad_ok = e.notna() & (e % 1 == 0) & e.between(0, 120)
    ub = raw_sin_pie["UBIGEO_PACIENTE"].str.strip()
    ub_ok = ub.str.fullmatch(r"\d{6}")
    fecha_ok = fc.notna() & fm.notna() & (fm <= fc)
    valido = fecha_ok & edad_ok & ub_ok
    uuid_nulo = raw_sin_pie["UUID"].str.strip().isin(["", "NULL"])
    R = [
        ("T0", "Filas en Genoma2021_Raw (LASTROW = 6372)", len(raw_sin_pie)),
        ("T0b", "Filas del CSV leídas con el pie de exportación", len(g)),
        ("T1", "fn_EdadValida(25, -5, NULL, 121)", "1, 0, 0, 0"),
        ("T2", "ADVERTENCIA_UUID_NULO", int(uuid_nulo.sum())),
        ("T2", "FECHA_MUESTRA_INVALIDA", int((~fecha_ok).sum())),
        ("T2", "EDAD_INVALIDA", int((~edad_ok).sum())),
        ("T2", "UBIGEO_INVALIDO", int((~ub_ok).sum())),
        ("T2b", "FILA_MALFORMADA con el pie insertado", int(pie.sum())),
        ("T3", "RegistrosInsertados / TotalValidados", int(valido.sum())),
        ("T3", "RegistrosRechazados", int((~valido).sum())),
        ("T4", "Segunda ingesta", "error 50001; total sigue igual"),
        ("T5", "Auditoría UPDATE", "1 fila de log, FilasAfectadas = 1"),
        ("T6/T7", "Edad -5 y muestra posterior al corte", "error 50002; total sigue igual"),
    ]
    out = pd.DataFrame(R, columns=["PRUEBA", "DESCRIPCION", "ESPERADO"])
    out.to_csv(salida, index=False, encoding="utf-8-sig")
    print(out.to_string(index=False))


if __name__ == "__main__":
    ap = argparse.ArgumentParser(); ap.add_argument("--genoma"); ap.add_argument("--salida", default="esperados_automatizacion.csv")
    a = ap.parse_args()
    g = a.genoma or (sorted(glob.glob(os.path.join(os.path.dirname(os.path.abspath(__file__)), "pmGenoma*.csv")))[:1] or [None])[0]
    if not g: raise SystemExit("No se encontro pmGenoma*.csv en la carpeta del script; use --genoma.")
    main(g, a.salida)
