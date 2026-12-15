-- Informe «Graduados» (Informes → Graduados): candidatos a graduación de Seminarios e Institutos por año y estaca.
-- Requiere 0036 y 0038 aplicadas antes (entornos, entorno_actual, es_admin, nucleo_estaca).
--
-- * Una fila por alumno y año de graduación. Seminarios guarda el avance curso por curso (Libro de Mormón,
--   Nuevo Testamento, Antiguo Testamento y Doctrina y Convenios, dos periodos cada uno) en "cursos";
--   Institutos, el estado (graduado o candidato).
-- * Todo pasa por funciones: las tablas no se leen directo (RLS sin políticas).
-- * Cada estaca tiene un enlace fijo de solo lectura (y uno de todo el programa, estaca '*') para compartir la
--   lista con sus líderes. Lleva una clave al azar; el administrador puede cambiarla y la anterior deja de servir.
--   El enlace no entrega las notas internas del administrador.

begin;

create table if not exists public.graduados (
  id uuid primary key default gen_random_uuid(),
  entorno_id uuid not null references public.entornos (id) on delete cascade,
  anio smallint not null check (anio between 2000 and 2100),       -- año de graduación (la lista)
  programa text not null check (programa in ('S', 'I')),
  estaca text not null,
  nucleo text not null,                                             -- nucleo_estaca(estaca)
  barrio text not null default '',
  apellidos text not null default '',
  nombres text not null default '',
  promocion text not null default '',                               -- Seminarios: "2025" (rezagado), "2027", "18+"…
  wise boolean not null default true,
  cursos jsonb not null default '{}'::jsonb,                        -- { "LM": [celda, celda], "NT": […], "AT": […], "DYC": […] }
  estado text not null default '',                                  -- Institutos: "graduado" o "" (candidato)
  nota text not null default '',                                    -- solo la ve el administrador
  orden integer not null default 0,
  creado_en timestamptz not null default now(),
  actualizado_en timestamptz not null default now()
);
create index if not exists graduados_lista on public.graduados (entorno_id, anio, programa, nucleo);

create table if not exists public.graduados_enlaces (
  entorno_id uuid not null references public.entornos (id) on delete cascade,
  estaca text not null,                                             -- '*' = todas las estacas del programa
  clave text not null unique,
  creado_en timestamptz not null default now(),
  primary key (entorno_id, estaca)
);

alter table public.graduados enable row level security;
alter table public.graduados_enlaces enable row level security;
revoke all on public.graduados, public.graduados_enlaces from public, anon, authenticated;

-- Una fila de graduados como JSON (con o sin la nota del administrador).
create or replace function public.graduados_json(g public.graduados, con_nota boolean)
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select jsonb_build_object('id', g.id, 'anio', g.anio, 'programa', g.programa, 'estaca', g.estaca, 'barrio', g.barrio,
    'apellidos', g.apellidos, 'nombres', g.nombres, 'promocion', g.promocion, 'wise', g.wise, 'cursos', g.cursos,
    'estado', g.estado, 'orden', g.orden, 'actualizado_en', g.actualizado_en)
    || case when con_nota then jsonb_build_object('nota', g.nota) else '{}'::jsonb end;
$$;

-- Administrador: la lista de un año (los dos programas), los años que tienen datos y los enlaces de las estacas
-- (crea los que falten: uno por estaca del entorno y uno de todo el programa).
create or replace function public.graduados_admin(su_anio integer)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  e uuid := public.entorno_actual();
  k text;
begin
  if not public.es_admin() or e is null then
    raise exception 'Solo el administrador' using errcode = '42501';
  end if;
  for k in
    select '*'
    union select es.estaca from public.entorno_estacas es where es.entorno_id = e
  loop
    insert into public.graduados_enlaces (entorno_id, estaca, clave)
    values (e, k, substr(replace(pg_catalog.gen_random_uuid()::text, '-', ''), 1, 16))
    on conflict (entorno_id, estaca) do nothing;
  end loop;
  return jsonb_build_object(
    'programa', (select x.programa from public.entornos x where x.id = e),
    'anios', coalesce((select jsonb_agg(distinct g.anio order by g.anio) from public.graduados g where g.entorno_id = e), '[]'::jsonb),
    'filas', coalesce((select jsonb_agg(public.graduados_json(g, true) order by g.programa, g.nucleo, g.orden, g.apellidos, g.nombres)
                       from public.graduados g where g.entorno_id = e and g.anio = su_anio), '[]'::jsonb),
    'enlaces', coalesce((select jsonb_object_agg(l.estaca, l.clave) from public.graduados_enlaces l where l.entorno_id = e), '{}'::jsonb));
end;
$$;

-- Lee una fila de JSON a graduados (sin guardar). Devuelve null si le faltan datos.
create or replace function public.graduados_desde_json(e uuid, f jsonb)
returns public.graduados
language plpgsql
stable
set search_path = ''
as $$
declare
  g public.graduados;
begin
  g.entorno_id := e;
  g.anio := (f ->> 'anio')::smallint;
  g.programa := coalesce(f ->> 'programa', '');
  g.estaca := left(btrim(coalesce(f ->> 'estaca', '')), 120);
  g.nucleo := public.nucleo_estaca(g.estaca);
  g.barrio := left(btrim(coalesce(f ->> 'barrio', '')), 120);
  g.apellidos := left(btrim(regexp_replace(coalesce(f ->> 'apellidos', ''), '\s+', ' ', 'g')), 120);
  g.nombres := left(btrim(regexp_replace(coalesce(f ->> 'nombres', ''), '\s+', ' ', 'g')), 160);
  g.promocion := left(btrim(coalesce(f ->> 'promocion', '')), 20);
  g.wise := coalesce((f ->> 'wise')::boolean, true);
  g.cursos := case when jsonb_typeof(f -> 'cursos') = 'object' then f -> 'cursos' else '{}'::jsonb end;
  g.estado := left(btrim(coalesce(f ->> 'estado', '')), 40);
  g.nota := left(coalesce(f ->> 'nota', ''), 1000);
  g.orden := coalesce((f ->> 'orden')::integer, 0);
  if g.anio is null or g.programa not in ('S', 'I') or g.nucleo = '' or (g.apellidos = '' and g.nombres = '') then
    return null;
  end if;
  return g;
exception when others then
  return null;
end;
$$;

-- Administrador: guarda filas (con "id" actualiza la suya; sin "id" crea una nueva). Devuelve las filas guardadas.
create or replace function public.graduados_guardar(filas jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  e uuid := public.entorno_actual();
  f jsonb;
  g public.graduados;
  fid uuid;
  ids uuid[] := '{}';
begin
  if not public.es_admin() or e is null then
    raise exception 'Solo el administrador' using errcode = '42501';
  end if;
  if jsonb_typeof(filas) <> 'array' or jsonb_array_length(filas) > 3000 then
    raise exception 'Datos no válidos';
  end if;
  for f in select * from jsonb_array_elements(filas) loop
    g := public.graduados_desde_json(e, f);
    if g is null then
      raise exception 'Falta el nombre, la estaca, el año o el programa de un alumno';
    end if;
    fid := nullif(f ->> 'id', '')::uuid;
    if fid is not null then
      update public.graduados x set
        anio = g.anio, programa = g.programa, estaca = g.estaca, nucleo = g.nucleo, barrio = g.barrio,
        apellidos = g.apellidos, nombres = g.nombres, promocion = g.promocion, wise = g.wise, cursos = g.cursos,
        estado = g.estado, nota = g.nota, orden = g.orden, actualizado_en = now()
      where x.id = fid and x.entorno_id = e;
      if not found then fid := null; end if;
    end if;
    if fid is null then
      insert into public.graduados (entorno_id, anio, programa, estaca, nucleo, barrio, apellidos, nombres, promocion, wise, cursos, estado, nota, orden)
      values (e, g.anio, g.programa, g.estaca, g.nucleo, g.barrio, g.apellidos, g.nombres, g.promocion, g.wise, g.cursos, g.estado, g.nota, g.orden)
      returning id into fid;
    end if;
    ids := ids || fid;
  end loop;
  return coalesce((select jsonb_agg(public.graduados_json(x, true)) from public.graduados x where x.id = any (ids)), '[]'::jsonb);
end;
$$;

-- Administrador: borra filas de su entorno.
create or replace function public.graduados_borrar(ids uuid[])
returns integer
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  e uuid := public.entorno_actual();
  n integer;
begin
  if not public.es_admin() or e is null then
    raise exception 'Solo el administrador' using errcode = '42501';
  end if;
  delete from public.graduados x where x.entorno_id = e and x.id = any (ids);
  get diagnostics n = row_count;
  return n;
end;
$$;

-- Administrador: reemplaza la lista de un año, programa y estaca por la del Excel (importar).
create or replace function public.graduados_reemplazar(su_anio integer, su_programa text, su_estaca text, filas jsonb)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  e uuid := public.entorno_actual();
  n text := public.nucleo_estaca(su_estaca);
  f jsonb;
  g public.graduados;
  c integer := 0;
begin
  if not public.es_admin() or e is null then
    raise exception 'Solo el administrador' using errcode = '42501';
  end if;
  if su_programa not in ('S', 'I') or n = '' or su_anio is null or jsonb_typeof(filas) <> 'array' or jsonb_array_length(filas) > 3000 then
    raise exception 'Datos no válidos';
  end if;
  delete from public.graduados x where x.entorno_id = e and x.anio = su_anio and x.programa = su_programa and x.nucleo = n;
  for f in select * from jsonb_array_elements(filas) loop
    g := public.graduados_desde_json(e, f || jsonb_build_object('anio', su_anio, 'programa', su_programa, 'estaca', su_estaca));
    if g is null then continue; end if;
    insert into public.graduados (entorno_id, anio, programa, estaca, nucleo, barrio, apellidos, nombres, promocion, wise, cursos, estado, nota, orden)
    values (e, g.anio, g.programa, g.estaca, g.nucleo, g.barrio, g.apellidos, g.nombres, g.promocion, g.wise, g.cursos, g.estado, g.nota, g.orden);
    c := c + 1;
  end loop;
  return c;
end;
$$;

-- Administrador: cambia la clave del enlace de una estaca (o '*'); el anterior deja de servir.
create or replace function public.graduados_enlace_renovar(su_estaca text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  e uuid := public.entorno_actual();
  k text := substr(replace(pg_catalog.gen_random_uuid()::text, '-', ''), 1, 16);
begin
  if not public.es_admin() or e is null then
    raise exception 'Solo el administrador' using errcode = '42501';
  end if;
  insert into public.graduados_enlaces (entorno_id, estaca, clave) values (e, su_estaca, k)
  on conflict (entorno_id, estaca) do update set clave = excluded.clave, creado_en = now();
  return k;
end;
$$;

-- Cualquiera con la clave: la lista de esa estaca (o de todas) de un año, sin las notas del administrador.
-- Sin año, el más reciente que tiene datos.
create or replace function public.graduados_publico(clave_enlace text, su_anio integer default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  l public.graduados_enlaces;
  prog text;
  n text;
  a integer;
begin
  select x.* into l from public.graduados_enlaces x
  join public.entornos en on en.id = x.entorno_id and en.estado = 'activo'
  where x.clave = clave_enlace;
  if not found then
    return null;
  end if;
  select en.programa into prog from public.entornos en where en.id = l.entorno_id;
  n := case when l.estaca = '*' then '' else public.nucleo_estaca(l.estaca) end;
  a := coalesce(su_anio, (select max(g.anio) from public.graduados g where g.entorno_id = l.entorno_id and (n = '' or g.nucleo = n)));
  return jsonb_build_object(
    'programa', prog, 'estaca', l.estaca, 'anio', a,
    'anios', coalesce((select jsonb_agg(distinct g.anio order by g.anio) from public.graduados g where g.entorno_id = l.entorno_id and (n = '' or g.nucleo = n)), '[]'::jsonb),
    'actualizado', (select max(g.actualizado_en) from public.graduados g where g.entorno_id = l.entorno_id and g.anio = a and (n = '' or g.nucleo = n)),
    'filas', coalesce((select jsonb_agg(public.graduados_json(g, false) order by g.programa, g.nucleo, g.orden, g.apellidos, g.nombres)
                       from public.graduados g where g.entorno_id = l.entorno_id and g.anio = a and (n = '' or g.nucleo = n)), '[]'::jsonb));
end;
$$;

revoke execute on function public.graduados_json(public.graduados, boolean) from public, anon, authenticated;
revoke execute on function public.graduados_desde_json(uuid, jsonb) from public, anon, authenticated;
revoke execute on function public.graduados_admin(integer) from public, anon;
revoke execute on function public.graduados_guardar(jsonb) from public, anon;
revoke execute on function public.graduados_borrar(uuid[]) from public, anon;
revoke execute on function public.graduados_reemplazar(integer, text, text, jsonb) from public, anon;
revoke execute on function public.graduados_enlace_renovar(text) from public, anon;
revoke execute on function public.graduados_publico(text, integer) from public;
grant execute on function public.graduados_admin(integer) to authenticated;
grant execute on function public.graduados_guardar(jsonb) to authenticated;
grant execute on function public.graduados_borrar(uuid[]) to authenticated;
grant execute on function public.graduados_reemplazar(integer, text, text, jsonb) to authenticated;
grant execute on function public.graduados_enlace_renovar(text) to authenticated;
grant execute on function public.graduados_publico(text, integer) to anon, authenticated;

notify pgrst, 'reload schema';

commit;
