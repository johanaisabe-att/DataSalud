/* ==========================================================================
   DataSalud Perú - MongoDB | 02 Verificación de la carga (B.3)
   Base de datos: datasalud_peru   Colección: linajes_genomicos
   Ejecución: mongosh "mongodb://localhost:27017" --file js/<este archivo>
              (o pegar el contenido en la consola de mongosh / pestaña MONGOSH de Compass)
   Antes: importar datos/genoma_documentos.ndjson. Este script no inserta ni modifica.
   ========================================================================== */

const bd  = db.getSiblingDB('datasalud_peru');
const col = bd.linajes_genomicos;

/* La carga de los 6 371 documentos reales se hace con mongoimport o con Compass (Import Data):
   mongoimport --uri "mongodb://localhost:27017" --db datasalud_peru --collection linajes_genomicos
               --file datos/genoma_documentos.ndjson --type json
   Como la colección tiene validación estricta, un documento que incumpla el esquema se rechaza. */

const total = col.countDocuments({});
print('Documentos en la colección: ' + total + '   (esperado: 6371)');

print('\n-- Un documento real (el _id 1) --');
printjson(col.findOne({ _id: 1 }));

print('\n-- Conteo por método de resolución geográfica (esperado: CODIGO_Y_NOMBRES 647, NOMBRE_EXACTO 5655, SIN_RESOLVER 69) --');
col.aggregate([ { $group: { _id: '$calidad.metodo_geo', registros: { $sum: 1 } } }, { $sort: { registros: -1 } } ]).forEach(printjson);

print('\n-- Tipos de dato: fechas como Date y edad como entero (ambos deben dar 6371) --');
print('muestra.fecha tipo date : ' + col.countDocuments({ 'muestra.fecha': { $type: 'date' } }));
print('paciente.edad tipo int  : ' + col.countDocuments({ 'paciente.edad': { $type: 'int' } }) + '   (si no es 6371, revise cómo se importó el archivo)');
