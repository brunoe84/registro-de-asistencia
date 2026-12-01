-- Historial de cambios de la asistencia de cada clase (Compartir → Historial de cambios).
-- Cada marca que se pone, cambia o borra queda registrada: quién (nombre y rol), cuándo, alumno,
-- fecha de clase, valor anterior y nuevo. No se registra lo que se borra junto con un alumno o una
-- clase (por ejemplo, la limpieza de fin de año). Solo lo ven quienes tienen acceso a la clase.

begin;

create table if not exists public.asistencia_historial (
  id bigint generated always as identity primary key,
  clase_id uuid not null,
  alumno_id uuid,
  alumno text not null default '',
  fecha date not null,
  antes text,
  despues text,
  usuario_id uuid,
  quien text not null default '',
  rol text not null default '',
  creado_en timestamptz not null default now()
);
create index if not exists asistencia_historial_clase on public.asistencia_historial (clase_id, creado_en desc);
alter table public.asistencia_historial enable row level security;
revoke all on public.asistencia_historial from anon, authenticated;

create or replace function public.historial_asistencia()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  c uuid := case when tg_op = 'DELETE' then old.clase_id else new.clase_id end;
  a uuid := case when tg_op = 'DELETE' then old.alumno_id else new.alumno_id end;
  u uuid := auth.uid();
  n text;
  q text := '';
  r text := '';
begin
  if tg_op = 'UPDATE' and new.estado is not distinct from old.estado and new.fecha = old.fecha then
    return null;
  end if;
  -- Alumno o clase borrados (se van sus marcas en cascada): no se registra.
  select x.nombre into n from public.clase_alumnos x where x.id = a;
  if n is null then
    return null;
  end if;
  if u is not null then
    select coalesce(p.nombre, '') into q from public.perfiles p where p.id = u;
    r := case when public.es_admin() then 'administrador'
              else coalesce((select x.tipo from public.clase_accesos x where x.clase_id = c and x.usuario_id = u
                             order by (x.tipo = 'titular') desc limit 1), '') end;
  else
    r := 'sistema';
  end if;
  insert into public.asistencia_historial (clase_id, alumno_id, alumno, fecha, antes, despues, usuario_id, quien, rol)
  values (c, a, n, case when tg_op = 'DELETE' then old.fecha else new.fecha end,
          case when tg_op = 'INSERT' then null else old.estado end,
          case when tg_op = 'DELETE' then null else new.estado end,
          u, coalesce(q, ''), r);
  return null;
end;
$$;
drop trigger if exists historial_asistencia on public.asistencia;
create trigger historial_asistencia after insert or update or delete on public.asistencia
  for each row execute function public.historial_asistencia();

-- Historial de una clase (lo más reciente primero).
create or replace function public.historial_clase(clase uuid, limite integer default 3000)
returns table (creado_en timestamptz, usuario_id uuid, quien text, rol text, alumno text, fecha date, antes text, despues text)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not public.puede_usar_clase(clase) then
    raise exception 'No tienes acceso a esta clase' using errcode = '42501';
  end if;
  return query
    select h.creado_en, h.usuario_id, h.quien, h.rol, h.alumno, h.fecha, h.antes, h.despues
    from public.asistencia_historial h
    where h.clase_id = clase
    order by h.creado_en desc, h.id desc
    limit greatest(1, least(coalesce(limite, 3000), 10000));
end;
$$;

revoke execute on function public.historial_asistencia() from public, anon, authenticated;
revoke execute on function public.historial_clase(uuid, integer) from public, anon;
grant execute on function public.historial_clase(uuid, integer) to authenticated;

notify pgrst, 'reload schema';

commit;
