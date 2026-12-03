# -*- coding: utf-8 -*-
"""
DataSalud Perú - ETL de limpieza e integración (Python/pandas)
Curso: Base de Datos Avanzada y Big Data (CIIN1021P) - UPN

Versión corregida de ETL_DataSaludPeru.py (original conservado en el repositorio).

Qué hace
  E  Extrae el CSV genómico pmGenoma_25Septiembre2021.csv (separador "|")
     y la hoja de población proyectada del INEI (2018-2026).
  T  Limpia, normaliza, valida y enriquece (ver tabla de transformaciones T01-T12).
  L  Exporta un libro Excel (DataSaludPeru_Dataset_Limpio.xlsx) con hechos,
     dimensiones, rechazos y un resumen de calidad.

Correcciones respecto al original (verificadas con los dos archivos reales del proyecto)
  C1  FECHA_MUESTRA se leía con dayfirst=True sobre texto AAAAMMDD. pandas intercambiaba
      día y mes cuando el día era <= 12 (p. ej. 20210310 -> 2021-10-03). Afectó
      3 122 de 6 371 registros. Ahora se usa format="%Y%m%d" explícito (T04).
  C2  La tabla de población mezclaba niveles (país, departamento, provincia y
      distrito) sin marcarlos. Sumar por departamento duplicaba población.
      Ahora se agrega la columna NIVEL y FACT_POBLACION conserva solo DISTRITO (T11).
  C3  Se agrega el diagnóstico PREFIJO_UBIGEO_RENIEC_OK: el UBIGEO del CSV usa la
      codificación RENIEC/MINSA y no la del INEI (ver informe, sección 1.2.6).
      El cruce directo por UBIGEO solo valida los casos donde ambas codificaciones
      coinciden; el mapeo completo por nombres se hace en SQL (etl.usp_ProcesarDW).
  C4  Se eliminan rutas fijas: los archivos se reciben por argumentos.
  C5  Se comprueba la conciliación leídas = limpias + malformadas + duplicadas.

Dependencias: Python 3.10+, pandas, numpy, openpyxl.
Ejecución:
  python 01_etl_dataset_limpio.py --genoma pmGenoma_25Septiembre2021.csv \
      --inei 6894980-peru-poblacion-total-proyectada-....xlsx --salida RESULTADOS_DATASALUD
Estado: ejecutado con los dos archivos reales (CSV pmGenoma_25Septiembre2021 e INEI 2018-2026):
        6 372 filas leídas, 6 371 válidas, conciliación OK, 647 registros validados por código y nombres.
"""
import argparse
import os
import re
import sys
import unicodedata

import numpy as np
import pandas as pd

# Departamentos según UBIGEO RENIEC/MINSA (usado por el CSV pmGenoma_25Septiembre2021).
# El INEI numera distinto desde el 07 (07 = Callao, 24 = Tumbes en INEI).
DEP_RENIEC = {
    "01": "AMAZONAS", "02": "ANCASH", "03": "APURIMAC", "04": "AREQUIPA", "05": "AYACUCHO",
    "06": "CAJAMARCA", "07": "CUSCO", "08": "HUANCAVELICA", "09": "HUANUCO", "10": "ICA",
    "11": "JUNIN", "12": "LA LIBERTAD", "13": "LAMBAYEQUE", "14": "LIMA", "15": "LORETO",
    "16": "MADRE DE DIOS", "17": "MOQUEGUA", "18": "PASCO", "19": "PIURA", "20": "PUNO",
    "21": "SAN MARTIN", "22": "TACNA", "23": "TUMBES", "24": "CALLAO", "25": "UCAYALI",
}


# ----------------------------------------------------------------------------
# Funciones de normalización (T02, T03, T08)
# ----------------------------------------------------------------------------
def norm_text(x):
    """Mayúsculas, sin tildes ni signos, espacios simples. Nulo -> cadena vacía."""
    if pd.isna(x):
        return ""
    s = unicodedata.normalize("NFKD", str(x).strip().upper()).encode("ascii", "ignore").decode("ascii")
    s = re.sub(r"[^A-Z0-9 ]", " ", s)
    return re.sub(r"\s+", " ", s).strip()


def norm_geo_name(x):
    """Nombre INEI sin nota al pie ('HUACCANA 15/' -> 'HUACCANA') y normalizado."""
    if pd.isna(x):
        return ""
    s = re.split(r"\d", str(x), maxsplit=1)[0]
    return norm_text(s)


def norm_code(x):
    """UBIGEO a 6 dígitos con ceros a la izquierda (salvaguarda; ver SUP-03)."""
    if pd.isna(x):
        return pd.NA
    s = str(x).strip()
    if re.fullmatch(r"\d+(\.0+)?", s):
        s = s.split(".")[0]
        if len(s) <= 6:
            return s.zfill(6)
    return s


def nivel_ubigeo(u):
    """Nivel geográfico del código INEI de 6 dígitos."""
    if u == "000000":
        return "PAIS"
    if u.endswith("0000"):
        return "DEPARTAMENTO"
    if u.endswith("00"):
        return "PROVINCIA"
    return "DISTRITO"


def main(genoma, inei, out):
    os.makedirs(out, exist_ok=True)

    # ------------------------------------------------------------------ E: genoma
    g = pd.read_csv(genoma, sep="|", dtype=str)
    filas_originales = len(g)
    g.columns = [c.strip().upper() for c in g.columns]
    g["ARCHIVO_ORIGEN"] = os.path.basename(genoma)

    # T01 filas malformadas: la exportación SQL añade "(N row(s) affected)"
    bad = g["FECHA_CORTE"].astype(str).str.contains("affected|row", case=False, na=False)
    malformed = g[bad].copy()
    g = g[~bad].copy()

    # T02 duplicados exactos (se conserva la primera copia)
    dups = g[g.duplicated(keep="first")].copy()
    g = g.drop_duplicates().copy()

    # T03 espacios sobrantes
    for c in g.select_dtypes(include=["object", "string"]).columns:
        g[c] = g[c].astype("string").str.strip()

    # T04 fechas (CORREGIDO C1: formato explícito AAAAMMDD)
    g["FECHA_CORTE_DT"] = pd.to_datetime(g["FECHA_CORTE"], format="%Y%m%d", errors="coerce")
    g["FECHA_MUESTRA_DT"] = pd.to_datetime(g["FECHA_MUESTRA"], format="%Y%m%d", errors="coerce")

    # T05 edad entera entre 0 y 120
    g["EDAD_NUM"] = pd.to_numeric(g["EDAD"], errors="coerce")
    age_bad = g["EDAD_NUM"].isna() | (g["EDAD_NUM"] < 0) | (g["EDAD_NUM"] > 120) | (g["EDAD_NUM"] % 1 != 0)
    date_bad = (
        g["FECHA_CORTE_DT"].isna() | g["FECHA_MUESTRA_DT"].isna()
        | (g["FECHA_MUESTRA_DT"] > g["FECHA_CORTE_DT"])  # regla adicional: muestra <= corte
    )
    g["ANIO_MUESTRA"] = g["FECHA_MUESTRA_DT"].dt.year.astype("Int64")

    # T06 UBIGEO a 6 dígitos
    g["UBIGEO_STD"] = g["UBIGEO_PACIENTE"].map(norm_code).astype("string")

    # ------------------------------------------------------------------ E: INEI
    p0 = pd.read_excel(inei, sheet_name=0, header=None)
    p = p0.iloc[6:].copy()
    p = p.iloc[:, :11]
    p.columns = ["UBIGEO", "NOMBRE_GEOGRAFICO"] + [str(y) for y in range(2018, 2027)]
    p = p.dropna(subset=["UBIGEO", "NOMBRE_GEOGRAFICO"])
    p["UBIGEO"] = p["UBIGEO"].map(norm_code).astype("string")
    p = p[p["UBIGEO"].str.fullmatch(r"\d{6}", na=False)].copy()
    for y in map(str, range(2018, 2027)):
        p[y] = pd.to_numeric(p[y], errors="coerce")
    p["NIVEL"] = p["UBIGEO"].map(nivel_ubigeo)  # CORREGIDO C2

    dm = {r.UBIGEO[:2]: r.NOMBRE_GEOGRAFICO for r in p[p.NIVEL == "DEPARTAMENTO"].itertuples()}
    pm = {r.UBIGEO[:4]: r.NOMBRE_GEOGRAFICO for r in p[p.NIVEL == "PROVINCIA"].itertuples()}
    d = p[p.NIVEL == "DISTRITO"].copy()
    d["DEPARTAMENTO_INEI"] = d["UBIGEO"].str[:2].map(dm)
    d["PROVINCIA_INEI"] = d["UBIGEO"].str[:4].map(pm)
    d["DISTRITO_INEI"] = d["NOMBRE_GEOGRAFICO"]
    for c in ["DEPARTAMENTO_INEI", "PROVINCIA_INEI", "DISTRITO_INEI"]:
        d[c + "_N"] = d[c].map(norm_geo_name)
    lookup = d.set_index("UBIGEO")

    # ------------------------------------------------------------------ T07 validación geográfica
    for c in ["DEPARTAMENTO_PACIENTE", "PROVINCIA_PACIENTE", "DISTRITO_PACIENTE"]:
        g[c + "_N"] = g[c].map(norm_text)

    # C3: ¿el prefijo del UBIGEO del CSV coincide con el departamento declarado bajo RENIEC?
    g["PREFIJO_UBIGEO_RENIEC_OK"] = g["UBIGEO_STD"].str[:2].map(DEP_RENIEC) == g["DEPARTAMENTO_PACIENTE_N"]

    def check_geo(r):
        code = r["UBIGEO_STD"]
        if pd.isna(code) or code not in lookup.index:
            return "UBIGEO_NO_ENCONTRADO"
        ref = lookup.loc[code]
        names = (r["DEPARTAMENTO_PACIENTE_N"], r["PROVINCIA_PACIENTE_N"], r["DISTRITO_PACIENTE_N"])
        expected = (ref["DEPARTAMENTO_INEI_N"], ref["PROVINCIA_INEI_N"], ref["DISTRITO_INEI_N"])
        if not all(names):
            return "NOMBRES_GEOGRAFICOS_INCOMPLETOS"
        return "VALIDO" if names == expected else "UBIGEO_NOMBRES_NO_COINCIDEN"

    g["ESTADO_GEOGRAFICO"] = g.apply(check_geo, axis=1)
    # C6 Resolución del UBIGEO INEI. El código del CSV usa codificación RENIEC/MINSA, por lo que
    # el cruce por código solo es fiable cuando coinciden los nombres (ESTADO_GEOGRAFICO = VALIDO).
    # Para el resto se asigna el UBIGEO INEI por nombres: departamento (prefijo RENIEC) + provincia + distrito.
    ALIAS = {"LIMA METROPOLITANA": "LIMA", "PROV. CONST. DEL CALLAO": "CALLAO",
             "PROVINCIA CONSTITUCIONAL DEL CALLAO": "CALLAO"}
    nom = lambda x: ALIAS.get(norm_geo_name(x), norm_geo_name(x))
    llave = {}
    for u, dn, pn, tn in zip(d["UBIGEO"], d["DEPARTAMENTO_INEI"], d["PROVINCIA_INEI"], d["DISTRITO_INEI"]):
        llave.setdefault((nom(dn), nom(pn), nom(tn)), u)
    dep_reniec = g["UBIGEO_STD"].str[:2].map(DEP_RENIEC)
    por_nombre = pd.Series([llave.get((nom(a), nom(b), nom(c))) for a, b, c in
                            zip(dep_reniec, g["PROVINCIA_PACIENTE"], g["DISTRITO_PACIENTE"])], index=g.index)
    g["UBIGEO_INEI"] = np.where(g["ESTADO_GEOGRAFICO"] == "VALIDO", g["UBIGEO_STD"], por_nombre)
    g["METODO_GEO"] = np.where(g["ESTADO_GEOGRAFICO"] == "VALIDO", "CODIGO_Y_NOMBRES",
                       np.where(por_nombre.notna(), "NOMBRE_EXACTO", "SIN_RESOLVER"))
    geo_bad = g[g["METODO_GEO"] == "SIN_RESOLVER"].copy()
    geo_ok = g[g["METODO_GEO"] != "SIN_RESOLVER"].copy()

    # ------------------------------------------------------------------ T11 población (solo distritos)
    pop = d.melt(id_vars=["UBIGEO", "NIVEL"], value_vars=[str(y) for y in range(2018, 2027)],
                 var_name="ANIO", value_name="POBLACION_PROYECTADA")
    pop["ANIO"] = pop["ANIO"].astype(int)
    pop = pop.dropna(subset=["POBLACION_PROYECTADA"])

    # ------------------------------------------------------------------ hechos
    ok_mask = ~age_bad.loc[geo_ok.index] & ~date_bad.loc[geo_ok.index]
    eligible = geo_ok[ok_mask].copy()
    eligible["EDAD"] = eligible["EDAD_NUM"].astype("Int64")
    eligible["ID_TIEMPO_MUESTRA"] = eligible["FECHA_MUESTRA_DT"].dt.strftime("%Y%m%d")
    fact_genoma = eligible[["UUID", "UBIGEO_STD", "UBIGEO_INEI", "METODO_GEO", "ID_TIEMPO_MUESTRA", "EDAD", "SEXO", "INSTITUCION",
                            "RESULTADO", "TIPO_MUESTRA", "FECHA_CORTE_DT", "ARCHIVO_ORIGEN"]].copy()

    # ------------------------------------------------------------------ integración UBIGEO + año
    integrated = eligible.merge(pop, left_on=["UBIGEO_INEI", "ANIO_MUESTRA"], right_on=["UBIGEO", "ANIO"],
                                how="left", suffixes=("", "_INEI"))
    integrated["REGISTROS_GENOMICOS"] = 1
    # Aporte de cada registro a la tasa; la tasa por UBIGEO-año es la SUMA de este campo.
    # Es una tasa de registros genómicos (muestras secuenciadas), NO incidencia ni prevalencia.
    integrated["TASA_REGISTROS_X_100MIL"] = np.where(
        integrated["POBLACION_PROYECTADA"].notna() & (integrated["POBLACION_PROYECTADA"] > 0),
        100000 / integrated["POBLACION_PROYECTADA"], np.nan)
    integrated_ok = integrated[integrated["POBLACION_PROYECTADA"].notna()].copy()
    integrated_pending = integrated[integrated["POBLACION_PROYECTADA"].isna()].copy()

    # ------------------------------------------------------------------ dimensiones
    dim_geo = d[["UBIGEO", "NIVEL", "DEPARTAMENTO_INEI", "PROVINCIA_INEI", "DISTRITO_INEI"]].drop_duplicates()
    fechas = pd.concat([g["FECHA_CORTE_DT"], g["FECHA_MUESTRA_DT"]]).dropna().drop_duplicates().sort_values()
    dim_time = pd.DataFrame({"FECHA": fechas})
    dim_time["ID_TIEMPO"] = dim_time["FECHA"].dt.strftime("%Y%m%d")
    dim_time["ANIO"] = dim_time["FECHA"].dt.year
    dim_time["MES"] = dim_time["FECHA"].dt.month
    dim_time["DIA"] = dim_time["FECHA"].dt.day

    def make_dim(col, idcol):
        x = g[col].dropna().astype(str).drop_duplicates().sort_values()
        z = pd.DataFrame({col: x})
        z.insert(0, idcol, range(1, len(z) + 1))
        return z

    dim_inst = make_dim("INSTITUCION", "ID_INSTITUCION")
    dim_result = make_dim("RESULTADO", "ID_RESULTADO")
    dim_sample = make_dim("TIPO_MUESTRA", "ID_TIPO_MUESTRA")

    # ------------------------------------------------------------------ calidad
    outliers = g[age_bad].copy()
    invalid_dates = g[date_bad].copy()
    conciliacion_ok = filas_originales == len(g) + len(malformed) + len(dups)
    quality = pd.DataFrame([
        ["Filas originales", filas_originales],
        ["Filas malformadas", len(malformed)],
        ["Duplicados exactos", len(dups)],
        ["Filas tras limpieza", len(g)],
        ["Conciliación leídas = limpias + malformadas + duplicadas", "OK" if conciliacion_ok else "FALLA"],
        ["UUID nulo", int(g["UUID"].isna().sum())],
        ["Edades inválidas", int(age_bad.sum())],
        ["Fechas inválidas (incluye muestra > corte)", int(date_bad.sum())],
        ["Diagnóstico por código INEI: VALIDO", int((g["ESTADO_GEOGRAFICO"] == "VALIDO").sum())],
        ["Geografía por código y nombres (cruce directo)", int((g["METODO_GEO"] == "CODIGO_Y_NOMBRES").sum())],
        ["Geografía resuelta por nombre exacto (UBIGEO INEI asignado)", int((g["METODO_GEO"] == "NOMBRE_EXACTO").sum())],
        ["Geografía sin resolver (requiere regla aproximada o revisión)", len(geo_bad)],
        ["Prefijo UBIGEO coincide con dpto. bajo codificación RENIEC", int(g["PREFIJO_UBIGEO_RENIEC_OK"].sum())],
        ["Registros integrados con población", len(integrated_ok)],
        ["Registros sin población", len(integrated_pending)],
    ], columns=["INDICADOR", "CANTIDAD"])

    profile = pd.DataFrame({
        "COLUMNA": g.columns,
        "TIPO_DETECTADO": [str(g[c].dtype) for c in g.columns],
        "NULOS": [int(g[c].isna().sum()) for c in g.columns],
        "VALORES_UNICOS": [int(g[c].nunique(dropna=True)) for c in g.columns],
    })
    log = pd.DataFrame([
        ["Lectura", "CSV Genoma", filas_originales, "Archivo separado por |"],
        ["Estructura", "Filas malformadas", len(malformed), "Separadas para revisión"],
        ["Duplicados", "Duplicados exactos", len(dups), "Se conserva una sola copia"],
        ["Normalización", "UBIGEO", len(g), "Se normaliza a seis dígitos"],
        ["Fechas", "AAAAMMDD", len(g), "Formato explícito %Y%m%d (corrección C1)"],
        ["Validación", "Geografía", int((g["ESTADO_GEOGRAFICO"] == "VALIDO").sum()),
         "Se compara UBIGEO y nombres con INEI (cruce directo)"],
    ], columns=["ETAPA", "ELEMENTO", "REGISTROS", "DETALLE"])

    sheets = {
        "DATASET_INTEGRADO": integrated_ok,
        "FACT_VIGILANCIA_GENOMICA": fact_genoma,
        "FACT_POBLACION": pop,
        "DIM_GEOGRAFIA": dim_geo,
        "DIM_TIEMPO": dim_time[["ID_TIEMPO", "FECHA", "ANIO", "MES", "DIA"]],
        "DIM_INSTITUCION": dim_inst,
        "DIM_RESULTADO": dim_result,
        "DIM_TIPO_MUESTRA": dim_sample,
        "REGISTROS_PENDIENTES": pd.concat([geo_bad, integrated_pending], ignore_index=True, sort=False),
        "INCONSISTENCIAS_GEO": geo_bad,
        "DUPLICADOS": dups,
        "OUTLIERS_EDAD": outliers,
        "FECHAS_INVALIDAS": invalid_dates,
        "FILAS_MALFORMADAS": malformed,
        "RESUMEN_CALIDAD": quality,
        "PERFIL_ORIGEN": profile,
        "LOG_LIMPIEZA": log,
    }
    archivo_salida = os.path.join(out, "DataSaludPeru_Dataset_Limpio.xlsx")
    with pd.ExcelWriter(archivo_salida, engine="openpyxl") as writer:
        for nombre, df in sheets.items():
            df.to_excel(writer, sheet_name=nombre[:31], index=False)

    print("\nPROCESO ETL COMPLETADO")
    print(quality.to_string(index=False))
    print("\nHojas generadas:", len(sheets))
    print("Archivo:", archivo_salida)
    return 0 if conciliacion_ok else 1


if __name__ == "__main__":
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[1])
    base = os.path.dirname(os.path.abspath(__file__))
    ap.add_argument("--genoma", default=os.path.join(base, "pmGenoma_25Septiembre2021.csv"))
    ap.add_argument("--inei", default=os.path.join(base, "6894980-peru-poblacion-total-proyectada-al-30-de-junio-de-cada-ano-segun-departamento-provincia-y-distrito-2018-2026.xlsx"))
    ap.add_argument("--salida", default=os.path.join(base, "RESULTADOS_DATASALUD"))
    a = ap.parse_args()
    sys.exit(main(a.genoma, a.inei, a.salida))
