<#
  DataSalud Peru - Medicion reproducible de la consulta critica antes y despues del indice.
  Para cada fase: 1 ejecucion con plan real (STATISTICS XML) y lecturas logicas (STATISTICS IO),
  luego 30 ejecuciones cronometradas en caliente (cache de datos ya cargado).
  Salidas en 03_seguridad\resultados:
    indice_antes_despues.csv            metricas por fase
    indice_tiempos_ejecuciones.csv      las 30 mediciones de cada fase
    plan_ANTES_sin_indice.sqlplan       planes reales (se abren en SSMS)
    plan_DESPUES_con_indice.sqlplan
  Uso: powershell -ExecutionPolicy Bypass -File 03_seguridad\04_Medir_Indice.ps1 [-Servidor ISISCER] [-Repeticiones 30]
#>
param([string]$Servidor = 'ISISCER', [int]$Repeticiones = 30)
$ErrorActionPreference = 'Stop'
$out = Join-Path $PSScriptRoot 'resultados'
New-Item -ItemType Directory -Force $out | Out-Null
$consulta = @"
SELECT RESULTADO, COUNT(*) AS Muestras
FROM dbo.Genoma2021_Validado
WHERE DEPARTAMENTO_PACIENTE = N'LA LIBERTAD'
  AND FECHA_MUESTRA BETWEEN N'20210101' AND N'20210630'
GROUP BY RESULTADO
ORDER BY Muestras DESC;
"@
$cn = New-Object System.Data.SqlClient.SqlConnection "Server=$Servidor;Database=DataSaludPeru;Integrated Security=True;TrustServerCertificate=True"
$script:mensajes = New-Object System.Collections.Generic.List[string]
$cn.add_InfoMessage({ param($s, $e) foreach ($m in $e.Errors) { $script:mensajes.Add($m.Message) } })
$cn.Open()
function Invoke-Sql([string]$sql) { $c = $cn.CreateCommand(); $c.CommandText = $sql; $c.CommandTimeout = 0; [void]$c.ExecuteNonQuery() }
function Measure-Fase([string]$fase) {
    $script:mensajes.Clear()
    Invoke-Sql 'SET STATISTICS IO ON; SET STATISTICS XML ON;'
    $c = $cn.CreateCommand(); $c.CommandText = $consulta
    $r = $c.ExecuteReader(); $filas = 0; $muestras = 0; $plan = $null
    do {
        while ($r.Read()) {
            if ($r.GetName(0) -like 'Microsoft SQL Server*') { $plan = $r.GetString(0) }
            else { $filas++; $muestras += [int]$r['Muestras'] }
        }
    } while ($r.NextResult())
    $r.Close()
    Invoke-Sql 'SET STATISTICS XML OFF; SET STATISTICS IO OFF;'
    $lecturas = ($script:mensajes | Select-String "Table 'Genoma2021_Validado'.*?logical reads (\d+)" | ForEach-Object { [int]$_.Matches[0].Groups[1].Value } | Measure-Object -Sum).Sum
    [xml]$x = $plan
    $ns = New-Object Xml.XmlNamespaceManager $x.NameTable; $ns.AddNamespace('p', 'http://schemas.microsoft.com/sqlserver/2004/07/showplan')
    $stmt = $x.SelectSingleNode('//p:StmtSimple', $ns)
    $ops = ($x.SelectNodes('//p:RelOp', $ns) | ForEach-Object { $_.PhysicalOp } | Select-Object -Unique) -join ' > '
    $acceso = ($x.SelectNodes('//p:RelOp', $ns) | Where-Object { $_.PhysicalOp -match 'Scan|Seek' } | ForEach-Object { $_.PhysicalOp }) -join ', '
    $leidasPlan = ($x.SelectNodes('//p:RelOp', $ns) | Where-Object { $_.PhysicalOp -match 'Scan|Seek' } | ForEach-Object { [double]$_.EstimatedRowsRead } | Measure-Object -Sum).Sum
    $archivo = Join-Path $out ("plan_{0}.sqlplan" -f $fase)
    [IO.File]::WriteAllText($archivo, $plan, (New-Object Text.UTF8Encoding $false))
    # tiempos en caliente
    $sw = New-Object Diagnostics.Stopwatch; $tiempos = @()
    for ($i = 1; $i -le $Repeticiones; $i++) {
        $c2 = $cn.CreateCommand(); $c2.CommandText = $consulta
        $sw.Restart(); $r2 = $c2.ExecuteReader(); while ($r2.Read()) { }; $r2.Close(); $sw.Stop()
        $tiempos += $sw.Elapsed.TotalMilliseconds
    }
    $ord = $tiempos | Sort-Object
    [pscustomobject]@{
        Fase = $fase; FilasResultado = $filas; MuestrasContadas = $muestras
        OperadorAcceso = $acceso; OperadoresPlan = $ops
        FilasLeidasEstimadas = $leidasPlan
        LecturasLogicas = $lecturas
        CosteEstimadoPlan = [math]::Round([double]$stmt.StatementSubTreeCost, 6)
        TiempoMedioMs = [math]::Round(($tiempos | Measure-Object -Average).Average, 3)
        TiempoMedianaMs = [math]::Round($ord[[int][math]::Floor($ord.Count / 2)], 3)
        TiempoMinMs = [math]::Round($ord[0], 3); TiempoMaxMs = [math]::Round($ord[-1], 3)
        Repeticiones = $Repeticiones; Plan = Split-Path $archivo -Leaf
        Fecha = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
    }, $tiempos
}
Invoke-Sql 'DROP INDEX IF EXISTS IX_Genoma2021_Validado_Depto_Fecha ON dbo.Genoma2021_Validado;'
$antes, $tAntes = Measure-Fase 'ANTES_sin_indice'
Invoke-Sql 'CREATE NONCLUSTERED INDEX IX_Genoma2021_Validado_Depto_Fecha ON dbo.Genoma2021_Validado (DEPARTAMENTO_PACIENTE, FECHA_MUESTRA) INCLUDE (RESULTADO);'
$despues, $tDespues = Measure-Fase 'DESPUES_con_indice'
$cn.Close()
$antes, $despues | Export-Csv (Join-Path $out 'indice_antes_despues.csv') -NoTypeInformation -Encoding UTF8
$det = for ($i = 0; $i -lt $Repeticiones; $i++) { [pscustomobject]@{ Ejecucion = $i + 1; AntesMs = [math]::Round($tAntes[$i], 3); DespuesMs = [math]::Round($tDespues[$i], 3) } }
$det | Export-Csv (Join-Path $out 'indice_tiempos_ejecuciones.csv') -NoTypeInformation -Encoding UTF8
$antes, $despues | Format-List
"Reduccion de lecturas logicas: {0:N1} %" -f ((1 - $despues.LecturasLogicas / $antes.LecturasLogicas) * 100)
"Reduccion del coste estimado:  {0:N1} %" -f ((1 - $despues.CosteEstimadoPlan / $antes.CosteEstimadoPlan) * 100)
"Mismo resultado antes y despues: {0}" -f ($antes.MuestrasContadas -eq $despues.MuestrasContadas -and $antes.FilasResultado -eq $despues.FilasResultado)
