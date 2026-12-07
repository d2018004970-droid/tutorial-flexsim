<#
  build.ps1 — Conversor Word-Mestre (.md) -> assets/js/content.js
  Le o Word_Mestre.md (texto simples com marcadores entre colchetes),
  monta a hierarquia Aula -> Modelo -> Etapa -> Coluna -> Campos/Propriedades
  de forma deterministica (sem IA) e gera:
    - assets/js/content.js   (window.TUTORIAL_CONTENT = {...})
    - build/relatorio-build.txt (contagens + avisos)
    - images/web/*.jpg        (copias otimizadas para o site)
    - Word_Mestre_Visualizacao.docx (documento Word so-leitura, para visualizar)
  Downloads: arquivos em downloads/ (roteiros em downloads/roteiros/) sao detectados aqui;
  o site monta os botoes de download automaticamente (ver docs/Guia_Word_Mestre.html, secao 8).
  Uso: duplo clique em build/Gerar_Site.bat, ou:
    powershell -NoProfile -ExecutionPolicy Bypass -File build\build.ps1
#>

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.IO.Compression.FileSystem

# ------------------------------------------------------------------
# Caminhos
# ------------------------------------------------------------------
$RootDir       = Split-Path -Parent $PSScriptRoot
$MdPath        = Join-Path $RootDir 'Word_Mestre.md'
$ImagesDir     = Join-Path $RootDir 'images'
$WebImagesDir  = Join-Path $ImagesDir 'web'
$WordMediaDir  = Join-Path $ImagesDir 'word-media'
$AssetsJsDir   = Join-Path $RootDir 'assets\js'
$ContentJsPath = Join-Path $AssetsJsDir 'content.js'
$ReportPath    = Join-Path $PSScriptRoot 'relatorio-build.txt'

foreach ($d in @($WebImagesDir, $WordMediaDir, $AssetsJsDir)) {
  if (-not (Test-Path $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
}

if (-not (Test-Path $MdPath)) {
  Write-Host "ERRO: nao encontrei $MdPath" -ForegroundColor Red
  exit 1
}

# ------------------------------------------------------------------
# Avisos / relatorio
# ------------------------------------------------------------------
$Warnings = New-Object System.Collections.Generic.List[string]
function Add-Warning([string]$msg) { [void]$Warnings.Add($msg) }

function Escape-Html([string]$s) {
  # Escapa & < > do texto digitado pelo autor, MAS preserva as tags literais
  # <b> e </b> (usadas para negrito), trocando-as por marcadores temporarios
  # antes de escapar e devolvendo-as depois.
  if ($null -eq $s) { return '' }
  $s = $s -replace '<b>', "`u{E000}"
  $s = $s -replace '</b>', "`u{E001}"
  $s = $s -replace '&', '&amp;'
  $s = $s -replace '<', '&lt;'
  $s = $s -replace '>', '&gt;'
  $s = $s -replace "`u{E000}", '<b>'
  $s = $s -replace "`u{E001}", '</b>'
  return $s
}

# ------------------------------------------------------------------
# 1)-3) Ler o Word_Mestre.md e achatar em uma lista de "linhas"
#       {text, style}. style='Ttulo2' para "## Aula", 'Ttulo3' para "### Modelo".
#       Tudo antes do primeiro "## " e ignorado (preambulo/comentarios).
# ------------------------------------------------------------------
$RawLines = Get-Content -Path $MdPath -Encoding UTF8
$Lines = New-Object System.Collections.Generic.List[object]
$seenFirstHeading = $false

foreach ($raw in $RawLines) {
  if ($raw -match '^\s*<!--.*-->\s*$') { continue }  # comentarios HTML no .md, ignorados
  $style = $null
  $text = $raw
  if ($raw -match '^##\s+(.*)$') { $style = 'Ttulo2'; $text = Escape-Html $Matches[1].Trim(); $seenFirstHeading = $true }
  elseif ($raw -match '^###\s+(.*)$') { $style = 'Ttulo3'; $text = Escape-Html $Matches[1].Trim(); $seenFirstHeading = $true }
  elseif (-not $seenFirstHeading) { continue }  # preambulo antes da 1a Aula
  else { $text = Escape-Html $raw }
  $Lines.Add([PSCustomObject]@{ text = $text; style = $style })
}
$WorkLines = $Lines

# ------------------------------------------------------------------
# 5) Tabelas de marcadores
# ------------------------------------------------------------------
$PropertyTitleMap = @{
  'NOME'            = 'Nome'
  'VISUALS'         = 'Visuals'
  'SOURCE'          = 'Source'
  'QUEUE'           = 'Queue'
  'PROCESSOR'       = 'Processor'
  'MULTIPROCESSOR'  = 'MultiProcessor'
  'CONVEYOR'        = 'Conveyor'
  'NETWORKNODE'     = 'NetworkNode'
  'DECISION_POINT'  = 'Decision Point'
  'OPTIONS'         = 'Options'
  'A*NAVIGATION'    = 'A* Navigator Properties'
  'A*_NAVIGATOR'    = 'A* Navigator Properties'
  'GLOBAL_TABLE'    = 'Global Table'
  'TABLE'           = 'Table'
  'PORTS'           = 'Ports'
  'TRIGGERS'        = 'Triggers'
  'OUTPUT'          = 'Output'
  'STORAGE_OBJECT'  = 'Storage Object'
  'FUNCTIONS'       = 'Functions'
  'MEMBERS'         = 'Members'
  'DATA'            = 'Data'
  'SAMPLE_GENERATION' = 'Sample Generation'
  'EXPERIMENTER'    = 'Experimenter'
  'RUN TIME'        = 'Run Time'
  'RUN_TIME'        = 'Run Time'
  'TASKEXECUTER'    = 'TaskExecuter'
  'ROBOT'           = 'Robot'
  'GROUP_PROPERTIES' = 'Group Properties'
  'JOBS'            = 'Jobs'
  'NAME'            = 'Name'
}
$InlineOnlyTokens = @('CHECK', 'UNCHECK', 'PLUS', 'LETRA_VERMELHA', 'FIM_LETRA_VERMELHA')
$KnownSimpleMarkers = @('TITULO','PRINT','ROTEIRO','OBJETO','CAMINHO','ACAO_MOUSE','OBSERVACAO','PROPERTIES','ETAPA','COLUNA','FIM_COLUNA')

# ------------------------------------------------------------------
# 6) Maquina de estados
# ------------------------------------------------------------------
$Courses = New-Object System.Collections.Generic.List[object]
$curCourse = $null
$curModel = $null
$curStage = $null
$curColumn = $null
$currentTarget = $null   # scriptblock: recebe uma linha de texto e acumula no campo aberto

function New-Column {
  return [PSCustomObject]@{
    title       = $null
    prints      = (New-Object System.Collections.Generic.List[object])
    roteiro     = (New-Object System.Collections.Generic.List[string])
    objeto      = (New-Object System.Collections.Generic.List[string])
    caminho     = (New-Object System.Collections.Generic.List[string])
    acao        = (New-Object System.Collections.Generic.List[string])
    properties  = (New-Object System.Collections.Generic.List[object])
    observacoes = (New-Object System.Collections.Generic.List[object])
  }
}

function Ensure-Column([string]$markerName) {
  if (-not $script:curStage) {
    Add-Warning "[$markerName] fora de uma Etapa — ignorado."
    return $false
  }
  if (-not $script:curColumn) {
    $loc = "Modelo $($script:curModel.number), Etapa $($script:curStage.number)"
    Add-Warning "[$markerName] fora de [COLUNA] — coluna implicita criada ($loc)."
    $script:curColumn = New-Column
    $script:curStage.columns.Add($script:curColumn)
  }
  return $true
}

$reCourse = '^\s*\d+\)\s*Aula\s*0*(\d+)\s*[-\u2013\u2014]?\s*(.*)$'
$reModel  = '^\s*(\d+)\.(\d+)\)\s*Modelo\s*0*(\d+)\b\s*(.*)$'
$reMarker = '^\[([^\]]+)\]\s*(.*)$'

foreach ($ln in $WorkLines) {
  $text = $ln.text
  $style = $ln.style

  if ($style -eq 'Ttulo2') {
    if (-not $text.Trim()) { continue }
    if ($text -match $reCourse) {
      $num = [int]$Matches[1]
      $title = $Matches[2].Trim()
      $curCourse = [PSCustomObject]@{
        id     = ('aula-{0:D2}' -f $num)
        number = $num
        title  = $title
        models = (New-Object System.Collections.Generic.List[object])
      }
      if (-not $title) { Add-Warning "Aula $num sem titulo apos o traco." }
      $Courses.Add($curCourse)
      $curModel = $null; $curStage = $null; $curColumn = $null; $currentTarget = $null
    } else {
      Add-Warning "Linha Ttulo2 nao reconhecida como Aula: '$text'"
    }
    continue
  }

  if ($style -eq 'Ttulo3') {
    if (-not $text.Trim()) { continue }
    if ($text -match $reModel) {
      if (-not $curCourse) {
        Add-Warning "Modelo '$text' encontrado sem Aula corrente — ignorado."
        continue
      }
      $modelNum = [int]$Matches[3]
      $curModel = [PSCustomObject]@{
        id     = ('modelo-{0:D2}' -f $modelNum)
        number = $modelNum
        label  = $text.Trim()
        stages = (New-Object System.Collections.Generic.List[object])
        layout = $null
        roteiroFile = $null
      }
      $curCourse.models.Add($curModel)
      $curStage = $null; $curColumn = $null; $currentTarget = $null
    } else {
      Add-Warning "Linha Ttulo3 nao reconhecida como Modelo: '$text'"
    }
    continue
  }

  $marker = $null; $rest = $text
  if ($text -match $reMarker) { $marker = $Matches[1]; $rest = $Matches[2] }

  $isImageFile = $marker -and ($marker -match '\.(png|bmp|ico|jpg|jpeg|svg)$')
  $isInlineOnly = $marker -and ($InlineOnlyTokens -contains $marker.ToUpper())

  if (-not $marker -or $isImageFile -or $isInlineOnly) {
    if ($currentTarget) { & $currentTarget $text }
    elseif ($text.Trim()) { Add-Warning "Texto fora de qualquer campo ignorado: '$text'" }
    continue
  }

  $M = $marker.ToUpper()

  switch ($M) {
    'ETAPA' {
      if (-not $curModel) {
        Add-Warning "[ETAPA] '$rest' encontrada sem Modelo corrente — ignorada."
        $curStage = $null; continue
      }
      $stageType = 'normal'
      # So e "Resultados" se o titulo COMECA assim (com ou sem "Etapa NN -"); a palavra no meio do titulo nao conta.
      if ($rest -match '(?i)^\s*(Etapa\s*\d+\W+)?resultados?\b') { $stageType = 'results' }
      elseif ($rest -match '(?i)\bfinal\b') { $stageType = 'final' }
      $numMatch = [regex]::Match($rest, '(?i)Etapa\s*0*(\d+)')
      $stageNumber = if ($numMatch.Success) { '{0:D2}' -f [int]$numMatch.Groups[1].Value } else { '{0:D2}' -f ($curModel.stages.Count + 1) }
      $curStage = [PSCustomObject]@{
        id      = "$($curModel.id)-etapa-$stageNumber"
        number  = $stageNumber
        type    = $stageType
        title   = $rest.Trim()
        columns = (New-Object System.Collections.Generic.List[object])
      }
      $curModel.stages.Add($curStage)
      $curColumn = $null; $currentTarget = $null
    }
    'COLUNA' {
      if (-not $curStage) { Add-Warning "[COLUNA] fora de uma Etapa — ignorada."; continue }
      $curColumn = New-Column
      $curStage.columns.Add($curColumn)
      $currentTarget = $null
      if ($rest.Trim()) { if ($currentTarget) { & $currentTarget $rest } }
    }
    'FIM_COLUNA' {
      $curColumn = $null; $currentTarget = $null
    }
    'TITULO' {
      if (-not (Ensure-Column $M)) { continue }
      $col = $curColumn
      if ($rest.Trim()) { $col.title = $rest.Trim() }
      $currentTarget = { param($t) if ($t.Trim()) { $col.title = (($col.title, $t.Trim()) -join ' ').Trim() } }.GetNewClosure()
    }
    'PRINT' {
      if (-not (Ensure-Column $M)) { continue }
      $pr = [PSCustomObject]@{ file = $rest.Trim(); w = $null; h = $null }
      $curColumn.prints.Add($pr)
      $currentTarget = { param($t) if ($t.Trim()) { $pr.file = ($pr.file + $t).Trim() } }.GetNewClosure()
    }
    'ROTEIRO' {
      if (-not (Ensure-Column $M)) { continue }
      $lst = $curColumn.roteiro
      if ($rest.Trim() -or $rest -eq '') { $lst.Add($rest) }
      $currentTarget = { param($t) $lst.Add($t) }.GetNewClosure()
    }
    'OBJETO' {
      if (-not (Ensure-Column $M)) { continue }
      $lst = $curColumn.objeto
      $lst.Add($rest)
      $currentTarget = { param($t) $lst.Add($t) }.GetNewClosure()
    }
    'CAMINHO' {
      if (-not (Ensure-Column $M)) { continue }
      $lst = $curColumn.caminho
      $lst.Add($rest)
      $currentTarget = { param($t) $lst.Add($t) }.GetNewClosure()
    }
    'ACAO_MOUSE' {
      if (-not (Ensure-Column $M)) { continue }
      $lst = $curColumn.acao
      $lst.Add($rest)
      $currentTarget = { param($t) $lst.Add($t) }.GetNewClosure()
    }
    'OBSERVACAO' {
      if (-not (Ensure-Column $M)) { continue }
      $block = New-Object System.Collections.Generic.List[string]
      $block.Add($rest)
      $curColumn.observacoes.Add($block)
      $currentTarget = { param($t) $block.Add($t) }.GetNewClosure()
    }
    'PROPERTIES' {
      if (-not (Ensure-Column $M)) { continue }
      $currentTarget = $null
    }
    default {
      if (-not (Ensure-Column $M)) { continue }
      $title = $PropertyTitleMap[$M]
      if (-not $title) {
        $title = $marker
        $loc = "Modelo $($curModel.number), Etapa $($curStage.number)"
        Add-Warning "Marcador desconhecido '[$marker]' tratado como propriedade generica ($loc)."
      }
      $keyNorm = if ($M -eq 'A*_NAVIGATOR') { 'A*NAVIGATION' } else { $M }
      $propObj = [PSCustomObject]@{ key = $keyNorm; title = $title; lines = (New-Object System.Collections.Generic.List[string]) }
      $propObj.lines.Add($rest)
      $curColumn.properties.Add($propObj)
      $currentTarget = { param($t) $propObj.lines.Add($t) }.GetNewClosure()
    }
  }
}

# ------------------------------------------------------------------
# 7) Limpeza: remover linhas totalmente vazias nas bordas de cada campo,
#    checar prints (existencia + dimensao), montar contagens.
# ------------------------------------------------------------------
function Trim-EdgeBlank([System.Collections.Generic.List[string]]$list) {
  while ($list.Count -gt 0 -and $list[0].Trim() -eq '') { $list.RemoveAt(0) }
  while ($list.Count -gt 0 -and $list[$list.Count - 1].Trim() -eq '') { $list.RemoveAt($list.Count - 1) }
}

$countColumns = 0
$countPrints = 0
$countStages = 0
$countModels = 0
$usedPrints = New-Object 'System.Collections.Generic.HashSet[string]'

foreach ($course in $Courses) {
  foreach ($model in $course.models) {
    $countModels++
    foreach ($stage in $model.stages) {
      $countStages++
      foreach ($col in $stage.columns) {
        $countColumns++
        Trim-EdgeBlank $col.roteiro
        Trim-EdgeBlank $col.objeto
        Trim-EdgeBlank $col.caminho
        Trim-EdgeBlank $col.acao
        foreach ($block in $col.observacoes) { Trim-EdgeBlank $block }
        foreach ($p in $col.properties) { Trim-EdgeBlank $p.lines }
        if (-not $col.title) {
          Add-Warning "Coluna sem [TITULO] em Modelo $($model.number), Etapa $($stage.number)."
        }
        foreach ($pr in $col.prints) {
          $countPrints++
          [void]$usedPrints.Add($pr.file.ToLowerInvariant())
          $imgPath = Join-Path $ImagesDir $pr.file
          if (-not (Test-Path $imgPath)) {
            Add-Warning "Print ausente: '$($pr.file)' (Modelo $($model.number), Etapa $($stage.number))."
          } else {
            try {
              $img = [System.Drawing.Image]::FromFile($imgPath)
              $pr.w = $img.Width; $pr.h = $img.Height
              $img.Dispose()
            } catch { Add-Warning "Nao consegui ler dimensoes de '$($pr.file)'." }
          }
        }
      }
    }
  }
}

# prints soltos: arquivos AULAX_MODELOY_* em images/ que nenhum [PRINT] do Word_Mestre.md cita.
# So olha nomes no padrao de print; icones repetidos (down_arrow.bmp etc.) sao ignorados.
Get-ChildItem -LiteralPath $ImagesDir -File |
  Where-Object { $_.Name -match '^AULA\d+_MODELO\d+_.+\.(png|jpe?g|bmp)$' } |
  Sort-Object Name |
  ForEach-Object {
    if (-not $usedPrints.Contains($_.Name.ToLowerInvariant())) {
      Add-Warning "Print na pasta images/ que nao esta no Word_Mestre.md: '$($_.Name)'."
    }
  }

# ------------------------------------------------------------------
# 8) Dados derivados: resultados (KPIs) por etapa final/resultados
# ------------------------------------------------------------------
function Get-JoinedText($col) {
  $parts = @()
  $parts += $col.roteiro
  foreach ($b in $col.observacoes) { $parts += $b }
  return ($parts -join "`n")
}

foreach ($course in $Courses) {
  foreach ($model in $course.models) {
    foreach ($stage in $model.stages) {
      if ($stage.type -ne 'results' -and $stage.type -ne 'final') { continue }
      $allText = ($stage.columns | ForEach-Object { Get-JoinedText $_ }) -join "`n"
      $throughput = $null
      $tpMatch = [regex]::Match($allText, '([\d\.]{2,})\s*unidades')
      if ($tpMatch.Success) { $throughput = $tpMatch.Groups[1].Value }
      $processing = New-Object System.Collections.Generic.List[object]
      foreach ($m in [regex]::Matches($allText, '([A-ZÁÉÍÓÚÇ_][A-ZÁÉÍÓÚÇ0-9_]{2,}?)\s*:\s*(\d+,\d+)\s*%')) {
        $processing.Add([PSCustomObject]@{ name = $m.Groups[1].Value; pct = [double]($m.Groups[2].Value -replace ',', '.') })
      }
      if ($throughput -or $processing.Count -gt 0) {
        $stage | Add-Member -NotePropertyName results -NotePropertyValue ([PSCustomObject]@{
          throughput = $throughput
          processing = $processing
          raw        = $allText
        })
      }
    }
  }
}

# ------------------------------------------------------------------
# 9) Layout (mini-mapa): objetos e coordenadas por modelo, acumulado
# ------------------------------------------------------------------
function Normalize-ObjName([string]$n) {
  if (-not $n) { return $n }
  $n = $n.ToUpper().Trim()
  $n = $n -replace '[ÁÀÂÃ]', 'A' -replace '[ÉÊ]', 'E' -replace '[ÍÎ]', 'I' -replace '[ÓÔÕ]', 'O' -replace '[ÚÛ]', 'U' -replace 'Ç', 'C'
  $n = $n -replace '["“”]', ''
  $n = $n.Trim()
  return $n
}

$typeRegex = '(Location\s*[-–—]\s*(?:Kiosk|Registration)|Source|Queue|MultiProcessor|Processor|Sink|Operator|Conveyor|NetworkNode|Decision Point|Combiner|Separator|Rack|Global Table|A\*? ?Navigation)'
function Normalize-ObjType([string]$t) {
  $t = $t.Trim()
  if ($t -match '^Location.*(Kiosk|Registration)$') { return "Location - $($Matches[1])" }
  return $t
}
# Tamanho padrao (X x Y, em metros) de cada tipo recem-inserido no FlexSim, para o mini-mapa em escala.
# Objetos redimensionados informam o tamanho real no [VISUALS]:  "NOME" - Size X = 25.00 ; Y = 1.50
$DefaultSizes = @{
  'Source'                  = @(1.06, 1.06)
  'Queue'                   = @(2.00, 2.00)
  'Processor'               = @(4.00, 3.00)
  'MultiProcessor'          = @(5.00, 3.08)
  'Combiner'                = @(4.02, 3.01)
  'Separator'               = @(4.02, 3.01)
  'Sink'                    = @(1.06, 1.06)
  'Operator'                = @(0.40, 0.58)
  'Rack'                    = @(20.00, 1.50)
  'NetworkNode'             = @(0.01, 0.01)
  'Decision Point'          = @(0.01, 0.01)
  'Location - Kiosk'        = @(0.36, 0.58)
  'Location - Registration' = @(2.00, 2.00)
}
$sizeMap = @{}        # nome normalizado -> @(X, Y) informado com "Size" no [VISUALS]
$globalLayout = @{}   # nome normalizado -> objeto layout (persistente entre modelos)
$nameTypeMap = @{}    # nome normalizado -> tipo (persistente no documento inteiro, para nao depender
                       # de qual foi o ULTIMO tipo mencionado na mesma coluna quando ha mais de um objeto)

foreach ($course in $Courses) {
  # Aulas Extras (numero >= 90) sao modelos independentes: o mini-mapa delas comeca vazio e
  # nada delas "vaza" para as aulas normais seguintes (ex.: Sink SAIDA_CLIENTES do Modelo 90
  # nao pode mover o SAIDA_CLIENTES da fabrica no Modelo 11).
  $isExtraCourse = ($course.number -ge 90)
  if ($isExtraCourse) {
    $savedLayout = $globalLayout; $savedTypes = $nameTypeMap; $savedSizes = $sizeMap
    $globalLayout = @{}; $nameTypeMap = $nameTypeMap.Clone(); $sizeMap = @{}
  }
  foreach ($model in $course.models) {
    $newNamesThisModel = New-Object System.Collections.Generic.HashSet[string]

    foreach ($stage in $model.stages) {
      foreach ($col in $stage.columns) {
        # nomes citados em [OBJETO]
        $namePattern = $typeRegex + '\s*[-–—]?\s*["“]?([A-Za-zÀ-ÿ0-9_]+)'
        $namesInObjeto = New-Object System.Collections.Generic.List[string]
        $typeInObjeto = $null
        foreach ($ln2 in $col.objeto) {
          $namePattern = $typeRegex + '\s*[-\u2013\u2014]?\s*["\u201c]?([A-Za-z\u00c0-\u00ff0-9_]+)'
          $mm = [regex]::Match($ln2, $namePattern)
          if ($mm.Success) {
            $typeInObjeto = Normalize-ObjType $mm.Groups[1].Value
            $nm = Normalize-ObjName $mm.Groups[2].Value
            # "(REMOVIDO)" no [OBJETO]: o objeto foi apagado do modelo -> sai do mini-mapa daqui em diante
            if ($nm -and $ln2 -match '\(\s*REMOVID[OA]S?\s*\)') {
              if ($globalLayout.ContainsKey($nm)) { $globalLayout.Remove($nm) }
              if ($sizeMap.ContainsKey($nm)) { $sizeMap.Remove($nm) }
              continue
            }
            if ($nm) {
              $namesInObjeto.Add($nm)
              $nameTypeMap[$nm] = $typeInObjeto
            }
          }
        }

        # renomeacao: [NOME]/[NAME] com linhas "Tipo - "NOVO_NOME"" renomeia os objetos do [OBJETO]
        # da mesma coluna, casando por tipo e na ordem (ex.: Processor "TESTE" -> Processor "TESTE_1").
        # O nome antigo sai do mini-mapa (senao vira objeto fantasma) e o novo herda a posicao.
        $objTypes = @($namesInObjeto | ForEach-Object { $nameTypeMap[$_] })
        $usedIdx = @{}
        foreach ($p in $col.properties) {
          if ($p.key -notin @('NOME', 'NAME')) { continue }
          foreach ($ln2 in $p.lines) {
            $mm = [regex]::Match($ln2, $namePattern)
            if (-not $mm.Success) { continue }
            $newType = Normalize-ObjType $mm.Groups[1].Value
            $newNm = Normalize-ObjName $mm.Groups[2].Value
            if (-not $newNm) { continue }
            $nameTypeMap[$newNm] = $newType
            for ($oi = 0; $oi -lt $namesInObjeto.Count; $oi++) {
              if ($usedIdx.ContainsKey($oi) -or $objTypes[$oi] -ne $newType) { continue }
              $usedIdx[$oi] = $true
              $oldNm = $namesInObjeto[$oi]
              if ($oldNm -ne $newNm) {
                if ($globalLayout.ContainsKey($oldNm)) {
                  if (-not $globalLayout.ContainsKey($newNm)) {
                    $moved = $globalLayout[$oldNm]
                    $globalLayout[$newNm] = [PSCustomObject]@{ name = $newNm; type = $newType; x = $moved.x; y = $moved.y; rot = $moved.rot; stageId = $stage.id }
                    [void]$newNamesThisModel.Add($newNm)
                  }
                  $globalLayout.Remove($oldNm)
                }
                $namesInObjeto[$oi] = $newNm
              }
              break
            }
          }
        }

        # posicoes em properties (VISUALS / NOME+coords / DECISION_POINT)
        foreach ($p in $col.properties) {
          if ($p.key -notin @('VISUALS', 'DECISION_POINT')) { continue }
          # No [VISUALS], como no Quick Properties do FlexSim: [Mid6_small.png] = posicao,
          # [rotate_arrow.png] = rotacao, [_resize.png] (ou a palavra Size) = tamanho.
          # Tamanho e rotacao sao lidos a parte para nao serem confundidos com posicao.
          # (No [DECISION_POINT] o _resize.png continua sendo lido como posicao, como sempre foi.)
          $sizeRe = if ($p.key -eq 'VISUALS') { '\bSize\b|resize\.png' } else { '\bSize\b' }
          $sizeLines = @($p.lines | Where-Object { $_ -match $sizeRe })
          $rotLines  = @($p.lines | Where-Object { $_ -match 'rotate_arrow' })
          $lines2 = @($p.lines | Where-Object { $_ -notmatch $sizeRe -and $_ -notmatch 'rotate_arrow' }) -join "`n"
          $prefixRe = '(?:["“]?([A-Za-zÀ-ÿ0-9_]+)["”]?\s*[:–-]\s*(?:\[[^\]]*\]\s*)?)?'
          $coordMatches = @([regex]::Matches($lines2, $prefixRe + 'X\s*=\s*(-?[\d.,]+)\s*;\s*Y\s*=\s*(-?[\d.,]+)'))
          $placedHere = New-Object System.Collections.Generic.List[string]
          for ($ci = 0; $ci -lt $coordMatches.Count; $ci++) {
            $coordM = $coordMatches[$ci]
            $nmPrefix = $coordM.Groups[1].Value
            $x = [double]($coordM.Groups[2].Value -replace ',', '.')
            $y = [double]($coordM.Groups[3].Value -replace ',', '.')
            $targetName = $null
            if ($nmPrefix) { $targetName = Normalize-ObjName $nmPrefix }
            elseif ($namesInObjeto.Count -eq 1) { $targetName = $namesInObjeto[0] }
            elseif ($namesInObjeto.Count -eq $coordMatches.Count -and $namesInObjeto.Count -gt 1) {
              $targetName = $namesInObjeto[$ci]
            } elseif ($namesInObjeto.Count -gt 1) {
              # varios objetos citados mas so uma coordenada sem prefixo: prioriza o(s) nome(s)
              # que ainda NAO tem posicao conhecida (objetos ja posicionados em modelos
              # anteriores nao precisam de uma nova coordenada aqui).
              $unresolved = @($namesInObjeto | Where-Object { -not $globalLayout.ContainsKey($_) })
              if ($unresolved.Count -eq 1) {
                $targetName = $unresolved[0]
              } else {
                $targetName = $namesInObjeto[$namesInObjeto.Count - 1]
                Add-Warning "Posicao ambigua (varios objetos, sem prefixo de nome) em Modelo $($model.number), Etapa $($stage.number) — associada a '$targetName'."
              }
            }
            if ($targetName) {
              # mover um objeto nao desfaz a rotacao que ele ja tinha
              $rotVal = 0
              if ($globalLayout.ContainsKey($targetName) -and $globalLayout[$targetName].rot) { $rotVal = $globalLayout[$targetName].rot }
              $resolvedType = if ($nameTypeMap.ContainsKey($targetName)) { $nameTypeMap[$targetName] } else { $typeInObjeto }
              $obj = [PSCustomObject]@{ name = $targetName; type = $resolvedType; x = $x; y = $y; rot = $rotVal; stageId = $stage.id }
              $globalLayout[$targetName] = $obj
              [void]$newNamesThisModel.Add($targetName)
              $placedHere.Add($targetName)
            }
          }

          # Resolve a qual objeto uma linha SEM nome se refere: o unico posicionado neste bloco,
          # o i-esimo (se a quantidade bate) ou o unico citado no [OBJETO].
          $resolveUnnamed = {
            param([int]$idx, [int]$total)
            if ($placedHere.Count -eq $total -and $total -gt 1) { return $placedHere[$idx] }
            if ($placedHere.Count -eq 1) { return $placedHere[0] }
            if ($placedHere.Count -eq 0 -and $namesInObjeto.Count -eq 1) { return $namesInObjeto[0] }
            return $null
          }

          # rotacao:  ["NOME" - ][rotate_arrow.png] Z = 270.00
          for ($ri = 0; $ri -lt $rotLines.Count; $ri++) {
            $rm = [regex]::Match($rotLines[$ri], '^\s*(?:["“]?([A-Za-zÀ-ÿ0-9_]+)["”]?\s*[:–-]\s*)?.*?Z\s*=\s*(-?[\d.,]+)')
            if (-not $rm.Success) { continue }
            $rn = if ($rm.Groups[1].Value) { Normalize-ObjName $rm.Groups[1].Value } else { & $resolveUnnamed $ri $rotLines.Count }
            if ($rn -and $globalLayout.ContainsKey($rn)) { $globalLayout[$rn].rot = [double]($rm.Groups[2].Value -replace ',', '.') }
          }

          # tamanho:  ["NOME" - ][_resize.png] X = 25.00 ; Y = 1.50 ; Z = ...   (ou "Size X = ...")
          for ($si = 0; $si -lt $sizeLines.Count; $si++) {
            $sm = [regex]::Match(($sizeLines[$si] -replace '</?b>', ''), $prefixRe + '(?:Size\s*:?\s*)?X\s*=\s*(-?[\d.,]+)\s*;\s*Y\s*=\s*(-?[\d.,]+)')
            if (-not $sm.Success) { continue }
            $sn = if ($sm.Groups[1].Value) { Normalize-ObjName $sm.Groups[1].Value } else { & $resolveUnnamed $si $sizeLines.Count }
            if ($sn) { $sizeMap[$sn] = @([double]($sm.Groups[2].Value -replace ',', '.'), [double]($sm.Groups[3].Value -replace ',', '.')) }
          }
        }

        # esteiras (CONVEYOR: Start/End)
        foreach ($p in $col.properties) {
          if ($p.key -ne 'CONVEYOR') { continue }
          $lines2 = $p.lines -join "`n"
          $noise = '(?:<[^>]+>|\[[^\]]*\]|\s)*'
          $s1 = [regex]::Match($lines2, "Start:?$noise" + 'X\s*=\s*(-?[\d.,]+)\s*;' + "$noise" + 'Y\s*=\s*(-?[\d.,]+)')
          $e1 = [regex]::Match($lines2, "End:?$noise" + 'X\s*=\s*(-?[\d.,]+)\s*;' + "$noise" + 'Y\s*=\s*(-?[\d.,]+)')
          if ($s1.Success -and $e1.Success) {
            $convName = "CONVEYOR_$($stage.id)_$($col.title -replace '\s','_')"
            $conv = [PSCustomObject]@{
              name = $convName; type = 'Conveyor'
              x1 = [double]($s1.Groups[1].Value -replace ',', '.'); y1 = [double]($s1.Groups[2].Value -replace ',', '.')
              x2 = [double]($e1.Groups[1].Value -replace ',', '.'); y2 = [double]($e1.Groups[2].Value -replace ',', '.')
              stageId = $stage.id
            }
            $globalLayout[$convName] = $conv
            [void]$newNamesThisModel.Add($convName)
          }
        }
      }
    }

    $objectsSnapshot = @()
    foreach ($k in $globalLayout.Keys) {
      $o = $globalLayout[$k]
      $isNew = $newNamesThisModel.Contains($k)
      if ($o.PSObject.Properties.Match('x1').Count -gt 0) {
        $objectsSnapshot += [PSCustomObject]@{ name = $o.name; type = 'Conveyor'; x1 = $o.x1; y1 = $o.y1; x2 = $o.x2; y2 = $o.y2; stageId = $o.stageId; isNew = $isNew }
      } else {
        $sz = $null
        if ($sizeMap.ContainsKey($o.name)) { $sz = $sizeMap[$o.name] }
        elseif ($o.type -and $DefaultSizes.ContainsKey($o.type)) { $sz = $DefaultSizes[$o.type] }
        $sxv = if ($sz) { $sz[0] } else { $null }
        $syv = if ($sz) { $sz[1] } else { $null }
        $objectsSnapshot += [PSCustomObject]@{ name = $o.name; type = $o.type; x = $o.x; y = $o.y; rot = $o.rot; sx = $sxv; sy = $syv; stageId = $o.stageId; isNew = $isNew }
      }
    }
    $model.layout = [PSCustomObject]@{ objects = $objectsSnapshot }
  }
  if ($isExtraCourse) { $globalLayout = $savedLayout; $nameTypeMap = $savedTypes; $sizeMap = $savedSizes }
}

# ------------------------------------------------------------------
# 10) Glossario e atalhos
# ------------------------------------------------------------------
$glossaryMap = @{}
foreach ($course in $Courses) {
  foreach ($model in $course.models) {
    foreach ($obj in $model.layout.objects) {
      if (-not $obj.type) { continue }
      $t = $obj.type
      if (-not $glossaryMap.ContainsKey($t)) { $glossaryMap[$t] = New-Object System.Collections.Generic.HashSet[string] }
      [void]$glossaryMap[$t].Add($obj.stageId)
    }
  }
}
$Glossary = @()
foreach ($k in ($glossaryMap.Keys | Sort-Object)) {
  $Glossary += [PSCustomObject]@{ type = $k; count = $glossaryMap[$k].Count; stages = @($glossaryMap[$k]) }
}

$shortcutPatterns = @(
  @{ key = 'A'; re = '(?i)tecla\s*[“"]?A[”"]?' },
  @{ key = 'S'; re = '(?i)tecla\s*[“"]?S[”"]?' },
  @{ key = 'Q'; re = '(?i)tecla\s*[“"]?Q[”"]?' },
  @{ key = 'Ctrl+C / Ctrl+V'; re = '(?i)CTRL\s*\+\s*C.*CTRL\s*\+\s*V|CTRL\s*\+\s*C|CTRL\s*\+\s*V' },
  @{ key = 'Ctrl + clique'; re = '(?i)CTRL.*clique|segure a tecla ctrl' },
  @{ key = 'Shift + clique'; re = '(?i)shift.*clique' }
)
$shortcutMap = @{}
foreach ($course in $Courses) {
  foreach ($model in $course.models) {
    foreach ($stage in $model.stages) {
      foreach ($col in $stage.columns) {
        $txt = (($col.acao + $col.objeto + $col.roteiro) -join "`n")
        foreach ($sp in $shortcutPatterns) {
          if ($txt -match $sp.re) {
            if (-not $shortcutMap.ContainsKey($sp.key)) { $shortcutMap[$sp.key] = New-Object System.Collections.Generic.HashSet[string] }
            [void]$shortcutMap[$sp.key].Add($stage.id)
          }
        }
      }
    }
  }
}
$Shortcuts = @()
foreach ($k in $shortcutMap.Keys) { $Shortcuts += [PSCustomObject]@{ key = $k; contexts = @($shortcutMap[$k]) } }

# ------------------------------------------------------------------
# 11) Imagens otimizadas para a web (build incremental)
# ------------------------------------------------------------------
$MaxWebWidth = 1400
$JpegQuality = 88
$jpegCodec = [System.Drawing.Imaging.ImageCodecInfo]::GetImageEncoders() | Where-Object { $_.MimeType -eq 'image/jpeg' }
$encParams = New-Object System.Drawing.Imaging.EncoderParameters(1)
$encParams.Param[0] = New-Object System.Drawing.Imaging.EncoderParameter([System.Drawing.Imaging.Encoder]::Quality, [int64]$JpegQuality)

$optimizedCount = 0
# GIFs entram aqui tambem: o DrawImage pega so o primeiro quadro, que o site mostra parado (com botao de play).
Get-ChildItem $ImagesDir -File | Where-Object { $_.Extension -match '\.(png|jpg|jpeg|bmp|gif)$' } | ForEach-Object {
  $srcFile = $_
  $destName = [System.IO.Path]::GetFileNameWithoutExtension($srcFile.Name) + '.jpg'
  $destFile = Join-Path $WebImagesDir $destName
  if ((Test-Path $destFile) -and ((Get-Item $destFile).LastWriteTimeUtc -ge $srcFile.LastWriteTimeUtc)) { return }
  try {
    $imgOrig = [System.Drawing.Image]::FromFile($srcFile.FullName)
    $targetW = [Math]::Min($MaxWebWidth, $imgOrig.Width)
    $targetH = [int]([double]$imgOrig.Height * $targetW / $imgOrig.Width)
    $bmp = New-Object System.Drawing.Bitmap($targetW, $targetH)
    $gfx = [System.Drawing.Graphics]::FromImage($bmp)
    $gfx.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
    $gfx.DrawImage($imgOrig, 0, 0, $targetW, $targetH)
    $bmp.Save($destFile, $jpegCodec, $encParams)
    $gfx.Dispose(); $bmp.Dispose(); $imgOrig.Dispose()
    $optimizedCount++
  } catch {
    Add-Warning "Falha ao otimizar imagem '$($srcFile.Name)': $($_.Exception.Message)"
  }
}

# ------------------------------------------------------------------
# 11.5) Downloads: roteiro de cada modelo (downloads/roteiros/) e arquivos
#       citados como [arquivo.ext] dentro das colunas (downloads/)
# ------------------------------------------------------------------
$DownloadsDir = Join-Path $RootDir 'downloads'
$RoteirosDir  = Join-Path $DownloadsDir 'roteiros'
foreach ($d in @($DownloadsDir, $RoteirosDir)) {
  if (-not (Test-Path $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
}
$DownloadTokenRe = '\[([^\[\]]+\.(?:xlsx|xlsm|xls|csv|skp|docx|doc|pdf|pptx|ppt|zip|fsm|txt))\]'
$roteiroFiles = @(Get-ChildItem -LiteralPath $RoteirosDir -File | Sort-Object Name)
$countRoteiros = 0
$countDownloads = 0

foreach ($course in $Courses) {
  foreach ($model in $course.models) {
    # roteiro do modelo: arquivo em downloads/roteiros cujo nome contem "Modelo N" (qualquer posicao,
    # maiusculas/minusculas tanto faz). Ex.: "ROTEIRO DO MODELO 01 - Education Video Tutorial.docx"
    $matchFiles = @()
    foreach ($rf in $roteiroFiles) {
      if ($rf.Name -match 'modelo[\s_\-]*0*(\d+)(?!\d)') {
        if ([int]$Matches[1] -eq [int]$model.number) { $matchFiles += $rf }
      }
    }
    if ($matchFiles.Count -ge 1) {
      $model.roteiroFile = 'roteiros/' + $matchFiles[0].Name
      $countRoteiros++
      if ($matchFiles.Count -gt 1) {
        Add-Warning "Mais de um roteiro para o Modelo $($model.number) em downloads/roteiros — usando '$($matchFiles[0].Name)'."
      }
    }

    # arquivos citados como [arquivo.ext] nos textos das colunas
    foreach ($stage in $model.stages) {
      foreach ($col in $stage.columns) {
        $texts = New-Object System.Collections.Generic.List[string]
        foreach ($fld in @($col.objeto, $col.caminho, $col.acao, $col.roteiro)) {
          foreach ($t in $fld) { [void]$texts.Add([string]$t) }
        }
        foreach ($blk in $col.observacoes) {
          foreach ($t in $blk) { [void]$texts.Add([string]$t) }
        }
        foreach ($t in $texts) {
          foreach ($mm in [regex]::Matches($t, $DownloadTokenRe, 'IgnoreCase')) {
            $fname = ($mm.Groups[1].Value -replace '&amp;', '&')
            if (Test-Path -LiteralPath (Join-Path $DownloadsDir $fname)) {
              $countDownloads++
            } else {
              Add-Warning "Arquivo para download '$fname' nao encontrado na pasta downloads/ (Modelo $($model.number), Etapa $($stage.number))."
            }
          }
        }
      }
    }
  }
}

# ------------------------------------------------------------------
# 12) Montar objeto final e serializar
# ------------------------------------------------------------------
$Content = [PSCustomObject]@{
  meta = [PSCustomObject]@{
    title = 'Tutorial de Modelagem utilizando FlexSim Education v2027-0'
    generatedAt = (Get-Date -Format 'o')
    source = 'Word_Mestre.md'
    counts = [PSCustomObject]@{ courses = $Courses.Count; models = $countModels; stages = $countStages; columns = $countColumns; prints = $countPrints; roteiros = $countRoteiros; downloads = $countDownloads }
  }
  courses   = $Courses
  glossary  = $Glossary
  shortcuts = $Shortcuts
  warnings  = @($Warnings)
}

$json = $Content | ConvertTo-Json -Depth 30
Set-Content -Path $ContentJsPath -Value "window.TUTORIAL_CONTENT = $json;" -Encoding UTF8

# ------------------------------------------------------------------
# 12.5) Gerar Word_Mestre_Visualizacao.docx — documento so-leitura, bonito
#       de olhar, montado a partir do mesmo Word_Mestre.md, reaproveitando
#       os estilos (fontes, cores, cabecalhos) de build/modelo_estilos.docx.
# ------------------------------------------------------------------
$StyleTemplatePath = Join-Path $PSScriptRoot 'modelo_estilos.docx'
$VisualizacaoPath  = Join-Path $RootDir 'Word_Mestre_Visualizacao.docx'

function Escape-Xml([string]$s) {
  if ($null -eq $s) { return '' }
  return ($s -replace '&', '&amp;' -replace '<', '&lt;' -replace '>', '&gt;')
}

function ConvertTo-DocxParagraph([string]$lineText, [string]$pStyle) {
  # lineText ja vem com <b>/</b> literais (do Escape-Html) e & < > ja
  # escapados como entidades — ou seja, e seguro tratar <b> e </b> como
  # os UNICOS marcadores de tag reais dentro da string.
  $sb = New-Object System.Text.StringBuilder
  [void]$sb.Append('<w:p>')
  if ($pStyle) { [void]$sb.Append("<w:pPr><w:pStyle w:val=`"$pStyle`"/></w:pPr>") }
  if ($lineText) {
    $parts = $lineText -split '(<b>|</b>)'
    $bold = $false
    foreach ($part in $parts) {
      if ($part -eq '<b>') { $bold = $true; continue }
      if ($part -eq '</b>') { $bold = $false; continue }
      if ($part -eq '') { continue }
      $rPr = if ($bold) { '<w:rPr><w:b/></w:rPr>' } else { '' }
      [void]$sb.Append("<w:r>$rPr<w:t xml:space=`"preserve`">$part</w:t></w:r>")
    }
  }
  [void]$sb.Append('</w:p>')
  return $sb.ToString()
}

if (-not (Test-Path $StyleTemplatePath)) {
  Add-Warning "modelo_estilos.docx nao encontrado em build/ — Word_Mestre_Visualizacao.docx nao foi gerado."
} else {
  try {
    $VisTempDir = Join-Path $env:TEMP ('flexsim_vis_' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $VisTempDir -Force | Out-Null
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [System.IO.Compression.ZipFile]::ExtractToDirectory($StyleTemplatePath, $VisTempDir)

    $templateDocXml = Get-Content -Raw -Encoding UTF8 (Join-Path $VisTempDir 'word\document.xml')
    $rootOpenTag = [regex]::Match($templateDocXml, '<w:document\b[^>]*>').Value
    $sectPr = [regex]::Match($templateDocXml, '<w:sectPr\b.*</w:sectPr>').Value
    if (-not $sectPr) { $sectPr = '<w:sectPr><w:pgSz w:w="11906" w:h="16838"/><w:pgMar w:top="1417" w:right="1701" w:bottom="1417" w:left="1701" w:header="708" w:footer="708" w:gutter="0"/></w:sectPr>' }

    $bodyParts = New-Object System.Collections.Generic.List[string]
    $bodyParts.Add(($rootOpenTag))
    $bodyParts.Add('<w:body>')
    $bodyParts.Add((ConvertTo-DocxParagraph (Escape-Xml 'Word-Mestre — Visualizacao (gerado automaticamente a partir de Word_Mestre.md)') 'Ttulo1'))
    $bodyParts.Add((ConvertTo-DocxParagraph (Escape-Xml 'Este documento e SOMENTE PARA LEITURA. Para editar o conteudo, edite Word_Mestre.md no VS Code e rode Gerar_Site.bat de novo.') $null))
    foreach ($ln in $WorkLines) {
      $pStyle = $ln.style
      $bodyParts.Add((ConvertTo-DocxParagraph $ln.text $pStyle))
    }
    $bodyParts.Add($sectPr)
    $bodyParts.Add('</w:body></w:document>')

    $newDocXml = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>' + ($bodyParts -join '')
    [System.IO.File]::WriteAllText((Join-Path $VisTempDir 'word\document.xml'), $newDocXml, (New-Object System.Text.UTF8Encoding($false)))

    if (Test-Path $VisualizacaoPath) { Remove-Item $VisualizacaoPath -Force }
    $zip = [System.IO.Compression.ZipFile]::Open($VisualizacaoPath, [System.IO.Compression.ZipArchiveMode]::Create)
    Get-ChildItem $VisTempDir -Recurse -File | ForEach-Object {
      $relPath = $_.FullName.Substring($VisTempDir.Length + 1) -replace '\\', '/'
      [System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $_.FullName, $relPath) | Out-Null
    }
    $zip.Dispose()
    Remove-Item $VisTempDir -Recurse -Force -ErrorAction SilentlyContinue
  } catch {
    Add-Warning "Falha ao gerar Word_Mestre_Visualizacao.docx: $($_.Exception.Message)"
  }
}

# ------------------------------------------------------------------
# 13) Relatorio
# ------------------------------------------------------------------
$report = New-Object System.Collections.Generic.List[string]
[void]$report.Add('=== RELATORIO DE GERACAO DO SITE — Tutorial FlexSim ===')
[void]$report.Add("Gerado em: $(Get-Date -Format 'dd/MM/yyyy HH:mm:ss')")
[void]$report.Add('')
[void]$report.Add("Aulas: $($Courses.Count)")
[void]$report.Add("Modelos: $countModels")
[void]$report.Add("Etapas: $countStages")
[void]$report.Add("Colunas: $countColumns")
[void]$report.Add("Prints referenciados: $countPrints")
[void]$report.Add("Roteiros para download (downloads/roteiros): $countRoteiros")
[void]$report.Add("Arquivos para download referenciados: $countDownloads")
[void]$report.Add("Imagens otimizadas nesta execucao: $optimizedCount")
[void]$report.Add('')
[void]$report.Add("=== AVISOS ($($Warnings.Count)) ===")
if ($Warnings.Count -eq 0) {
  [void]$report.Add('Nenhum aviso. Tudo certo!')
} else {
  foreach ($w in $Warnings) { [void]$report.Add("- $w") }
}
Set-Content -Path $ReportPath -Value $report -Encoding UTF8

Write-Host ''
Write-Host '=== Site gerado com sucesso ===' -ForegroundColor Green
Write-Host "Aulas: $($Courses.Count)  Modelos: $countModels  Etapas: $countStages  Colunas: $countColumns  Prints: $countPrints"
Write-Host "Avisos: $($Warnings.Count)  (veja build\relatorio-build.txt)"
Write-Host "content.js gerado em: $ContentJsPath"

