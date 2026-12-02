-- Modelo Coordinador colaborativo: el administrador comparte un enlace (…/#/informecoordinador/<clave>)
-- y quien lo abre queda como colaborador del informe de ese entorno (como colaborar en una clase).
-- Desde entonces lo ve en su panel principal (sección Informes) y lo llena junto con el administrador.
-- Requiere 0048, 0049 y 0051 aplicadas antes.
--
-- * El enlace lleva una clave al azar: sin ella no se entra. El administrador puede cambiarla (el enlace
--   anterior deja de servir para entrar) y quitar colaboradores.
-- * Todo pasa por funciones: las tablas siguen solo para el administrador (RLS de 0048).
-- * Los colaboradores no ven ni cambian el OMSE (documento interno) y no reciben los alumnos del Class
--   Roll, solo cuántos son.
-- * Las marcas se guardan casilla por casilla (se mezclan): dos personas pueden marcar a la vez.

begin;

create table if not exists public.modelo_cr_enlace (
  entorno_id uuid primary key references public.entornos (id) on delete cascade,
  clave text not null unique,
  creado_en timestamptz not null default now()
);

create table if not exists public.modelo_cr_colaboradores (
  entorno_id uuid not null references public.entornos (id) on delete cascade,
  usuario_id uuid not null,
  nombre text not null default '',
  creado_en timestamptz not null default now(),
  usado_en timestamptz not null default now(),
  primary key (entorno_id, usuario_id)
);
create index if not exists modelo_cr_colaboradores_usuario on public.modelo_cr_colaboradores (usuario_id);

alter table public.modelo_cr_enlace enable row level security;
alter table public.modelo_cr_colaboradores enable row level security;
revoke all on public.modelo_cr_enlace, public.modelo_cr_colaboradores from anon, authenticated;

-- ¿Puede usar el informe de ese entorno? Su administrador o un colaborador (con el entorno activo).
create or replace function public.mcr_puede(e uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select auth.uid() is not null and (public.admin_de(e) or exists (
    select 1 from public.modelo_cr_colaboradores c join public.entornos x on x.id = c.entorno_id and x.estado = 'activo'
    where c.entorno_id = e and c.usuario_id = auth.uid()));
$$;

-- Administrador: la clave del enlace de su entorno (la crea si falta; "renovar" la cambia) y los colaboradores.
create or replace function public.mcr_enlace(renovar boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  e uuid := public.entorno_actual();
begin
  if not public.es_admin() or e is null then
    raise exception 'Solo el administrador' using errcode = '42501';
  end if;
  if renovar then
    delete from public.modelo_cr_enlace l where l.entorno_id = e;
  end if;
  insert into public.modelo_cr_enlace (entorno_id, clave)
  values (e, substr(replace(pg_catalog.gen_random_uuid()::text, '-', ''), 1, 16))
  on conflict (entorno_id) do nothing;
  return jsonb_build_object(
    'clave', (select l.clave from public.modelo_cr_enlace l where l.entorno_id = e),
    'colaboradores', coalesce((select jsonb_agg(jsonb_build_object('usuario', c.usuario_id, 'nombre', c.nombre, 'creado_en', c.creado_en, 'usado_en', c.usado_en) order by c.creado_en)
      from public.modelo_cr_colaboradores c where c.entorno_id = e), '[]'::jsonb));
end;
$$;

create or replace function public.mcr_quitar_colaborador(usuario uuid)
returns void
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
  delete from public.modelo_cr_colaboradores c where c.entorno_id = e and c.usuario_id = usuario;
end;
$$;

-- Quien abre el enlace: queda como colaborador. Devuelve el entorno, o null si la clave no sirve.
create or replace function public.mcr_unirse(clave_enlace text, nombre text default '')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  e uuid;
  prog text;
begin
  if auth.uid() is null then
    raise exception 'Sin sesión' using errcode = '42501';
  end if;
  select l.entorno_id, x.programa into e, prog
  from public.modelo_cr_enlace l join public.entornos x on x.id = l.entorno_id and x.estado = 'activo'
  where l.clave = clave_enlace;
  if e is null then
    return null;
  end if;
  if not public.admin_de(e) then
    insert into public.modelo_cr_colaboradores (entorno_id, usuario_id, nombre)
    values (e, auth.uid(), left(btrim(coalesce(nombre, '')), 120))
    on conflict (entorno_id, usuario_id) do update
      set nombre = case when btrim(excluded.nombre) <> '' then excluded.nombre else public.modelo_cr_colaboradores.nombre end,
          usado_en = now();
  end if;
  return jsonb_build_object('entorno', e, 'programa', prog, 'admin', public.admin_de(e));
end;
$$;

-- Informes que comparten con esta cuenta (para su panel principal).
create or replace function public.mis_informes_mcr()
returns table (entorno uuid, programa text)
language sql
stable
security definer
set search_path = ''
as $$
  select c.entorno_id, x.programa
  from public.modelo_cr_colaboradores c join public.entornos x on x.id = c.entorno_id and x.estado = 'activo'
  where c.usuario_id = auth.uid()
  order by c.creado_en;
$$;

-- Datos del informe de un mes: maestros del Class Roll del entorno (sin alumnos, solo cuántos),
-- personas agregadas o editadas y las marcas del mes.
create or replace function public.mcr_datos(entorno uuid, mes text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  adm boolean := public.admin_de(entorno);
begin
  if not public.mcr_puede(entorno) then
    raise exception 'No tienes acceso a este informe' using errcode = '42501';
  end if;
  return jsonb_build_object(
    'programa', (select x.programa from public.entornos x where x.id = entorno),
    'admin', adm,
    'wises', coalesce((
      select jsonb_agg(jsonb_build_object('maestro', w.maestro, 'programa', w.programa, 'estaca', w.estaca, 'fechas', w.fechas,
        'alumnos', case when jsonb_typeof(w.alumnos) = 'array' then jsonb_array_length(w.alumnos) else 0 end, 'ignorada', w.ignorada))
      from public.wise_clases w
      where exists (select 1 from public.entorno_estacas s
        where s.entorno_id = entorno and s.nucleo = public.nucleo_estaca(w.estaca) and s.programa = w.programa)), '[]'::jsonb),
    'personas', coalesce((
      select jsonb_agg(to_jsonb(p) - 'entorno_id' - case when adm then '' else 'omse' end order by p.clave)
      from public.modelo_cr_personas p where p.entorno_id = entorno), '[]'::jsonb),
    'marcas', coalesce((
      select jsonb_agg(jsonb_build_object('clave', m.clave, 'marcas', m.marcas))
      from public.modelo_cr m where m.entorno_id = entorno and m.mes = mes), '[]'::jsonb));
end;
$$;

-- Guarda marcas: filas [{ mes, clave, marcas }]. Se mezclan con lo guardado casilla por casilla (false = desmarcada).
create or replace function public.mcr_guardar_marcas(entorno uuid, filas jsonb)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not public.mcr_puede(entorno) then
    raise exception 'No tienes acceso a este informe' using errcode = '42501';
  end if;
  insert into public.modelo_cr as t (entorno_id, mes, clave, marcas, actualizado_en)
  select entorno, f.mes, f.clave, coalesce(f.marcas, '{}'::jsonb), now()
  from jsonb_to_recordset(coalesce(filas, '[]'::jsonb)) as f (mes text, clave text, marcas jsonb)
  where f.mes ~ '^\d{4}-\d{2}$' and coalesce(f.clave, '') <> ''
  on conflict (entorno_id, mes, clave) do update
    set marcas = t.marcas || excluded.marcas, actualizado_en = now();
  if not public.admin_de(entorno) then
    update public.modelo_cr_colaboradores c set usado_en = now() where c.entorno_id = entorno and c.usuario_id = auth.uid();
  end if;
end;
$$;

-- Guarda los datos de una persona (los campos que vengan). El OMSE solo lo cambia el administrador.
create or replace function public.mcr_guardar_persona(entorno uuid, fila jsonb)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  f jsonb := coalesce(fila, '{}'::jsonb);
begin
  if not public.mcr_puede(entorno) then
    raise exception 'No tienes acceso a este informe' using errcode = '42501';
  end if;
  if coalesce(f ->> 'clave', '') = '' then
    raise exception 'Falta la persona';
  end if;
  if not public.admin_de(entorno) then
    f := f - 'omse';
  end if;
  insert into public.modelo_cr_personas as t (entorno_id, clave, nombre, estaca, barrio, programa, maestro, supervisor, celular, manual, oculto, omse, maps, actualizado_en)
  values (entorno, f ->> 'clave', coalesce(f ->> 'nombre', ''), coalesce(f ->> 'estaca', ''), coalesce(f ->> 'barrio', ''),
    coalesce(f ->> 'programa', ''), coalesce((f ->> 'maestro')::boolean, false), coalesce((f ->> 'supervisor')::boolean, false),
    coalesce(f ->> 'celular', ''), coalesce((f ->> 'manual')::boolean, false), coalesce((f ->> 'oculto')::boolean, false),
    coalesce((f ->> 'omse')::boolean, false), coalesce(f ->> 'maps', ''), now())
  on conflict (entorno_id, clave) do update set
    nombre = case when f ? 'nombre' then excluded.nombre else t.nombre end,
    estaca = case when f ? 'estaca' then excluded.estaca else t.estaca end,
    barrio = case when f ? 'barrio' then excluded.barrio else t.barrio end,
    programa = case when f ? 'programa' then excluded.programa else t.programa end,
    maestro = case when f ? 'maestro' then excluded.maestro else t.maestro end,
    supervisor = case when f ? 'supervisor' then excluded.supervisor else t.supervisor end,
    celular = case when f ? 'celular' then excluded.celular else t.celular end,
    manual = case when f ? 'manual' then excluded.manual else t.manual end,
    oculto = case when f ? 'oculto' then excluded.oculto else t.oculto end,
    omse = case when f ? 'omse' then excluded.omse else t.omse end,
    maps = case when f ? 'maps' then excluded.maps else t.maps end,
    actualizado_en = now();
end;
$$;

revoke execute on function public.mcr_puede(uuid) from public, anon, authenticated;
revoke execute on function public.mcr_enlace(boolean) from public, anon;
revoke execute on function public.mcr_quitar_colaborador(uuid) from public, anon;
revoke execute on function public.mcr_unirse(text, text) from public, anon;
revoke execute on function public.mis_informes_mcr() from public, anon;
revoke execute on function public.mcr_datos(uuid, text) from public, anon;
revoke execute on function public.mcr_guardar_marcas(uuid, jsonb) from public, anon;
revoke execute on function public.mcr_guardar_persona(uuid, jsonb) from public, anon;
grant execute on function public.mcr_enlace(boolean) to authenticated;
grant execute on function public.mcr_quitar_colaborador(uuid) to authenticated;
grant execute on function public.mcr_unirse(text, text) to authenticated;
grant execute on function public.mis_informes_mcr() to authenticated;
grant execute on function public.mcr_datos(uuid, text) to authenticated;
grant execute on function public.mcr_guardar_marcas(uuid, jsonb) to authenticated;
grant execute on function public.mcr_guardar_persona(uuid, jsonb) to authenticated;

notify pgrst, 'reload schema';

commit;
