# -*- coding: utf-8 -*-
"""
DataSalud Perú - Verificación reproducible de los conteos de calidad (EP) - CIIN1021P, UPN

Lee DIRECTAMENTE las dos fuentes del proyecto, sin pasar por el Excel del ETL:
  1. pmGenoma_25Septiembre2021.csv (separador "|")
  2. Población total proyectada al 30 de junio de cada año, por departamento,
     provincia y distrito, 2018-2026 (INEI, .xlsx)
No modifica los archivos de entrada; escribe un CSV (ID, DESCRIPCION, VALOR) con las
cifras citadas en las secciones 1.1 y 1.2 del informe.

Uso:  python 02_verificacion_calidad_ep.py            (busca los dos archivos en esta carpeta)
      python 02_verificacion_calidad_ep.py --genoma <csv> --inei <xlsx> --salida verificacion_ep.csv
Dependencias: Python 3.10+, pandas, openpyxl. Requiere 01_etl_dataset_limpio.py en la misma carpeta
(se reutilizan sus funciones de normalización para que ambos scripts apliquen la misma regla).
"""
import argparse, importlib.util, os, re
import numpy as np
import pandas as pd

here = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("etl01", os.path.join(here, "01_etl_dataset_limpio.py"))
etl = importlib.util.module_from_spec(spec); spec.loader.exec_module(etl)


def localizar_fuentes(genoma=None, inei=None):
    """Devuelve las rutas de los dos datasets del proyecto.
    Si no se indican, los busca en la carpeta del script: el CSV pmGenoma*.csv y el .xlsx de
    población proyectada del INEI (nombre que contiene 'poblacion')."""
    def buscar(patron, ext):
        hallados = sorted(f for f in os.listdir(here)
                          if f.lower().endswith(ext) and re.search(patron, f, re.I) and not f.startswith("~$"))
        if not hallados:
            raise SystemExit("No se encontro un archivo %s con '%s' en %s. Indiquelo con el argumento." % (ext, patron, here))
        return os.path.join(here, hallados[0])
    return genoma or buscar("genoma", ".csv"), inei or buscar("poblacion", ".xlsx")


def main(genoma, inei, salida):
    R = []
    def add(i, d, v): R.append((i, d, v))

    # ------------------------------------------------------------ archivo genómico en bruto
    with open(genoma, "rb") as f:
        raw = f.read()
    lines = raw.decode("utf-8-sig").splitlines()
    add("A-01", "Líneas del archivo (cabecera, datos, línea vacía y pie)", len(lines))
    add("A-02", "Cabecera", lines[0])
    g = pd.read_csv(genoma, sep="|", dtype=str, encoding="utf-8-sig", keep_default_na=False)
    add("G-01", "Filas leídas del CSV (sin línea vacía)", len(g))
    bad = ~g["FECHA_CORTE"].str.fullmatch(r"\d{8}")
    add("G-02", "Filas malformadas (mensaje de consola)", int(bad.sum()))
    add("G-02b", "Texto de la fila malformada", g.loc[bad, "FECHA_CORTE"].iloc[0])
    g = g[~bad].copy()
    g.columns = [c.strip().upper() for c in g.columns]
    add("G-03", "Registros válidos tras separar la fila malformada", len(g))
    add("G-04", "Filas completas duplicadas", int(g.duplicated().sum()))
    for c in g.columns:
        g[c] = g[c].str.strip()

    # ------------------------------------------------------------ completitud y unicidad
    nul = g.replace({"": np.nan, "NULL": np.nan})
    for c in g.columns:
        add("N-" + c, "Nulos o vacíos en " + c, int(nul[c].isna().sum()))
        add("V-" + c, "Valores distintos en " + c, int(nul[c].nunique()))
    u = nul["UUID"].dropna()
    add("Q-02", "Valores de UUID repetidos (distintos)", int(u[u.duplicated()].nunique()))
    add("Q-03", "Filas con UUID repetido", int(u.duplicated(keep=False).sum()))

    # ------------------------------------------------------------ validez
    add("Q-04", "UBIGEO_PACIENTE con longitud distinta de 6 en el CSV", int((g["UBIGEO_PACIENTE"].str.len() != 6).sum()))
    fm = pd.to_datetime(g["FECHA_MUESTRA"], format="%Y%m%d", errors="coerce")
    fc = pd.to_datetime(g["FECHA_CORTE"], format="%Y%m%d", errors="coerce")
    add("Q-06", "FECHA_MUESTRA no convertible con AAAAMMDD", int(fm.isna().sum()))
    import warnings; warnings.simplefilter("ignore")
    bug = pd.to_datetime(g["FECHA_MUESTRA"], dayfirst=True, errors="coerce")
    add("Q-07", "FECHA_MUESTRA con día <= 12", int((fm.dt.day <= 12).sum()))
    add("Q-08", "FECHA_MUESTRA mal interpretada con dayfirst=True (ETL original)", int((bug != fm).sum()))
    add("Q-09", "Muestras posteriores al corte con dayfirst=True", int((bug > fc).sum()))
    add("Q-10", "Muestras posteriores al corte con AAAAMMDD", int((fm > fc).sum()))
    add("Q-11", "Rango de FECHA_MUESTRA", f"{fm.min().date()} a {fm.max().date()}")
    e = pd.to_numeric(g["EDAD"], errors="coerce")
    add("Q-12", "EDAD no numérica o fuera de 0-120", int((e.isna() | (e < 0) | (e > 120)).sum()))
    add("Q-12b", "EDAD mínima y máxima", f"{int(e.min())} y {int(e.max())}")
    r = g["RESULTADO"]
    add("Q-13", "Etiquetas distintas en RESULTADO", int(r.nunique()))
    for pref in ["Linaje", "Sublinaje", "LINAJE"]:
        add("Q-14", f"RESULTADO con prefijo '{pref}'", int(r.str.startswith(pref + " ").sum()))
    add("Q-15", "Sexo (FEMENINO / MASCULINO)", " / ".join(f"{k}: {v}" for k, v in g["SEXO"].value_counts().items()))

    # ------------------------------------------------------------ INEI
    p0 = pd.read_excel(inei, sheet_name=0, header=None)
    add("I-00", "Filas de la hoja INEI (con títulos y notas)", len(p0))
    p = p0.iloc[6:, :11].copy()
    p.columns = ["UBIGEO", "NOMBRE"] + [str(y) for y in range(2018, 2027)]
    p = p.dropna(subset=["UBIGEO", "NOMBRE"])
    p["UBIGEO"] = p["UBIGEO"].map(etl.norm_code)
    p = p[p["UBIGEO"].str.fullmatch(r"\d{6}", na=False)].copy()
    p["NIVEL"] = p["UBIGEO"].map(etl.nivel_ubigeo)
    for n, c in p["NIVEL"].value_counts().items():
        add("I-01", f"Filas INEI nivel {n}", int(c))
    d = p[p.NIVEL == "DISTRITO"]
    for y in range(2018, 2027):
        d = d.assign(**{str(y): pd.to_numeric(d[str(y)], errors="coerce")})
    add("I-02", "Población 2021 suma de distritos", int(d["2021"].sum()))
    pais = pd.to_numeric(p.loc[p.NIVEL == "PAIS", "2021"], errors="coerce").iloc[0]
    add("I-03", "Población 2021 nivel país", int(pais))
    tot_mixto = pd.to_numeric(p["2021"], errors="coerce").sum()
    add("I-04", "Suma de 2021 sumando todos los niveles (doble conteo)", int(tot_mixto))
    add("I-05", "Nombres con espacio final", int((p["NOMBRE"].astype(str) != p["NOMBRE"].astype(str).str.strip()).sum()))
    add("I-06", "Nombres con nota al pie numérica", int(p["NOMBRE"].astype(str).str.contains(r"\d+/\s*$").sum()))
    add("I-07", "Años de proyección", "2018-2026")

    # ------------------------------------------------------------ integración
    g["UBIGEO_STD"] = g["UBIGEO_PACIENTE"].map(etl.norm_code)
    for c in ["DEPARTAMENTO_PACIENTE", "PROVINCIA_PACIENTE", "DISTRITO_PACIENTE"]:
        g[c + "_N"] = g[c].map(etl.norm_text)
    pre_reniec = g["UBIGEO_STD"].str[:2].map(etl.DEP_RENIEC) == g["DEPARTAMENTO_PACIENTE_N"]
    dep_inei = dict(p[p.NIVEL == "DEPARTAMENTO"].assign(k=lambda x: x.UBIGEO.str[:2]).set_index("k")["NOMBRE"])
    pre_inei = g["UBIGEO_STD"].str[:2].map(dep_inei).map(etl.norm_text) == g["DEPARTAMENTO_PACIENTE_N"]
    add("U-01", "Prefijo UBIGEO coincide con dpto. declarado, codificación INEI", int(pre_inei.sum()))
    add("U-02", "Prefijo UBIGEO coincide con dpto. declarado, codificación RENIEC", int(pre_reniec.sum()))
    ll = g["DEPARTAMENTO_PACIENTE_N"] == "LA LIBERTAD"
    add("U-03", "Registros con paciente en La Libertad", int(ll.sum()))
    add("U-03b", "Registros con UBIGEO 12xxxx (La Libertad según RENIEC)", int(g["UBIGEO_STD"].str.startswith("12").sum()))
    dist = d.copy()
    dm = {r.UBIGEO[:2]: r.NOMBRE for r in p[p.NIVEL == "DEPARTAMENTO"].itertuples()}
    pm = {r.UBIGEO[:4]: r.NOMBRE for r in p[p.NIVEL == "PROVINCIA"].itertuples()}
    dist["k"] = list(zip(dist.UBIGEO.str[:2].map(dm).map(etl.norm_geo_name),
                         dist.UBIGEO.str[:4].map(pm).map(etl.norm_geo_name),
                         dist.NOMBRE.map(etl.norm_geo_name)))
    nombres_inei = set(dist["k"])
    k = list(zip(g.DEPARTAMENTO_PACIENTE_N, g.PROVINCIA_PACIENTE_N, g.DISTRITO_PACIENTE_N))
    directo = g["UBIGEO_STD"].isin(set(dist.UBIGEO))
    add("U-04", "UBIGEO existe tal cual en INEI (nivel distrito)", int(directo.sum()))
    add("U-05", "Terna dpto-prov-distrito del CSV existe en INEI por nombre", int(sum(1 for x in k if x in nombres_inei)))
    add("U-06", "Registros de La Libertad cuya terna existe en INEI por nombre", int(sum(1 for x, m in zip(k, ll) if m and x in nombres_inei)))
    add("U-07", "Registros de La Libertad cuyo UBIGEO existe tal cual en INEI", int((ll & directo).sum()))
    add("U-08", "Registros sin departamento del paciente declarado", int((g["DEPARTAMENTO_PACIENTE_N"] == "").sum()))

    # Resolución por nombres (la que usa el diseño): departamento por prefijo RENIEC + provincia + distrito
    ALIAS = {"LIMA METROPOLITANA": "LIMA", "PROV. CONST. DEL CALLAO": "CALLAO", "PROVINCIA CONSTITUCIONAL DEL CALLAO": "CALLAO"}
    def nom(x):
        x = etl.norm_geo_name(x); return ALIAS.get(x, x)
    inei_n = set(zip(dist.UBIGEO.str[:2].map(dm).map(nom), dist.UBIGEO.str[:4].map(pm).map(nom), dist.NOMBRE.map(nom)))
    dep_r = g["UBIGEO_STD"].str[:2].map(etl.DEP_RENIEC)
    kk = list(zip(dep_r.map(nom), g.PROVINCIA_PACIENTE.map(nom), g.DISTRITO_PACIENTE.map(nom)))
    res = [x in inei_n for x in kk]
    add("U-09", "Resueltos por nombre exacto (dpto. por prefijo RENIEC + provincia + distrito)", int(sum(res)))
    add("U-10", "No resueltos por nombre exacto (requieren regla aproximada o revisión)", int(len(res) - sum(res)))
    add("U-11", "La Libertad resueltos por nombre exacto", int(sum(1 for r_, m in zip(res, ll) if r_ and m)))
    add("I-08", "Pares distrito-año con población (FACT_POBLACION, solo distritos)", int(sum(d[str(y)].notna().sum() for y in range(2018, 2027))))
    ll_pop = pd.to_numeric(p.loc[p.UBIGEO == "130000", "2021"], errors="coerce").iloc[0]
    add("I-09", "Población proyectada 2021 de La Libertad (INEI, 130000)", int(ll_pop))
    add("I-10", "Registros genómicos de La Libertad por 100 000 hab. (305 / población 2021)", round(float(ll.sum()) / ll_pop * 100000, 1))
    add("U-12", "UBIGEO de nivel departamento (terminado en 0000) en el CSV", int(g["UBIGEO_STD"].str.endswith("0000").sum()))
    add("U-13", "Registros de provincia 'LIMA' (el INEI la nombra 'LIMA METROPOLITANA')", int(((g["UBIGEO_STD"].str[:2] == "14") & (g["PROVINCIA_PACIENTE_N"] == "LIMA")).sum()))
    pd.DataFrame(R, columns=["ID", "DESCRIPCION", "VALOR"]).to_csv(salida, index=False, encoding="utf-8-sig")
    print(pd.DataFrame(R, columns=["ID", "DESCRIPCION", "VALOR"]).to_string(index=False))


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--genoma"); ap.add_argument("--inei")
    ap.add_argument("--salida", default="verificacion_ep_resultado.csv")
    a = ap.parse_args()
    g, i = localizar_fuentes(a.genoma, a.inei)
    print("Genoma:", g); print("INEI:  ", i)
    main(g, i, a.salida)
