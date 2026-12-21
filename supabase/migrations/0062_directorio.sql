-- Directorio de maestros y de líderes (Informes → Directorio).
-- Requiere 0036, 0038 y 0059 aplicadas antes.
--
-- * Directorio de maestros: uno por programa, estaca y maestro (las palabras de su nombre, en cualquier orden).
--   La app del administrador lo llena sola con las clases de la app, el Class Roll de Wise y Programados: en qué
--   año y periodo dictó y qué curso. El celular y el barrio se completan solos cuando se conocen y se pueden
--   escribir a mano. Lo escrito a mano (manual.<campo>) nunca lo cambia el llenado automático.
-- * Directorio de líderes: uno por estaca o distrito (barrio '') y uno por barrio o rama. No es de un entorno:
--   lo comparten los programas que tienen esa estaca. Por unidad: el líder, 1er y 2do consejero y secretario
--   (nombre, celular y correo). Lo cambian el administrador que ve la estaca y el líder aprobado (0059): el
--   presidente de estaca, su estaca y sus barrios; el obispo o presidente de rama, solo su barrio o rama.
-- * El líder aprobado ve el directorio de su estaca (el obispo: su barrio y la presidencia de estaca) y los
--   maestros de su estaca (el obispo: los que tienen su barrio).
--
-- Se aplica una sola vez, completa (va dentro de una transacción: si algo falla, no cambia nada).

begin;

-- ---------- 1. Ayudas ----------
-- Texto sin espacios de más y con un largo máximo.
create or replace function public.dir_txt(t text, n integer)
returns text
language sql
immutable
set search_path = ''
as $$
  select left(btrim(regexp_replace(coalesce(t, ''), '\s+', ' ', 'g')), n);
$$;

-- Periodos de un maestro: { "AAAA-N": ["Curso", …] } (N = 1 a 6), sin cursos vacíos ni repetidos.
create or replace function public.dir_periodos(p jsonb)
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select coalesce(jsonb_object_agg(e.k, (
           select coalesce(jsonb_agg(distinct public.dir_txt(x, 120)) filter (where public.dir_txt(x, 120) <> ''), '[]'::jsonb)
           from jsonb_array_elements_text(case when jsonb_typeof(e.v) = 'array' then e.v else '[]'::jsonb end) x)), '{}'::jsonb)
  from jsonb_each(case when jsonb_typeof(p) = 'object' then p else '{}'::jsonb end) e(k, v)
  where e.k ~ '^\d{4}-[1-6]$';
$$;

-- Lo escrito a mano: solo nombre, celular, barrio y los cursos de un periodo ("p:AAAA-N").
create or replace function public.dir_manual(m jsonb)
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select coalesce(jsonb_object_agg(e.k, true), '{}'::jsonb)
  from jsonb_each(case when jsonb_typeof(m) = 'object' then m else '{}'::jsonb end) e(k, v)
  where (e.k in ('nombre', 'celular', 'barrio') or e.k ~ '^p:\d{4}-[1-6]$') and e.v = 'true'::jsonb;
$$;

-- Personas de una unidad: { lider:{ n, c, e }, c1:{…}, c2:{…}, sec:{…} } (nombre, celular y correo).
create or replace function public.dir_lider_datos(d jsonb)
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select coalesce(jsonb_object_agg(r, jsonb_build_object(
           'n', public.dir_txt(d -> r ->> 'n', 120),
           'c', public.dir_txt(d -> r ->> 'c', 30),
           'e', lower(public.dir_txt(d -> r ->> 'e', 120)))), '{}'::jsonb)
  from unnest(array['lider', 'c1', 'c2', 'sec']) r
  where jsonb_typeof(d -> r) = 'object'
    and (public.dir_txt(d -> r ->> 'n', 120) <> '' or public.dir_txt(d -> r ->> 'c', 30) <> '' or public.dir_txt(d -> r ->> 'e', 120) <> '');
$$;

-- ---------- 2. Directorio de maestros ----------
create table if not exists public.directorio_maestros (
  id uuid primary key default gen_random_uuid(),
  programa text not null check (programa in ('S', 'I')),
  estaca text not null,
  nucleo text not null,                          -- nucleo_estaca(estaca)
  clave text not null,                           -- palabras del nombre, ordenadas
  nombre text not null,
  celular text not null default '',
  barrio text not null default '',
  periodos jsonb not null default '{}'::jsonb,   -- { "2026-1": ["Curso", …], … }
  manual jsonb not null default '{}'::jsonb,     -- lo escrito a mano: { "celular": true, "p:2026-1": true, … }
  oculto boolean not null default false,         -- quitado del directorio: el llenado automático no lo vuelve a poner
  creado_en timestamptz not null default now(),
  actualizado_en timestamptz not null default now(),
  unique (programa, nucleo, clave)
);
alter table public.directorio_maestros enable row level security;
revoke all on public.directorio_maestros from public, anon, authenticated;

create or replace function public.dir_maestro_json(d public.directorio_maestros, con_control boolean)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select jsonb_build_object('id', d.id, 'programa', d.programa, 'estaca', d.estaca, 'clave', d.clave, 'nombre', d.nombre,
           'celular', d.celular, 'barrio', d.barrio, 'periodos', d.periodos)
         || case when con_control then jsonb_build_object('manual', d.manual, 'oculto', d.oculto, 'actualizado_en', d.actualizado_en)
                 else '{}'::jsonb end;
$$;

-- Administrador: el directorio de los maestros de su entorno (también los quitados, para poder volver a ponerlos).
create or replace function public.directorio_maestros_admin()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.es_admin() then raise exception 'Solo el administrador' using errcode = '42501'; end if;
  return coalesce((
    select jsonb_agg(public.dir_maestro_json(d, true) order by d.programa, d.nucleo, d.nombre)
    from public.directorio_maestros d
    where public.en_entorno(d.estaca, d.programa)
  ), '[]'::jsonb);
end;
$$;

-- Administrador: las clases de la app de su entorno, con el celular del maestro (el de la clase o el último
-- guardado para el mismo nombre en otra de sus clases). Sirve para llenar el directorio.
create or replace function public.directorio_maestros_clases()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.es_admin() then raise exception 'Solo el administrador' using errcode = '42501'; end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'programa', c.programa, 'estaca', c.estaca, 'barrio', c.barrio, 'maestro', c.maestro_nombre,
      'curso', c.curso, 'titulo', c.titulo, 'inicio', c.inicio, 'fin', c.fin,
      'celular', coalesce(nullif(c.maestro_celular, ''), (
        select nullif(x.maestro_celular, '') from public.clases x
        where coalesce(x.maestro_celular, '') <> ''
          and lower(btrim(x.maestro_nombre)) = lower(btrim(c.maestro_nombre))
        order by x.maestro_celular_en desc nulls last
        limit 1), '')))
    from public.clases c
    where c.base = 'ica' and public.en_entorno(c.estaca, c.programa) and btrim(coalesce(c.maestro_nombre, '')) <> ''
  ), '[]'::jsonb);
end;
$$;

-- Administrador: guarda maestros del directorio.
--   modo 'sync'   (llenado automático): agrega a los nuevos; en los que ya están pone el celular y el barrio que
--                  no se escribieron a mano y los cursos de cada periodo enviado (salvo los escritos a mano).
--                  Nunca cambia el nombre, lo escrito a mano ni a los quitados.
--   modo 'editar' (el administrador lo cambió): guarda la fila tal cual (con "id" la cambia; sin "id" la crea).
-- filas = [{ id?, programa, estaca, clave, nombre, celular, barrio, periodos, manual?, oculto? }]
create or replace function public.directorio_maestros_guardar(filas jsonb, modo text default 'sync')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  f jsonb;
  p text;
  k text;
  n text;
  cl text;
  nom text;
  v_id uuid;
  r public.directorio_maestros;
  salida jsonb := '[]'::jsonb;
  c integer := 0;
begin
  if not public.es_admin() then raise exception 'Solo el administrador' using errcode = '42501'; end if;
  if coalesce(modo, '') not in ('sync', 'editar') then raise exception 'Modo no válido'; end if;
  if jsonb_typeof(filas) is distinct from 'array' or jsonb_array_length(filas) > 3000 or octet_length(filas::text) > 4000000 then
    raise exception 'Datos no válidos';
  end if;
  for f in select * from jsonb_array_elements(filas) loop
    p := coalesce(f ->> 'programa', '');
    k := public.dir_txt(f ->> 'estaca', 80);
    n := public.nucleo_estaca(k);
    cl := public.dir_txt(f ->> 'clave', 160);
    nom := public.dir_txt(f ->> 'nombre', 120);
    if p not in ('S', 'I') or n = '' or cl = '' or nom = '' then continue; end if;
    if not public.admin_ve(k, p) then continue; end if;
    if modo = 'sync' then
      insert into public.directorio_maestros as d (programa, estaca, nucleo, clave, nombre, celular, barrio, periodos)
      values (p, k, n, cl, nom, public.dir_txt(f ->> 'celular', 30), public.dir_txt(f ->> 'barrio', 80), public.dir_periodos(f -> 'periodos'))
      on conflict (programa, nucleo, clave) do update set
        celular = case when d.manual ? 'celular' or excluded.celular = '' then d.celular else excluded.celular end,
        barrio = case when d.manual ? 'barrio' or excluded.barrio = '' then d.barrio else excluded.barrio end,
        periodos = d.periodos || coalesce((
          select jsonb_object_agg(e.k, e.v) from jsonb_each(excluded.periodos) e(k, v)
          -- Sin curso conocido solo se agrega el periodo (no borra los cursos que ya tenía).
          where not (d.manual ? ('p:' || e.k)) and (jsonb_array_length(e.v) > 0 or not (d.periodos ? e.k))), '{}'::jsonb),
        actualizado_en = now();
      c := c + 1;
    else
      v_id := case when coalesce(f ->> 'id', '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then (f ->> 'id')::uuid end;
      if v_id is not null then
        select * into r from public.directorio_maestros d where d.id = v_id;
        if r.id is null or not public.admin_ve(r.estaca, r.programa) then continue; end if;
        update public.directorio_maestros d set
          programa = p, estaca = k, nucleo = n, clave = cl, nombre = nom,
          celular = public.dir_txt(f ->> 'celular', 30), barrio = public.dir_txt(f ->> 'barrio', 80),
          periodos = public.dir_periodos(f -> 'periodos'), manual = public.dir_manual(f -> 'manual'),
          oculto = coalesce(f -> 'oculto' = 'true'::jsonb, false), actualizado_en = now()
        where d.id = v_id
        returning * into r;
      else
        insert into public.directorio_maestros as d (programa, estaca, nucleo, clave, nombre, celular, barrio, periodos, manual, oculto)
        values (p, k, n, cl, nom, public.dir_txt(f ->> 'celular', 30), public.dir_txt(f ->> 'barrio', 80),
                public.dir_periodos(f -> 'periodos'), public.dir_manual(f -> 'manual'), coalesce(f -> 'oculto' = 'true'::jsonb, false))
        on conflict (programa, nucleo, clave) do update set
          nombre = excluded.nombre, celular = excluded.celular, barrio = excluded.barrio,
          periodos = d.periodos || excluded.periodos, manual = d.manual || excluded.manual, oculto = excluded.oculto, actualizado_en = now()
        returning * into r;
      end if;
      salida := salida || jsonb_build_array(public.dir_maestro_json(r, true));
      c := c + 1;
    end if;
  end loop;
  return jsonb_build_object('n', c, 'filas', salida);
end;
$$;

-- ---------- 3. Directorio de líderes ----------
create table if not exists public.directorio_lideres (
  nucleo text not null,                          -- nucleo_estaca(estaca)
  nbarrio text not null default '',              -- nucleo_barrio(barrio); '' = la estaca o distrito
  estaca text not null,
  barrio text not null default '',
  cargo text not null default 'obispo' check (cargo in ('estaca', 'distrito', 'obispo', 'rama')),
  datos jsonb not null default '{}'::jsonb,       -- { lider:{ n, c, e }, c1:{…}, c2:{…}, sec:{…} }
  actualizado_en timestamptz not null default now(),
  actualizado_por text not null default '',
  primary key (nucleo, nbarrio)
);
alter table public.directorio_lideres enable row level security;
revoke all on public.directorio_lideres from public, anon, authenticated;

-- ¿Puede cambiar la unidad? El administrador que ve la estaca; el presidente de estaca aprobado, su estaca y sus
-- barrios; el obispo o presidente de rama aprobado, solo su barrio o rama.
create or replace function public.puede_directorio_lider(p_estaca text, p_barrio text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select public.admin_ve(p_estaca, '')
    or exists (
      select 1 from public.lideres l
      where l.usuario_id = auth.uid() and l.estado = 'aprobado'
        and public.nucleo_estaca(l.estaca) = public.nucleo_estaca(p_estaca)
        and (l.cargo = 'estaca'
             or (coalesce(p_barrio, '') <> '' and public.nucleo_barrio(l.barrio) = public.nucleo_barrio(p_barrio))));
$$;

create or replace function public.dir_lider_json(d public.directorio_lideres)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object('estaca', d.estaca, 'barrio', d.barrio, 'cargo', d.cargo, 'datos', d.datos,
    'actualizado_en', d.actualizado_en, 'actualizado_por', d.actualizado_por,
    'puede', public.puede_directorio_lider(d.estaca, d.barrio));
$$;

-- Administrador: las unidades de las estacas de su entorno (la estaca primero y después sus barrios).
create or replace function public.directorio_lideres_admin()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.es_admin() then raise exception 'Solo el administrador' using errcode = '42501'; end if;
  return coalesce((
    select jsonb_agg(public.dir_lider_json(d) order by d.nucleo, d.nbarrio <> '', d.barrio)
    from public.directorio_lideres d
    where public.en_entorno(d.estaca, '')
  ), '[]'::jsonb);
end;
$$;

-- Líder aprobado: el directorio de su estaca (el obispo o presidente de rama: su barrio y la estaca) y los
-- maestros de su estaca (el obispo: los que tienen su barrio), sin los quitados.
create or replace function public.directorio_mio()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  l public.lideres;
  n text;
  nb text;
begin
  select * into l from public.lideres x where x.usuario_id = auth.uid() and x.estado = 'aprobado';
  if l.usuario_id is null then raise exception 'Solo para líderes aprobados' using errcode = '42501'; end if;
  n := public.nucleo_estaca(l.estaca);
  nb := public.nucleo_barrio(l.barrio);
  return jsonb_build_object(
    'cargo', l.cargo, 'estaca', l.estaca, 'barrio', l.barrio,
    'yo', jsonb_build_object('n', btrim(l.nombres || ' ' || l.apellidos), 'c', l.celular),
    'lideres', coalesce((
      select jsonb_agg(public.dir_lider_json(d) order by d.nbarrio <> '', d.barrio)
      from public.directorio_lideres d
      where d.nucleo = n and (l.cargo = 'estaca' or d.nbarrio = '' or d.nbarrio = nb)), '[]'::jsonb),
    'maestros', coalesce((
      select jsonb_agg(public.dir_maestro_json(m, false) order by m.programa, m.nombre)
      from public.directorio_maestros m
      where m.nucleo = n and not m.oculto
        and (l.cargo = 'estaca' or (nb <> '' and public.nucleo_barrio(m.barrio) = nb))), '[]'::jsonb));
end;
$$;

-- Guarda unidades (el administrador o el líder que puede cambiarlas).
-- filas = [{ estaca, barrio ('' = la estaca), cargo, datos:{ lider, c1, c2, sec }, borrar? }]
-- "borrar" quita la unidad del directorio (solo el administrador).
create or replace function public.directorio_lideres_guardar(filas jsonb)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  f jsonb;
  k text;
  b text;
  n text;
  nb text;
  cg text;
  quien text;
  c integer := 0;
begin
  if auth.uid() is null then raise exception 'Sin sesión'; end if;
  if jsonb_typeof(filas) is distinct from 'array' or jsonb_array_length(filas) > 500 or octet_length(filas::text) > 1000000 then
    raise exception 'Datos no válidos';
  end if;
  select coalesce(nullif(btrim(p.nombre), ''), case when p.rol = 'admin' then 'Administrador' else '' end) into quien
  from public.perfiles p where p.id = auth.uid();
  for f in select * from jsonb_array_elements(filas) loop
    k := public.dir_txt(f ->> 'estaca', 80);
    b := public.dir_txt(f ->> 'barrio', 80);
    n := public.nucleo_estaca(k);
    nb := case when b = '' then '' else public.nucleo_barrio(b) end;
    if n = '' or (b <> '' and nb = '') then continue; end if;
    if not public.puede_directorio_lider(k, b) then
      raise exception 'No puedes cambiar el directorio de %', coalesce(nullif(b, ''), k) using errcode = '42501';
    end if;
    if coalesce(f -> 'borrar' = 'true'::jsonb, false) then
      if not public.admin_ve(k, '') then raise exception 'Solo el administrador puede quitar una unidad' using errcode = '42501'; end if;
      delete from public.directorio_lideres d where d.nucleo = n and d.nbarrio = nb;
      c := c + 1;
      continue;
    end if;
    cg := coalesce(f ->> 'cargo', '');
    if b = '' and cg not in ('estaca', 'distrito') then cg := 'estaca'; end if;
    if b <> '' and cg not in ('obispo', 'rama') then cg := 'obispo'; end if;
    insert into public.directorio_lideres as d (nucleo, nbarrio, estaca, barrio, cargo, datos, actualizado_en, actualizado_por)
    values (n, nb, k, b, cg, public.dir_lider_datos(f -> 'datos'), now(), coalesce(quien, ''))
    on conflict (nucleo, nbarrio) do update set
      estaca = excluded.estaca, barrio = excluded.barrio, cargo = excluded.cargo, datos = excluded.datos,
      actualizado_en = now(), actualizado_por = excluded.actualizado_por;
    c := c + 1;
  end loop;
  return c;
end;
$$;

-- ---------- 4. Permisos de ejecución ----------
revoke execute on function public.dir_txt(text, integer) from public, anon, authenticated;
revoke execute on function public.dir_periodos(jsonb) from public, anon, authenticated;
revoke execute on function public.dir_manual(jsonb) from public, anon, authenticated;
revoke execute on function public.dir_lider_datos(jsonb) from public, anon, authenticated;
revoke execute on function public.dir_maestro_json(public.directorio_maestros, boolean) from public, anon, authenticated;
revoke execute on function public.dir_lider_json(public.directorio_lideres) from public, anon, authenticated;
revoke execute on function public.puede_directorio_lider(text, text) from public, anon, authenticated;
revoke execute on function public.directorio_maestros_admin() from public, anon;
grant execute on function public.directorio_maestros_admin() to authenticated;
revoke execute on function public.directorio_maestros_clases() from public, anon;
grant execute on function public.directorio_maestros_clases() to authenticated;
revoke execute on function public.directorio_maestros_guardar(jsonb, text) from public, anon;
grant execute on function public.directorio_maestros_guardar(jsonb, text) to authenticated;
revoke execute on function public.directorio_lideres_admin() from public, anon;
grant execute on function public.directorio_lideres_admin() to authenticated;
revoke execute on function public.directorio_mio() from public, anon;
grant execute on function public.directorio_mio() to authenticated;
revoke execute on function public.directorio_lideres_guardar(jsonb) from public, anon;
grant execute on function public.directorio_lideres_guardar(jsonb) to authenticated;

commit;

notify pgrst, 'reload schema';
