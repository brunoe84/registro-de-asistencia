-- Avisos masivos (campanita): el administrador de un entorno envía un mensaje a todos los maestros
-- (y colaboradores) de sus clases, o solo a un programa o a una estaca. Cada maestro ve los avisos de los
-- entornos de sus clases; se registra quién los vio. Requiere 0036 y 0038 aplicadas antes.

begin;

create table if not exists public.avisos (
  id uuid primary key default gen_random_uuid(),
  entorno_id uuid not null default public.entorno_actual() references public.entornos (id) on delete cascade,
  texto text not null check (length(btrim(texto)) between 1 and 2000),
  tipo text not null default 'aviso' check (tipo in ('felicitacion', 'urgente', 'recordatorio', 'aviso')),
  programa text not null default '' check (programa in ('', 'S', 'I')),
  estaca text not null default '',
  creado_por uuid default auth.uid(),
  creado_en timestamptz not null default now(),
  borrado_en timestamptz
);
create index if not exists avisos_entorno on public.avisos (entorno_id, creado_en desc);

create table if not exists public.avisos_vistos (
  aviso_id uuid not null references public.avisos (id) on delete cascade,
  usuario_id uuid not null,
  visto_en timestamptz not null default now(),
  primary key (aviso_id, usuario_id)
);

alter table public.avisos enable row level security;
alter table public.avisos_vistos enable row level security;
revoke all on public.avisos, public.avisos_vistos from anon, authenticated;

-- Destinatarios de un aviso: quienes tienen acceso vigente a una clase del entorno (y del programa / estaca).
create or replace function public.aviso_para(v public.avisos, usuario uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.clase_accesos a
    join public.clases c on c.id = a.clase_id
    join public.entorno_estacas x on x.entorno_id = v.entorno_id and x.nucleo = public.nucleo_estaca(c.estaca) and x.programa = c.programa
    where a.usuario_id = usuario and (a.vence_en is null or a.vence_en > now())
      and (v.programa = '' or c.programa = v.programa)
      and (v.estaca = '' or public.nucleo_estaca(c.estaca) = public.nucleo_estaca(v.estaca))
  );
$$;

create or replace function public.mis_avisos()
returns table (id uuid, texto text, tipo text, creado_en timestamptz, programa text, estaca text, entorno text, visto boolean)
language sql
stable
security definer
set search_path = ''
as $$
  select v.id, v.texto, v.tipo, v.creado_en, v.programa, v.estaca, e.programa,
    exists (select 1 from public.avisos_vistos s where s.aviso_id = v.id and s.usuario_id = auth.uid())
  from public.avisos v join public.entornos e on e.id = v.entorno_id and e.estado = 'activo'
  where auth.uid() is not null and v.borrado_en is null and v.creado_en > now() - interval '90 days'
    and public.aviso_para(v, auth.uid())
  order by v.creado_en desc
  limit 30;
$$;

create or replace function public.marcar_avisos_vistos(ids uuid[])
returns void
language sql
security definer
set search_path = ''
as $$
  insert into public.avisos_vistos (aviso_id, usuario_id)
  select v.id, auth.uid() from public.avisos v
  where auth.uid() is not null and v.id = any(coalesce(ids, '{}')) and public.aviso_para(v, auth.uid())
  on conflict do nothing;
$$;

create or replace function public.enviar_aviso(texto text, tipo text default 'aviso', programa text default '', estaca text default '')
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  ent uuid := public.entorno_actual();
  r uuid;
begin
  if not public.es_admin() or ent is null then
    raise exception 'Solo el administrador' using errcode = '42501';
  end if;
  insert into public.avisos (entorno_id, texto, tipo, programa, estaca)
  values (ent, btrim(texto), coalesce(nullif(tipo, ''), 'aviso'), coalesce(programa, ''), coalesce(estaca, ''))
  returning id into r;
  return r;
end;
$$;

-- Avisos enviados en el entorno actual, con cuántos destinatarios tienen y cuántos los vieron.
create or replace function public.avisos_admin()
returns table (id uuid, texto text, tipo text, creado_en timestamptz, programa text, estaca text, destinatarios bigint, vistos bigint)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  ent uuid := public.entorno_actual();
begin
  if not public.es_admin() or ent is null then
    raise exception 'Solo el administrador' using errcode = '42501';
  end if;
  return query
    select v.id, v.texto, v.tipo, v.creado_en, v.programa, v.estaca,
      (select count(distinct a.usuario_id) from public.clase_accesos a where public.aviso_para(v, a.usuario_id)),
      (select count(*) from public.avisos_vistos s where s.aviso_id = v.id)
    from public.avisos v
    where v.entorno_id = ent and v.borrado_en is null and v.creado_en > now() - interval '90 days'
    order by v.creado_en desc
    limit 30;
end;
$$;

create or replace function public.borrar_aviso(aviso uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not public.es_admin() then
    raise exception 'Solo el administrador' using errcode = '42501';
  end if;
  update public.avisos v set borrado_en = now() where v.id = aviso and public.admin_de(v.entorno_id);
end;
$$;

revoke execute on function public.aviso_para(public.avisos, uuid) from public, anon, authenticated;
revoke execute on function public.mis_avisos() from public, anon;
revoke execute on function public.marcar_avisos_vistos(uuid[]) from public, anon;
revoke execute on function public.enviar_aviso(text, text, text, text) from public, anon;
revoke execute on function public.avisos_admin() from public, anon;
revoke execute on function public.borrar_aviso(uuid) from public, anon;
grant execute on function public.mis_avisos() to authenticated;
grant execute on function public.marcar_avisos_vistos(uuid[]) to authenticated;
grant execute on function public.enviar_aviso(text, text, text, text) to authenticated;
grant execute on function public.avisos_admin() to authenticated;
grant execute on function public.borrar_aviso(uuid) to authenticated;

notify pgrst, 'reload schema';

commit;
