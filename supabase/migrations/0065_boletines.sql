-- Boletines: el boletín de clase y el individual salen de los datos de la app, y el alumno (o su padre, madre o
-- tutor) puede ver el suyo.
-- Requiere 0030, 0038, 0042, 0062 y 0064 aplicadas antes.
--
-- * Datos: la asistencia sale de la app y del Class Roll, como en la planilla. Lo que solo está en Wise2 (año,
--   lectura, evaluación, crédito, tareas por recuperar) se guarda por alumno y periodo en boletin_datos: lo pega o
--   lo marca el maestro; el crédito y el % llegan también de Programados con la sincronización del administrador.
-- * Datos del programa (quien firma, su cargo y su número, y los textos del boletín): una sola vez por programa, en
--   entorno_datos. Sirven para todas las clases y para otras herramientas que los necesiten.
-- * Enlace: cada clase tiene el suyo, con una clave larga al azar. Lo crea, cambia o apaga el maestro titular o el
--   administrador. Con el enlace solo se puede buscar a los alumnos de esa clase, nunca en toda la base.
-- * Quien entra: elige si es el alumno o su padre, madre o tutor, busca el nombre y crea un PIN de 4 números (para
--   volver a entrar desde otro celular). El maestro aprueba a cada persona antes de que vea el boletín; si prefiere
--   que entren solos, por alumno entran 1 alumno y 2 tutores y los demás esperan. En Institutos (mayores de edad) el
--   padre o tutor siempre espera. El maestro ve quién entró y puede quitar a quien no corresponda.
-- * Quien no tiene el enlace deja una solicitud: la respuesta es siempre la misma, exista o no ese alumno, para que
--   nadie averigüe por aquí quién lleva clases. La atiende el maestro de esa clase o el administrador.
-- * Lo que ve es solo el boletín de ese alumno: sus marcas y las fechas de clase, sin nombres de sus compañeros.
--
-- Se aplica una sola vez, completa (va dentro de una transacción: si algo falla, no cambia nada).

begin;

-- ---------- 1. Tablas (nadie las lee ni escribe directamente: solo las funciones de abajo) ----------
create table if not exists public.boletin_clases (
  clase_id uuid primary key references public.clases (id) on delete cascade,
  clave text unique,                              -- la del enlace; null = todavía no se compartió
  activo boolean not null default true,           -- false = apagado: no se puede entrar ni ver
  aprobar boolean not null default true,          -- true = cada persona espera el visto bueno del maestro
  opciones jsonb not null default '{}'::jsonb,    -- mínimo de asistencia, cómo se calcula, qué se muestra
  creado_por uuid references public.perfiles (id) on delete set null,
  creado_en timestamptz not null default now(),
  cambiado_en timestamptz not null default now()
);

-- Complemento de cada alumno por periodo: año y número ("2026-2"), o '' si la clase no tiene periodos.
create table if not exists public.boletin_datos (
  alumno_id uuid not null references public.clase_alumnos (id) on delete cascade,
  periodo text not null default '',
  clase_id uuid not null references public.clases (id) on delete cascade,
  datos jsonb not null default '{}'::jsonb,
  wise_en timestamptz,                            -- última vez que se pegó lo de Wise2
  actualizado_en timestamptz not null default now(),
  actualizado_por uuid references public.perfiles (id) on delete set null,
  primary key (alumno_id, periodo)
);
create index if not exists boletin_datos_clase on public.boletin_datos (clase_id);

-- Personas que ven (o piden ver) el boletín de un alumno. clase_id y alumno_id vacíos: solicitud sin enlace cuyo
-- alumno no se encontró con seguridad (la atiende el administrador).
create table if not exists public.boletin_accesos (
  id uuid primary key default gen_random_uuid(),
  clase_id uuid references public.clases (id) on delete cascade,
  alumno_id uuid references public.clase_alumnos (id) on delete cascade,
  tipo text not null check (tipo in ('alumno', 'tutor')),
  nombre text not null default '',
  celular text not null default '',
  sal text not null default '',
  pin text not null default '',                   -- sha256(sal:PIN): el PIN no se guarda
  estado text not null default 'activo' check (estado in ('activo', 'pendiente', 'quitado')),
  via text not null default 'enlace' check (via in ('enlace', 'solicitud')),
  programa text not null default '' check (programa in ('', 'S', 'I')),
  estaca text not null default '',
  buscado text not null default '',               -- nombre del alumno como lo escribió en la solicitud
  entorno_id uuid references public.entornos (id) on delete cascade,
  creado_en timestamptz not null default now(),
  resuelto_en timestamptz,
  resuelto_por uuid references public.perfiles (id) on delete set null
);
create index if not exists boletin_accesos_clase on public.boletin_accesos (clase_id, estado);
create index if not exists boletin_accesos_alumno on public.boletin_accesos (alumno_id);
create index if not exists boletin_accesos_entorno on public.boletin_accesos (entorno_id, estado);

-- Celulares y computadoras de cada persona (la sesión del navegador).
create table if not exists public.boletin_sesiones (
  acceso_id uuid not null references public.boletin_accesos (id) on delete cascade,
  usuario_id uuid not null references public.perfiles (id) on delete cascade,
  creado_en timestamptz not null default now(),
  visto_en timestamptz,
  veces integer not null default 0,
  primary key (acceso_id, usuario_id)
);
create index if not exists boletin_sesiones_usuario on public.boletin_sesiones (usuario_id);

-- PIN equivocados: con varios seguidos se bloquea el ingreso por PIN de ese alumno por un día.
create table if not exists public.boletin_fallos (
  id bigint generated always as identity primary key,
  alumno_id uuid not null references public.clase_alumnos (id) on delete cascade,
  creado_en timestamptz not null default now()
);
create index if not exists boletin_fallos_alumno on public.boletin_fallos (alumno_id, creado_en);

-- Datos del programa que usan los boletines y que puede usar cualquier otra herramienta.
create table if not exists public.entorno_datos (
  entorno_id uuid primary key references public.entornos (id) on delete cascade,
  datos jsonb not null default '{}'::jsonb,       -- { "S": { "firma": {…}, "textos": {…} }, "I": { … } }
  actualizado_en timestamptz not null default now(),
  actualizado_por uuid references public.perfiles (id) on delete set null
);

alter table public.boletin_clases enable row level security;
alter table public.boletin_datos enable row level security;
alter table public.boletin_accesos enable row level security;
alter table public.boletin_sesiones enable row level security;
alter table public.boletin_fallos enable row level security;
alter table public.entorno_datos enable row level security;
revoke all on public.boletin_clases, public.boletin_datos, public.boletin_accesos, public.boletin_sesiones,
  public.boletin_fallos, public.entorno_datos from public, anon, authenticated;

-- ---------- 2. Ayudas ----------
create or replace function public.boletin_clave_nueva()
returns text
language sql
volatile
set search_path = ''
as $$
  select substr(encode(sha256(uuid_send(gen_random_uuid()) || uuid_send(gen_random_uuid())), 'hex'), 1, 24);
$$;

create or replace function public.boletin_pin(sal text, pin text)
returns text
language sql
immutable
set search_path = ''
as $$
  select encode(sha256(convert_to(coalesce(sal, '') || ':' || coalesce(pin, ''), 'UTF8')), 'hex');
$$;

-- Periodo como se guarda: año y número ("2026-2" = segundo periodo de 2026), o '' si la clase no tiene periodos.
create or replace function public.boletin_periodo(t text)
returns text
language sql
immutable
set search_path = ''
as $$
  select case when coalesce(t, '') ~ '^\d{4}-\d{1,2}$' then t else '' end;
$$;

-- Solo los datos que usa el boletín, con textos cortos. null borra el dato.
create or replace function public.boletin_limpio(d jsonb)
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select coalesce(jsonb_object_agg(e.key,
      case when jsonb_typeof(e.value) = 'string' then to_jsonb(public.dir_txt(e.value #>> '{}', 60)) else e.value end), '{}'::jsonb)
  from jsonb_each(case when jsonb_typeof(d) = 'object' then d else '{}'::jsonb end) e
  where e.key in ('anio', 'lec', 'eval', 'cred', 'pct', 'asis', 'fal', 'ses', 'comp', 'com', 'pcred', 'ppct', 'pasis')
    and jsonb_typeof(e.value) in ('string', 'number', 'null');
$$;

create or replace function public.boletin_opciones(o jsonb)
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select jsonb_strip_nulls(jsonb_build_object(
    'min', case when jsonb_typeof(o -> 'min') = 'number' and (o ->> 'min')::numeric between 1 and 100 then round((o ->> 'min')::numeric) end,
    'comp', case when o ->> 'comp' in ('app', 'wise2') then o ->> 'comp' end,
    'vacios', case when jsonb_typeof(o -> 'vacios') = 'boolean' then (o ->> 'vacios')::boolean end,
    'fechas', case when o ->> 'fechas' in ('todos', 'deben', 'no') then o ->> 'fechas' end,
    'curso', nullif(public.dir_txt(o ->> 'curso', 120), ''),
    'nota', nullif(left(btrim(coalesce(o ->> 'nota', '')), 600), '')
  ));
$$;

-- Palabras de un nombre para compararlo con Wise (igual que wiseTokens en la app).
create or replace function public.boletin_palabras(t text)
returns text[]
language sql
immutable
set search_path = ''
as $$
  select coalesce(array_agg(x.w order by x.n), '{}'::text[])
  from unnest(string_to_array(btrim(regexp_replace(regexp_replace(lower(normalize(coalesce(t, ''), NFD)), '[\u0300-\u036f]', '', 'g'), '[^a-z0-9]+', ' ', 'g')), ' ')) with ordinality x(w, n)
  where length(x.w) > 1 and x.w <> all (array['de', 'del', 'la', 'las', 'los', 'y', 'da', 'do', 'dos', 'van', 'von', 'mc']);
$$;

-- Cuántas palabras tienen en común (tolera una letra distinta en las de 5 o más), igual que wiseComunes en la app.
create or replace function public.boletin_comunes(a text[], b text[])
returns integer
language plpgsql
immutable
set search_path = ''
as $$
declare
  n integer := 0;
  largo integer := coalesce(cardinality(b), 0);
  usadas integer[] := '{}';
  x text;
begin
  if coalesce(cardinality(a), 0) = 0 or largo = 0 then return 0; end if;
  foreach x in array a loop
    for j in 1 .. largo loop
      if not (j = any (usadas)) and (b[j] = x or (length(x) >= 5 and length(b[j]) >= 5
          and abs(length(x) - length(b[j])) <= 1 and extensions.levenshtein(x, b[j]) <= 1)) then
        usadas := usadas || j; n := n + 1; exit;
      end if;
    end loop;
  end loop;
  return n;
end;
$$;

-- Marcas de Wise de un alumno: qué fila del Class Roll de su clase es la suya (igual que cruzarWise en la app).
create or replace function public.boletin_roll(p_clase uuid, p_alumno uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  lista jsonb;
  par record;
  con_alumno uuid[] := '{}';
  con_fila integer[] := '{}';
begin
  select w.alumnos into lista from public.wise_clases w where w.clase_id = p_clase limit 1;
  if lista is null or jsonb_typeof(lista) <> 'array' then return null; end if;
  for par in
    with s as (
      select a.id, public.boletin_palabras(a.nombre) as t, row_number() over (order by a.nombre, a.id) as i
      from public.clase_alumnos a where a.clase_id = p_clase and a.retirado_en is null
    ), r as (
      select e.n::integer as j, public.boletin_palabras(e.v ->> 'n') as t,
        case when position(',' in coalesce(e.v ->> 'n', '')) > 1 then public.boletin_palabras(split_part(e.v ->> 'n', ',', 1)) else '{}'::text[] end as ap
      from jsonb_array_elements(lista) with ordinality e(v, n)
    ), p as (
      select s.id, s.i, r.j, public.boletin_comunes(s.t, r.t) as c, cardinality(s.t) as ns, cardinality(r.t) as nr, s.t, r.ap
      from s cross join r
    )
    select p.id, p.j from p
    where p.c >= 2 and p.c >= least(p.ns, p.nr) - 1
      and (cardinality(p.ap) = 0 or public.boletin_comunes(p.ap, p.t) >= 1)
    order by p.c desc, p.c::numeric / greatest(p.ns, p.nr) desc, p.i, p.j
  loop
    if par.id = any (con_alumno) or par.j = any (con_fila) then continue; end if;
    if par.id = p_alumno then return coalesce(lista -> (par.j - 1) -> 'm', '{}'::jsonb); end if;
    con_alumno := con_alumno || par.id;
    con_fila := con_fila || par.j;
  end loop;
  return null;
end;
$$;

-- Firma y textos del boletín para una clase. Sin datos guardados: el coordinador del entorno, sin su número
-- (el número solo sale en los boletines cuando el administrador lo confirma en "Datos del programa").
create or replace function public.boletin_programa(p_clase uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select case when c.base = 'propia' or e.id is null then jsonb_build_object('nombre', '', 'firma', null, 'textos', '{}'::jsonb)
    else jsonb_build_object(
      'nombre', e.programa,
      'firma', coalesce(d.datos -> c.programa -> 'firma',
        case when e.coordinador_nombre <> '' then jsonb_build_object('nombre', e.coordinador_nombre, 'cargo', 'Coordinador Seminarios e Institutos', 'celular', '') end),
      'textos', coalesce(d.datos -> c.programa -> 'textos', '{}'::jsonb)) end
  from public.clases c
  left join public.entornos e on e.id = public.entorno_de_clase(c.id)
  left join public.entorno_datos d on d.entorno_id = e.id
  where c.id = p_clase;
$$;

-- ---------- 3. Maestro y administrador: datos del boletín ----------
-- Todo lo que falta para armar los boletines de una clase (la asistencia ya la tiene la app).
create or replace function public.boletin_de_clase(clase uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  b public.boletin_clases%rowtype;
  edita boolean := public.puede_editar_clase(clase);
begin
  if not public.puede_usar_clase(clase) then
    raise exception 'No tienes acceso a esta clase' using errcode = '42501';
  end if;
  select * into b from public.boletin_clases x where x.clase_id = clase;
  return jsonb_build_object(
    'edita', edita,
    'opciones', coalesce(b.opciones, '{}'::jsonb),
    'enlace', case when edita and b.clave is not null then jsonb_build_object('clave', b.clave, 'activo', b.activo, 'aprobar', b.aprobar) end,
    'programa', public.boletin_programa(clase),
    'datos', coalesce((select jsonb_object_agg(y.alumno_id, y.d) from (
        select d.alumno_id, jsonb_object_agg(d.periodo, d.datos || case when d.wise_en is null then '{}'::jsonb else jsonb_build_object('w', d.wise_en) end) as d
        from public.boletin_datos d where d.clase_id = clase group by d.alumno_id) y), '{}'::jsonb),
    'personas', (select count(*) from public.boletin_accesos a where a.clase_id = clase and a.estado = 'activo'),
    'pendientes', case when edita then (select count(*) from public.boletin_accesos a where a.clase_id = clase and a.estado = 'pendiente') else 0 end
  );
end;
$$;

-- Guarda lo pegado de Wise2 (es_wise) o lo que marca el maestro: filas = [{ "id": alumno, "d": { … } }].
create or replace function public.boletin_guardar_datos(clase uuid, periodo text, filas jsonb, es_wise boolean default false)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  n integer;
begin
  if not public.puede_usar_clase(clase) then
    raise exception 'No tienes acceso a esta clase' using errcode = '42501';
  end if;
  insert into public.boletin_datos as t (alumno_id, periodo, clase_id, datos, wise_en, actualizado_por)
  select distinct on (a.id) a.id, public.boletin_periodo(periodo), clase, jsonb_strip_nulls(public.boletin_limpio(f -> 'd')),
    case when es_wise then now() end, auth.uid()
  from jsonb_array_elements(case when jsonb_typeof(filas) = 'array' then filas else '[]'::jsonb end) f
  join public.clase_alumnos a on a.clase_id = clase and a.id::text = f ->> 'id'
  on conflict on constraint boletin_datos_pkey do update set
    datos = jsonb_strip_nulls(t.datos || public.boletin_limpio((
      select f -> 'd' from jsonb_array_elements(filas) f where f ->> 'id' = excluded.alumno_id::text limit 1))),
    clase_id = excluded.clase_id,
    wise_en = coalesce(excluded.wise_en, t.wise_en),
    actualizado_en = now(), actualizado_por = auth.uid();
  get diagnostics n = row_count;
  return n;
end;
$$;

create or replace function public.boletin_guardar_opciones(clase uuid, opciones jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  o jsonb := public.boletin_opciones(opciones);
begin
  if not public.puede_usar_clase(clase) then
    raise exception 'No tienes acceso a esta clase' using errcode = '42501';
  end if;
  insert into public.boletin_clases as b (clase_id, opciones, creado_por) values (clase, o, auth.uid())
  on conflict (clase_id) do update set opciones = excluded.opciones, cambiado_en = now();
  return o;
end;
$$;

-- Administrador, con la sincronización diaria: crédito y % de Programados. filas = [{ "id": alumno, "p": periodo, "d": {…} }].
-- Solo escribe lo que cambió y solo en clases de su programa.
create or replace function public.boletin_cargar_programados(filas jsonb)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  n integer;
begin
  if not public.es_admin() then
    raise exception 'Solo el administrador' using errcode = '42501';
  end if;
  insert into public.boletin_datos as t (alumno_id, periodo, clase_id, datos, actualizado_por)
  select x.id, x.p, x.clase_id, x.d, auth.uid()
  from (
    select distinct on (a.id, public.boletin_periodo(f ->> 'p')) a.id, public.boletin_periodo(f ->> 'p') as p, a.clase_id,
      jsonb_strip_nulls(jsonb_build_object('pcred', public.boletin_limpio(f -> 'd') -> 'pcred', 'ppct', public.boletin_limpio(f -> 'd') -> 'ppct',
        'pasis', public.boletin_limpio(f -> 'd') -> 'pasis')) as d
    from jsonb_array_elements(case when jsonb_typeof(filas) = 'array' then filas else '[]'::jsonb end) f
    join public.clase_alumnos a on a.id::text = f ->> 'id'
  ) x
  where x.d <> '{}'::jsonb
    and x.clase_id in (select c.id from public.clases c where public.admin_ve(c.estaca, c.programa))
  on conflict on constraint boletin_datos_pkey do update set
    datos = t.datos || excluded.datos, actualizado_en = now(), actualizado_por = auth.uid()
    where not (t.datos @> excluded.datos);
  get diagnostics n = row_count;
  return n;
end;
$$;

-- ---------- 4. Datos del programa (administrador) ----------
create or replace function public.programa_datos()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  ent uuid := public.entorno_actual();
begin
  if not public.es_admin() or ent is null then
    raise exception 'Solo el administrador' using errcode = '42501';
  end if;
  return (select jsonb_build_object('entorno', e.id, 'programa', e.programa, 'datos', coalesce(d.datos, '{}'::jsonb), 'actualizado_en', d.actualizado_en,
      'sugerido', jsonb_build_object('nombre', e.coordinador_nombre, 'celular', e.coordinador_celular))
    from public.entornos e left join public.entorno_datos d on d.entorno_id = e.id where e.id = ent);
end;
$$;

create or replace function public.guardar_programa_datos(datos jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  ent uuid := public.entorno_actual();
  limpio jsonb := '{}'::jsonb;
  g text;
  f jsonb;
  t jsonb;
begin
  if not public.es_admin() or ent is null then
    raise exception 'Solo el administrador' using errcode = '42501';
  end if;
  foreach g in array array['S', 'I'] loop
    f := datos -> g -> 'firma';
    t := datos -> g -> 'textos';
    limpio := limpio || jsonb_build_object(g, jsonb_strip_nulls(jsonb_build_object(
      'firma', case when jsonb_typeof(f) = 'object' and public.dir_txt(f ->> 'nombre', 80) <> '' then jsonb_build_object(
        'nombre', public.dir_txt(f ->> 'nombre', 80), 'cargo', public.dir_txt(f ->> 'cargo', 60), 'celular', public.dir_cel(f ->> 'celular')) end,
      'textos', case when jsonb_typeof(t) = 'object' then (
        select jsonb_object_agg(e.key, to_jsonb(left(btrim(e.value #>> '{}'), 1200)))
        from jsonb_each(t) e
        where jsonb_typeof(e.value) = 'string' and e.key in ('programa', 'brand', 'org', 'title', 'datePrefix', 'intro', 'readingLabel', 'readingText', 'evalLabel', 'evalText')) end)));
  end loop;
  insert into public.entorno_datos as d (entorno_id, datos, actualizado_por) values (ent, limpio, auth.uid())
  on conflict (entorno_id) do update set datos = d.datos || excluded.datos, actualizado_en = now(), actualizado_por = auth.uid();
  return public.programa_datos();
end;
$$;

-- ---------- 5. Maestro y administrador: el enlace y quién lo ve ----------
-- accion: crear (o volver a encender) · cambiar (clave nueva; quien ya entró sigue viendo) · apagar · aprobar_si · aprobar_no
create or replace function public.boletin_enlace(clase uuid, accion text default 'crear')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not public.puede_editar_clase(clase) then
    raise exception 'Solo el maestro de la clase o el administrador' using errcode = '42501';
  end if;
  if accion not in ('crear', 'cambiar', 'apagar', 'aprobar_si', 'aprobar_no') then
    raise exception 'Acción no válida';
  end if;
  insert into public.boletin_clases (clase_id, creado_por) values (clase, auth.uid()) on conflict (clase_id) do nothing;
  update public.boletin_clases b set
    clave = case when accion = 'cambiar' or (accion = 'crear' and b.clave is null) then public.boletin_clave_nueva() else b.clave end,
    activo = case when accion in ('crear', 'cambiar') then true when accion = 'apagar' then false else b.activo end,
    aprobar = case when accion = 'aprobar_si' then true when accion = 'aprobar_no' then false else b.aprobar end,
    cambiado_en = now()
  where b.clase_id = clase;
  return (select jsonb_build_object('clave', b.clave, 'activo', b.activo, 'aprobar', b.aprobar) from public.boletin_clases b where b.clase_id = clase);
end;
$$;

-- Quién ve los boletines de la clase y quién lo pide.
create or replace function public.boletin_accesos_clase(clase uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not public.puede_editar_clase(clase) then
    raise exception 'Solo el maestro de la clase o el administrador' using errcode = '42501';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object(
      'id', a.id, 'alumno_id', a.alumno_id, 'alumno', s.nombre, 'tipo', a.tipo, 'nombre', a.nombre, 'celular', a.celular,
      'estado', a.estado, 'via', a.via, 'creado_en', a.creado_en, 'buscado', a.buscado,
      'visto_en', (select max(z.visto_en) from public.boletin_sesiones z where z.acceso_id = a.id),
      'equipos', (select count(*) from public.boletin_sesiones z where z.acceso_id = a.id))
      order by (a.estado = 'pendiente') desc, s.nombre, a.tipo, a.creado_en)
    from public.boletin_accesos a left join public.clase_alumnos s on s.id = a.alumno_id
    where a.clase_id = clase and a.estado <> 'quitado'), '[]'::jsonb);
end;
$$;

-- Aprueba o quita a una persona. Quitar borra también sus celulares: deja de ver el boletín en el acto.
create or replace function public.boletin_resolver(acceso uuid, accion text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  a public.boletin_accesos%rowtype;
begin
  select * into a from public.boletin_accesos x where x.id = acceso for update;
  if not found or not (case when a.clase_id is null then public.admin_de(a.entorno_id) else public.puede_editar_clase(a.clase_id) end) then
    raise exception 'No puedes atender esta solicitud' using errcode = '42501';
  end if;
  if accion = 'aprobar' then
    if a.alumno_id is null then
      raise exception 'Falta saber de qué alumno es: envíale el enlace de su clase';
    end if;
    update public.boletin_accesos x set estado = 'activo', resuelto_en = now(), resuelto_por = auth.uid() where x.id = acceso;
    -- Solicitud sin enlace en una clase que todavía no compartía sus boletines: queda lista para que lo pueda ver.
    insert into public.boletin_clases (clase_id, clave, creado_por) values (a.clase_id, public.boletin_clave_nueva(), auth.uid()) on conflict (clase_id) do nothing;
  elsif accion = 'quitar' then
    update public.boletin_accesos x set estado = 'quitado', resuelto_en = now(), resuelto_por = auth.uid() where x.id = acceso;
  else
    raise exception 'Acción no válida';
  end if;
end;
$$;

-- Clases con su boletín: las mías (maestro) o las de mi programa (administrador).
create or replace function public.boletin_mis_clases()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  adm boolean := public.es_admin();
begin
  return coalesce((select jsonb_agg(to_jsonb(q) order by q.programa desc, q.maestro, q.horario) from (
    select c.id, c.codigo, c.titulo, c.maestro_nombre as maestro, c.programa, c.estaca, c.horario, c.curso, c.inicio, c.fin,
      (select count(*) from public.clase_alumnos x where x.clase_id = c.id and x.retirado_en is null) as alumnos,
      b.clave is not null and b.activo as compartido,
      coalesce(p.personas, 0) as personas, coalesce(p.pendientes, 0) as pendientes,
      (select max(d.wise_en) from public.boletin_datos d where d.clase_id = c.id) as wise_en
    from public.clases c
    left join public.boletin_clases b on b.clase_id = c.id
    left join (select a.clase_id, count(*) filter (where a.estado = 'activo') as personas, count(*) filter (where a.estado = 'pendiente') as pendientes
      from public.boletin_accesos a group by a.clase_id) p on p.clase_id = c.id
    where c.id in (select t.clase_id from public.clase_accesos t where t.usuario_id = auth.uid() and (t.vence_en is null or t.vence_en > now()))
      or (adm and c.base = 'ica' and public.en_entorno(c.estaca, c.programa))
  ) q), '[]'::jsonb);
end;
$$;

-- Administrador: solicitudes sin enlace de su programa que todavía nadie atendió.
create or replace function public.boletin_solicitudes()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  ent uuid := public.entorno_actual();
begin
  if not public.es_admin() then
    raise exception 'Solo el administrador' using errcode = '42501';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object(
      'id', a.id, 'tipo', a.tipo, 'nombre', a.nombre, 'celular', a.celular, 'programa', a.programa, 'estaca', a.estaca, 'buscado', a.buscado,
      'creado_en', a.creado_en, 'via', a.via, 'alumno', s.nombre, 'clase_id', c.id, 'codigo', c.codigo, 'maestro', c.maestro_nombre, 'horario', c.horario) order by a.creado_en)
    from public.boletin_accesos a
    left join public.clase_alumnos s on s.id = a.alumno_id
    left join public.clases c on c.id = a.clase_id
    where a.estado = 'pendiente'
      and (case when c.id is null then a.entorno_id = ent else c.base = 'ica' and public.en_entorno(c.estaca, c.programa) end)), '[]'::jsonb);
end;
$$;

-- Cuántas personas esperan respuesta (para avisar en el inicio y en la clase).
create or replace function public.boletin_pendientes()
returns integer
language sql
stable
security definer
set search_path = ''
as $$
  select count(*)::integer from public.boletin_accesos a
  left join public.clases c on c.id = a.clase_id
  where a.estado = 'pendiente' and (
    exists (select 1 from public.clase_accesos t where t.clase_id = a.clase_id and t.usuario_id = auth.uid()
      and t.tipo in ('titular', 'dispositivo') and (t.vence_en is null or t.vence_en > now()))
    or (public.es_admin() and case when c.id is null then a.entorno_id = public.entorno_actual() else c.base = 'ica' and public.en_entorno(c.estaca, c.programa) end));
$$;

-- ---------- 6. Alumno, padre, madre o tutor ----------
-- Deja entrar a este celular (hasta 5 por persona: el que hace más tiempo no entra sale).
create or replace function public.boletin_abrir_sesion(p_acceso uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into public.boletin_sesiones (acceso_id, usuario_id) values (p_acceso, auth.uid()) on conflict do nothing;
  delete from public.boletin_sesiones s where s.acceso_id = p_acceso and s.usuario_id <> auth.uid() and s.usuario_id not in (
    select z.usuario_id from public.boletin_sesiones z where z.acceso_id = p_acceso and z.usuario_id <> auth.uid()
    order by coalesce(z.visto_en, z.creado_en) desc limit 4);
end;
$$;

-- Al abrir el enlace: de qué clase es y si esta persona ya entró. Sin nombres de alumnos, salvo los suyos.
create or replace function public.boletin_por_enlace(clave text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  b public.boletin_clases%rowtype;
begin
  select * into b from public.boletin_clases x where x.clave = clave;
  if not found then return jsonb_build_object('estado', 'no'); end if;
  if not b.activo then return jsonb_build_object('estado', 'apagado'); end if;
  return (select jsonb_build_object('estado', 'ok', 'aprobar', b.aprobar,
      'clase', jsonb_build_object('titulo', c.titulo, 'maestro', c.maestro_nombre, 'programa', c.programa, 'estaca', c.estaca, 'horario', c.horario, 'curso', c.curso),
      'mios', coalesce((select jsonb_agg(jsonb_build_object('acceso', a.id, 'estado', a.estado, 'tipo', a.tipo, 'alumno', s.nombre) order by s.nombre)
        from public.boletin_accesos a join public.boletin_sesiones z on z.acceso_id = a.id and z.usuario_id = auth.uid()
        join public.clase_alumnos s on s.id = a.alumno_id
        where a.clase_id = c.id and a.estado <> 'quitado'), '[]'::jsonb),
      -- Alumnos de esta clase que ya ve en otra (un periodo anterior, por ejemplo): entra sin volver a registrarse.
      'conocidos', coalesce((select jsonb_agg(distinct jsonb_build_object('id', s.id, 'nombre', s.nombre, 'tipo', a.tipo))
        from public.boletin_sesiones z join public.boletin_accesos a on a.id = z.acceso_id and a.estado = 'activo'
        join public.clase_alumnos v on v.id = a.alumno_id and v.persona_id is not null
        join public.clase_alumnos s on s.clase_id = c.id and s.persona_id = v.persona_id and s.retirado_en is null
        where z.usuario_id = auth.uid() and a.clase_id <> c.id), '[]'::jsonb))
    from public.clases c where c.id = b.clase_id);
end;
$$;

-- Busca a un alumno solo dentro de la clase del enlace (mínimo 3 letras, 6 resultados).
create or replace function public.boletin_buscar(clave text, texto text)
returns table (id uuid, nombre text)
language sql
stable
security definer
set search_path = ''
as $$
  select s.id, s.nombre
  from public.boletin_clases b
  join public.clase_alumnos s on s.clase_id = b.clase_id and s.retirado_en is null
  cross join lateral (select public.puntaje_nombre(public.norm_nombre(s.nombre), boletin_buscar.texto) as p) m
  where b.clave = boletin_buscar.clave and b.activo and auth.uid() is not null
    and length(regexp_replace(public.norm_nombre(boletin_buscar.texto), '[^a-z]', '', 'g')) >= 3 and m.p is not null
  order by m.p desc, s.nombre
  limit 6;
$$;

-- Registro con el enlace. Devuelve { estado }: activo (ya puede ver) · pendiente (falta el visto bueno) ·
-- ya_hay (otra persona ya entró como alumno, o ya hay dos tutores: entra con su PIN o pide permiso con pedir = true).
create or replace function public.boletin_registrar(clave text, alumno uuid, tipo text, nombre text default '', pin text default '', pedir boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  yo uuid := auth.uid();
  b public.boletin_clases%rowtype;
  s public.clase_alumnos%rowtype;
  previo public.boletin_accesos%rowtype;
  prog text;
  quien text := public.dir_txt(nombre, 80);
  hash text;
  granito text := public.boletin_clave_nueva();
  espera boolean;
  conocida boolean := false;
  hay integer;
  nuevo uuid;
begin
  if yo is null then raise exception 'Sesión no válida'; end if;
  select * into b from public.boletin_clases x where x.clave = clave and x.activo;
  if not found then return jsonb_build_object('estado', 'no'); end if;
  if tipo not in ('alumno', 'tutor') then raise exception 'Indica si eres el alumno o su padre, madre o tutor'; end if;
  -- Un registro a la vez por alumno: así no entran dos a la vez en el mismo lugar.
  select * into s from public.clase_alumnos x where x.id = alumno and x.clase_id = b.clase_id and x.retirado_en is null for update;
  if not found then raise exception 'Ese alumno ya no está en la clase'; end if;
  select c.programa into prog from public.clases c where c.id = b.clase_id;

  -- Ya entró con este celular.
  select a.* into previo from public.boletin_accesos a join public.boletin_sesiones z on z.acceso_id = a.id and z.usuario_id = yo
  where a.alumno_id = s.id and a.estado in ('activo', 'pendiente') order by a.estado, a.creado_en limit 1;
  if found then return jsonb_build_object('estado', previo.estado, 'acceso', previo.id); end if;

  -- Ya ve a este mismo alumno en otra clase: se usan su nombre y su PIN de entonces.
  if s.persona_id is not null then
    select a.* into previo from public.boletin_accesos a
    join public.boletin_sesiones z on z.acceso_id = a.id and z.usuario_id = yo
    join public.clase_alumnos v on v.id = a.alumno_id and v.persona_id = s.persona_id
    where a.estado = 'activo' and a.tipo = tipo and a.clase_id <> b.clase_id order by a.creado_en desc limit 1;
  end if;
  if previo.id is not null then
    quien := coalesce(nullif(quien, ''), previo.nombre);
    -- Un maestro o el administrador ya la aprobó para este mismo alumno: no se le pide esperar otra vez.
    conocida := previo.resuelto_por is not null;
    if coalesce(pin, '') !~ '^\d{4}$' then granito := previo.sal; hash := previo.pin; end if;
  end if;
  if hash is null then
    if coalesce(pin, '') !~ '^\d{4}$' then raise exception 'El PIN debe tener 4 números'; end if;
    hash := public.boletin_pin(granito, pin);
  end if;
  if tipo = 'alumno' then quien := s.nombre;
  elsif length(quien) < 5 or position(' ' in quien) = 0 then raise exception 'Escribe tu nombre y tu apellido'; end if;

  -- Límites para que nadie registre a toda la clase desde un mismo celular ni llene de solicitudes al maestro.
  if (select count(distinct a.alumno_id) from public.boletin_accesos a join public.boletin_sesiones z on z.acceso_id = a.id
      where z.usuario_id = yo and a.clase_id = b.clase_id) >= 5 then
    raise exception 'Este celular ya registró a varios alumnos de esta clase. Pide ayuda a tu maestro.';
  end if;
  if (select count(*) from public.boletin_accesos a where a.alumno_id = s.id and a.estado = 'pendiente') >= 4 then
    raise exception 'Ya hay varias solicitudes para este alumno. Pide a tu maestro que las revise.';
  end if;

  select count(*) into hay from public.boletin_accesos a where a.alumno_id = s.id and a.tipo = tipo and a.estado = 'activo';
  espera := (not conocida and (b.aprobar or (prog = 'I' and tipo = 'tutor')))
    -- A quien el maestro quitó, solo el maestro lo vuelve a dejar entrar.
    or exists (select 1 from public.boletin_accesos a join public.boletin_sesiones z on z.acceso_id = a.id and z.usuario_id = yo
      where a.clase_id = b.clase_id and a.estado = 'quitado');
  if hay >= (case when tipo = 'alumno' then 1 else 2 end) then
    if not coalesce(pedir, false) then return jsonb_build_object('estado', 'ya_hay', 'tipo', tipo); end if;
    espera := true;
  end if;

  insert into public.boletin_accesos (clase_id, alumno_id, tipo, nombre, sal, pin, estado, via, programa, entorno_id)
  values (b.clase_id, s.id, tipo, quien, granito, hash, case when espera then 'pendiente' else 'activo' end, 'enlace', prog, public.entorno_de_clase(b.clase_id))
  returning id into nuevo;
  perform public.boletin_abrir_sesion(nuevo);
  return jsonb_build_object('estado', case when espera then 'pendiente' else 'activo' end, 'acceso', nuevo);
end;
$$;

-- Volver a entrar (otro celular): el enlace, el alumno y su PIN. No lanza error cuando el PIN está mal, para que
-- el intento quede contado.
create or replace function public.boletin_entrar(clave text, alumno uuid, pin text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  b public.boletin_clases%rowtype;
  a public.boletin_accesos%rowtype;
  fallos integer;
begin
  if auth.uid() is null then raise exception 'Sesión no válida'; end if;
  select * into b from public.boletin_clases x where x.clave = clave and x.activo;
  if not found then return jsonb_build_object('estado', 'no'); end if;
  perform 1 from public.clase_alumnos x where x.id = alumno and x.clase_id = b.clase_id and x.retirado_en is null for update;
  if not found then return jsonb_build_object('estado', 'no'); end if;
  select count(*) into fallos from public.boletin_fallos f where f.alumno_id = alumno and f.creado_en > now() - interval '24 hours';
  if fallos >= 8 then return jsonb_build_object('estado', 'bloqueado'); end if;
  select * into a from public.boletin_accesos x
  where x.alumno_id = alumno and x.estado in ('activo', 'pendiente') and x.pin <> '' and x.pin = public.boletin_pin(x.sal, pin)
  order by x.estado, x.creado_en limit 1;
  if not found then
    delete from public.boletin_fallos f where f.creado_en < now() - interval '30 days';
    insert into public.boletin_fallos (alumno_id) values (alumno);
    return jsonb_build_object('estado', 'mal', 'quedan', 7 - fallos);
  end if;
  perform public.boletin_abrir_sesion(a.id);
  return jsonb_build_object('estado', a.estado, 'acceso', a.id);
end;
$$;

-- Sin enlace: deja la solicitud. Si el nombre coincide con un solo alumno de esa estaca, le llega a su maestro; si
-- no, al administrador. La respuesta es la misma en los dos casos.
create or replace function public.boletin_solicitar(programa text, estaca text, alumno text, tipo text, nombre text, celular text, pin text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  yo uuid := auth.uid();
  quien text := public.dir_txt(nombre, 80);
  busca text := public.dir_txt(alumno, 100);
  cel text := public.dir_cel(celular);
  granito text := public.boletin_clave_nueva();
  ent uuid;
  m record;
  m_clase uuid;
  m_alumno uuid;
  m_persona text;
  nuevo uuid;
begin
  if yo is null then raise exception 'Sesión no válida'; end if;
  if programa not in ('S', 'I') then raise exception 'Elige Seminarios o Institutos'; end if;
  if tipo not in ('alumno', 'tutor') then raise exception 'Indica si eres el alumno o su padre, madre o tutor'; end if;
  if length(busca) < 6 or position(' ' in busca) = 0 then raise exception 'Escribe el nombre y los apellidos del alumno'; end if;
  if tipo = 'alumno' then quien := busca;
  elsif length(quien) < 5 or position(' ' in quien) = 0 then raise exception 'Escribe tu nombre y tu apellido'; end if;
  if cel = '' then raise exception 'Escribe un celular válido'; end if;
  if coalesce(pin, '') !~ '^\d{4}$' then raise exception 'El PIN debe tener 4 números'; end if;
  select x.entorno_id into ent from public.entorno_estacas x join public.entornos e on e.id = x.entorno_id and e.estado = 'activo'
  where x.nucleo = public.nucleo_estaca(estaca) and x.programa = programa order by e.creado_en, e.id limit 1;
  if ent is null then raise exception 'Elige tu estaca de la lista'; end if;
  if (select count(*) from public.boletin_accesos a join public.boletin_sesiones z on z.acceso_id = a.id
      where z.usuario_id = yo and a.via = 'solicitud' and a.creado_en > now() - interval '24 hours') >= 4 then
    raise exception 'Ya enviaste varias solicitudes hoy. Espera la respuesta o pide el enlace a tu maestro.';
  end if;
  -- El mejor resultado, si no empata con otra persona (la misma en dos clases cuenta como una: vale la más reciente).
  for m in
    select q.*, dense_rank() over (order by q.p desc) as puesto from (
      select s.id, s.clase_id, coalesce(s.persona_id::text, public.norm_nombre(s.nombre)) as persona, c.inicio,
        public.puntaje_nombre(public.norm_nombre(s.nombre), busca, false) as p
      from public.clases c join public.clase_alumnos s on s.clase_id = c.id and s.retirado_en is null
      where c.programa = programa and c.base = 'ica' and public.nucleo_estaca(c.estaca) = public.nucleo_estaca(estaca)
        and (c.fin is null or c.fin > public.hoy_lima() - 120)
    ) q where q.p is not null order by q.p desc, q.inicio desc nulls last, q.id
  loop
    exit when m.puesto > 1;
    if m_persona is null then m_alumno := m.id; m_clase := m.clase_id; m_persona := m.persona;
    elsif m.persona <> m_persona then m_alumno := null; m_clase := null; exit; end if;
  end loop;
  -- Las solicitudes viejas que nadie pudo atender no se guardan para siempre.
  delete from public.boletin_accesos a where a.via = 'solicitud' and a.clase_id is null and a.creado_en < now() - interval '180 days';
  insert into public.boletin_accesos (clase_id, alumno_id, tipo, nombre, celular, sal, pin, estado, via, programa, estaca, buscado, entorno_id)
  values (m_clase, m_alumno, tipo, quien, cel, granito, public.boletin_pin(granito, pin), 'pendiente', 'solicitud', programa, public.dir_txt(estaca, 80), busca, ent)
  returning id into nuevo;
  perform public.boletin_abrir_sesion(nuevo);
  return jsonb_build_object('estado', 'enviada');
end;
$$;

-- Los boletines de esta persona en este celular. De una solicitud sin aprobar solo se devuelve lo que ella escribió.
create or replace function public.mis_boletines()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(case
      when a.estado = 'activo' and s.id is not null then jsonb_build_object('acceso', a.id, 'estado', case when b.activo is false then 'apagado' when s.retirado_en is not null then 'fuera' else 'activo' end,
        'tipo', a.tipo, 'nombre', a.nombre, 'alumno', s.nombre, 'clase', c.titulo, 'maestro', c.maestro_nombre, 'programa', c.programa, 'curso', c.curso, 'horario', c.horario, 'inicio', c.inicio, 'fin', c.fin)
      else jsonb_build_object('acceso', a.id, 'estado', a.estado, 'tipo', a.tipo, 'nombre', a.nombre,
        'alumno', case when a.via = 'enlace' then s.nombre else a.buscado end, 'programa', a.programa, 'creado_en', a.creado_en) end
    order by (a.estado = 'activo') desc, c.inicio desc nulls last, a.creado_en desc), '[]'::jsonb)
  from public.boletin_sesiones z
  join public.boletin_accesos a on a.id = z.acceso_id
  left join public.clase_alumnos s on s.id = a.alumno_id
  left join public.clases c on c.id = a.clase_id
  left join public.boletin_clases b on b.clase_id = a.clase_id
  where z.usuario_id = auth.uid() and (a.estado <> 'quitado' or a.resuelto_en > now() - interval '30 days');
$$;

-- El boletín de un alumno para quien tiene permiso: lo suyo y el calendario de su clase, nada de sus compañeros.
create or replace function public.boletin_ver(acceso uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  a public.boletin_accesos%rowtype;
  s public.clase_alumnos%rowtype;
  c public.clases%rowtype;
  b public.boletin_clases%rowtype;
  w record;
begin
  update public.boletin_sesiones z set visto_en = now(), veces = z.veces + 1 where z.acceso_id = acceso and z.usuario_id = auth.uid();
  if not found then return jsonb_build_object('estado', 'no'); end if;
  select * into a from public.boletin_accesos x where x.id = acceso;
  if a.estado <> 'activo' then return jsonb_build_object('estado', a.estado); end if;
  select * into s from public.clase_alumnos x where x.id = a.alumno_id;
  select * into c from public.clases x where x.id = a.clase_id;
  if s.retirado_en is not null then return jsonb_build_object('estado', 'fuera', 'maestro', c.maestro_nombre); end if;
  select * into b from public.boletin_clases x where x.clase_id = c.id;
  if b.clase_id is null or not b.activo then return jsonb_build_object('estado', 'apagado', 'maestro', c.maestro_nombre); end if;
  select x.archivo_en, x.actualizado_en,
    (select jsonb_agg(distinct f.key) from jsonb_array_elements(x.alumnos) e, jsonb_each_text(case when jsonb_typeof(e -> 'm') = 'object' then e -> 'm' else '{}'::jsonb end) f where f.value in ('P', 'T', 'M')) as fechas
    into w from public.wise_clases x where x.clase_id = c.id limit 1;
  return jsonb_build_object(
    'estado', 'activo',
    'acceso', jsonb_build_object('id', a.id, 'tipo', a.tipo, 'nombre', a.nombre),
    'alumno', jsonb_build_object('nombre', s.nombre, 'estaca', s.estaca, 'barrio', s.barrio),
    'clase', jsonb_build_object('titulo', c.titulo, 'maestro_nombre', c.maestro_nombre, 'programa', c.programa, 'estaca', c.estaca, 'barrio', c.barrio,
      'horario', c.horario, 'curso', c.curso, 'dias', c.dias, 'inicio', c.inicio, 'fin', c.fin, 'fechas_extra', c.fechas_extra, 'fechas_omitidas', c.fechas_omitidas),
    'marcas', coalesce((select jsonb_object_agg(m.fecha, m.estado) from public.asistencia m where m.alumno_id = s.id and m.clase_id = c.id), '{}'::jsonb),
    'fechas', coalesce((select jsonb_agg(distinct m.fecha) from public.asistencia m where m.clase_id = c.id), '[]'::jsonb),
    'roll', public.boletin_roll(c.id, s.id), 'roll_fechas', coalesce(w.fechas, '[]'::jsonb), 'roll_en', coalesce(w.archivo_en, w.actualizado_en),
    'datos', coalesce((select jsonb_object_agg(d.periodo, d.datos || case when d.wise_en is null then '{}'::jsonb else jsonb_build_object('w', d.wise_en) end) from public.boletin_datos d where d.alumno_id = s.id), '{}'::jsonb),
    'opciones', b.opciones,
    'programa', public.boletin_programa(c.id),
    'entorno', case when c.base = 'propia' then null else public.entorno_de_clase(c.id) end,
    'otros', coalesce((select jsonb_agg(jsonb_build_object('tipo', x.tipo, 'nombre', x.nombre) order by x.creado_en) from public.boletin_accesos x
      where x.alumno_id = s.id and x.estado = 'activo' and x.id <> a.id), '[]'::jsonb),
    'ultimo_cambio', (select max(m.actualizado_en) from public.asistencia m where m.clase_id = c.id)
  );
end;
$$;

-- Quitar un boletín de este celular (se puede volver a entrar con el enlace y el PIN).
create or replace function public.boletin_dejar(acceso uuid)
returns void
language sql
security definer
set search_path = ''
as $$
  delete from public.boletin_sesiones z where z.acceso_id = boletin_dejar.acceso and z.usuario_id = auth.uid();
$$;

-- ---------- 7. Permisos ----------
revoke execute on function public.boletin_clave_nueva() from public, anon, authenticated;
revoke execute on function public.boletin_pin(text, text) from public, anon, authenticated;
revoke execute on function public.boletin_periodo(text) from public, anon, authenticated;
revoke execute on function public.boletin_limpio(jsonb) from public, anon, authenticated;
revoke execute on function public.boletin_opciones(jsonb) from public, anon, authenticated;
revoke execute on function public.boletin_palabras(text) from public, anon, authenticated;
revoke execute on function public.boletin_comunes(text[], text[]) from public, anon, authenticated;
revoke execute on function public.boletin_roll(uuid, uuid) from public, anon, authenticated;
revoke execute on function public.boletin_programa(uuid) from public, anon, authenticated;
revoke execute on function public.boletin_abrir_sesion(uuid) from public, anon, authenticated;

revoke execute on function public.boletin_de_clase(uuid) from public, anon;
revoke execute on function public.boletin_guardar_datos(uuid, text, jsonb, boolean) from public, anon;
revoke execute on function public.boletin_guardar_opciones(uuid, jsonb) from public, anon;
revoke execute on function public.boletin_cargar_programados(jsonb) from public, anon;
revoke execute on function public.programa_datos() from public, anon;
revoke execute on function public.guardar_programa_datos(jsonb) from public, anon;
revoke execute on function public.boletin_enlace(uuid, text) from public, anon;
revoke execute on function public.boletin_accesos_clase(uuid) from public, anon;
revoke execute on function public.boletin_resolver(uuid, text) from public, anon;
revoke execute on function public.boletin_mis_clases() from public, anon;
revoke execute on function public.boletin_solicitudes() from public, anon;
revoke execute on function public.boletin_pendientes() from public, anon;
revoke execute on function public.boletin_por_enlace(text) from public, anon;
revoke execute on function public.boletin_buscar(text, text) from public, anon;
revoke execute on function public.boletin_registrar(text, uuid, text, text, text, boolean) from public, anon;
revoke execute on function public.boletin_entrar(text, uuid, text) from public, anon;
revoke execute on function public.boletin_solicitar(text, text, text, text, text, text, text) from public, anon;
revoke execute on function public.mis_boletines() from public, anon;
revoke execute on function public.boletin_ver(uuid) from public, anon;
revoke execute on function public.boletin_dejar(uuid) from public, anon;

grant execute on function public.boletin_de_clase(uuid) to authenticated;
grant execute on function public.boletin_guardar_datos(uuid, text, jsonb, boolean) to authenticated;
grant execute on function public.boletin_guardar_opciones(uuid, jsonb) to authenticated;
grant execute on function public.boletin_cargar_programados(jsonb) to authenticated;
grant execute on function public.programa_datos() to authenticated;
grant execute on function public.guardar_programa_datos(jsonb) to authenticated;
grant execute on function public.boletin_enlace(uuid, text) to authenticated;
grant execute on function public.boletin_accesos_clase(uuid) to authenticated;
grant execute on function public.boletin_resolver(uuid, text) to authenticated;
grant execute on function public.boletin_mis_clases() to authenticated;
grant execute on function public.boletin_solicitudes() to authenticated;
grant execute on function public.boletin_pendientes() to authenticated;
grant execute on function public.boletin_por_enlace(text) to authenticated;
grant execute on function public.boletin_buscar(text, text) to authenticated;
grant execute on function public.boletin_registrar(text, uuid, text, text, text, boolean) to authenticated;
grant execute on function public.boletin_entrar(text, uuid, text) to authenticated;
grant execute on function public.boletin_solicitar(text, text, text, text, text, text, text) to authenticated;
grant execute on function public.mis_boletines() to authenticated;
grant execute on function public.boletin_ver(uuid) to authenticated;
grant execute on function public.boletin_dejar(uuid) to authenticated;

notify pgrst, 'reload schema';

commit;
