/* ==========================================================================
   DataSalud Perú - MongoDB | 05 Agregaciones sobre los datos genómicos (B.5)
   Base de datos: datasalud_peru   Colección: linajes_genomicos
   Ejecución: mongosh "mongodb://localhost:27017" --file js/<este archivo>
   Solo lectura. Los valores esperados están en datos/esperados_mongodb.csv (calculados con Python).
   ========================================================================== */

const bd  = db.getSiblingDB('datasalud_peru');
const col = bd.linajes_genomicos;

// A1. Composición por variante OMS. Finalidad: ver qué variantes dominan el corte. Esperado: LAMBDA 3601, GAMMA 1520, DELTA 702, OTRO 348, MU 174, ALPHA 16, IOTA 8, ZETA 1, EPSILON 1 (E07).
print('--- A1 registros por variante OMS ---');
col.aggregate([
  { $group: { _id: '$linaje.variante_oms', registros: { $sum: 1 } } },
  { $sort: { registros: -1 } }
]).forEach(printjson);

// A2. Serie mensual por variante. Finalidad: seguir la sustitución de variantes en el tiempo (usa ix_periodo). Esperado: 60 pares periodo-variante (E12); GAMMA domina en 2021-08 (E13).
print('--- A2 serie mensual por variante (periodo, variante, registros) ---');
const serie = col.aggregate([
  { $group: { _id: { periodo: '$muestra.periodo', variante: '$linaje.variante_oms' }, registros: { $sum: 1 } } },
  { $sort: { '_id.periodo': 1, registros: -1 } }
]).toArray();
print('Pares periodo-variante: ' + serie.length);
serie.filter(x => x._id.periodo === '2021-08').forEach(printjson);

// A3. Cinco departamentos con más registros y su variante dominante (usa ix_depto_variante). Esperado: LIMA 1661, AREQUIPA 532, LA LIBERTAD 305, JUNIN 297, CAJAMARCA 251 (E11, E18).
print('--- A3 top 5 departamentos y variante dominante ---');
col.aggregate([
  { $group: { _id: { dep: '$ubicacion.departamento', v: '$linaje.variante_oms' }, n: { $sum: 1 } } },
  { $sort: { n: -1 } },
  { $group: { _id: '$_id.dep', total: { $sum: '$n' }, variante_dominante: { $first: '$_id.v' }, n_dominante: { $first: '$n' } } },
  { $sort: { total: -1 } },
  { $limit: 5 }
]).forEach(printjson);

// A4. Distribución por grupo etario y sexo, con edad promedio. Esperado: totales por grupo según E14; edad promedio global 39.5 (E15).
print('--- A4 grupo etario x sexo ---');
col.aggregate([
  { $group: { _id: { grupo: '$paciente.grupo_etario', sexo: '$paciente.sexo' }, registros: { $sum: 1 }, edad_promedio: { $avg: '$paciente.edad' } } },
  { $sort: { '_id.grupo': 1, '_id.sexo': 1 } }
]).forEach(printjson);
print('Edad promedio global: ' + col.aggregate([{ $group: { _id: null, p: { $avg: '$paciente.edad' } } }]).toArray()[0].p.toFixed(2));

// A5. Calidad geográfica. Finalidad: cuantificar cuántos registros se pueden unir con la población INEI (informe, 1.2.6). Esperado: CODIGO_Y_NOMBRES 647, NOMBRE_EXACTO 5655, SIN_RESOLVER 69 (E02).
print('--- A5 método de resolución geográfica ---');
col.aggregate([
  { $group: { _id: '$calidad.metodo_geo', registros: { $sum: 1 } } },
  { $sort: { registros: -1 } }
]).forEach(printjson);

// A6. Registros por departamento según la codificación INEI. Finalidad: entregar a SQL Server el numerador de la tasa por 100 mil habitantes;
//     la población y la tasa se calculan en SQL Server (no se duplica población en MongoDB). Esperado: prefijo 13 (La Libertad) = 305 (E19).
print('--- A6 registros por departamento INEI (prefijo de ubigeo_inei) ---');
col.aggregate([
  { $match: { 'ubicacion.ubigeo_inei': { $type: 'string' } } },
  { $group: { _id: { $substrBytes: ['$ubicacion.ubigeo_inei', 0, 2] }, registros: { $sum: 1 } } },
  { $sort: { _id: 1 } }
]).forEach(printjson);
