/* ==========================================================================
   DataSalud Perú - MongoDB | 04 Operaciones CRUD documentadas (B.4)
   Base de datos: datasalud_peru   Colección: linajes_genomicos
   Ejecución: mongosh "mongodb://localhost:27017" --file js/<este archivo>
              (o pegar el contenido en la consola de mongosh / pestaña MONGOSH de Compass)
   Las modificaciones y eliminaciones solo afectan documentos de prueba (demo: true, _id >= 900001); los 6 371 reales no se tocan.
   ========================================================================== */

const bd  = db.getSiblingDB('datasalud_peru');
const col = bd.linajes_genomicos;

/* Limpieza previa de ejecuciones anteriores de ESTE script: solo borra documentos marcados demo: true. */
print('Documentos demo eliminados antes de empezar: ' + col.deleteMany({ demo: true }).deletedCount);

/* ======================= CREATE ======================= */
// C1. insertOne: un registro de prueba con la misma estructura que los reales.
// Finalidad: demostrar el alta de un resultado de secuenciación. Esperado: acknowledged true, insertedId 900001.
printjson(col.insertOne({
  _id: 900001, demo: true, uuid: 'DEMO-0001', fecha_corte: ISODate('2021-09-25'),
  linaje: { resultado_original: 'Linaje C.37.1', pango: 'C.37.1', familia: 'C', variante_oms: 'LAMBDA' },
  muestra: { fecha: ISODate('2021-09-20'), periodo: '2021-09', tipo: 'HISOPADO NASAL Y FARINGEO', institucion: 'MINISTERIO DE SALUD' },
  paciente: { edad: NumberInt(41), grupo_etario: '30-59 ADULTO', sexo: 'FEMENINO' },
  ubicacion: { ubigeo_origen: '140101', departamento: 'LIMA', provincia: 'LIMA', distrito: 'LIMA', ubigeo_inei: '150101' },
  calidad: { metodo_geo: 'CODIGO_Y_NOMBRES', requiere_revision_geo: false },
  origen: { archivo: 'DEMO', linea: NumberInt(2) }
}));

// C2. insertMany: dos registros de prueba, uno con un linaje nuevo que no existe en los datos reales
//     y un campo adicional (anotacion): el modelo documental admite campos variables sin ALTER TABLE.
printjson(col.insertMany([
  { _id: 900002, demo: true, uuid: null, fecha_corte: ISODate('2021-09-25'),
    linaje: { resultado_original: 'Linaje AY.4', pango: 'AY.4', familia: 'AY', variante_oms: 'DELTA' },
    muestra: { fecha: ISODate('2021-09-21'), periodo: '2021-09', tipo: 'HISOPADO NASAL Y FARINGEO', institucion: 'ESSALUD' },
    paciente: { edad: NumberInt(63), grupo_etario: '60+ ADULTO MAYOR', sexo: 'MASCULINO' },
    ubicacion: { ubigeo_origen: '040101', departamento: 'AREQUIPA', provincia: 'AREQUIPA', distrito: 'AREQUIPA', ubigeo_inei: '040101' },
    calidad: { metodo_geo: 'CODIGO_Y_NOMBRES', requiere_revision_geo: false },
    origen: { archivo: 'DEMO', linea: NumberInt(3) },
    anotacion: 'Linaje no presente en el corte 2021' },
  { _id: 900003, demo: true, uuid: null, fecha_corte: ISODate('2021-09-25'),
    linaje: { resultado_original: 'Linaje P.1', pango: 'P.1', familia: 'P', variante_oms: 'GAMMA' },
    muestra: { fecha: ISODate('2021-09-22'), periodo: '2021-09', tipo: 'HISOPADO NASAL Y FARINGEO', institucion: 'MINISTERIO DE SALUD' },
    paciente: { edad: NumberInt(29), grupo_etario: '18-29 JOVEN', sexo: 'FEMENINO' },
    ubicacion: { ubigeo_origen: '250104', departamento: 'UCAYALI', provincia: 'CORONEL PORTILLO', distrito: 'MANANTAY', ubigeo_inei: null },
    calidad: { metodo_geo: 'SIN_RESOLVER', requiere_revision_geo: true },
    origen: { archivo: 'DEMO', linea: NumberInt(4) } }
]));

// C3. Inserción inválida: edad 999. Finalidad: comprobar que la validación protege la integridad.
//     Esperado: error 'Document failed validation' (código 121).
try {
  col.insertOne({ _id: 900004, demo: true, linaje: { pango: 'X' }, paciente: { edad: NumberInt(999) } });
  print('ERROR: el documento inválido se insertó (revisar la validación).');
} catch (e) {
  print('Rechazado por la validación: ' + e.message + ' (código ' + e.code + ')');
}

/* ======================= READ ======================= */
// R1. countDocuments con filtro: registros del linaje C.37 en el departamento LIMA. Esperado: 762 (el demo 900001 es C.37.1 y no cuenta).
print('R1 C.37 en LIMA: ' + col.countDocuments({ 'linaje.pango': 'C.37', 'ubicacion.departamento': 'LIMA' }));

// R2. find con proyección, orden y límite: las 3 muestras más recientes de la variante DELTA.
//     Esperado: 3 documentos, el primero con fecha 2021-09-21 (el demo 900002).
col.find({ 'linaje.variante_oms': 'DELTA' }, { 'linaje.pango': 1, 'muestra.fecha': 1, 'ubicacion.departamento': 1 })
   .sort({ 'muestra.fecha': -1 }).limit(3).forEach(printjson);

// R3. Consulta por rango y lista: mayores de 60 años de La Libertad o Cajamarca. Esperado: ver E17 en esperados_mongodb.csv.
print('R3 mayores de 60 en LA LIBERTAD o CAJAMARCA: ' +
      col.countDocuments({ 'paciente.edad': { $gte: 60 }, 'ubicacion.departamento': { $in: ['LA LIBERTAD', 'CAJAMARCA'] } }));

// R4. Documentos pendientes de revisión geográfica. Esperado: 69 reales + 1 demo = 70.
print('R4 requieren revisión geográfica: ' + col.countDocuments({ 'calidad.requiere_revision_geo': true }));

/* ======================= UPDATE ======================= */
// U1. updateOne: corregir la institución del demo 900001 y añadir una anotación (campo variable).
//     Esperado: matchedCount 1, modifiedCount 1.
printjson(col.updateOne({ _id: 900001 },
  { $set: { 'muestra.institucion': 'ESSALUD' }, $push: { anotaciones: { fecha: ISODate('2021-10-01'), texto: 'Institución corregida tras revisión' } } }));

// U2. updateMany: marcar como revisados los documentos demo con geografía sin resolver. Esperado: matchedCount 1 (el 900003).
printjson(col.updateMany({ demo: true, 'calidad.metodo_geo': 'SIN_RESOLVER' },
  { $set: { 'calidad.requiere_revision_geo': false, 'calidad.revisado': true } }));

// U3. update con pipeline: baja la edad del demo 900002 en 10 años y recalcula el grupo etario con el mismo
//     criterio del ETL. Finalidad: actualizar un campo derivado a partir de otro. Esperado: edad 53 y grupo '30-59 ADULTO'.
printjson(col.updateOne({ _id: 900002 }, [
  { $set: { 'paciente.edad': { $subtract: ['$paciente.edad', NumberInt(10)] } } },
  { $set: { 'paciente.grupo_etario': { $switch: { branches: [
      { case: { $lte: ['$paciente.edad', 11] }, then: '00-11 NINEZ' },
      { case: { $lte: ['$paciente.edad', 17] }, then: '12-17 ADOLESCENTE' },
      { case: { $lte: ['$paciente.edad', 29] }, then: '18-29 JOVEN' },
      { case: { $lte: ['$paciente.edad', 59] }, then: '30-59 ADULTO' } ], default: '60+ ADULTO MAYOR' } } } }
]));
printjson(col.findOne({ _id: 900002 }, { 'paciente': 1 }));

/* ======================= DELETE ======================= */
// D1. deleteOne: eliminar un documento de prueba. Esperado: deletedCount 1.
printjson(col.deleteOne({ _id: 900001 }));
// D2. deleteMany: eliminar los demás documentos de prueba. Esperado: deletedCount 2.
printjson(col.deleteMany({ demo: true }));
// D3. Verificación final: los datos reales quedan intactos. Esperado: 6371 y 0.
print('Documentos reales: ' + col.countDocuments({}) + ' | de prueba: ' + col.countDocuments({ demo: true }));
