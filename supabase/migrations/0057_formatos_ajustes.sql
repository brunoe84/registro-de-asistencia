-- Formatos de Maestros y Supervisores por entorno (cada programa con su administrador).
--   - El área de firma que el administrador acomoda con «Ajustar área de firma» en el OMSE o en la solicitud de
--     reembolso se guarda y la usan todos los que abren el enlace de su programa.
--   - En el OMSE, los datos de «Información de Seminarios e Institutos de Religión» (representante autorizado y
--     supervisor de estaca) que escribe el administrador quedan escritos en el formato para todos.
--   - Los formatos recibidos pasan a ser del entorno del enlace: los ve el administrador de ese programa (y el
--     general, en el entorno en el que esté trabajando).
-- El enlace lleva el programa: /maestros/<formato>/<programa>/<código>, donde el código son los 8 primeros
-- caracteres del id del entorno. Sin código (enlaces anteriores): el entorno más antiguo, el del administrador general.
-- Requiere 0036 y 0056 aplicadas antes.

begin;

-- ---------- 1. Ajustes de cada formato en cada entorno ----------
create table if not exists public.formatos_ajustes (
  entorno_id uuid not null references public.entornos (id) on delete cascade,
  tipo text not null check (tipo in ('reembolso', 'omse')),
  firma jsonb,                                  -- {"<página>": {"x","y","w","h"}} en unidades de la vista previa; null = la del documento
  valores jsonb not null default '{}'::jsonb,   -- valores fijos de campos del formato: {"o13": "…"}
  actualizado_en timestamptz not null default now(),
  actualizado_por uuid,
  primary key (entorno_id, tipo)
);
alter table public.formatos_ajustes enable row level security;
revoke all on public.formatos_ajustes from anon, authenticated;

-- Código del enlace (8 primeros caracteres del id del entorno) -> entorno activo. Null si no corresponde a ninguno.
create or replace function public.formato_entorno(p_codigo text)
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  select e.id from public.entornos e
  where e.estado = 'activo' and lower(coalesce(p_codigo, '')) ~ '^[0-9a-f]{8}$'
    and left(e.id::text, 8) = lower(p_codigo)
  order by e.creado_en, e.id
  limit 1;
$$;

-- Lo que el formulario necesita al abrirse (sin iniciar sesión): el programa del enlace, el área de firma y los
-- valores fijos. Con un código que no corresponde a ningún entorno activo, los del entorno más antiguo.
create or replace function public.formato_ajustes(p_tipo text, p_entorno text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_enlace uuid := public.formato_entorno(p_entorno);
  v uuid := coalesce(v_enlace, public.entorno_por_defecto());
  r jsonb;
begin
  if p_tipo is null or p_tipo not in ('reembolso', 'omse') then
    raise exception 'Formato no válido';
  end if;
  if v is null then
    return null;
  end if;
  select jsonb_build_object(
      'entorno', left(e.id::text, 8), 'programa', e.programa, 'del_enlace', v_enlace is not null,
      'firma', a.firma, 'valores', coalesce(a.valores, '{}'::jsonb), 'actualizado_en', a.actualizado_en)
    into r
    from public.entornos e
    left join public.formatos_ajustes a on a.entorno_id = e.id and a.tipo = p_tipo
   where e.id = v;
  return r;
end;
$$;

-- El administrador del programa guarda el área de firma y/o los valores fijos. p_cambios trae solo lo que cambia:
-- {"firma": {...} | null} y/o {"valores": {...}}. Sin código, el entorno en el que trabaja.
create or replace function public.formato_guardar_ajustes(p_entorno text, p_tipo text, p_cambios jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v uuid := case when coalesce(p_entorno, '') = '' then public.entorno_actual() else public.formato_entorno(p_entorno) end;
  v_firma jsonb;
begin
  if p_tipo is null or p_tipo not in ('reembolso', 'omse') then
    raise exception 'Formato no válido';
  end if;
  if v is null or not public.admin_de(v) then
    raise exception 'Solo el administrador de este programa puede cambiar sus formatos';
  end if;
  if p_cambios is null or jsonb_typeof(p_cambios) <> 'object' or octet_length(p_cambios::text) > 20000 then
    raise exception 'Los cambios no son válidos';
  end if;
  if p_cambios ? 'firma' then
    v_firma := p_cambios -> 'firma';
    if jsonb_typeof(v_firma) = 'null' then
      v_firma := null;
    elsif jsonb_typeof(v_firma) <> 'object' or exists (
      select 1 from jsonb_each(v_firma) x
      where x.key !~ '^[0-9]{1,3}$' or jsonb_typeof(x.value) <> 'object'
         or jsonb_typeof(x.value -> 'x') <> 'number' or jsonb_typeof(x.value -> 'y') <> 'number'
         or jsonb_typeof(x.value -> 'w') <> 'number' or jsonb_typeof(x.value -> 'h') <> 'number'
         or (x.value ->> 'w')::numeric <= 0 or (x.value ->> 'h')::numeric <= 0) then
      raise exception 'El área de firma no es válida';
    end if;
  end if;
  if p_cambios ? 'valores' and (jsonb_typeof(p_cambios -> 'valores') <> 'object' or exists (
      select 1 from jsonb_each(p_cambios -> 'valores') x
      where x.key !~ '^[A-Za-z0-9_.-]{1,80}$' or jsonb_typeof(x.value) not in ('string', 'boolean')
         or char_length(x.value #>> '{}') > 300)) then
    raise exception 'Los datos del formato no son válidos';
  end if;
  insert into public.formatos_ajustes as a (entorno_id, tipo, firma, valores, actualizado_por)
  values (v, p_tipo, v_firma, coalesce(p_cambios -> 'valores', '{}'::jsonb), auth.uid())
  on conflict (entorno_id, tipo) do update
    set firma = case when p_cambios ? 'firma' then excluded.firma else a.firma end,
        valores = case when p_cambios ? 'valores' then excluded.valores else a.valores end,
        actualizado_en = now(),
        actualizado_por = auth.uid();
  return public.formato_ajustes(p_tipo, left(v::text, 8));
end;
$$;

-- ---------- 2. Formatos recibidos: de su entorno ----------
alter table public.formatos_recibidos add column if not exists entorno_id uuid references public.entornos (id) on delete cascade;
update public.formatos_recibidos f set entorno_id = public.entorno_por_defecto() where f.entorno_id is null;
create index if not exists formatos_recibidos_entorno on public.formatos_recibidos (entorno_id, actualizado_en desc);

-- Aviso en vivo (Realtime) al administrador del programa: solo las columnas del aviso, nunca los datos ni la firma.
grant select (id, tipo, nombre, detalle, creado_en, actualizado_en, visto_en, entorno_id) on public.formatos_recibidos to authenticated;
drop policy if exists "formatos: administrador general" on public.formatos_recibidos;
drop policy if exists "formatos: administrador del programa" on public.formatos_recibidos;
create policy "formatos: administrador del programa" on public.formatos_recibidos
  for select to authenticated using (public.admin_de(entorno_id));

-- El maestro guarda su copia en el entorno del enlace (p_entorno = código). Sin código o con uno que no corresponde
-- a ningún entorno activo, en el más antiguo. Las páginas abiertas antes de este cambio siguen llamando sin p_entorno.
drop function if exists public.formato_enviar(uuid, text, text, text, jsonb);
create or replace function public.formato_enviar(p_id uuid, p_tipo text, p_nombre text, p_detalle text, p_datos jsonb, p_entorno text default null)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_nombre text := left(coalesce(nullif(btrim(regexp_replace(coalesce(p_nombre, ''), '\s+', ' ', 'g')), ''), 'Sin nombre'), 160);
  v_detalle text := left(btrim(regexp_replace(coalesce(p_detalle, ''), '\s+', ' ', 'g')), 300);
  v_entorno uuid := coalesce(public.formato_entorno(p_entorno), public.entorno_por_defecto());
begin
  if p_id is null or p_tipo is null or p_tipo not in ('reembolso', 'omse') then
    raise exception 'Formato no válido';
  end if;
  if p_datos is null or jsonb_typeof(p_datos) <> 'object' or octet_length(p_datos::text) > 2000000 then
    raise exception 'Los datos del formato no son válidos o pesan demasiado';
  end if;
  update public.formatos_recibidos f
     set nombre = v_nombre, detalle = v_detalle, datos = p_datos, actualizado_en = now(), visto_en = null,
         entorno_id = coalesce(v_entorno, f.entorno_id)
   where f.id = p_id and f.tipo = p_tipo;
  if found then return; end if;
  if exists (select 1 from public.formatos_recibidos f where f.id = p_id) then
    raise exception 'Formato no válido';
  end if;
  -- Freno contra envíos masivos: como mucho 60 formatos nuevos por hora entre todos.
  if (select count(*) from public.formatos_recibidos f where f.creado_en > now() - interval '1 hour') >= 60 then
    raise exception 'Llegaron demasiados formatos en poco tiempo. Inténtalo más tarde.';
  end if;
  insert into public.formatos_recibidos (id, tipo, nombre, detalle, datos, entorno_id)
  values (p_id, p_tipo, v_nombre, v_detalle, p_datos, v_entorno)
  on conflict (id) do nothing;
end;
$$;

-- Lista del entorno en el que trabaja el administrador (sin los datos ni la firma).
create or replace function public.formatos_lista()
returns table (id uuid, tipo text, nombre text, detalle text, creado_en timestamptz, actualizado_en timestamptz, visto_en timestamptz)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.es_admin() then
    raise exception 'Solo el administrador ve los formatos recibidos';
  end if;
  return query
    select f.id, f.tipo, f.nombre, f.detalle, f.creado_en, f.actualizado_en, f.visto_en
    from public.formatos_recibidos f
    where f.entorno_id = public.entorno_actual()
    order by f.actualizado_en desc
    limit 500;
end;
$$;

-- Número de formatos sin ver del entorno en el que trabaja (campanita y panel); 0 para quien no es administrador.
create or replace function public.formatos_sin_ver()
returns integer
language sql
stable
security definer
set search_path = ''
as $$
  select case when public.es_admin()
    then (select count(*)::integer from public.formatos_recibidos f
          where f.visto_en is null and f.entorno_id = public.entorno_actual())
    else 0 end;
$$;

create or replace function public.formato_datos(p_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  d jsonb;
  e uuid;
begin
  select f.datos, f.entorno_id into d, e from public.formatos_recibidos f where f.id = p_id;
  if d is null then
    raise exception 'Ese formato ya no existe';
  end if;
  if not public.admin_de(e) then
    raise exception 'Solo el administrador de este programa ve este formato';
  end if;
  return d;
end;
$$;

create or replace function public.formatos_marcar_vistos(p_ids uuid[])
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.es_admin() then
    raise exception 'Solo el administrador ve los formatos recibidos';
  end if;
  update public.formatos_recibidos f set visto_en = now()
   where f.id = any(p_ids) and f.visto_en is null and public.admin_de(f.entorno_id);
end;
$$;

create or replace function public.formato_borrar(p_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.es_admin() then
    raise exception 'Solo el administrador ve los formatos recibidos';
  end if;
  delete from public.formatos_recibidos f where f.id = p_id and public.admin_de(f.entorno_id);
end;
$$;

-- ---------- 3. Permisos ----------
revoke execute on function public.formato_entorno(text) from public, anon, authenticated;
revoke execute on function public.formato_ajustes(text, text) from public;
revoke execute on function public.formato_guardar_ajustes(text, text, jsonb) from public, anon;
revoke execute on function public.formato_enviar(uuid, text, text, text, jsonb, text) from public;
grant execute on function public.formato_ajustes(text, text) to anon, authenticated;
grant execute on function public.formato_guardar_ajustes(text, text, jsonb) to authenticated;
grant execute on function public.formato_enviar(uuid, text, text, text, jsonb, text) to anon, authenticated;

notify pgrst, 'reload schema';

commit;
