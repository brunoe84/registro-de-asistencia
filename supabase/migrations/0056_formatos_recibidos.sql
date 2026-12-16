-- Formatos recibidos (Maestros y Supervisores): cuando un maestro o supervisor llena la solicitud de reembolso
-- o el OMSE en /maestros/<formato> y llega a la revisión final, el formulario guarda aquí una copia (lo que
-- escribió y su firma). Así el administrador general la ve en su panel y descarga el PDF aunque el maestro no
-- se lo envíe por WhatsApp. El PDF no se guarda: se vuelve a generar con el mismo formulario en el navegador
-- del administrador. Solo el administrador general ve estos formatos. Requiere 0036 aplicada antes.

begin;

create table if not exists public.formatos_recibidos (
  id uuid primary key,                        -- lo genera el navegador del maestro: uno por cada vez que llena el formato
  tipo text not null check (tipo in ('reembolso', 'omse')),
  nombre text not null check (char_length(nombre) between 1 and 160),
  detalle text not null default '' check (char_length(detalle) <= 300),
  datos jsonb not null,                       -- valores del formulario, firma y ubicación de la firma
  creado_en timestamptz not null default now(),
  actualizado_en timestamptz not null default now(),
  visto_en timestamptz                        -- cuándo lo descargó o marcó como visto el administrador
);
create index if not exists formatos_recibidos_fecha on public.formatos_recibidos (actualizado_en desc);

alter table public.formatos_recibidos enable row level security;
revoke all on public.formatos_recibidos from anon, authenticated;

-- Aviso en vivo (Realtime) al administrador general: solo las columnas del aviso, nunca los datos ni la firma.
grant select (id, tipo, nombre, detalle, creado_en, actualizado_en, visto_en) on public.formatos_recibidos to authenticated;
drop policy if exists "formatos: administrador general" on public.formatos_recibidos;
create policy "formatos: administrador general" on public.formatos_recibidos
  for select to authenticated using (public.es_general());
do $$
begin
  alter publication supabase_realtime add table public.formatos_recibidos;
exception when duplicate_object then null;
end $$;

-- El maestro (sin iniciar sesión) guarda su copia; si vuelve a la revisión con cambios, se actualiza la misma.
create or replace function public.formato_enviar(p_id uuid, p_tipo text, p_nombre text, p_detalle text, p_datos jsonb)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_nombre text := left(coalesce(nullif(btrim(regexp_replace(coalesce(p_nombre, ''), '\s+', ' ', 'g')), ''), 'Sin nombre'), 160);
  v_detalle text := left(btrim(regexp_replace(coalesce(p_detalle, ''), '\s+', ' ', 'g')), 300);
begin
  if p_id is null or p_tipo is null or p_tipo not in ('reembolso', 'omse') then
    raise exception 'Formato no válido';
  end if;
  if p_datos is null or jsonb_typeof(p_datos) <> 'object' or octet_length(p_datos::text) > 2000000 then
    raise exception 'Los datos del formato no son válidos o pesan demasiado';
  end if;
  update public.formatos_recibidos f
     set nombre = v_nombre, detalle = v_detalle, datos = p_datos, actualizado_en = now(), visto_en = null
   where f.id = p_id and f.tipo = p_tipo;
  if found then return; end if;
  if exists (select 1 from public.formatos_recibidos f where f.id = p_id) then
    raise exception 'Formato no válido';
  end if;
  -- Freno contra envíos masivos: como mucho 60 formatos nuevos por hora entre todos.
  if (select count(*) from public.formatos_recibidos f where f.creado_en > now() - interval '1 hour') >= 60 then
    raise exception 'Llegaron demasiados formatos en poco tiempo. Inténtalo más tarde.';
  end if;
  insert into public.formatos_recibidos (id, tipo, nombre, detalle, datos)
  values (p_id, p_tipo, v_nombre, v_detalle, p_datos)
  on conflict (id) do nothing;
end;
$$;

-- Lista para el panel del administrador general (sin los datos ni la firma).
create or replace function public.formatos_lista()
returns table (id uuid, tipo text, nombre text, detalle text, creado_en timestamptz, actualizado_en timestamptz, visto_en timestamptz)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.es_general() then
    raise exception 'Solo el administrador general ve los formatos recibidos';
  end if;
  return query
    select f.id, f.tipo, f.nombre, f.detalle, f.creado_en, f.actualizado_en, f.visto_en
    from public.formatos_recibidos f
    order by f.actualizado_en desc
    limit 500;
end;
$$;

-- Número de formatos sin ver (para la campanita y el panel); 0 para quien no es administrador general.
create or replace function public.formatos_sin_ver()
returns integer
language sql
stable
security definer
set search_path = ''
as $$
  select case when public.es_general()
    then (select count(*)::integer from public.formatos_recibidos f where f.visto_en is null)
    else 0 end;
$$;

-- Datos de un formato, para volver a generar su PDF.
create or replace function public.formato_datos(p_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  d jsonb;
begin
  if not public.es_general() then
    raise exception 'Solo el administrador general ve los formatos recibidos';
  end if;
  select f.datos into d from public.formatos_recibidos f where f.id = p_id;
  if d is null then
    raise exception 'Ese formato ya no existe';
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
  if not public.es_general() then
    raise exception 'Solo el administrador general ve los formatos recibidos';
  end if;
  update public.formatos_recibidos f set visto_en = now() where f.id = any(p_ids) and f.visto_en is null;
end;
$$;

create or replace function public.formato_borrar(p_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.es_general() then
    raise exception 'Solo el administrador general ve los formatos recibidos';
  end if;
  delete from public.formatos_recibidos f where f.id = p_id;
end;
$$;

revoke execute on function public.formato_enviar(uuid, text, text, text, jsonb) from public;
revoke execute on function public.formatos_lista() from public, anon;
revoke execute on function public.formatos_sin_ver() from public, anon;
revoke execute on function public.formato_datos(uuid) from public, anon;
revoke execute on function public.formatos_marcar_vistos(uuid[]) from public, anon;
revoke execute on function public.formato_borrar(uuid) from public, anon;
grant execute on function public.formato_enviar(uuid, text, text, text, jsonb) to anon, authenticated;
grant execute on function public.formatos_lista() to authenticated;
grant execute on function public.formatos_sin_ver() to authenticated;
grant execute on function public.formato_datos(uuid) to authenticated;
grant execute on function public.formatos_marcar_vistos(uuid[]) to authenticated;
grant execute on function public.formato_borrar(uuid) to authenticated;

notify pgrst, 'reload schema';

commit;
