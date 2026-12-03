# DataSalud Perú — CIIN1021P, Evaluación Final

Sistema integrado de base de datos segura, automatizada e inteligente para analizar los registros de linaje genómico de SARS-CoV-2 (corte `pmGenoma_25Septiembre2021`, MINSA) junto con la población proyectada del INEI 2018-2026. Caso de aplicación: DIRESA La Libertad.

Informe: `08_documentacion/DataSalud_CIIN1021P_EF_v7.docx`. Las secciones del informe ([1.1] a [1.9]) siguen la numeración de los pasos del Desafío.

## 1. Estructura del repositorio

| Carpeta | Contenido | Sección del informe |
|---|---|---|
| `01_datos/` | Fuentes originales (CSV del MINSA y Excel del INEI), ETL de limpieza en Python (`01`), perfil de calidad (`02`) y resultados esperados de las pruebas (`03`). | 1.1 |
| `02_automatizacion/` | Tablas `Genoma2021_*`, función `fn_EdadValida`, procedimientos de validación e ingesta, triggers de auditoría e integridad, pruebas T0-T9 y carga idempotente de la tabla cruda. `resultados/`: evidencia de la ejecución. | 1.2 |
| `03_seguridad/` | Backup y restore (`01`), roles, privilegios y enmascaramiento (`02`), SQL Server Audit (`03`), índice y plan de ejecución (`04` + `04_Medir_Indice.ps1`), pruebas de seguridad (`05`). `backup/`: archivos `.bak`. `resultados/`: métricas, planes `.sqlplan` y evidencia. | 1.3 |
| `04_nosql/` | MongoDB: generación de documentos (Python), scripts `js/01`-`js/06` (colección con `$jsonSchema`, carga, índices, CRUD, agregaciones, `explain`) y conciliación con SQL Server (`sql/07`). `resultados/`: salida de `mongosh`. | 1.4 |
| `05_dw_Etl/` | `DW/DW/`: DDL del Data Warehouse (`01`), versión inicial ELT (`02`), consultas de validación (`03`), control y vistas del ETL incremental (`04`, `05`), pruebas P1-P5 (`06`, `08`) y reinicio del DW solo para pruebas (`07`). `DataSalud_ETL/`: proyecto SSIS (`Package.dtsx`, `Project.params`). `pruebas_incrementales/`: archivos de las pruebas P3 y P4. | 1.5 |
| `06_dashboard/` | Proyecto Power BI en formato PBIP (modelo semántico TMDL y páginas KPIs, OLAP y Calidad) y consulta SQL con los valores de control de cada KPI. | 1.6 |
| `07_bigdata/` | Notebook PySpark (RDD, DataFrame, Spark SQL, particionamiento, caché y comparación con SQL Server). `resultados/`: CSV y gráficos de cada experimento. | 1.7 |
| `08_documentacion/` | Informe, Desafío y diapositivas. | — |
| `_respaldos_EF_20261202/` | Copias de los archivos antes de las correcciones de la EF. | — |

## 2. Herramientas y versiones

| Herramienta | Versión usada | Uso |
|---|---|---|
| SQL Server | 2025 (17.0.1000.7), Standard Developer Edition, instancia `ISISCER` | Base `DataSaludPeru` y Data Warehouse `DW_DataSaludPeru` |
| SQL Server Management Studio | 22.12 | Ejecución de scripts y capturas |
| Visual Studio Community 2022 (17.14) + SQL Server Integration Services Projects 17.0 | — | Paquete ETL `Package.dtsx` |
| Python | 3.14 (pandas, openpyxl, pyodbc, matplotlib) | Limpieza, perfil de calidad, documentos MongoDB |
| MongoDB Server + mongosh / Compass | 9.0.8 / 2.14 | Colección `linajes_genomicos` |
| Apache Spark (PySpark) + Java 17 | 4.3.0, `local[12]` | Análisis Big Data |
| Power BI Desktop | 2.155 (formato PBIP) | Dashboard |

## 3. Orden de ejecución

Todos los scripts SQL son idempotentes (`CREATE OR ALTER` o comprobación previa) salvo que se indique lo contrario.

1. **Datos y calidad** — `python 01_datos/02_verificacion_calidad_ep.py` y `python 01_datos/01_etl_dataset_limpio.py --genoma <csv> --inei <xlsx> --salida <carpeta>`.
2. **Automatización** (base `DataSaludPeru`) — `02_automatizacion/01` → `02` → `03` → `04` → `06` (carga idempotente: `EXEC dbo.usp_CargarGenoma2021_Raw @RutaArchivo = N'...\pmGenoma_25Septiembre2021.csv'`) → `05` (pruebas T0-T9).
3. **Data Warehouse y ETL** (base `DW_DataSaludPeru`) — `05_dw_Etl/DW/DW/01` → `04` → `05`; luego ejecutar `Package.dtsx` en Visual Studio (ajustar `pRutaDatos`, `pServidor` y `pBaseDatos` en `Project.params`) y verificar con `08_ETL_Verificacion_Pruebas.sql` (`@PRUEBA = 'P1'`...`'P5'`). `07_ETL_Reinicio_DW_SOLO_PRUEBAS.sql` borra el DW: úsese solo para repetir la prueba P1.
4. **Seguridad** — `03_seguridad/02` (roles y DDM) → `03` (auditoría; requiere permisos de servidor) → `04` (índice) y `powershell -ExecutionPolicy Bypass -File 03_seguridad/04_Medir_Indice.ps1` → `05` (pruebas de seguridad) → `01` (backup, verificación y restore de prueba).
5. **NoSQL** — `python 04_nosql/python/04_generar_documentos_mongodb.py`; en `mongosh`: `js/01` → importar `datos/genoma_documentos.ndjson` → `js/02` … `js/06`; en SSMS: `sql/07`.
6. **Dashboard** — abrir `06_dashboard/DataSalud_Dashboard.pbip`, actualizar datos y contrastar con `06_KPIs_Validacion_DW.sql`.
7. **Big Data** — abrir `07_bigdata/07_PySpark_DataSalud.ipynb` y ejecutar todas las celdas (crea las réplicas ×10 y ×100 y escribe en `resultados/`).

## 4. Datos personales

El dataset es abierto, pero contiene UUID de muestra y ubicación a nivel de distrito. Los scripts de seguridad aplican roles de mínimo privilegio y enmascaramiento dinámico; las evidencias enmascaran el usuario de Windows. Los archivos `.bak` contienen registros a nivel de paciente y no deben publicarse.
