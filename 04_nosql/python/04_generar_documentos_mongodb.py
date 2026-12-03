# -*- coding: utf-8 -*-
"""
DataSalud Perú - Generación de los documentos para MongoDB (NDJSON) y de los resultados esperados
Curso: Base de Datos Avanzada y Big Data (CIIN1021P) - UPN

Qué hace
  1. Lee las dos fuentes reales del proyecto: pmGenoma_25Septiembre2021.csv y el Excel de población
     proyectada del INEI 2018-2026.
  2. Aplica las mismas reglas que el ETL del proyecto (01_etl_dataset_limpio.py y etl.usp_ProcesarDW):
     fechas AAAAMMDD, edad 0-120, mayúsculas, linaje Pango y variante OMS, resolución del UBIGEO INEI
     por código y nombres, o solo por nombres.
  3. Escribe un documento por registro válido en datos/genoma_documentos.ndjson (formato Extended JSON,
     listo para mongoimport o MongoDB Compass).
  4. Valida cada documento contra el mismo esquema que usa MongoDB (esquema_validacion.json).
  5. Calcula los resultados ESPERADOS de las consultas de los scripts JS (esperados_mongodb.csv).
     Son cálculos en Python sobre el mismo archivo: no son resultados de MongoDB. Se contrastan al ejecutar.

Dependencias: Python 3.10+, pandas, numpy, openpyxl.
Ejecución:
  python 04_generar_documentos_mongodb.py --genoma pmGenoma_25Septiembre2021.csv --inei <archivo INEI>.xlsx --salida ../datos
"""
import argparse, csv, json, os, re, sys, unicodedata
from collections import Counter, defaultdict
import numpy as np
import pandas as pd

DEP_RENIEC = {
    "01": "AMAZONAS", "02": "ANCASH", "03": "APURIMAC", "04": "AREQUIPA", "05": "AYACUCHO",
    "06": "CAJAMARCA", "07": "CUSCO", "08": "HUANCAVELICA", "09": "HUANUCO", "10": "ICA",
    "11": "JUNIN", "12": "LA LIBERTAD", "13": "LAMBAYEQUE", "14": "LIMA", "15": "LORETO",
    "16": "MADRE DE DIOS", "17": "MOQUEGUA", "18": "PASCO", "19": "PIURA", "20": "PUNO",
    "21": "SAN MARTIN", "22": "TACNA", "23": "TUMBES", "24": "CALLAO", "25": "UCAYALI"}
ALIAS = {"LIMA METROPOLITANA": "LIMA", "PROV. CONST. DEL CALLAO": "CALLAO",
         "PROVINCIA CONSTITUCIONAL DEL CALLAO": "CALLAO"}
NE = "NO ESPECIFICADO"
FUENTE = "pmGenoma_25Septiembre2021.csv"

# Esquema de validación (el mismo se usa en js/01_crear_coleccion_validacion.js).
# Los campos enteros se validan como "number" (acepta int, long y double) para no depender de cómo cada
# herramienta de importación interprete los números; en el NDJSON se escriben como {"$numberInt": ...}
# para que se almacenen como enteros de 32 bits.
ESQUEMA = {
    "bsonType": "object",
    "required": ["_id", "fecha_corte", "linaje", "muestra", "paciente", "ubicacion", "calidad", "origen"],
    "properties": {
        "_id": {"bsonType": "number", "minimum": 1},
        "uuid": {"bsonType": ["string", "null"]},
        "fecha_corte": {"bsonType": "date"},
        "linaje": {"bsonType": "object", "required": ["resultado_original", "pango", "familia", "variante_oms"],
                   "properties": {"resultado_original": {"bsonType": "string"},
                                  "pango": {"bsonType": "string", "minLength": 1},
                                  "familia": {"bsonType": "string", "minLength": 1},
                                  "variante_oms": {"bsonType": "string", "pattern": "^[A-Z ]+$"}}},
        "muestra": {"bsonType": "object", "required": ["fecha", "periodo", "tipo", "institucion"],
                    "properties": {"fecha": {"bsonType": "date"},
                                   "periodo": {"bsonType": "string", "pattern": "^20[0-9]{2}-(0[1-9]|1[0-2])$"},
                                   "tipo": {"bsonType": "string"}, "institucion": {"bsonType": "string"}}},
        "paciente": {"bsonType": "object", "required": ["edad", "grupo_etario", "sexo"],
                     "properties": {"edad": {"bsonType": "number", "minimum": 0, "maximum": 120},
                                    "grupo_etario": {"bsonType": "string"},
                                    "sexo": {"enum": ["FEMENINO", "MASCULINO", "NO ESPECIFICADO"]}}},
        "ubicacion": {"bsonType": "object", "required": ["ubigeo_origen", "departamento", "provincia", "distrito"],
                      "properties": {"ubigeo_origen": {"bsonType": "string", "pattern": "^[0-9]{6}$"},
                                     "departamento": {"bsonType": "string"}, "provincia": {"bsonType": "string"},
                                     "distrito": {"bsonType": "string"},
                                     "ubigeo_inei": {"bsonType": ["string", "null"], "pattern": "^[0-9]{6}$"}}},
        "calidad": {"bsonType": "object", "required": ["metodo_geo", "requiere_revision_geo"],
                    "properties": {"metodo_geo": {"enum": ["CODIGO_Y_NOMBRES", "NOMBRE_EXACTO", "SIN_RESOLVER"]},
                                   "requiere_revision_geo": {"bsonType": "bool"}}},
        "origen": {"bsonType": "object", "required": ["archivo", "linea"],
                   "properties": {"archivo": {"bsonType": "string"}, "linea": {"bsonType": "number", "minimum": 2}}},
    },
}


def norm_text(x):
    if x is None or (isinstance(x, float) and np.isnan(x)) or pd.isna(x):
        return ""
    s = unicodedata.normalize("NFKD", str(x).strip().upper()).encode("ascii", "ignore").decode("ascii")
    s = re.sub(r"[^A-Z0-9 ]", " ", s)
    return re.sub(r"\s+", " ", s).strip()


def norm_geo_name(x):
    if pd.isna(x):
        return ""
    return norm_text(re.split(r"\d", str(x), maxsplit=1)[0])


def norm_code(x):
    if pd.isna(x):
        return None
    s = str(x).strip()
    if re.fullmatch(r"\d+(\.0+)?", s):
        s = s.split(".")[0]
        if len(s) <= 6:
            return s.zfill(6)
    return s


def nivel(u):
    return "PAIS" if u == "000000" else "DEPARTAMENTO" if u.endswith("0000") else "PROVINCIA" if u.endswith("00") else "DISTRITO"


def linaje(resultado):
    """Misma lógica que etl.usp_ProcesarDW (CROSS APPLY L1..L3, FAM y CASE de variante)."""
    if resultado is None:
        return NE, NE, NE
    l1 = resultado.strip().upper()
    l2 = l1[10:] if l1.startswith("SUBLINAJE ") else l1[7:] if l1.startswith("LINAJE ") else l1
    l2 = l2.lstrip()
    if re.match(r"^[A-Z] [0-9]", l2):
        l3 = l2[:1] + "." + l2[2:]
    elif re.match(r"^[A-Z]{2} [0-9]", l2):
        l3 = l2[:2] + "." + l2[3:]
    elif re.match(r"^[A-Z]{3} [0-9]", l2):
        l3 = l2[:3] + "." + l2[4:]
    else:
        l3 = l2
    lin = l3.replace(" ", "")
    fam = lin.split(".")[0]
    if lin == "C.37" or lin.startswith("C.37."): v = "LAMBDA"
    elif lin == "P.1" or lin.startswith("P.1."): v = "GAMMA"
    elif lin == "B.1.617.2" or lin.startswith("AY."): v = "DELTA"
    elif lin == "B.1.1.7" or lin.startswith("Q."): v = "ALPHA"
    elif lin == "B.1.351" or lin.startswith("B.1.351."): v = "BETA"
    elif lin == "B.1.621" or lin.startswith("B.1.621."): v = "MU"
    elif lin in ("B.1.427", "B.1.429"): v = "EPSILON"
    elif lin == "P.2": v = "ZETA"
    elif lin == "B.1.525": v = "ETA"
    elif lin == "P.3": v = "THETA"
    elif lin == "B.1.526": v = "IOTA"
    elif lin == "B.1.617.1": v = "KAPPA"
    elif lin == "B.1.1.529" or lin.startswith("B.1.1.529."): v = "OMICRON"
    elif fam.startswith("X"): v = "RECOMBINANTE"
    elif len(fam) >= 2 and fam >= "BA": v = "OMICRON"
    else: v = "OTRO"
    return lin, fam, v


def grupo_etario(e):
    return ("00-11 NINEZ" if e <= 11 else "12-17 ADOLESCENTE" if e <= 17 else "18-29 JOVEN" if e <= 29
            else "30-59 ADULTO" if e <= 59 else "60+ ADULTO MAYOR")


def valida(doc, esq, ruta="doc"):
    """Validador mínimo del subconjunto de $jsonSchema usado aquí. Devuelve lista de errores."""
    err = []
    tipos = {"object": dict, "string": str, "date": str, "bool": bool, "null": type(None)}  # date = {"$date": ...}
    def tipo_ok(v, bt):
        bts = bt if isinstance(bt, list) else [bt]
        for b in bts:
            if b in ("int", "number") and isinstance(v, int) and not isinstance(v, bool): return True
            if b == "date" and isinstance(v, dict) and "$date" in v: return True
            if b == "object" and isinstance(v, dict) and "$date" not in v: return True
            if b == "string" and isinstance(v, str): return True
            if b == "bool" and isinstance(v, bool): return True
            if b == "null" and v is None: return True
        return False
    if "bsonType" in esq and not tipo_ok(doc, esq["bsonType"]):
        return ["%s: tipo %r no permitido" % (ruta, type(doc).__name__)]
    if "enum" in esq and doc not in esq["enum"]:
        err.append("%s: %r fuera de enum" % (ruta, doc))
    if isinstance(doc, (int,)) and not isinstance(doc, bool):
        if "minimum" in esq and doc < esq["minimum"]: err.append("%s: menor que mínimo" % ruta)
        if "maximum" in esq and doc > esq["maximum"]: err.append("%s: mayor que máximo" % ruta)
    if isinstance(doc, str):
        if "pattern" in esq and not re.search(esq["pattern"], doc): err.append("%s: patrón %r" % (ruta, doc))
        if "minLength" in esq and len(doc) < esq["minLength"]: err.append("%s: longitud" % ruta)
    if isinstance(doc, dict) and "$date" not in doc:
        for r in esq.get("required", []):
            if r not in doc: err.append("%s: falta %s" % (ruta, r))
        for k, sub in esq.get("properties", {}).items():
            if k in doc and not (doc[k] is None and "null" in (sub.get("bsonType") if isinstance(sub.get("bsonType"), list) else [sub.get("bsonType")])):
                err += valida(doc[k], sub, ruta + "." + k)
    return err


def a_ejson(doc):
    """Copia del documento con los enteros como Extended JSON canónico ($numberInt)."""
    d = json.loads(json.dumps(doc))
    d["_id"] = {"$numberInt": str(doc["_id"])}
    d["paciente"]["edad"] = {"$numberInt": str(doc["paciente"]["edad"])}
    d["origen"]["linea"] = {"$numberInt": str(doc["origen"]["linea"])}
    return d


def construir(genoma, inei):
    raw = pd.read_csv(genoma, sep="|", dtype=str, encoding="utf-8-sig")
    leidas = len(raw)
    raw.columns = [c.strip().upper() for c in raw.columns]
    raw["LINEA"] = np.arange(2, 2 + len(raw))                     # línea del CSV (1 = encabezado)
    malf = raw["FECHA_CORTE"].astype(str).str.contains("affected|row", case=False, na=False)
    g = raw[~malf].copy()
    for c in g.columns:
        if c != "LINEA":
            g[c] = g[c].astype("string").str.strip()
    dups = g.drop(columns="LINEA").duplicated(keep="first").sum()
    g = g.loc[~g.drop(columns="LINEA").duplicated(keep="first")].copy()
    g["FC"] = pd.to_datetime(g["FECHA_CORTE"], format="%Y%m%d", errors="coerce")
    g["FM"] = pd.to_datetime(g["FECHA_MUESTRA"], format="%Y%m%d", errors="coerce")
    g["ED"] = pd.to_numeric(g["EDAD"], errors="coerce")
    mala = g["ED"].isna() | (g["ED"] < 0) | (g["ED"] > 120) | (g["ED"] % 1 != 0) | g["FC"].isna() | g["FM"].isna() | (g["FM"] > g["FC"])
    g = g[~mala].copy()
    g["U6"] = g["UBIGEO_PACIENTE"].map(norm_code)
    # INEI (solo distritos) para resolver UBIGEO INEI
    p = pd.read_excel(inei, sheet_name=0, header=None).iloc[6:, :11].copy()
    p.columns = ["UBIGEO", "NOM"] + [str(y) for y in range(2018, 2027)]
    p = p.dropna(subset=["UBIGEO", "NOM"])
    p["UBIGEO"] = p["UBIGEO"].map(norm_code)
    p = p[p["UBIGEO"].astype(str).str.fullmatch(r"\d{6}")].copy()
    p["NIVEL"] = p["UBIGEO"].map(nivel)
    dm = {r.UBIGEO[:2]: r.NOM for r in p[p.NIVEL == "DEPARTAMENTO"].itertuples()}
    pm = {r.UBIGEO[:4]: r.NOM for r in p[p.NIVEL == "PROVINCIA"].itertuples()}
    d = p[p.NIVEL == "DISTRITO"].copy()
    d["DEP"] = d["UBIGEO"].str[:2].map(dm); d["PRO"] = d["UBIGEO"].str[:4].map(pm)
    nom = lambda x: ALIAS.get(norm_geo_name(x), norm_geo_name(x))
    llave, porcodigo = {}, {}
    for u, dn, pn, tn in zip(d["UBIGEO"], d["DEP"], d["PRO"], d["NOM"]):
        llave.setdefault((nom(dn), nom(pn), nom(tn)), u)
        porcodigo[u] = (norm_geo_name(dn), norm_geo_name(pn), norm_geo_name(tn))
    docs = []
    for r in g.itertuples(index=False):
        dep_n, pro_n, dis_n = norm_text(r.DEPARTAMENTO_PACIENTE), norm_text(r.PROVINCIA_PACIENTE), norm_text(r.DISTRITO_PACIENTE)
        u6 = r.U6
        if u6 in porcodigo and (dep_n, pro_n, dis_n) == porcodigo[u6] and all((dep_n, pro_n, dis_n)):
            u_inei, metodo = u6, "CODIGO_Y_NOMBRES"
        else:
            u_inei = llave.get((nom(DEP_RENIEC.get(str(u6)[:2], "")), nom(r.PROVINCIA_PACIENTE), nom(r.DISTRITO_PACIENTE)))
            metodo = "NOMBRE_EXACTO" if u_inei else "SIN_RESOLVER"
        res = None if pd.isna(r.RESULTADO) else str(r.RESULTADO)
        lin, fam, var = linaje(res)
        ed = int(r.ED)
        sexo = NE if pd.isna(r.SEXO) else str(r.SEXO).upper()
        doc = {
            "_id": len(docs) + 1,
            "uuid": None if pd.isna(r.UUID) else str(r.UUID),
            "fecha_corte": {"$date": r.FC.strftime("%Y-%m-%dT00:00:00Z")},
            "linaje": {"resultado_original": NE if res is None else res.strip(), "pango": lin, "familia": fam, "variante_oms": var},
            "muestra": {"fecha": {"$date": r.FM.strftime("%Y-%m-%dT00:00:00Z")}, "periodo": r.FM.strftime("%Y-%m"),
                        "tipo": NE if pd.isna(r.TIPO_MUESTRA) else str(r.TIPO_MUESTRA).upper(),
                        "institucion": NE if pd.isna(r.INSTITUCION) else str(r.INSTITUCION).upper()},
            "paciente": {"edad": ed, "grupo_etario": grupo_etario(ed), "sexo": sexo},
            "ubicacion": {"ubigeo_origen": u6, "departamento": str(r.DEPARTAMENTO_PACIENTE) if not pd.isna(r.DEPARTAMENTO_PACIENTE) else NE,
                          "provincia": str(r.PROVINCIA_PACIENTE) if not pd.isna(r.PROVINCIA_PACIENTE) else NE,
                          "distrito": str(r.DISTRITO_PACIENTE) if not pd.isna(r.DISTRITO_PACIENTE) else NE,
                          "ubigeo_inei": u_inei},
            "calidad": {"metodo_geo": metodo, "requiere_revision_geo": metodo == "SIN_RESOLVER"},
            "origen": {"archivo": FUENTE, "linea": int(r.LINEA)},
        }
        docs.append(doc)
    return docs, leidas, int(malf.sum()), int(dups), int(mala.sum())


def esperados(docs):
    """Resultados esperados de js/05_agregaciones.js y de los conteos de js/04_crud.js."""
    E = []
    add = lambda cod, desc, val: E.append((cod, desc, val))
    n = len(docs)
    add("E01", "Documentos en la colección tras la carga", n)
    c = Counter(d["calidad"]["metodo_geo"] for d in docs)
    for k in ("CODIGO_Y_NOMBRES", "NOMBRE_EXACTO", "SIN_RESOLVER"):
        add("E02", "metodo_geo = " + k, c[k])
    add("E03", "Documentos con requiere_revision_geo = true", sum(d["calidad"]["requiere_revision_geo"] for d in docs))
    add("E04", "Documentos con uuid nulo", sum(d["uuid"] is None for d in docs))
    add("E05", "Linajes Pango distintos", len({d["linaje"]["pango"] for d in docs}))
    add("E06", "Departamentos distintos (como vienen en el CSV)", len({d["ubicacion"]["departamento"] for d in docs}))
    for k, v in Counter(d["linaje"]["variante_oms"] for d in docs).most_common():
        add("E07", "Registros de la variante " + k, v)
    add("E08", "Registros del linaje C.37 en LIMA", sum(d["linaje"]["pango"] == "C.37" and d["ubicacion"]["departamento"] == "LIMA" for d in docs))
    add("E09", "Registros con departamento LA LIBERTAD", sum(d["ubicacion"]["departamento"] == "LA LIBERTAD" for d in docs))
    add("E10", "Registros con ubigeo_inei no nulo", sum(d["ubicacion"]["ubigeo_inei"] is not None for d in docs))
    top = Counter(d["ubicacion"]["departamento"] for d in docs).most_common(5)
    for i, (k, v) in enumerate(top, 1):
        add("E11", "Departamento n.º %d por registros: %s" % (i, k), v)
    mes = Counter((d["muestra"]["periodo"], d["linaje"]["variante_oms"]) for d in docs)
    add("E12", "Pares periodo-variante en la serie mensual", len(mes))
    add("E13", "Variante dominante en 2021-08", max(((v, c2) for (p, v), c2 in mes.items() if p == "2021-08"), key=lambda x: x[1])[0])
    ge = Counter(d["paciente"]["grupo_etario"] for d in docs)
    for k in sorted(ge): add("E14", "Registros del grupo etario " + k, ge[k])
    add("E15", "Edad promedio (redondeada a 2 decimales)", round(sum(d["paciente"]["edad"] for d in docs) / n, 2))
    add("E17", "Mayores de 60 años en LA LIBERTAD o CAJAMARCA", sum(d["paciente"]["edad"] >= 60 and d["ubicacion"]["departamento"] in ("LA LIBERTAD", "CAJAMARCA") for d in docs))
    dv = defaultdict(Counter)
    for d in docs: dv[d["ubicacion"]["departamento"]][d["linaje"]["variante_oms"]] += 1
    for k, _ in top:
        v, n2 = dv[k].most_common(1)[0]
        add("E18", "Variante dominante en %s" % k, "%s (%d)" % (v, n2))
    add("E19", "Registros con prefijo ubigeo_inei 13 (La Libertad, codificación INEI)", sum((d["ubicacion"]["ubigeo_inei"] or "")[:2] == "13" for d in docs))
    add("E20", "Registros del linaje C.37 (nReturned de la consulta Q1)", sum(d["linaje"]["pango"] == "C.37" for d in docs))
    add("E21", "LA LIBERTAD y variante LAMBDA (nReturned de la consulta Q2)", sum(d["ubicacion"]["departamento"] == "LA LIBERTAD" and d["linaje"]["variante_oms"] == "LAMBDA" for d in docs))
    fm = [d["muestra"]["fecha"]["$date"][:10] for d in docs]
    add("E16", "Fecha de muestra mínima", min(fm)); add("E16", "Fecha de muestra máxima", max(fm))
    return E


def main(genoma, inei, salida):
    os.makedirs(salida, exist_ok=True)
    docs, leidas, malf, dups, malas = construir(genoma, inei)
    errores = []
    for dct in docs:
        errores += valida(dct, ESQUEMA, "_id=%d" % dct["_id"])
    ids = [dct["_id"] for dct in docs]
    assert len(ids) == len(set(ids))
    print("Filas leídas: %d | malformadas: %d | duplicadas: %d | inválidas: %d | documentos: %d" % (leidas, malf, dups, malas, len(docs)))
    print("Conciliación: %s" % ("OK" if leidas == len(docs) + malf + dups + malas else "FALLA"))
    print("Documentos que incumplen el esquema: %d" % len({e.split(':')[0] for e in errores}))
    if errores:
        print("\n".join(errores[:10]))
        return 1
    with open(os.path.join(salida, "genoma_documentos.ndjson"), "w", encoding="utf-8", newline="\n") as f:
        for dct in docs:
            f.write(json.dumps(a_ejson(dct), ensure_ascii=False, separators=(",", ":")) + "\n")
    with open(os.path.join(salida, "esquema_validacion.json"), "w", encoding="utf-8") as f:
        json.dump(ESQUEMA, f, ensure_ascii=False, indent=2)
    with open(os.path.join(salida, "documentos_ejemplo.json"), "w", encoding="utf-8") as f:
        json.dump([a_ejson(x) for x in docs[:3]], f, ensure_ascii=False, indent=2)
    with open(os.path.join(salida, "esperados_mongodb.csv"), "w", encoding="utf-8-sig", newline="") as f:
        w = csv.writer(f); w.writerow(["ID", "DESCRIPCION", "VALOR_ESPERADO"]); w.writerows(esperados(docs))
    print("Archivos escritos en", salida)
    return 0


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    base = os.path.dirname(os.path.abspath(__file__))
    ap.add_argument("--genoma", default=os.path.join(base, "pmGenoma_25Septiembre2021.csv"))
    ap.add_argument("--inei", required=True)
    ap.add_argument("--salida", default=os.path.join(base, "..", "datos"))
    a = ap.parse_args()
    sys.exit(main(a.genoma, a.inei, a.salida))
