# Registro de asistencia

Asistencia de Seminarios e Institutos para las estacas Cañete, Chincha, Ica, Nasca y Pisco.

`index.html` es la aplicación: maestros entran a su clase y el administrador ve todas las clases en vivo. Se publica tal cual en Vercel, sin paso de compilación.

## Tecnología elegida

| Parte | Elección |
|---|---|
| Frontend | HTML y JavaScript en un solo archivo, en Vercel (migrar a TypeScript y Next.js queda para más adelante) |
| Base de datos | PostgreSQL en Supabase |
| Acceso | Supabase Auth, con reglas Row Level Security |
| Tiempo real | Supabase Realtime |

## Regla de datos personales

De cada persona solo se guarda nombre, estaca, barrio y género (si la base lo trae en una columna Género, Sexo o Gender). El programa (Seminario o Instituto) pertenece a la clase. El género solo sirve para formar los grupos de un evento.

Excepción: quien se registra con el QR de una clase sin estar en su lista deja su cédula de la Iglesia, usuario de la Iglesia, fecha de nacimiento y celular para inscribirlo en Wise2. Esos datos están en la tabla `inscripciones` y **solo el administrador** los puede ver.

Para los boletines se guardan además, por alumno y periodo, el año en seminario, la lectura, la evaluación, el crédito y los totales de asistencia de Wise (tabla `boletin_datos`). De quien se registra para ver un boletín se guarda si es el alumno o su padre, madre o tutor, su nombre y su PIN transformado (tabla `boletin_accesos`); el celular, solo si pide el acceso sin el enlace de la clase.

Este repositorio es público. No subas aquí nombres ni exportes de alumnos: van solo en Supabase, protegidos por RLS. En `index.html` solo va la clave pública de Supabase (`anon` o `publishable`). La clave `service_role` o `secret` nunca debe llegar al código ni al navegador.

## Diseño

`index.html` lleva cinco hojas de estilo, en este orden:

- `css-base`: la hoja original. Es la de los informes y sus exportaciones (la de presidentes copia su texto tal cual), así que no se edita.
- `piel`: el diseño de las pantallas. Se apaga en los informes (`CA_PIEL()`, en el `<head>`), porque son formatos ya establecidos.
- `marco`: barra superior, avisos y pantalla de espera. Vale en toda la app, también en los informes.
- `css-boletin`: el formato del boletín de clase y del individual. Es la misma para la pantalla, la imagen y la impresión.
- `css-bolui`: los controles de los boletines y su hoja de impresión.

El logo (`favicon.png`, `icon-192.png`, `icon-512.png`, `badge-96.png`) y el Templo de Salt Lake de la pantalla de espera son dibujos propios de esta app, no emblemas oficiales.

## Tutoriales

La sección **Tutoriales** (`#/tutoriales`) es pública: se abre sin iniciar sesión y se llega desde el inicio (**Aprende → Tutoriales**). Se comparte como `https://<dominio>/tutoriales`, y cada video como `https://<dominio>/tutoriales/<nombre>`. Esas rutas están en `vercel.json`.

Cada tutorial es una página autónoma en `tutoriales/<nombre>/index.html`. Las capturas van dentro del mismo archivo, así se puede descargar y abrir sin la app. Al lado va su `miniatura.jpg` de 960×540. Para agregar uno, crea su carpeta y suma su ficha en la lista `TUTORIALES` de `index.html`.

Las capturas deben llevar pixelados los nombres y datos de alumnos y maestros, porque este repositorio es público.

## Maestros y Supervisores

La sección **Maestros y Supervisores** (`#/maestros`) también es pública y se llega desde el inicio. Se comparte como `https://<dominio>/maestros`, y cada formulario como `https://<dominio>/maestros/<nombre>` (rutas en `vercel.json`). Cada recurso es una página autónoma en `maestros/<nombre>/index.html` con su ficha en la lista `MAESTROS` de `index.html`.

Los dos formatos salen del firmador del repositorio `solicitud-reembolso-sei`, vestidos con el tema de esta app (encabezado azul marino con «volver», «inicio» y el título del documento en lugar del logo de AutograFlow, los morados pasados al azul de la app, y su fondo, tarjetas, botones y tipografías):

- **Solicitud de reembolso** (`maestros/solicitud-de-reembolso/`): el mismo formulario.
- **OMSE** (`maestros/omse/`): el mismo motor con el PDF del OMSE sin sus campos rellenables (`scripts/omse/omse.pdf`), sus vistas previas (`vista.jpg`, `pagina.jpg`) y sus campos en `scripts/omse/campos.json` (en puntos del PDF, desde arriba a la izquierda). La firma va sobre la línea «Firma del maestro o supervisor de estaca» y el tipo de voluntariado es una opción obligatoria que se marca con ✓.

Si el formulario cambia en `solicitud-reembolso-sei` o se ajustan los campos del OMSE, se vuelven a generar los dos con:

```powershell
pwsh -File scripts/generar-formatos.ps1
```

(Por defecto toma `../solicitud-reembolso-sei/index.html`; `-Origen` indica otra ruta y `-Solo omse` o `-Solo reembolso` genera uno solo.) La carpeta `scripts/` no se publica (`.vercelignore`).

### Formatos recibidos

Al firmar y al llegar a la revisión final, cada formato guarda una copia (lo que escribió el maestro y su firma, unos 15 KB) con `formato_enviar` (migración `0056_formatos_recibidos.sql`). Si no hay conexión, queda en el celular y se envía la próxima vez que se abra el formato. La copia llega al programa (entorno) del enlace con que se abrió el formato. Su administrador la ve en **Administración → Formatos recibidos** y en la campanita, con aviso en vivo cuando llega una nueva, y descarga el PDF: la app abre el mismo formulario en un marco oculto con `?generar=1` (así no envía nada) y vuelve a generar el PDF con esos datos. Cada administrador ve solo los formatos del entorno en el que trabaja; el general, los del entorno que elija.

### Enlaces de cada programa y ajustes del formato

Cada programa (entorno) comparte sus propios enlaces: `/maestros/<programa>/<código>` para la sección y `/maestros/<formato>/<programa>/<código>` para cada formato (por ejemplo `/maestros/omse/seminarios-e-institutos-ica/1a2b3c4d`). El código son los 8 primeros caracteres del id del entorno; el nombre del programa solo orienta. Como archivo, sin servidor, el código va en `?ent=<código>`. Un enlace sin código (los anteriores) usa el último programa que se abrió en ese celular y, si no, el del administrador general.

El administrador que abre **Maestros y Supervisores** con su sesión ve los enlaces de su programa. Al abrir un formato desde ahí:

- Ve el enlace de su programa para copiarlo o compartirlo.
- **Ajustar área de firma**: al tocar «✓ Listo» el área queda guardada para todos los que abran su enlace (por ejemplo, más alta para que la firma no salga pequeña). **↺ Área original** vuelve a la del documento.
- En el OMSE, **🏛️ Datos de Seminarios e Institutos**: el representante autorizado y el supervisor de estaca (campos con `"fijo"` en `scripts/omse/campos.json`) quedan escritos en el formato de todos los que abran su enlace. El maestro los ve ya llenos y puede corregirlos.

Se guardan con `formato_guardar_ajustes` y el formulario los lee al abrirse con `formato_ajustes` (migración `0057_formatos_ajustes.sql`, que también separa los formatos recibidos por entorno).

## Herramientas

`#/herramientas` muestra cosas distintas según quién entra:

- **Administrador del entorno** (desde **Administración → Herramientas**): los botones de favoritos para Wise2 (Pasar asistencia, Crear año en Wise, Crear clase en Wise) y las aplicaciones Creador de horarios de institutos (`horariosinstitutos.vercel.app`) y Creador de boletines (`boletinessei.vercel.app`).
- **Maestros y supervisores** (desde su inicio): solo el Creador de boletines, el único con `publico:true` en `APPS_HERRAMIENTAS`.

Las aplicaciones se abren en otra pestaña.

Junto al Creador de boletines está **Boletines** (marcado «Nuevo»), la versión integrada en esta app. Cuando reemplace del todo a la externa, se quita la ficha de `boletinessei.vercel.app` en `APPS_HERRAMIENTAS` y se pone `BOL_NUEVO` en `false`.

## Coordinador y Director de Campus

Cada administrador trabaja en su propio entorno, con sus estacas. Lo pide en **Soy administrador → Crear nuevo administrador** y lo aprueba el administrador general en **Administradores**. Al registrarse elige quién está a cargo:

| | Coordinador | Director de Campus |
|---|---|---|
| Lleva | Seminarios e Institutos | Solo Institutos, en un edificio |
| Se pide | Nombre del programa y sus estacas, con Seminario, Instituto o los dos | Nombre del campus y las estacas que atiende |
| Firma del boletín | Coordinador Seminarios e Institutos | Director de Campus |

Si un programa y un campus comparten una estaca, los dos ven sus clases de Instituto, pero las atiende el campus: firma del boletín, inscripciones nuevas y periodos. Al aprobar, la app lo avisa. El entorno principal no puede ser un campus. El tipo está en `entornos.tipo` (migración `0066_director_de_campus.sql`).

## Boletines

Cada clase en línea tiene la pestaña **Boletín**, con el boletín de clase y el individual de cada alumno en el formato del Creador de boletines. Se arma con lo que la app ya tiene:

| Dato | De dónde sale |
|---|---|
| Asistencia y fechas que faltó | La app y el Class Roll. Una falta marcada y un día sin marcar se ven distinto; los dos cuentan como falta (en **Ajustes** se puede no contar los días sin marcar). Las fechas salen solo a quien debe compensar; en **Ajustes** se puede mostrarlas a todos o a nadie |
| % y crédito oficiales | Programados, cada vez que el administrador lee la carpeta del día |
| Año, lectura y evaluación | Lo copiado de WISE2 (**Pegar de WISE2**) o lo que el maestro elige en la tabla |
| Quién firma | El coordinador o director de campus, con el nombre y celular de su entorno (**Administradores**). Si cambian ahí, cambian en los boletines |
| Otra firma y los textos | **Datos del programa** o **Datos del campus** (tabla `entorno_datos`): se escriben una vez y sirven para todas las clases. Ahí también se quita el celular o se deja que firme el maestro |

**Debe compensar** es lo que falta para llegar al mínimo (75 %, se cambia en **Ajustes**) según las clases del periodo hasta hoy. Se puede elegir que salga el número copiado de WISE2. Con el crédito ya dado en Wise, el alumno aprueba y no debe nada. Al tocar una fecha, el maestro anota que la compensó o corrige la asistencia. Todo se descarga en imagen, PDF o ZIP.

### Alumnos y padres

En **Compartir → Boletín para alumnos y padres** el maestro titular o el administrador crea el enlace de su clase: `/boletin/<programa-maestro-horario>/<clave>`. La clave es larga y al azar, distinta en cada clase; se puede cambiar (el enlace anterior deja de abrir) o apagar.

- Con el enlace se elige si es el alumno o su padre, madre o tutor, se busca el nombre **solo entre los alumnos de esa clase** y se crea un PIN de 4 números para entrar desde otro celular.
- **Entran solos** viene marcado: por alumno entran 1 alumno y 2 padres o tutores, y los demás esperan al maestro. En Institutos el padre o tutor siempre espera. Si el maestro lo prefiere, aprueba a cada persona antes de que vea el boletín.
- Cada persona ve solo el boletín de su alumno, al día. No recibe nombres ni datos de sus compañeros.
- Con 8 PIN equivocados en un día se bloquea el ingreso por PIN de ese alumno.
- Desde el inicio (**Seminarista o Padre - tutor / Alumno de Instituto**) quien no tiene el enlace deja una solicitud, sin buscar en la base. La atiende el maestro o el administrador en `#/boletines`.

### Enlace para maestros

En `#/boletines` → **Enlace para maestros** el administrador tiene un enlace por estaca, siempre el mismo: `/boletines-maestros/<estaca>/<clave>`. Lo envía al grupo de maestros de esa estaca para que cada uno comparta su clase.

- El maestro lo abre sin registrarse, toca su clase y le sale el enlace de esa clase, listo para el grupo de WhatsApp de sus alumnos y padres. Si la clase todavía no tenía enlace, se crea ahí, con **Entran solos**. Si alguien lo apagó, no se vuelve a encender.
- Muestra el maestro, el horario, el curso y cuántos alumnos tiene cada clase, nunca los nombres de los alumnos. Salen las clases que siguen y las que terminaron hace menos de 120 días.
- Con este enlace se abre el de cualquier clase de la estaca, así que va solo a maestros. Se puede cambiar (el anterior deja de abrir) o apagar, y los enlaces de las clases siguen igual.
- **Que entren solos** sale cuando en alguna clase de la estaca el maestro aprueba a cada persona: pasa todas a **Entran solos** y deja entrar a quienes ya esperaban.

### Base de datos de los boletines

Las tablas y funciones están en las migraciones `0065_boletines.sql`, `0066_director_de_campus.sql` (la firma) y `0067_enlace_para_maestros.sql`. Nadie lee las tablas directamente, solo por sus funciones. Sin la migración, la pestaña muestra el boletín con la asistencia y avisa que falta aplicarla.

## Progreso de maestro

`#/informes/progreso` muestra, semana a semana o mes a mes, los alumnos de cada maestro según el Class Roll de Wise y la app. Junto al nombre del maestro hay estas columnas:

- **Potencial** (solo Seminario): los jóvenes de 14 a 17 años del barrio del maestro según Potenciales. Debajo, «Faltan N» cuenta a los que no están enrolados en Seminario en el periodo actual (según Programados, columna `semAct`) ni en la lista de ninguna clase de Seminario de la estaca (Class Roll o app). Tocar el número abre la lista de los que faltan inscribir, con la opción **Copiar lista**. Si la cuenta guardada es anterior a `semAct`, se usan los enrolados del año hasta que se vuelvan a leer Potenciales y Programados.
- **Meta del año** (Seminario e Instituto): el promedio de alumnos con que el maestro cerró los periodos del año anterior (2 en Seminario, 3 en Instituto, los que haya dictado), más el **% de crecimiento**, redondeado hacia arriba. Cuando termina el último periodo del año, la meta pasa a ser la del año siguiente: en diciembre de 2026 se ve la meta 2027, calculada con 2026. Los datos salen de Programados: alumnos enrolados y sin retirarse en cada periodo («Term Number»). Durante el año de la meta, debajo dice cuántos alumnos faltan, o «✓ lograda».
- **Barrio** (solo Seminario): el barrio donde viven la mayoría de los alumnos del maestro. Cada alumno se busca por su nombre en Potenciales y Programados. Si no aparece ninguno, se usa el barrio donde Programados le cuenta más alumnos.

La meta de cada maestro se puede escribir a mano tocando el número. Queda guardada y marcada, y ↺ vuelve a la calculada. El **% de crecimiento** se cambia en los filtros (2 % al inicio) y vale para los dos programas. Solo cambia las metas calculadas, no las escritas a mano. Los filtros también tienen **Barrio** (Seminario) y **✕ Borrar filtros**, que vuelve a todo excepto al programa.

Los números se guardan cada vez que se cuentan Potenciales y Programados para el Informe para presidentes: al leer el Class Roll del día o al tocar **Actualizar**. Las cuentas de cada maestro, las metas escritas a mano y el % van en la fila `*` de `informe_estacas`. Esa fila no aparece en los enlaces de los presidentes. Programados solo trae un año escolar, así que cuando llega el del año siguiente, el del año anterior pasa a un historial por año (`mh`).

La asistencia de las clases de la app se lee con `progreso_asistencia` (migración `0058_progreso_asistencia.sql`). Esta función revisa el permiso una vez por clase. Antes se revisaba fila por fila, y con muchas clases el servidor cortaba la consulta («statement timeout»). Sin la migración, la app lee la asistencia por partes pequeñas.

## Enlaces para compartir

Los enlaces que se envían a líderes y maestros llevan el nombre de lo que se comparte: `/<sección>/<estaca o programa>/<clave>`.

| Enlace | Ejemplo |
|---|---|
| Informe para presidentes | `/presidentes/ica/<clave>` |
| Candidatos a graduación | `/graduados/chincha/<clave>` (todas las estacas: `/graduados/todas/<clave>`) |
| Elección de cursos | `/cursos/pisco/<clave>`: el formulario llega con esa estaca marcada (`/cursos/institutos/<clave>` si no se eligió estaca) |
| Modelo Coordinador | `/coordinador/<programa>/<clave>` |
| Inscripción | `/inscripcion/seminario/<token>` |
| Boletín de una clase | `/boletin/seminario-<maestro>-<horario>/<clave>` |
| Boletines, para los maestros de una estaca | `/boletines-maestros/pisco/<clave>` |
| Maestros y Supervisores de un programa | `/maestros/<programa>/<código>` y `/maestros/omse/<programa>/<código>` (ver «Enlaces de cada programa») |

Lo que abre el enlace es la clave; el nombre solo orienta a quien lo recibe, así que nadie entra cambiando el nombre. Las rutas están en `vercel.json` y la app las convierte en `/#/…` al abrir. Los enlaces anteriores (`?ip=`, `?gr=`, `?ec=`, `?i=`, `#/informecoordinador/…`) siguen funcionando. Si la app se abre como archivo, sin servidor, arma los enlaces del modo anterior.

## Base de datos

El esquema, los permisos y el tiempo real están en `supabase/migrations/`. Ejecuta los archivos en orden. Cada maestro accede a las clases que adoptó o le autorizaron; el administrador accede a todas.

## Clases

Las clases se crean desde **Todas las clases → programa → Importar clases**, con los Excel Class Roll. Los archivos en `CLASES/` y `data/` son privados y Git los ignora.

El maestro que entra desde otro celular o la PC pide acceso con su nombre: si coincide al menos un nombre y un apellido con el maestro de la clase, entra al instante. Con otro nombre, la solicitud espera la aprobación del administrador.

Para invitar a un colaborador, el maestro elige en **Compartir** cuánto durará el acceso (1 semana, 1 mes o todo el periodo) y envía el código de invitación. Cada código sirve para una sola persona; al usarse aparece otro. El código fijo de la clase no da acceso.

Las clases que un maestro creó en su dispositivo antes de la base en línea aparecen en el inicio: la app busca su clase en línea (por alumnos, maestro y curso) y, si él confirma, suma sus alumnos y su asistencia sin cambiar lo que ya estaba marcado.

## Eventos

Los eventos se guardan en línea: el organizador y quienes entran con el código del evento (EV-…) marcan en la misma lista.

En **Compartir → QR de asistencia** el organizador crea un QR. El asistente lo escanea, busca su nombre (o escribe sus datos si no está en la base) y puede anotar a quienes vinieron con él. Su celular lo recuerda para los siguientes eventos. Los acompañantes quedan **por aprobar** hasta que un colaborador confirma que vinieron, o hasta que ellos mismos escanean el QR. El QR solo funciona desde el día antes hasta el día después del evento, y para buscar en la base hay que escribir nombre y apellido.

En la pestaña **Grupos** se reparte la lista al azar en grupos del mismo tamaño, con 0, 1 o 2 líderes por grupo. Se puede mezclar barrios y mezclar hombres y mujeres; si se desmarca esto último, se forman grupos solo de hombres y grupos solo de mujeres. El género sale de la base; a quien no lo tiene, la app se lo deduce por el primer nombre, y el organizador puede corregirlo en **Revisar** o tocando a la persona (queda guardado solo en ese evento).

## Base de personas

Al subir el export de Potenciales de Wise se guardan nombre, estaca, barrio y programa (columna *Program Name*). El maestro filtra por programa, estaca y barrio al agregar alumnos.

## Recordatorios

La función `supabase/functions/recordatorios` avisa al celular de los maestros con más de una semana de atraso. La base de datos la ejecuta a las 7:00, 12:00, 17:00 y 22:00 (hora de Perú). Sus claves privadas están solo en los secretos de Supabase.
