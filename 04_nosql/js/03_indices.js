/* ==========================================================================
   DataSalud Perú - MongoDB | 03 Índices
   Base de datos: datasalud_peru   Colección: linajes_genomicos
   Ejecución: mongosh "mongodb://localhost:27017" --file js/<este archivo>
              (o pegar el contenido en la consola de mongosh / pestaña MONGOSH de Compass)
   Ejecutar después de la carga: crear los índices con datos ya cargados es más eficiente.
   ========================================================================== */

const bd  = db.getSiblingDB('datasalud_peru');
const col = bd.linajes_genomicos;

/* Cada índice responde a una consulta prevista de js/05 y js/06. Los campos del prefijo del índice
   son los que filtran; el segundo campo ordena o agrupa. */

// 1) Linaje y últimas muestras: find({'linaje.pango': ...}).sort({'muestra.fecha': -1})
col.createIndex({ 'linaje.pango': 1, 'muestra.fecha': -1 }, { name: 'ix_linaje_fecha' });

// 2) Conteo por departamento y variante OMS (consulta A3 y filtros por territorio)
col.createIndex({ 'ubicacion.departamento': 1, 'linaje.variante_oms': 1 }, { name: 'ix_depto_variante' });

// 3) Serie mensual por variante (consulta A2)
col.createIndex({ 'muestra.periodo': 1, 'linaje.variante_oms': 1 }, { name: 'ix_periodo' });

// 4) Clave de relación con SQL Server (dw.DimGeografia.UBIGEO_INEI). Parcial: solo documentos con
//    ubigeo_inei de tipo cadena (los 69 SIN_RESOLVER quedan fuera del índice).
col.createIndex({ 'ubicacion.ubigeo_inei': 1 },
                { name: 'ix_ubigeo_inei', partialFilterExpression: { 'ubicacion.ubigeo_inei': { $type: 'string' } } });

print('Índices de la colección (esperado: _id_ y los cuatro anteriores):');
col.getIndexes().forEach(i => print('  ' + i.name + '  ' + JSON.stringify(i.key)));
