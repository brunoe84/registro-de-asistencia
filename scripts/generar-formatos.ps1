<#
  Genera los formatos de la sección «Maestros y Supervisores» (maestros/<slug>/index.html) a partir del firmador de
  AutograFlow de la Solicitud de reembolso (repositorio solicitud-reembolso-sei):
    - solicitud-de-reembolso: el mismo formulario.
    - omse: el mismo motor con el PDF del OMSE (scripts/omse/omse.pdf, sin sus campos rellenables), sus vistas previas
      (vista.jpg 765x990 y pagina.jpg 1913x2475) y los campos de scripts/omse/campos.json.
  A los dos:
    - Les pone el tema de Check-in Asistencia: encabezado azul marino (volver a Maestros y Supervisores, ir a la app y
      el título del documento) en lugar del logo de AutograFlow, los morados pasan al azul de la app, fondo, tarjetas,
      botones y tipografías de la app.
    - Ajustes al motor: el texto sin espacios (correos) se achica si no cabe a lo ancho; las opciones con «tick» se marcan
      con ✓; las opciones con required:true son obligatorias; window.afMotor da el estado del formulario y vuelve a
      generar el PDF con un estado guardado.
    - Guardan una copia (datos escritos y firma) para el administrador al firmar y al llegar a la revisión final
      (migración 0056_formatos_recibidos.sql); el aviso de privacidad lo dice. Con ?generar=1 no envían nada:
      así los abre la app del administrador para volver a generar el PDF.
    - Son de un programa (entorno): el enlace /maestros/<slug>/<programa>/<código> (o ?ent=<código>) pone el área de
      firma y los valores fijos que guardó su administrador, y la copia llega a ese programa. El administrador que
      abre el formato con su sesión de la app ve el enlace de su programa, guarda el área de firma al tocar «✓ Listo»
      y, en el OMSE, los datos de Seminarios e Institutos (campos con "fijo" en campos.json). Migración 0057.
  Se vuelve a ejecutar cada vez que cambia el formulario original o los campos del OMSE:
    pwsh -File scripts/generar-formatos.ps1
#>
param(
  [string]$Origen = (Join-Path $PSScriptRoot '..\..\solicitud-reembolso-sei\index.html'),
  [string]$App = (Join-Path $PSScriptRoot '..'),
  [ValidateSet('reembolso', 'omse')][string[]]$Solo = @('reembolso', 'omse')
)
$ErrorActionPreference = 'Stop'
$utf8 = [Text.UTF8Encoding]::new($false)
$App = (Resolve-Path $App).Path
$plantilla = [IO.File]::ReadAllText((Resolve-Path $Origen), $utf8)
if ($plantilla.Contains('afAppTema')) { throw 'El origen ya tiene el tema de la app: usa el index.html de solicitud-reembolso-sei.' }

function Edit-Once([string]$text, [string]$old, [string]$new, [string]$what) {
  $i = $text.IndexOf($old, [StringComparison]::Ordinal)
  if ($i -lt 0) { throw "No encontrado: $what" }
  if ($text.IndexOf($old, $i + 1, [StringComparison]::Ordinal) -ge 0) { throw "Aparece mas de una vez: $what" }
  return $text.Substring(0, $i) + $new + $text.Substring($i + $old.Length)
}
function B64([byte[]]$b) { [Convert]::ToBase64String($b) }

# Servidor de la app (la clave pública anon; la secreta nunca va en el navegador).
$indexApp = [IO.File]::ReadAllText((Join-Path $App 'index.html'), $utf8)
$sbUrl = [regex]::Match($indexApp, 'supabaseUrl:\s*"([^"]+)"').Groups[1].Value
$sbKey = [regex]::Match($indexApp, 'supabaseKey:\s*"([^"]+)"').Groups[1].Value
if (-not $sbUrl -or -not $sbKey) { throw 'No se encontraron supabaseUrl y supabaseKey en index.html' }
$sbJs = [regex]::Match($indexApp, "SUPABASE_JS_URL\s*=\s*'([^']+)'").Groups[1].Value
if (-not $sbJs) { throw 'No se encontro SUPABASE_JS_URL en index.html' }

# ---------- Motor (JavaScript en base64 dentro de eval) ----------
$reMotor = 'eval\(decodeURIComponent\(escape\(atob\("([A-Za-z0-9+/=]+)"\)\)\)\)'
function Get-Motor([string]$html) {
  $m = [regex]::Match($html, $reMotor)
  if (-not $m.Success) { throw 'No se encontro el script codificado' }
  $js = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($m.Groups[1].Value))
  if ((B64 ([Text.Encoding]::UTF8.GetBytes($js))) -ne $m.Groups[1].Value) { throw 'El script no se decodifica y recodifica igual' }
  return $js
}
function Set-Motor([string]$html, [string]$js) {
  $m = [regex]::Match($html, $reMotor)
  return $html.Substring(0, $m.Groups[1].Index) + (B64 ([Text.Encoding]::UTF8.GetBytes($js))) + $html.Substring($m.Groups[1].Index + $m.Groups[1].Length)
}

$motorExtra = @'

;/* Check-in Asistencia: estado del formulario (lo escrito, la firma y dónde va) para guardar una copia y volver a
   generar el mismo PDF en la app del administrador. */
window.afMotor={
  estado:function(){const fp=DATA.fieldPages&&DATA.fieldPages[Number(DATA.role)-1];return{v:1,valores:JSON.parse(JSON.stringify(textValues||{})),libres:JSON.parse(JSON.stringify(freeTexts||[])),firma:data||null,cajas:fp?JSON.parse(JSON.stringify(fp)):null}},
  restaurar:function(s){s=s||{};Object.keys(textValues).forEach(k=>{delete textValues[k]});Object.assign(textValues,s.valores||{});freeTexts=Array.isArray(s.libres)?s.libres:[];data=s.firma||null;const fp=DATA.fieldPages&&DATA.fieldPages[Number(DATA.role)-1];if(fp&&s.cajas)Object.keys(s.cajas).forEach(p=>{const a=s.cajas[p]&&s.cajas[p].signature,b=fp[p]&&fp[p].signature;if(a&&b)['x','y','w','h'].forEach(k=>{const v=Number(a[k]);if(Number.isFinite(v))b[k]=v})})},
  pdf:function(){return finishPdf()},
  /* Área de firma de cada página ({"1":{x,y,w,h}}, unidades de la vista previa) y cómo ponerla: en todos los lugares
     donde vive el recuadro (vista previa, revisión final y PDF), como «Ajustar área de firma». */
  cajas:function(){const fp=(DATA.fieldPages&&DATA.fieldPages[Number(DATA.role)-1])||{},o={};Object.keys(fp).forEach(p=>{const s=fp[p]&&fp[p].signature;if(s)o[p]={x:Number(s.x),y:Number(s.y),w:Number(s.w),h:Number(s.h)}});return o},
  ponerCajas:function(m){if(!m||typeof m!=='object')return;const K=['x','y','w','h'],role=Number(DATA.role),fp=(DATA.fieldPages&&DATA.fieldPages[role-1])||{},per=signerPeople().find(p=>Number(p.number)===role)||null;Object.keys(m).forEach(p=>{const b=m[p];if(!b||!K.every(k=>Number.isFinite(Number(b[k]))))return;const ref=fp[p]&&fp[p].signature,list=new Set(),same=o=>!!o&&!!ref&&typeof o==='object'&&K.every(k=>Math.abs(Number(o[k])-Number(ref[k]))<1e-6);if(ref)list.add(ref);const pp=per&&per.pages&&per.pages[p]&&per.pages[p].signature;if(pp)list.add(pp);[DATA.box,per&&per.box].forEach(o=>{if(same(o))list.add(o)});list.forEach(o=>K.forEach(k=>{o[k]=Math.round(Number(b[k])*100)/100}))});try{const s=fieldsForParticipant(DATA.role,currentSignerPage).signature,el=document.getElementById('sig');if(s&&el)setBox(el,s)}catch(e){}}
};
'@
function Edit-Motor([string]$js) {
  # Texto sin espacios (un correo largo): también se achica si no cabe a lo ancho, en el PDF y en la vista previa.
  $js = Edit-Once $js 'while(size>5&&lines.length*size*1.18>bh-pad*2+0.5){size-=0.5;lines=wrap(size)}' 'while(size>5&&(lines.length*size*1.18>bh-pad*2+0.5||lines.some(l=>font.widthOfTextAtSize(l,size)>maxW))){size-=0.5;lines=wrap(size)}' 'PDF: texto ancho'
  $js = Edit-Once $js 'let lines=wrap();while(size>6&&lines.length*size*1.18>t.h-pad*2+1){size-=0.5;lines=wrap()}' 'let lines=wrap();while(size>6&&(lines.length*size*1.18>t.h-pad*2+1||lines.some(l=>ctx.measureText(l).width>maxW))){size-=0.5;lines=wrap()}' 'vista: texto ancho'
  # Opciones con «tick»: se marcan con ✓ (como en papel) en lugar de un punto.
  $js = Edit-Once $js "mark:kind==='radio'?'dot':'check'" "mark:kind==='radio'&&!t.tick?'dot':'check'" 'marca de opcion (PDF)'
  $js = Edit-Once $js "el.textContent=textValues[t.id]===true?(t.kind==='radio'?'●':'✓'):'';" "el.textContent=textValues[t.id]===true?(t.kind==='radio'&&!t.tick?'●':'✓'):'';" 'marca de opcion (vista)'
  # Opciones con required:true: «Continuar a la firma» pide elegir una.
  $js = Edit-Once $js 'missing=fields.filter(f=>f.required!==false&&(f.kind||"text")==="text"&&!String(textValues[f.id]||"").trim());' 'missing=fields.filter(f=>f.required!==false&&(f.kind||"text")==="text"&&!String(textValues[f.id]||"").trim()).concat(fields.filter((f,i)=>f.kind==="radio"&&f.required===true&&fields.findIndex(x=>x.kind==="radio"&&x.group===f.group)===i&&!fields.some(x=>x.kind==="radio"&&x.group===f.group&&textValues[x.id]===true)));' 'opciones obligatorias'
  if ($js.Contains('window.afMotor')) { throw 'El motor ya tiene afMotor' }
  return $js + $motorExtra
}

# ---------- OMSE: el mismo motor con otro PDF y otros campos ----------
function New-Omse([string]$html) {
  $dir = Join-Path $PSScriptRoot 'omse'
  $cfg = [IO.File]::ReadAllText((Join-Path $dir 'campos.json'), $utf8) | ConvertFrom-Json
  $js = Get-Motor $html
  $i0 = $js.IndexOf('const DATA=', [StringComparison]::Ordinal)
  $i1 = $js.IndexOf(';const bytes=', [StringComparison]::Ordinal)
  if ($i0 -ne 0 -or $i1 -lt 0) { throw 'No se encontro DATA en el motor' }
  $d = $js.Substring(11, $i1 - 11) | ConvertFrom-Json -AsHashtable -Depth 100
  $k = $d['coordinateScale']; if (-not $k) { $k = 1.25 }
  $r3 = { param($v) [Math]::Round([double]$v * $k, 3) }
  $caja = { [ordered]@{ x = (& $r3 $cfg.firma.x); y = (& $r3 $cfg.firma.y); w = (& $r3 $cfg.firma.w); h = (& $r3 $cfg.firma.h) } }
  $campos = foreach ($c in $cfg.campos) {
    $kind = if ($c.kind) { $c.kind } else { 'text' }
    $f = [ordered]@{ id = $c.id; kind = $kind; group = $(if ($c.group) { $c.group } else { $c.caption }); page = 1
      x = (& $r3 $c.x); y = (& $r3 $c.y); w = (& $r3 $c.w); h = (& $r3 $c.h)
      label = $(if ($c.option) { $c.option } else { $c.caption }); caption = $c.caption; labelAbove = ''; labelRight = ''; set = $null
      required = $(if ($null -ne $c.required) { [bool]$c.required } else { $kind -eq 'text' }); size = $(if ($c.size) { [double]$c.size } else { 10 }); format = $null }
    if ($c.hint) { $f.hint = $c.hint }
    if ($c.option) { $f.option = $c.option }
    if ($c.tick) { $f.tick = $true }
    if ($c.section) { $f.section = [ordered]@{ audience = $c.section.audience; title = $c.section.title; desc = $c.section.desc } }
    $f
  }
  $vista = 'data:image/jpeg;base64,' + (B64 ([IO.File]::ReadAllBytes((Join-Path $dir 'vista.jpg'))))
  $p = $d['participants'][0]
  $p['box'] = & $caja; $p['pages'] = [ordered]@{ '1' = [ordered]@{ signature = (& $caja); stamp = $null; fingerprint = $null } }
  $p['textFields'] = @($campos)
  $d['participants'] = @($p)
  $d['pdfB64'] = B64 ([IO.File]::ReadAllBytes((Join-Path $dir 'omse.pdf')))
  $d['preview'] = $vista
  $d['pagePreviews'] = @([ordered]@{ pageNumber = 1; width = 765; height = 990; image = 'data:image/jpeg;base64,' + (B64 ([IO.File]::ReadAllBytes((Join-Path $dir 'pagina.jpg')))) })
  $d['pageSizes'] = [ordered]@{ '1' = [ordered]@{ width = 765; height = 990 } }
  $d['fieldPages'] = @([ordered]@{ '1' = [ordered]@{ signature = (& $caja); stamp = $null; fingerprint = $null } })
  $d['box'] = & $caja
  $d['fieldNames'] = @{}
  $d['calc'] = $null
  $d['docId'] = $cfg.docId
  $d['name'] = $cfg.nombre
  $json = $d | ConvertTo-Json -Depth 100 -Compress
  $html = Set-Motor $html ('const DATA=' + $json + $js.Substring($i1))
  $img = [regex]::Match($html, '(<img id="pdfImage"[^>]*\ssrc=")([^"]*)(")')
  if (-not $img.Success) { throw 'No se encontro la vista previa (pdfImage)' }
  $html = $html.Substring(0, $img.Groups[2].Index) + $vista + $html.Substring($img.Groups[2].Index + $img.Groups[2].Length)
  $h3 = [regex]::Matches($html, '<h3>[^<]+</h3>')
  if ($h3.Count -lt 1) { throw 'No se encontro el titulo del documento (h3)' }
  $html = $html.Substring(0, $h3[0].Index) + "<h3>$($cfg.titulo)</h3>" + $html.Substring($h3[0].Index + $h3[0].Length)
  # Resumen para el aviso del administrador: el tipo de voluntariado (y lo que escribió en «Otro») y la ubicación.
  $ops = @($cfg.campos | Where-Object { $_.kind -eq 'radio' } | ForEach-Object { $o = [ordered]@{ id = $_.id; texto = $_.option }; if ($_.option -eq 'Otro') { $o.mas = 'o11' }; $o })
  # Datos que el administrador deja escritos para todos (Información de Seminarios e Institutos): campos con «fijo».
  $fijos = @($cfg.campos | Where-Object { $_.fijo } | ForEach-Object { [ordered]@{ id = $_.id; label = $_.caption; grupo = $_.fijo } })
  return @{ html = $html; detalle = @([ordered]@{ opciones = $ops }, 'o5'); nombre = 'o1'; datos = $fijos }
}

# ---------- Morado -> azul de la app (tono 222), solo en los estilos del documento ----------
function Convert-Tono([int]$rr, [int]$gg, [int]$bb) {
  $r1 = $rr / 255.0; $g1 = $gg / 255.0; $b1 = $bb / 255.0
  $mx = [Math]::Max($r1, [Math]::Max($g1, $b1)); $mn = [Math]::Min($r1, [Math]::Min($g1, $b1))
  $dd = $mx - $mn; $ll = ($mx + $mn) / 2
  if ($dd -lt 0.0001) { return $null }
  $ss = $dd / (1 - [Math]::Abs(2 * $ll - 1))
  if ($mx -eq $r1) { $hh = 60 * ((($g1 - $b1) / $dd) % 6) } elseif ($mx -eq $g1) { $hh = 60 * ((($b1 - $r1) / $dd) + 2) } else { $hh = 60 * ((($r1 - $g1) / $dd) + 4) }
  if ($hh -lt 0) { $hh += 360 }
  if ($hh -lt 240 -or $hh -gt 305 -or $ss -lt 0.12) { return $null }
  $hh = 222.0
  $cc = (1 - [Math]::Abs(2 * $ll - 1)) * $ss; $xx = $cc * (1 - [Math]::Abs((($hh / 60) % 2) - 1)); $m0 = $ll - $cc / 2
  # 222 grados cae en el sector 180-240: (0, x, c)
  return @([int][Math]::Round(($m0) * 255), [int][Math]::Round(($xx + $m0) * 255), [int][Math]::Round(($cc + $m0) * 255))
}
$script:cambios = 0
$hex6 = [Text.RegularExpressions.MatchEvaluator]{ param($m)
  $v = $m.Groups[1].Value
  $n = Convert-Tono ([Convert]::ToInt32($v.Substring(0,2),16)) ([Convert]::ToInt32($v.Substring(2,2),16)) ([Convert]::ToInt32($v.Substring(4,2),16))
  if (-not $n) { return $m.Value }
  $script:cambios++
  return ('#{0:x2}{1:x2}{2:x2}' -f $n[0], $n[1], $n[2]) + $m.Groups[2].Value }
$hex3 = [Text.RegularExpressions.MatchEvaluator]{ param($m)
  $v = $m.Groups[1].Value
  $n = Convert-Tono ([Convert]::ToInt32("$($v[0])$($v[0])",16)) ([Convert]::ToInt32("$($v[1])$($v[1])",16)) ([Convert]::ToInt32("$($v[2])$($v[2])",16))
  if (-not $n) { return $m.Value }
  $script:cambios++
  return ('#{0:x2}{1:x2}{2:x2}' -f $n[0], $n[1], $n[2]) }
$rgb = [Text.RegularExpressions.MatchEvaluator]{ param($m)
  $n = Convert-Tono ([int]$m.Groups[2].Value) ([int]$m.Groups[3].Value) ([int]$m.Groups[4].Value)
  if (-not $n) { return $m.Value }
  $script:cambios++
  return "$($m.Groups[1].Value)$($n[0]),$($n[1]),$($n[2])" }
$estilos = [Text.RegularExpressions.MatchEvaluator]{ param($m)
  $c = $m.Groups[2].Value
  $c = [regex]::Replace($c, '#([0-9a-fA-F]{6})([0-9a-fA-F]{2})?(?![0-9a-zA-Z_-])', $hex6)
  $c = [regex]::Replace($c, '#([0-9a-fA-F]{3})(?![0-9a-zA-Z_-])', $hex3)
  $c = [regex]::Replace($c, '(rgba?\(\s*)(\d{1,3})\s*,\s*(\d{1,3})\s*,\s*(\d{1,3})', $rgb)
  return $m.Groups[1].Value + $c + $m.Groups[3].Value }

$top = @'
<header class="afTop"><div class="afTopIn"><a class="afTopBtn" id="afNavHub" href="/maestros" aria-label="Volver a Maestros y Supervisores" title="Maestros y Supervisores"><svg viewBox="0 0 24 24" aria-hidden="true"><path d="M15 18l-6-6 6-6"/></svg></a><a class="afTopBtn" id="afNavApp" href="/" aria-label="Ir al inicio de la app" title="Inicio de Check-in Asistencia"><svg viewBox="0 0 24 24" aria-hidden="true"><path d="M3 10.5L12 3l9 7.5"/><path d="M5 9.5V20a1 1 0 0 0 1 1h4v-6h4v6h4a1 1 0 0 0 1-1V9.5"/></svg></a><div class="afTopTitle"><b>%%TITULO%%</b><small>Maestros y Supervisores · Seminarios e Institutos</small></div></div></header><script>(function(){var w=/^https?:$/.test(location.protocol),h=document.getElementById('afNavHub'),a=document.getElementById('afNavApp');if(h)h.href=w?'/maestros':'../../index.html#/maestros';if(a)a.href=w?'/':'../../index.html';})();</script>
'@
$tema = @'
<link rel="preconnect" href="https://fonts.googleapis.com"><link rel="preconnect" href="https://fonts.gstatic.com" crossorigin><link href="https://fonts.googleapis.com/css2?family=Manrope:wght@600;700;800&family=Inter:wght@400;500;600;700&display=swap" rel="stylesheet">
<style id="afAppTema">
/* Tema de Check-in Asistencia (Seminarios e Institutos) sobre el formulario de AutograFlow */
:root{--bg:#F3F1EC;--card:#fff;--ink:#18212F;--muted:#5A6373;--line:#E3DED4;--accent:#2453C8;--ok:#1E8449}
html body{background:#F3F1EC;color:#18212F;font-family:'Inter',system-ui,-apple-system,'Segoe UI',sans-serif;-webkit-font-smoothing:antialiased}
h1,h2,h3,h4{font-family:'Manrope','Inter',sans-serif;letter-spacing:-.015em}
main h1,main h2,main h3{color:#13233F}
header.afTop{position:relative;display:block;background:linear-gradient(180deg,#16294A 0%,#13233F 100%);color:#fff;border:0;padding:env(safe-area-inset-top) 0 0;box-shadow:0 8px 24px -12px rgba(8,18,36,.55);backdrop-filter:none;-webkit-backdrop-filter:none}
header.afTop::after{content:"";position:absolute;left:0;right:0;bottom:0;height:2px;background:linear-gradient(90deg,#E3A33A 0%,rgba(227,163,58,.35) 45%,rgba(227,163,58,0) 100%);pointer-events:none}
.afTopIn{max-width:1100px;margin:0 auto;min-height:62px;display:flex;align-items:center;gap:10px;padding:8px 16px;box-sizing:border-box}
.afTopBtn{width:40px;height:40px;border-radius:12px;display:inline-grid;place-items:center;flex:none;color:#fff;background:rgba(255,255,255,.08);box-shadow:inset 0 0 0 1px rgba(255,255,255,.1);text-decoration:none;transition:background .15s}
.afTopBtn:hover{background:rgba(255,255,255,.16)}
.afTopBtn svg{width:20px;height:20px;fill:none;stroke:currentColor;stroke-width:2;stroke-linecap:round;stroke-linejoin:round}
.afTopTitle{flex:1;min-width:0}
.afTopTitle b{display:block;font:800 15.5px/1.25 'Manrope','Inter',sans-serif;letter-spacing:-.01em;color:#fff}
.afTopTitle small{display:block;font-size:11.5px;line-height:1.35;color:#A9BAD3;font-weight:500;margin-top:2px}
@media(min-width:700px){.afTopTitle b{font-size:17px}}
html main .card,html .card,html .cropCard,html .afSheetCard,html .fpFitCard,html #modal .card{background:#fff;border:1px solid #E3DED4;border-radius:20px;box-shadow:0 1px 2px rgba(19,35,63,.05),0 8px 24px -12px rgba(19,35,63,.16);backdrop-filter:none;-webkit-backdrop-filter:none}
main .card h1{font-size:22px}
html .readyBar{background:transparent;border:0;border-radius:0;box-shadow:none;backdrop-filter:none;-webkit-backdrop-filter:none;padding:6px 0;margin-bottom:8px}
html .stampMethods,html .methods,html .bottom{background:#fff;border-color:#E3DED4;backdrop-filter:none;-webkit-backdrop-filter:none}
html button,html .filebtn{background:#fff;border:1px solid #D2CABC;color:#18212F;border-radius:12px;font-family:inherit;font-weight:700;text-shadow:none;box-shadow:0 1px 2px rgba(19,35,63,.06);backdrop-filter:none;-webkit-backdrop-filter:none}
html button:not(:disabled):hover,html .filebtn:hover{background:#F9F7F3;transform:none;filter:none;box-shadow:0 1px 2px rgba(19,35,63,.06)}
html button.primary,html .filebtn.primary{background:#2453C8;border-color:#2453C8;color:#fff;box-shadow:inset 0 1px 0 rgba(255,255,255,.16),0 6px 14px -7px rgba(36,83,200,.7)}
html button.primary:not(:disabled):hover,html .filebtn.primary:hover{background:#1B43A8;border-color:#1B43A8}
html button.success{background:#1E8449;border-color:#1E8449;color:#fff;box-shadow:inset 0 1px 0 rgba(255,255,255,.16),0 6px 14px -7px rgba(30,132,73,.7)}
html button.success:not(:disabled):hover{background:#176B3A;border-color:#176B3A}
html button.danger{background:#C73E31;border-color:#C73E31;color:#fff}
html button:disabled{background:#EFEBE4;border-color:#E3DED4;color:#8B919D;box-shadow:none}
html .preview,html #modal .signed{background:#E7E2D9;border:1px solid #E3DED4;border-radius:16px;box-shadow:inset 0 1px 3px rgba(19,35,63,.08);backdrop-filter:none;-webkit-backdrop-filter:none}
#afGuidedForm{border-color:#E3DED4!important;border-radius:20px!important;color:#18212F!important;box-shadow:0 1px 2px rgba(19,35,63,.05),0 8px 24px -12px rgba(19,35,63,.16)!important}
#afGuidedFields label:has(>input[type=radio]){display:flex!important;align-items:center;gap:10px;font-weight:600!important;padding:10px 12px;border:1px solid #E3DED4;border-radius:12px;background:#fff;cursor:pointer}
#afGuidedFields label:has(>input[type=radio]:checked){border-color:#2453C8;background:#EEF3FD}
#afGuidedFields input[type=radio]{width:20px;height:20px;margin:0;accent-color:#2453C8}
.afSigAdjHint{border:1px solid #E3DED4}
/* Administrador: enlace del programa, área de firma y datos fijos (script afAjustes) */
.afAdmin{margin:12px auto 0;max-width:760px;background:#EEF3FD;border:1px solid #C9D7F5;border-radius:16px;padding:12px 14px;color:#1E3A7A;font-size:13.5px;line-height:1.45;text-align:left;box-sizing:border-box}
.afAdmin .afAdmT{display:block;font:800 14px/1.3 'Manrope','Inter',sans-serif;color:#13233F;margin-bottom:4px}
.afAdmLink{display:flex;gap:8px;margin-top:10px;flex-wrap:wrap}
.afAdmLink input{flex:1 1 230px;min-width:0;border:1px solid #C9D7F5;border-radius:10px;padding:10px 12px;font:500 13px/1.3 'Inter',sans-serif;color:#18212F;background:#fff}
html .afAdmLink button{min-height:42px;padding:0 14px;flex:0 0 auto}
.afAdmMsg{margin:8px 0 0;font-weight:600}
.afAdmMsg:empty{display:none}
.afAdmMsg.ok{color:#1E8449}
.afAdmMsg.error{color:#C73E31}
.afSigAdjustRow #afAdmOrig{flex:0 1 auto}
.afAdmModal{position:fixed;inset:0;z-index:2147483000;background:rgba(10,18,34,.55);display:flex;align-items:flex-end;justify-content:center;padding:12px;box-sizing:border-box}
@media(min-width:600px){.afAdmModal{align-items:center}}
.afAdmCard{background:#fff;border-radius:20px;width:100%;max-width:560px;max-height:calc(100vh - 24px);overflow:auto;padding:18px;box-sizing:border-box;box-shadow:0 24px 60px -20px rgba(8,18,36,.55);color:#18212F;text-align:left}
.afAdmCard h3{margin:0 0 6px;font-size:18px;color:#13233F}
.afAdmCard>p{margin:0 0 12px;color:#5A6373;font-size:13px;line-height:1.45}
.afAdmCard fieldset{border:1px solid #E3DED4;border-radius:14px;padding:8px 12px 2px;margin:0 0 12px}
.afAdmCard legend{font:800 13px 'Manrope','Inter',sans-serif;color:#13233F;padding:0 4px}
.afAdmF{display:block;margin-bottom:10px}
.afAdmF span{display:block;font-size:12.5px;font-weight:600;color:#5A6373;margin-bottom:4px}
.afAdmF input{width:100%;box-sizing:border-box;border:1px solid #D2CABC;border-radius:10px;padding:11px 12px;font:500 15px/1.3 'Inter',sans-serif;color:#18212F;background:#fff}
.afAdmF input:focus{outline:2px solid #2453C8;outline-offset:0;border-color:#2453C8}
.afAdmCard .afAdmErr{color:#C73E31;margin:0 0 8px;font-size:13px;font-weight:600}
.afAdmCard .afAdmErr:empty{display:none}
.afAdmPie{display:flex;gap:8px;justify-content:flex-end;flex-wrap:wrap}
html .afAdmPie button{min-height:44px;padding:0 16px}
</style>
'@
$colores = @'
<style id="afAppColores">
/* Colores de la app: solo el marco de la página (barra, fondo, botones). El documento y su PDF no cambian. */
:root{--bg:#F1F4F8;--ink:#18253A;--muted:#4F5D74;--line:#DDE4ED;--accent:#1E5FAF;--ok:#1B7F4B}
html body{background:linear-gradient(180deg,#DFE8F3 0,rgba(241,244,248,0) 360px) no-repeat,#F1F4F8;color:#18253A}
main h1,main h2,main h3,.afAdmCard h3,.afAdmCard legend,.afAdmin .afAdmT{color:#0F2747}
header.afTop{background:linear-gradient(97deg,#0B1C37 0%,#11305A 58%,#1A4678 100%);box-shadow:0 12px 28px -18px rgba(8,20,42,.75)}
header.afTop::after{background:linear-gradient(90deg,#E2AC45 0%,rgba(226,172,69,.3) 36%,rgba(226,172,69,0) 80%)}
.afTopBtn{background:rgba(255,255,255,.09);box-shadow:inset 0 0 0 1px rgba(255,255,255,.12)}
.afTopBtn:hover{background:rgba(255,255,255,.18)}
.afTopBtn:focus-visible{outline:3px solid #F3C66C;outline-offset:2px}
.afTopTitle small{color:#B4C6DE}
html main .card,html .card,html .cropCard,html .afSheetCard,html .fpFitCard,html #modal .card{border-color:#DDE4ED;box-shadow:0 1px 2px rgba(15,39,71,.05),0 14px 30px -20px rgba(15,39,71,.28)}
html .stampMethods,html .methods,html .bottom,.afSigAdjHint,.afAdmCard fieldset{border-color:#DDE4ED}
html button,html .filebtn{border-color:#C6D1DF;color:#0F2747}
html button:not(:disabled):hover,html .filebtn:hover{background:#F3F7FC}
html button.primary,html .filebtn.primary{background:linear-gradient(180deg,#2870C6 0%,#1B57A3 100%);border-color:#1A5299;color:#fff;box-shadow:inset 0 1px 0 rgba(255,255,255,.2),0 8px 18px -10px rgba(27,87,163,.85)}
html button.primary:not(:disabled):hover,html .filebtn.primary:hover{background:linear-gradient(180deg,#2167BC 0%,#174B8E 100%);border-color:#164A8C}
html button.success{background:linear-gradient(180deg,#27935A,#17703F);border-color:#17703F}
html button.success:not(:disabled):hover{background:linear-gradient(180deg,#1F814D,#125C33);border-color:#125C33}
html button.danger{background:#C2382E;border-color:#C2382E}
html button:disabled{background:#E7ECF3;border-color:#DDE4ED;color:#66748B}
html .preview,html #modal .signed{background:#E1E8F0;border-color:#D3DCE8}
#afGuidedForm{border-color:#DDE4ED!important;color:#18253A!important}
#afGuidedFields label:has(>input[type=radio]){border-color:#DDE4ED}
#afGuidedFields label:has(>input[type=radio]:checked){border-color:#1E5FAF;background:#EBF2FB}
#afGuidedFields input[type=radio]{accent-color:#1E5FAF}
</style>
'@
$privacidad = @'
<div class="privNotice">🔒 <strong>Tu firma se hace en este dispositivo.</strong> Al firmar y al llegar a la revisión final se guarda una copia de este formato (lo que escribiste y tu firma) para el Administrador de Seminarios e Institutos, para que no se pierda aunque no llegues a enviarlo.<details><summary>Ver Política de Privacidad</summary><div class="privBody"><p>El documento se llena y se firma en tu navegador. Cuando firmas y llegas a la revisión final, la app Check-in Asistencia guarda una copia de los datos que escribiste y de tu firma en su servidor, solo para que el Administrador del Programa de Seminarios e Institutos pueda descargar el PDF. Nadie más la ve, no se usa para otro fin y el Administrador la borra cuando ya no la necesita.</p><p>Para pedir que se corrija o se borre tu información, escribe al Administrador por WhatsApp al +51 939 628 275.</p></div></details></div>
'@
$envio = @'
<script id="afEnvio">
/* Check-in Asistencia: copia del formato para el administrador del programa del enlace (migraciones 0056 y 0057).
   Al firmar, al abrir la revisión final y al descargar el PDF se guarda lo escrito y la firma (solo si cambió). Si no hay
   conexión, queda en este dispositivo y se envía la próxima vez que se abra el formato. Con ?generar=1 (la app del
   administrador vuelve a generar el PDF) no se envía nada. */
(function(){
  var C=%%CONFIG%%;
  if(/[?&]generar=/.test(location.search)){window.afSoloGenerar=true;return}
  var LSK='ca_formato_pendiente_'+C.tipo,id=null,ultimo='',ocupado=false,otraVez=false;
  function uuid(){if(window.crypto&&crypto.randomUUID)return crypto.randomUUID();var b=crypto.getRandomValues(new Uint8Array(16)),h='';b[6]=b[6]&15|64;b[8]=b[8]&63|128;for(var i=0;i<16;i++)h+=(b[i]+256).toString(16).slice(1);return h.slice(0,8)+'-'+h.slice(8,12)+'-'+h.slice(12,16)+'-'+h.slice(16,20)+'-'+h.slice(20)}
  function txt(v){return String(v==null?'':v).replace(/\s+/g,' ').trim()}
  function resumen(v){
    var det=(C.detalle||[]).map(function(d){
      if(typeof d==='string')return txt(v[d]);
      if(d.calc){var t='';try{t=txt(typeof afCalcText==='function'?afCalcText(d.calc):'')}catch(e){}return t&&Number(t.replace(/[^\d.]/g,''))?(d.pre||'')+t:''}
      if(d.opciones){var o=d.opciones.filter(function(x){return v[x.id]===true})[0];if(!o)return'';var mas=o.mas?txt(v[o.mas]):'';return o.texto+(mas?': '+mas:'')}
      return'';
    }).filter(Boolean);
    return{nombre:txt(v[C.nombre]),detalle:det.join(' · ')};
  }
  function post1(p){return fetch(C.url+'/rest/v1/rpc/formato_enviar',{method:'POST',headers:{apikey:C.key,Authorization:'Bearer '+C.key,'Content-Type':'application/json'},body:JSON.stringify(p)}).then(function(r){if(!r.ok)return r.text().then(function(t){var e=new Error(t||('HTTP '+r.status));e.status=r.status;throw e})})}
  // Con el programa del enlace (p_entorno, migración 0057); si el servidor aún no lo conoce, sin él.
  function post(p){return post1(p).catch(function(e){if(p.p_entorno&&/PGRST202|schema cache|Could not find/i.test(e.message||'')){var q={};for(var k in p)if(k!=='p_entorno')q[k]=p[k];return post1(q)}throw e})}
  function leer(){try{return JSON.parse(localStorage.getItem(LSK)||'null')}catch(e){return null}}
  function guardar(p){try{localStorage.setItem(LSK,JSON.stringify(p))}catch(e){}}
  function soltar(pid){var x=leer();if(x&&x.p_id===pid)try{localStorage.removeItem(LSK)}catch(e){}}
  // Datos rechazados por el servidor: no se reintenta. Sin conexión, demasiados envíos o base sin actualizar: sí.
  function definitivo(e){return!!e&&e.status>=400&&e.status<500&&e.status!==404&&e.status!==408&&e.status!==429&&!/demasiados|PGRST202|schema cache|Could not find/i.test(e.message||'')}
  function pendiente(){var x=leer();if(!x||!x.p_id||x.p_id===id)return;post(x).then(function(){soltar(x.p_id)},function(e){if(definitivo(e))soltar(x.p_id)})}
  // Una firma hecha con una foto muy grande se achica antes de enviarla.
  function achicar(e){return new Promise(function(res){if(!e.firma||e.firma.length<1500000)return res(e);var im=new Image();im.onload=function(){var k=Math.min(1,1000/im.naturalWidth,500/im.naturalHeight),c=document.createElement('canvas');c.width=Math.max(1,Math.round(im.naturalWidth*k));c.height=Math.max(1,Math.round(im.naturalHeight*k));c.getContext('2d').drawImage(im,0,0,c.width,c.height);e.firma=c.toDataURL('image/png');res(e)};im.onerror=function(){res(e)};im.src=e.firma})}
  function enviar(){
    if(ocupado){otraVez=true;return}
    var e;try{e=window.afMotor&&window.afMotor.estado()}catch(err){return}
    if(!e||!e.firma)return;
    var s=JSON.stringify(e);if(s===ultimo)return;
    ocupado=true;id=id||uuid();
    achicar(e).then(function(e2){
      var r=resumen(e2.valores||{}),p={p_id:id,p_tipo:C.tipo,p_nombre:r.nombre||'Sin nombre',p_detalle:r.detalle,p_datos:e2};
      if(window.afEntorno)p.p_entorno=window.afEntorno;
      guardar(p);
      return post(p).then(function(){ultimo=s;soltar(p.p_id)},function(err){console.warn('No se pudo guardar la copia del formato:',err&&err.message);if(definitivo(err)){ultimo=s;soltar(p.p_id)}});
    }).then(function(){ocupado=false;if(otraVez){otraVez=false;enviar()}});
  }
  var modal=document.getElementById('modal');
  if(modal&&window.MutationObserver)new MutationObserver(function(){if(modal.style.display==='flex')setTimeout(enviar,300)}).observe(modal,{attributes:true,attributeFilter:['style']});
  var ins=document.getElementById('insert');if(ins)ins.addEventListener('click',function(){setTimeout(enviar,1500)});
  ['finish','downloadFinal','whatsappFinal'].forEach(function(k){var b=document.getElementById(k);if(b)b.addEventListener('click',function(){setTimeout(enviar,0)})});
  document.addEventListener('visibilitychange',function(){if(document.visibilityState==='hidden')enviar()});
  window.addEventListener('online',function(){pendiente();enviar()});
  setTimeout(pendiente,1500);
})();
</script>
'@
$ajustes = @'
<script id="afAjustes">
/* Check-in Asistencia: ajustes del formato por programa (entorno). Migración 0057_formatos_ajustes.sql.
   - El enlace lleva el programa: /maestros/<formato>/<programa>/<código> (como archivo: ?ent=<código>). Sin código:
     el último programa abierto en este dispositivo y, si no, el del administrador general.
   - Al abrir se ponen el área de firma y los valores fijos que guardó el administrador de ese programa, y la copia
     del formato llega a ese programa.
   - Si lo abre un administrador (su sesión de la app está en este dispositivo): ve el enlace de su programa para
     compartirlo; al tocar «✓ Listo» en «Ajustar área de firma» el área se guarda para todos los que abran ese
     enlace; en el OMSE, «Datos de Seminarios e Institutos» deja escritos esos datos para todos. */
(function(){
  var C=%%CONFIG%%;
  if(window.afSoloGenerar||/[?&]generar=/.test(location.search))return;
  var LSE='ca_formato_entorno',web=/^https?:$/.test(location.protocol),$=function(id){return document.getElementById(id)};
  var SK='sb-'+((C.url.match(/^https:\/\/([^.]+)\./)||[])[1]||'')+'-auth-token';
  function esc(s){return String(s==null?'':s).replace(/[&<>"']/g,function(c){return{'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]})}
  function slug(s){return String(s||'').normalize('NFD').replace(/[̀-ͯ]/g,'').toLowerCase().replace(/[^a-z0-9\s]/g,' ').replace(/\s+/g,' ').trim().replace(/\s+/g,'-')||'enlace'}
  function deUrl(){var m=location.pathname.match(/\/maestros\/[^\/]+\/([^\/]+)\/([0-9a-fA-F]{8})\/?$/);if(m)return{id8:m[2].toLowerCase(),prog:m[1]};var q=new URLSearchParams(location.search).get('ent');return q&&/^[0-9a-f]{8}$/i.test(q)?{id8:q.toLowerCase(),prog:''}:null}
  function recordado(){try{var x=JSON.parse(localStorage.getItem(LSE)||'null');return x&&/^[0-9a-f]{8}$/.test(x.id8)?x:null}catch(e){return null}}
  function recordar(e){try{localStorage.setItem(LSE,JSON.stringify({id8:e.id8,prog:e.prog||''}))}catch(err){}}
  function enlace(e){return web?location.origin+'/maestros/'+C.slug+'/'+e.prog+'/'+e.id8:location.href.split(/[?#]/)[0]+'?ent='+e.id8}
  function faltaBase(e){return/PGRST202|schema cache|Could not find the function/i.test(String(e&&((e.code||'')+' '+(e.message||''))))}
  var url=deUrl(),ent=url||recordado(),aj=null,base=null,puestos={},admin=null,sb=null;
  window.afEntorno=ent?ent.id8:null;
  function M(){return window.afMotor}
  function irHub(){var h=$('afNavHub');if(h&&web&&ent&&ent.prog)h.href='/maestros/'+ent.prog+'/'+ent.id8}
  irHub();
  function rpc(fn,args){return fetch(C.url+'/rest/v1/rpc/'+fn,{method:'POST',headers:{apikey:C.key,Authorization:'Bearer '+C.key,'Content-Type':'application/json'},body:JSON.stringify(args)}).then(function(r){return r.text().then(function(t){var j=null;try{j=t?JSON.parse(t):null}catch(e){}if(!r.ok){var er=new Error((j&&j.message)||t||('HTTP '+r.status));er.code=j&&j.code;er.status=r.status;throw er}return j})})}
  function refrescar(){try{if(typeof renderTextInputs==='function')renderTextInputs()}catch(e){}try{if(typeof afSyncGuided==='function')afSyncGuided()}catch(e){}}
  // Pone el área de firma del programa (o la del documento) y sus valores fijos. Los valores solo llenan campos vacíos
  // o que tenían el valor fijo anterior; con forzar (el administrador los acaba de guardar) se escriben siempre.
  function aplicar(a,forzar){
    var m=M();if(!m||!a)return;
    if(!base)base=m.cajas();
    m.ponerCajas(a.firma||base);
    var tv=window.textValues,v=a.valores||{},antes=puestos,cambio=false;puestos={};
    if(tv){
      Object.keys(antes).forEach(function(k){if(!(k in v)&&tv[k]===antes[k]){delete tv[k];cambio=true}});
      Object.keys(v).forEach(function(k){var cur=tv[k];if(forzar||cur==null||cur===''||cur===antes[k]){if(cur!==v[k])cambio=true;tv[k]=v[k];puestos[k]=v[k]}});
    }
    if(cambio)refrescar();
  }
  function cargar(e,forzar){
    return rpc('formato_ajustes',{p_tipo:C.tipo,p_entorno:e?e.id8:null}).then(function(a){
      if(!a||!a.entorno)return null;
      aj=a;ent={id8:a.entorno,prog:slug(a.programa)};window.afEntorno=a.entorno;
      if(a.del_enlace&&url)recordar(ent);
      irHub();aplicar(a,forzar);return a;
    }).catch(function(err){console.warn('Ajustes del formato:',err&&err.message);return null});
  }
  var listo=cargar(ent,false);

  // ---------- Administrador ----------
  function haySesion(){try{var s=JSON.parse(localStorage.getItem(SK)||'null'),u=s&&(s.user||(s.currentSession&&s.currentSession.user));return!!(u&&!u.is_anonymous)}catch(e){return false}}
  function cargarLib(){return window.supabase?Promise.resolve():new Promise(function(ok,no){var s=document.createElement('script');s.src=C.sbjs;s.onload=ok;s.onerror=function(){no(new Error('No se pudo cargar la conexión'))};document.head.appendChild(s)})}
  function id8De(x){return String(x||'').slice(0,8).toLowerCase()}
  function puede(cod){if(!admin||!cod)return false;if(id8De(admin.id)===cod)return true;return!!(admin.general&&(admin.entornos||[]).some(function(x){return id8De(x.id)===cod&&x.estado==='activo'}))}
  function iguales(a,b){a=a||{};b=b||{};var ka=Object.keys(a),kb=Object.keys(b);if(ka.length!==kb.length)return false;return ka.every(function(p){return b[p]&&['x','y','w','h'].every(function(k){return Math.abs(Number(a[p][k])-Number(b[p][k]))<0.02})})}
  var caja=null;
  function msg(t,tipo){var el=$('afAdmMsg');if(!el)return;el.textContent=t||'';el.className='afAdmMsg'+(tipo?' '+tipo:'')}
  function guardar(cambios,ok){
    msg('Guardando…');
    return sb.rpc('formato_guardar_ajustes',{p_entorno:aj.entorno,p_tipo:C.tipo,p_cambios:cambios}).then(function(r){
      if(r.error)throw r.error;
      if(r.data)aj=r.data;botones();msg(ok,'ok');return true;
    }).catch(function(e){msg(faltaBase(e)?'Falta actualizar la base de datos (migración 0057) para guardar los ajustes de tu programa.':'No se pudo guardar: '+((e&&e.message)||e),'error');return false});
  }
  function guardarFirma(){
    if(!aj||!puede(aj.entorno)||!M())return;
    var c=M().cajas();
    if(iguales(c,aj.firma||base))return;
    guardar({firma:iguales(c,base)?null:c},'✓ Área de firma guardada: así la tendrán todos los que abran este enlace.');
  }
  function botones(){var o=$('afAdmOrig');if(o)o.classList.toggle('hidden',!(aj&&aj.firma))}
  function copiar(t){
    function viejo(){var i=$('afAdmUrl');if(i){i.focus();i.select();try{document.execCommand('copy')}catch(e){}}}
    (navigator.clipboard&&navigator.clipboard.writeText?navigator.clipboard.writeText(t).catch(viejo):Promise.resolve(viejo())).then(function(){msg('✓ Enlace copiado. Compártelo con los maestros y supervisores de tu programa.','ok')});
  }
  function abrirDatos(){
    var v=(aj&&aj.valores)||{},grupos=[];
    (C.datos||[]).forEach(function(d){var g=grupos.filter(function(x){return x.t===d.grupo})[0];if(!g){g={t:d.grupo,c:[]};grupos.push(g)}g.c.push(d)});
    var ov=document.createElement('div');ov.className='afAdmModal';
    ov.innerHTML='<div class="afAdmCard" role="dialog" aria-modal="true" aria-labelledby="afAdmDT"><h3 id="afAdmDT">Información de Seminarios e Institutos de Religión</h3>'
      +'<p>Lo que escribas aquí queda escrito en el OMSE de todos los que abran el enlace de <b>'+esc(aj.programa)+'</b>. Deja en blanco lo que no quieras llenar.</p>'
      +grupos.map(function(g){return'<fieldset><legend>'+esc(g.t)+'</legend>'+g.c.map(function(d){var t=/correo/i.test(d.label)?'email':/tel[eé]fono/i.test(d.label)?'tel':'text';return'<label class="afAdmF"><span>'+esc(d.label)+'</span><input type="'+t+'" data-k="'+esc(d.id)+'" maxlength="200" autocomplete="off" value="'+esc(v[d.id]||'')+'"></label>'}).join('')+'</fieldset>'}).join('')
      +'<p class="afAdmErr" role="alert"></p><div class="afAdmPie"><button type="button" data-x>Cancelar</button><button type="button" class="primary" data-ok>Guardar para todos</button></div></div>';
    document.body.appendChild(ov);
    var cerrar=function(){ov.remove();document.removeEventListener('keydown',tecla)},tecla=function(e){if(e.key==='Escape')cerrar()};
    document.addEventListener('keydown',tecla);
    ov.addEventListener('click',function(e){if(e.target===ov)cerrar()});
    ov.querySelector('[data-x]').onclick=cerrar;
    var ok=ov.querySelector('[data-ok]');
    ok.onclick=function(){
      var nv={};Object.keys(v).forEach(function(k){if(!(C.datos||[]).some(function(d){return d.id===k}))nv[k]=v[k]});
      ov.querySelectorAll('input[data-k]').forEach(function(i){var t=i.value.replace(/\s+/g,' ').trim();if(t)nv[i.dataset.k]=t});
      ok.disabled=true;ok.textContent='Guardando…';
      guardar({valores:nv},'✓ Datos de Seminarios e Institutos guardados: ya salen en el OMSE de todos los que abran este enlace.').then(function(b){
        if(b){aplicar(aj,true);cerrar()}else{ok.disabled=false;ok.textContent='Guardar para todos';ov.querySelector('.afAdmErr').textContent=($('afAdmMsg')||{}).textContent||'No se pudo guardar.'}
      });
    };
    var p=ov.querySelector('input');if(p)setTimeout(function(){p.focus()},50);
  }
  function pintarAdmin(propio){
    var row=$('afSigAdjustRow'),btn=$('afSigAdjBtn'),hint=$('afSigAdjHint');if(!row||!btn||$('afAdmin'))return;
    var edita=!!aj&&puede(aj.entorno);
    caja=document.createElement('div');caja.id='afAdmin';caja.className='afAdmin';
    var h='<b class="afAdmT">🛠️ Administrador · '+esc(edita?aj.programa:admin.programa)+'</b>';
    if(!aj)h+='<span>Falta actualizar la base de datos (migración 0057) para guardar el área de firma'+(C.datos?' y los datos de Seminarios e Institutos':'')+' de tu programa.</span>';
    else if(edita)h+='<span>Este es el enlace de este programa. El área de firma que acomodes (se guarda al tocar «✓ Listo»)'+(C.datos?' y los datos de Seminarios e Institutos quedan':' queda')+' así para todos los que lo abran.</span>'
      +'<div class="afAdmLink"><input id="afAdmUrl" readonly value="'+esc(enlace(ent))+'" aria-label="Enlace para compartir"><button type="button" id="afAdmCopy">📋 Copiar enlace</button>'+(navigator.share?'<button type="button" id="afAdmShare">Compartir</button>':'')+'</div>';
    else h+='<span>Este enlace es de <b>'+esc(aj.programa)+'</b>: su área de firma y sus datos los cambia su administrador.</span><div class="afAdmLink"><button type="button" class="primary" id="afAdmMio">Abrir el enlace de tu programa</button></div>';
    caja.innerHTML=h+'<p id="afAdmMsg" class="afAdmMsg" role="status"></p>';
    row.parentNode.insertBefore(caja,row.nextSibling);
    var mio=$('afAdmMio');if(mio)mio.onclick=function(){location.href=enlace(propio)};
    if(!edita)return;
    $('afAdmCopy').onclick=function(){copiar(enlace(ent))};
    var sh=$('afAdmShare');if(sh)sh.onclick=function(){navigator.share({title:document.title,url:enlace(ent)}).catch(function(){})};
    if(hint)hint.textContent='Arrastra el recuadro para moverlo, o arrastra sus esquinas y lados para cambiar su tamaño. Al tocar «✓ Listo» se guarda para todos los que abran el enlace de este programa.';
    var ant=btn;
    if(C.datos){var d=document.createElement('button');d.type='button';d.id='afAdmDatos';d.textContent='🏛️ Datos de Seminarios e Institutos';d.onclick=abrirDatos;ant.parentNode.insertBefore(d,ant.nextSibling);ant=d}
    var o=document.createElement('button');o.type='button';o.id='afAdmOrig';o.className='hidden';o.textContent='↺ Área original';o.title='Vuelve al área de firma del documento para todos';
    o.onclick=function(){if(!confirm('¿Volver al área de firma original del documento para todos los que abran este enlace?'))return;if(btn.getAttribute('aria-pressed')==='true')btn.click();M().ponerCajas(base);guardar({firma:null},'✓ Se volvió al área de firma original del documento.')};
    ant.parentNode.insertBefore(o,ant.nextSibling);botones();
    var antes=btn.getAttribute('aria-pressed')==='true';
    new MutationObserver(function(){var on=btn.getAttribute('aria-pressed')==='true';if(antes&&!on)guardarFirma();antes=on}).observe(btn,{attributes:true,attributeFilter:['aria-pressed']});
  }
  function iniciarAdmin(){
    if(!haySesion())return;
    cargarLib().then(function(){
      sb=window.supabase.createClient(C.url,C.key,{auth:{persistSession:true,autoRefreshToken:true,detectSessionInUrl:false}});
      return sb.rpc('mi_entorno');
    }).then(function(r){
      if(r.error)throw r.error;
      if(!r.data||!r.data.id)return;
      admin=r.data;
      var propio={id8:id8De(admin.id),prog:slug(admin.programa)};
      return listo.then(function(){
        // Sin código en el enlace: el de su programa.
        if(url)return;
        try{history.replaceState(null,'',web?'/maestros/'+C.slug+'/'+propio.prog+'/'+propio.id8+location.hash:'?ent='+propio.id8+location.hash)}catch(e){}
        url=propio;
        if(!aj||aj.entorno!==propio.id8){ent=propio;window.afEntorno=propio.id8;irHub();return cargar(propio,false)}
      }).then(function(){pintarAdmin(propio)});
    }).catch(function(e){console.warn('Administrador del formato:',e&&e.message)});
  }
  if(document.readyState==='loading')document.addEventListener('DOMContentLoaded',iniciarAdmin);else iniciarAdmin();
})();
</script>
'@

function Set-Tema([string]$html, [string]$pestana, [hashtable]$conf) {
  $script:cambios = 0
  $iBody = $html.IndexOf('<body')
  $cabeza = [regex]::Replace($html.Substring(0, $iBody), '(?s)(<style[^>]*>)(.*?)(</style>)', $estilos)
  $html = $cabeza + $html.Substring($iBody)
  # Título del documento: pasa al encabezado.
  $t = [regex]::Match($html, '<h3>([^<]+)</h3>')
  if (-not $t.Success) { throw 'No se encontro el titulo del documento (h3)' }
  $titulo = $t.Groups[1].Value
  $html = Edit-Once $html $t.Value "<h3 class=`"afDocTitle`" hidden>$titulo</h3>" 'titulo del documento'
  $html = [regex]::Replace($html, '<title>[^<]*</title>', "<title>$pestana</title>", 1)
  # Encabezado de la app en lugar del logo de AutograFlow.
  $hd = [regex]::Matches($html.Substring(0, $html.IndexOf('<main')), '(?s)<header>.*?</header>')
  if ($hd.Count -ne 1) { throw "Se esperaba un solo encabezado y hay $($hd.Count)" }
  $html = $html.Substring(0, $hd[0].Index) + $top.Trim().Replace('%%TITULO%%', $titulo) + $html.Substring($hd[0].Index + $hd[0].Length)
  $html = Edit-Once $html '</head>' ($tema.Trim() + $colores.Trim() + '</head>') 'cierre de head'
  # Aviso de privacidad: ahora se guarda una copia para el administrador.
  $pv = [regex]::Matches($html, '(?s)<div class="privNotice">.*?</details></div>')
  if ($pv.Count -ne 1) { throw "Se esperaba un aviso de privacidad y hay $($pv.Count)" }
  $html = $html.Substring(0, $pv[0].Index) + $privacidad.Trim() + $html.Substring($pv[0].Index + $pv[0].Length)
  # El formulario pone «AutograFlow — Firmante 1» como título de la pestaña al iniciar: se cambia al final.
  $cfgJson = ([ordered]@{ url = $sbUrl; key = $sbKey; tipo = $conf.tipo; nombre = $conf.nombre; detalle = $conf.detalle } | ConvertTo-Json -Depth 10 -Compress)
  $iFin = $html.LastIndexOf('</body>')
  $ajJson = ([ordered]@{ url = $sbUrl; key = $sbKey; tipo = $conf.tipo; slug = $conf.slug; sbjs = $sbJs; datos = $conf.datos } | ConvertTo-Json -Depth 10 -Compress)
  $html = $html.Substring(0, $iFin) + "<script>document.title='$pestana';</script>" + $envio.Trim().Replace('%%CONFIG%%', $cfgJson) + $ajustes.Trim().Replace('%%CONFIG%%', $ajJson) + $html.Substring($iFin)
  return @{ html = $html; titulo = $titulo }
}

$formatos = [ordered]@{
  reembolso = @{ slug = 'solicitud-de-reembolso'; pestana = 'Solicitud de reembolso · Maestros y Supervisores' }
  omse      = @{ slug = 'omse'; pestana = 'OMSE · Maestros y Supervisores' }
}
foreach ($tipo in $formatos.Keys) {
  if ($Solo -notcontains $tipo) { continue }
  $f = $formatos[$tipo]
  $html = $plantilla
  $conf = @{ tipo = $tipo; slug = $f.slug; datos = $null; nombre = 'pf0'; detalle = @('pf1', 'pf2', [ordered]@{ calc = 'AMNT_TotalExpenses'; pre = 'Total ' }) }
  if ($tipo -eq 'omse') { $o = New-Omse $html; $html = $o.html; $conf.nombre = $o.nombre; $conf.detalle = $o.detalle; $conf.datos = $o.datos }
  $html = Set-Motor $html (Edit-Motor (Get-Motor $html))
  $r = Set-Tema $html $f.pestana $conf
  $destino = Join-Path $App "maestros\$($f.slug)\index.html"
  New-Item -ItemType Directory -Force (Split-Path $destino) | Out-Null
  [IO.File]::WriteAllText($destino, $r.html, $utf8)
  "OK $tipo -> maestros/$($f.slug)/index.html ($([Math]::Round($r.html.Length / 1MB, 2)) MB, $script:cambios colores a azul, titulo: $($r.titulo))"
}
