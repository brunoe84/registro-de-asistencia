<#
  Copia la Solicitud de reembolso (repositorio solicitud-reembolso-sei) a la sección «Maestros y Supervisores»
  de esta app y la viste con el tema de Check-in Asistencia:
    - Encabezado azul marino de la app (volver a Maestros y Supervisores, ir a la app y el título del documento)
      en lugar del logo de AutograFlow; el título deja de repetirse dentro de la tarjeta.
    - Los morados del formulario pasan al azul de la app (se gira el tono y se conservan claridad y saturación).
    - Fondo, tarjetas, botones y tipografías de la app.
  Se vuelve a ejecutar cada vez que cambia el formulario original:
    pwsh -File scripts/copiar-solicitud-reembolso.ps1 -Origen ..\solicitud-reembolso-sei\index.html
#>
param(
  [string]$Origen = (Join-Path $PSScriptRoot '..\..\solicitud-reembolso-sei\index.html'),
  [string]$Destino = (Join-Path $PSScriptRoot '..\maestros\solicitud-de-reembolso\index.html')
)
$ErrorActionPreference = 'Stop'
$utf8 = [Text.UTF8Encoding]::new($false)
$html = [IO.File]::ReadAllText((Resolve-Path $Origen), $utf8)
if ($html.Contains('afAppTema')) { throw 'El origen ya tiene el tema de la app: usa el index.html de solicitud-reembolso-sei.' }

function Edit-Once([string]$text, [string]$old, [string]$new, [string]$what) {
  $i = $text.IndexOf($old, [StringComparison]::Ordinal)
  if ($i -lt 0) { throw "No encontrado: $what" }
  if ($text.IndexOf($old, $i + 1, [StringComparison]::Ordinal) -ge 0) { throw "Aparece mas de una vez: $what" }
  return $text.Substring(0, $i) + $new + $text.Substring($i + $old.Length)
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
$cambios = 0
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
$iBody = $html.IndexOf('<body')
$cabeza = [regex]::Replace($html.Substring(0, $iBody), '(?s)(<style[^>]*>)(.*?)(</style>)', $estilos)
$html = $cabeza + $html.Substring($iBody)

# ---------- Título del documento: pasa al encabezado ----------
$t = [regex]::Match($html, '<h3>([^<]+)</h3>')
if (-not $t.Success) { throw 'No se encontro el titulo del documento (h3)' }
$titulo = $t.Groups[1].Value
$html = Edit-Once $html $t.Value "<h3 class=`"afDocTitle`" hidden>$titulo</h3>" 'titulo del documento'
$html = [regex]::Replace($html, '<title>[^<]*</title>', '<title>Solicitud de reembolso · Maestros y Supervisores</title>', 1)

# ---------- Encabezado de la app (en lugar del logo de AutograFlow) ----------
$hd = [regex]::Matches($html.Substring(0, $html.IndexOf('<main')), '(?s)<header>.*?</header>')
if ($hd.Count -ne 1) { throw "Se esperaba un solo encabezado y hay $($hd.Count)" }
$top = @'
<header class="afTop"><div class="afTopIn"><a class="afTopBtn" id="afNavHub" href="/maestros" aria-label="Volver a Maestros y Supervisores" title="Maestros y Supervisores"><svg viewBox="0 0 24 24" aria-hidden="true"><path d="M15 18l-6-6 6-6"/></svg></a><a class="afTopBtn" id="afNavApp" href="/" aria-label="Ir al inicio de la app" title="Inicio de Check-in Asistencia"><svg viewBox="0 0 24 24" aria-hidden="true"><path d="M3 10.5L12 3l9 7.5"/><path d="M5 9.5V20a1 1 0 0 0 1 1h4v-6h4v6h4a1 1 0 0 0 1-1V9.5"/></svg></a><div class="afTopTitle"><b>%%TITULO%%</b><small>Maestros y Supervisores · Seminarios e Institutos</small></div></div></header><script>(function(){var w=/^https?:$/.test(location.protocol),h=document.getElementById('afNavHub'),a=document.getElementById('afNavApp');if(h)h.href=w?'/maestros':'../../index.html#/maestros';if(a)a.href=w?'/':'../../index.html';})();</script>
'@
$html = $html.Substring(0, $hd[0].Index) + $top.Trim().Replace('%%TITULO%%', $titulo) + $html.Substring($hd[0].Index + $hd[0].Length)

# ---------- Tipografías y tema de la app ----------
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
.afSigAdjHint{border:1px solid #E3DED4}
</style>
'@
$html = Edit-Once $html '</head>' ($tema.Trim() + '</head>') 'cierre de head'

# El formulario pone «AutograFlow — Firmante 1» como título de la pestaña al iniciar: se cambia al final.
$iFin = $html.LastIndexOf('</body>')
$html = $html.Substring(0, $iFin) + "<script>document.title='Solicitud de reembolso · Maestros y Supervisores';</script>" + $html.Substring($iFin)

New-Item -ItemType Directory -Force (Split-Path $Destino) | Out-Null
[IO.File]::WriteAllText($Destino, $html, $utf8)
"OK: $Destino ($($html.Length) caracteres, $cambios colores pasados a azul, titulo: $titulo)"
