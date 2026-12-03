/* ==========================================================================
   DataSalud Perú - MongoDB | 06 Plan de ejecución y latencia de consulta (B.5)
   Base de datos: datasalud_peru   Colección: linajes_genomicos
   Ejecución: mongosh "mongodb://localhost:27017" --file js/<este archivo>
   Solo lectura. Compara el plan con índice y sin índice;
   ========================================================================== */

const bd  = db.getSiblingDB('datasalud_peru');
const col = bd.linajes_genomicos;

/* Recorre el plan de ejecución y devuelve los nombres de las etapas (COLLSCAN, IXSCAN, FETCH, SORT...). */
function etapas(p) {
  if (!p) return [];
  let r = p.stage ? [p.stage] : [];
  if (p.inputStage) r = r.concat(etapas(p.inputStage));
  if (p.inputStages) p.inputStages.forEach(s => (r = r.concat(etapas(s))));
  return r;
}
function medir(nombre, filtro, orden, hint) {
  let cur = col.find(filtro);
  if (orden) cur = cur.sort(orden);
  if (hint) cur = cur.hint(hint);
  const e = cur.explain('executionStats');
  const x = e.executionStats;
  print(nombre.padEnd(28) + ' etapas=' + etapas(e.queryPlanner.winningPlan.queryPlan || e.queryPlanner.winningPlan).join('>') +
        ' | devueltos=' + x.nReturned + ' | claves=' + x.totalKeysExamined +
        ' | docs examinados=' + x.totalDocsExamined + ' | ms=' + x.executionTimeMillis);
}

// Q1: muestras del linaje C.37, de la más reciente a la más antigua (ix_linaje_fecha). Esperado: devueltos = E20 (3592 registros del linaje C.37).
print('--- Q1 linaje C.37 ordenado por fecha ---');
medir('Q1 con índice', { 'linaje.pango': 'C.37' }, { 'muestra.fecha': -1 }, null);
medir('Q1 sin índice (COLLSCAN)', { 'linaje.pango': 'C.37' }, { 'muestra.fecha': -1 }, { $natural: 1 });

// Q2: La Libertad y variante LAMBDA (ix_depto_variante). Esperado: devueltos = E21.
print('--- Q2 LA LIBERTAD y LAMBDA ---');
medir('Q2 con índice', { 'ubicacion.departamento': 'LA LIBERTAD', 'linaje.variante_oms': 'LAMBDA' }, null, null);
medir('Q2 sin índice (COLLSCAN)', { 'ubicacion.departamento': 'LA LIBERTAD', 'linaje.variante_oms': 'LAMBDA' }, null, { $natural: 1 });

/* Lectura de los resultados: con índice, 'docs examinados' debe ser igual o cercano a 'devueltos'; sin índice debe ser 6371.
   Los milisegundos con 6 371 documentos son del orden de unidades y varían entre ejecuciones: no sirven para comparar motores.
   Repita cada medición 3 veces y registre el rango. */
