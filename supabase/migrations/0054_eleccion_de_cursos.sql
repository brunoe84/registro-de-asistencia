-- Elección de cursos de Institutos (Informes → Elección de cursos).
-- El administrador comparte un enlace (…/?ec=CLAVE) para un periodo. Cada maestro elige su estaca, su nombre,
-- un curso, el día y la hora. En una misma estaca no se repite el curso ni el mismo día a la misma hora, así
-- las clases no se cruzan. El administrador ve las respuestas y quiénes faltan (maestros del periodo anterior).
-- Requiere 0036 y 0038 aplicadas antes.
--
-- * Todo pasa por funciones: las tablas no se leen directo (RLS sin políticas).
-- * El formulario solo entrega las estacas, los nombres de los maestros de la lista y lo ya elegido (curso, día,
--   hora y quién lo eligió). Nada de alumnos.
-- * Quien responde recibe un código para cambiar su elección desde el mismo celular. El administrador puede
--   borrar una respuesta (el curso y el horario quedan libres), cerrar el formulario y cambiar el enlace.

begin;

create table if not exists public.cursos_eleccion (
  entorno_id uuid not null references public.entornos (id) on delete cascade,
  periodo text not null check (periodo ~ '^\d{4}-\d{2}-\d{2}$'),   -- inicio del periodo que se elige
  nombre text not null default '',                                  -- "Primer Periodo 2027"
  fin text not null default '',
  clave text not null unique,
  abierto boolean not null default true,
  estacas jsonb not null default '[]'::jsonb,                       -- estacas de Instituto del entorno
  maestros jsonb not null default '{}'::jsonb,                      -- { estaca: ["Nombres Apellidos", …] } del periodo anterior
  creado_en timestamptz not null default now(),
  actualizado_en timestamptz not null default now(),
  constraint cursos_eleccion_pkey primary key (entorno_id, periodo)
);

create table if not exists public.cursos_eleccion_resp (
  id uuid primary key default gen_random_uuid(),
  entorno_id uuid not null,
  periodo text not null,
  estaca text not null,
  nucleo text not null,                                             -- nucleo_estaca(estaca)
  nombre text not null,
  nombre_clave text not null,                                       -- palabras del nombre ordenadas (un maestro, una elección)
  curso text not null,                                              -- código: "211", "390R"…
  curso_nombre text not null default '',
  dia smallint not null check (dia between 0 and 6),                -- 0 domingo, 1 lunes … 6 sábado
  hora text not null check (hora ~ '^\d{2}:\d{2}$'),
  token text not null,
  creado_en timestamptz not null default now(),
  actualizado_en timestamptz not null default now(),
  constraint cursos_eleccion_resp_form foreign key (entorno_id, periodo)
    references public.cursos_eleccion (entorno_id, periodo) on delete cascade
);
create unique index if not exists cursos_eleccion_resp_curso on public.cursos_eleccion_resp (entorno_id, periodo, nucleo, curso);
create unique index if not exists cursos_eleccion_resp_horario on public.cursos_eleccion_resp (entorno_id, periodo, nucleo, dia, hora);
create unique index if not exists cursos_eleccion_resp_maestro on public.cursos_eleccion_resp (entorno_id, periodo, nucleo, nombre_clave);
create index if not exists cursos_eleccion_resp_token on public.cursos_eleccion_resp (token);

alter table public.cursos_eleccion enable row level security;
alter table public.cursos_eleccion_resp enable row level security;
revoke all on public.cursos_eleccion, public.cursos_eleccion_resp from public, anon, authenticated;

-- Administrador: el formulario de un periodo de su entorno (lo crea si falta) con todas las respuestas.
-- "datos" cambia lo que traiga: nombre, fin, estacas, maestros, abierto. "renovar" cambia la clave del enlace.
create or replace function public.cursos_eleccion_admin(periodo_ini text, datos jsonb default null, renovar boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  e uuid := public.entorno_actual();
  d jsonb := coalesce(datos, '{}'::jsonb);
begin
  if not public.es_admin() or e is null then
    raise exception 'Solo el administrador' using errcode = '42501';
  end if;
  if coalesce(periodo_ini, '') !~ '^\d{4}-\d{2}-\d{2}$' then
    raise exception 'Periodo no válido';
  end if;
  insert into public.cursos_eleccion as t (entorno_id, periodo, nombre, fin, clave, abierto, estacas, maestros)
  values (e, periodo_ini, coalesce(d ->> 'nombre', ''), coalesce(d ->> 'fin', ''),
          substr(replace(pg_catalog.gen_random_uuid()::text, '-', ''), 1, 16),
          coalesce((d ->> 'abierto')::boolean, true),
          case when jsonb_typeof(d -> 'estacas') = 'array' then d -> 'estacas' else '[]'::jsonb end,
          case when jsonb_typeof(d -> 'maestros') = 'object' then d -> 'maestros' else '{}'::jsonb end)
  on conflict on constraint cursos_eleccion_pkey do update set
    nombre = case when d ? 'nombre' then excluded.nombre else t.nombre end,
    fin = case when d ? 'fin' then excluded.fin else t.fin end,
    abierto = case when d ? 'abierto' then excluded.abierto else t.abierto end,
    estacas = case when jsonb_typeof(d -> 'estacas') = 'array' then excluded.estacas else t.estacas end,
    maestros = case when jsonb_typeof(d -> 'maestros') = 'object' then excluded.maestros else t.maestros end,
    clave = case when coalesce(renovar, false) then excluded.clave else t.clave end,
    actualizado_en = now();
  return (
    select jsonb_build_object(
      'clave', c.clave, 'abierto', c.abierto, 'periodo', c.periodo, 'nombre', c.nombre, 'fin', c.fin,
      'programa', (select x.programa from public.entornos x where x.id = e),
      'respuestas', coalesce((
        select jsonb_agg(jsonb_build_object('id', r.id, 'estaca', r.estaca, 'nombre', r.nombre, 'nombre_clave', r.nombre_clave,
          'curso', r.curso, 'curso_nombre', r.curso_nombre, 'dia', r.dia, 'hora', r.hora,
          'creado_en', r.creado_en, 'actualizado_en', r.actualizado_en) order by r.creado_en)
        from public.cursos_eleccion_resp r where r.entorno_id = c.entorno_id and r.periodo = c.periodo), '[]'::jsonb))
    from public.cursos_eleccion c
    where c.entorno_id = e and c.periodo = periodo_ini
  );
end;
$$;

-- Administrador: borra una respuesta de su entorno (el curso y el horario quedan libres).
create or replace function public.cursos_eleccion_borrar(respuesta uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  e uuid := public.entorno_actual();
begin
  if not public.es_admin() or e is null then
    raise exception 'Solo el administrador' using errcode = '42501';
  end if;
  delete from public.cursos_eleccion_resp r where r.id = respuesta and r.entorno_id = e;
  return found;
end;
$$;

-- Con la clave del enlace: el formulario y lo ya elegido. "mio" marca la respuesta de ese código.
create or replace function public.cursos_eleccion_publico(clave_enlace text, token_resp text default null)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'programa', x.programa, 'periodo', c.periodo, 'nombre', c.nombre, 'fin', c.fin, 'abierto', c.abierto,
    'estacas', c.estacas, 'maestros', c.maestros,
    'ocupados', coalesce((
      select jsonb_agg(jsonb_build_object('estaca', r.estaca, 'nombre', r.nombre, 'nombre_clave', r.nombre_clave,
        'curso', r.curso, 'curso_nombre', r.curso_nombre, 'dia', r.dia, 'hora', r.hora,
        'mio', coalesce(token_resp, '') <> '' and r.token = token_resp) order by r.creado_en)
      from public.cursos_eleccion_resp r where r.entorno_id = c.entorno_id and r.periodo = c.periodo), '[]'::jsonb))
  from public.cursos_eleccion c
  join public.entornos x on x.id = c.entorno_id and x.estado = 'activo'
  where c.clave = clave_enlace;
$$;

-- El maestro envía (o cambia, con su código) su elección. No pisa lo que eligió otro maestro de su estaca:
-- devuelve { ok:false, error:'curso' | 'horario' | 'maestro' | 'cerrado' | 'enlace' | 'estaca' | 'datos' | 'lleno', con }.
create or replace function public.cursos_eleccion_responder(clave_enlace text, su_estaca text, su_nombre text, su_clave text,
  su_curso text, su_curso_nombre text, su_dia integer, su_hora text, token_resp text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  c public.cursos_eleccion;
  n text := public.nucleo_estaca(su_estaca);
  nom text := left(btrim(regexp_replace(coalesce(su_nombre, ''), '\s+', ' ', 'g')), 120);
  nk text;
  cur text := left(btrim(coalesce(su_curso, '')), 12);
  mio_id uuid;
  mio_token text;
  otro public.cursos_eleccion_resp;
  nuevo_id uuid;
begin
  nk := left(coalesce(nullif(btrim(coalesce(su_clave, '')), ''), lower(nom)), 160);
  select f.* into c from public.cursos_eleccion f
  join public.entornos x on x.id = f.entorno_id and x.estado = 'activo'
  where f.clave = clave_enlace;
  if not found then
    return jsonb_build_object('ok', false, 'error', 'enlace');
  end if;
  if not c.abierto then
    return jsonb_build_object('ok', false, 'error', 'cerrado');
  end if;
  if n = '' or not exists (select 1 from jsonb_array_elements_text(c.estacas) as s (v) where public.nucleo_estaca(s.v) = n) then
    return jsonb_build_object('ok', false, 'error', 'estaca');
  end if;
  if nom = '' or nk = '' or cur = '' or su_dia is null or su_dia < 0 or su_dia > 6 or coalesce(su_hora, '') !~ '^\d{2}:\d{2}$' then
    return jsonb_build_object('ok', false, 'error', 'datos');
  end if;
  -- Una respuesta a la vez en este formulario: dos maestros que eligen lo mismo al mismo tiempo no se pisan.
  perform pg_advisory_xact_lock(hashtext('cursos_eleccion:' || c.entorno_id::text || ':' || c.periodo));
  if coalesce(token_resp, '') <> '' then
    select r.id, r.token into mio_id, mio_token from public.cursos_eleccion_resp r
    where r.entorno_id = c.entorno_id and r.periodo = c.periodo and r.token = token_resp;
  end if;
  select r.* into otro from public.cursos_eleccion_resp r
  where r.entorno_id = c.entorno_id and r.periodo = c.periodo and r.nucleo = n and r.curso = cur and r.id is distinct from mio_id
  limit 1;
  if found then
    return jsonb_build_object('ok', false, 'error', 'curso', 'con', otro.nombre);
  end if;
  select r.* into otro from public.cursos_eleccion_resp r
  where r.entorno_id = c.entorno_id and r.periodo = c.periodo and r.nucleo = n and r.dia = su_dia and r.hora = su_hora and r.id is distinct from mio_id
  limit 1;
  if found then
    return jsonb_build_object('ok', false, 'error', 'horario', 'con', otro.nombre, 'curso', otro.curso);
  end if;
  select r.* into otro from public.cursos_eleccion_resp r
  where r.entorno_id = c.entorno_id and r.periodo = c.periodo and r.nucleo = n and r.nombre_clave = nk and r.id is distinct from mio_id
  limit 1;
  if found then
    return jsonb_build_object('ok', false, 'error', 'maestro', 'con', otro.nombre, 'curso', otro.curso, 'dia', otro.dia, 'hora', otro.hora);
  end if;
  if mio_id is not null then
    update public.cursos_eleccion_resp r set
      estaca = left(btrim(su_estaca), 120), nucleo = n, nombre = nom, nombre_clave = nk, curso = cur,
      curso_nombre = left(btrim(coalesce(su_curso_nombre, '')), 200), dia = su_dia, hora = su_hora, actualizado_en = now()
    where r.id = mio_id;
    return jsonb_build_object('ok', true, 'id', mio_id, 'token', mio_token, 'estado', 'actualizado');
  end if;
  if (select count(*) from public.cursos_eleccion_resp r where r.entorno_id = c.entorno_id and r.periodo = c.periodo) >= 800 then
    return jsonb_build_object('ok', false, 'error', 'lleno');
  end if;
  mio_token := replace(pg_catalog.gen_random_uuid()::text, '-', '');
  insert into public.cursos_eleccion_resp (entorno_id, periodo, estaca, nucleo, nombre, nombre_clave, curso, curso_nombre, dia, hora, token)
  values (c.entorno_id, c.periodo, left(btrim(su_estaca), 120), n, nom, nk, cur, left(btrim(coalesce(su_curso_nombre, '')), 200), su_dia, su_hora, mio_token)
  returning id into nuevo_id;
  return jsonb_build_object('ok', true, 'id', nuevo_id, 'token', mio_token, 'estado', 'nuevo');
exception when unique_violation then
  return jsonb_build_object('ok', false, 'error', 'ocupado');
end;
$$;

revoke execute on function public.cursos_eleccion_admin(text, jsonb, boolean) from public, anon;
revoke execute on function public.cursos_eleccion_borrar(uuid) from public, anon;
revoke execute on function public.cursos_eleccion_publico(text, text) from public;
revoke execute on function public.cursos_eleccion_responder(text, text, text, text, text, text, integer, text, text) from public;
grant execute on function public.cursos_eleccion_admin(text, jsonb, boolean) to authenticated;
grant execute on function public.cursos_eleccion_borrar(uuid) to authenticated;
grant execute on function public.cursos_eleccion_publico(text, text) to anon, authenticated;
grant execute on function public.cursos_eleccion_responder(text, text, text, text, text, text, integer, text, text) to anon, authenticated;

notify pgrst, 'reload schema';

commit;
