/* ==========================================================================
   DataSalud Perú - MongoDB | 01 Crear base, colección y validación
   Base de datos: datasalud_peru   Colección: linajes_genomicos
   Ejecución: mongosh "mongodb://localhost:27017" --file js/<este archivo>
              (o pegar el contenido en la consola de mongosh / pestaña MONGOSH de Compass)

   ========================================================================== */

const bd  = db.getSiblingDB('datasalud_peru');
const col = bd.linajes_genomicos;

/* 1) Esquema de validación ($jsonSchema). Es el mismo que valida python/04_generar_documentos_mongodb.py
      sobre los 6 371 documentos (0 incumplimientos). */
const esquema = {
  "bsonType": "object",
  "required": [
    "_id",
    "fecha_corte",
    "linaje",
    "muestra",
    "paciente",
    "ubicacion",
    "calidad",
    "origen"
  ],
  "properties": {
    "_id": {
      "bsonType": "number",
      "minimum": 1
    },
    "uuid": {
      "bsonType": [
        "string",
        "null"
      ]
    },
    "fecha_corte": {
      "bsonType": "date"
    },
    "linaje": {
      "bsonType": "object",
      "required": [
        "resultado_original",
        "pango",
        "familia",
        "variante_oms"
      ],
      "properties": {
        "resultado_original": {
          "bsonType": "string"
        },
        "pango": {
          "bsonType": "string",
          "minLength": 1
        },
        "familia": {
          "bsonType": "string",
          "minLength": 1
        },
        "variante_oms": {
          "bsonType": "string",
          "pattern": "^[A-Z ]+$"
        }
      }
    },
    "muestra": {
      "bsonType": "object",
      "required": [
        "fecha",
        "periodo",
        "tipo",
        "institucion"
      ],
      "properties": {
        "fecha": {
          "bsonType": "date"
        },
        "periodo": {
          "bsonType": "string",
          "pattern": "^20[0-9]{2}-(0[1-9]|1[0-2])$"
        },
        "tipo": {
          "bsonType": "string"
        },
        "institucion": {
          "bsonType": "string"
        }
      }
    },
    "paciente": {
      "bsonType": "object",
      "required": [
        "edad",
        "grupo_etario",
        "sexo"
      ],
      "properties": {
        "edad": {
          "bsonType": "number",
          "minimum": 0,
          "maximum": 120
        },
        "grupo_etario": {
          "bsonType": "string"
        },
        "sexo": {
          "enum": [
            "FEMENINO",
            "MASCULINO",
            "NO ESPECIFICADO"
          ]
        }
      }
    },
    "ubicacion": {
      "bsonType": "object",
      "required": [
        "ubigeo_origen",
        "departamento",
        "provincia",
        "distrito"
      ],
      "properties": {
        "ubigeo_origen": {
          "bsonType": "string",
          "pattern": "^[0-9]{6}$"
        },
        "departamento": {
          "bsonType": "string"
        },
        "provincia": {
          "bsonType": "string"
        },
        "distrito": {
          "bsonType": "string"
        },
        "ubigeo_inei": {
          "bsonType": [
            "string",
            "null"
          ],
          "pattern": "^[0-9]{6}$"
        }
      }
    },
    "calidad": {
      "bsonType": "object",
      "required": [
        "metodo_geo",
        "requiere_revision_geo"
      ],
      "properties": {
        "metodo_geo": {
          "enum": [
            "CODIGO_Y_NOMBRES",
            "NOMBRE_EXACTO",
            "SIN_RESOLVER"
          ]
        },
        "requiere_revision_geo": {
          "bsonType": "bool"
        }
      }
    },
    "origen": {
      "bsonType": "object",
      "required": [
        "archivo",
        "linea"
      ],
      "properties": {
        "archivo": {
          "bsonType": "string"
        },
        "linea": {
          "bsonType": "number",
          "minimum": 2
        }
      }
    }
  }
};

/* 2) Crear la colección con validación estricta. Si ya existe NO se elimina: solo se actualiza el
      validador con collMod (no se destruyen datos). */
const existe = bd.getCollectionNames().includes('linajes_genomicos');
// Protección: si existe una colección de la versión previa del modelo (sin el campo 'origen'), no se mezcla.
if (existe && col.countDocuments({}) > 0 && col.countDocuments({ origen: { $exists: true } }) === 0) {
  throw new Error("Existe una colección con el modelo anterior. Renómbrela como respaldo y vuelva a ejecutar: " +
                  "db.getSiblingDB('datasalud_peru').linajes_genomicos.renameCollection('linajes_genomicos_v1')");
}
if (!existe) {
  bd.createCollection('linajes_genomicos', {
    validator: { $jsonSchema: esquema },
    validationLevel: 'strict',     // valida inserciones y actualizaciones de todos los documentos
    validationAction: 'error'      // rechaza el documento que incumple (no solo advierte)
  });
  print('Colección creada: datasalud_peru.linajes_genomicos');
} else {
  bd.runCommand({ collMod: 'linajes_genomicos', validator: { $jsonSchema: esquema },
                  validationLevel: 'strict', validationAction: 'error' });
  print('La colección ya existía: se actualizó el validador, sin tocar los datos.');
}

/* 3) Comprobación: debe mostrar validationLevel 'strict' y validationAction 'error'. */
printjson(bd.getCollectionInfos({ name: 'linajes_genomicos' })[0].options);
