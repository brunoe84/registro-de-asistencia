-- Historial de asistencia: deshacer una sesión de cambios y conservar 120 días.
-- Requiere 0046 aplicada antes.
--
-- * historial_clase() devuelve además el id del cambio y del alumno.
-- * deshacer_historial(): vuelve cada marca al valor que tenía antes de esos cambios, solo si nadie la
--   cambió después (si cambió, se omite para no pisar lo más reciente). Lo deshecho queda también en el
--   historial. Las fechas de periodos cerrados no se tocan.
-- * Se borran solos los cambios con más de 120 días.

begin;

drop function if exists public.historial_clase(uuid, integer);
create or replace function public.historial_clase(clase uuid, limite integer default 3000)
returns table (id bigint, creado_en timestamptz, usuario_id uuid, quien text, rol text, alumno_id uuid, alumno text, fecha date, antes text, despues text)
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
    select h.id, h.creado_en, h.usuario_id, h.quien, h.rol, h.alumno_id, h.alumno, h.fecha, h.antes, h.despues
    from public.asistencia_historial h
    where h.clase_id = clase and h.creado_en > now() - interval '120 days'
    order by h.creado_en desc, h.id desc
    limit greatest(1, least(coalesce(limite, 3000), 10000));
end;
$$;

create or replace function public.deshacer_historial(clase uuid, ids bigint[])
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  h record;
  actual text;
  ok integer := 0;
  omitidas integer := 0;
  bloqueadas integer := 0;
  hechos text[] := '{}';
begin
  if not public.puede_usar_clase(clase) then
    raise exception 'No tienes acceso a esta clase' using errcode = '42501';
  end if;
  -- Del más reciente al más antiguo; cada alumno y fecha se deshace una sola vez (al valor más antiguo de la sesión).
  for h in
    select distinct on (x.alumno_id, x.fecha) x.alumno_id, x.fecha,
      (select y.antes from public.asistencia_historial y where y.id = any(ids) and y.clase_id = clase and y.alumno_id = x.alumno_id and y.fecha = x.fecha order by y.id asc limit 1) as antes,
      (select y.despues from public.asistencia_historial y where y.id = any(ids) and y.clase_id = clase and y.alumno_id = x.alumno_id and y.fecha = x.fecha order by y.id desc limit 1) as despues
    from public.asistencia_historial x
    where x.id = any(ids) and x.clase_id = clase and x.alumno_id is not null
  loop
    if not exists (select 1 from public.clase_alumnos a where a.id = h.alumno_id and a.clase_id = clase) then
      omitidas := omitidas + 1; continue;
    end if;
    select s.estado into actual from public.asistencia s where s.alumno_id = h.alumno_id and s.fecha = h.fecha;
    if actual is distinct from h.despues then
      omitidas := omitidas + 1; continue;   -- alguien la cambió después: no se pisa
    end if;
    begin
      if h.antes is null then
        delete from public.asistencia s where s.alumno_id = h.alumno_id and s.fecha = h.fecha;
      else
        insert into public.asistencia (clase_id, alumno_id, fecha, estado) values (clase, h.alumno_id, h.fecha, h.antes)
        on conflict (alumno_id, fecha) do update set estado = excluded.estado, marcado_por = auth.uid(), actualizado_en = now();
      end if;
      ok := ok + 1;
    exception when others then
      bloqueadas := bloqueadas + 1;         -- por ejemplo, periodo cerrado
    end;
  end loop;
  return jsonb_build_object('restauradas', ok, 'omitidas', omitidas, 'bloqueadas', bloqueadas);
end;
$$;

-- Limpieza: de vez en cuando, al registrar un cambio, se borran los de más de 120 días.
create or replace function public.historial_limpiar()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if random() < 0.002 then
    delete from public.asistencia_historial h where h.creado_en < now() - interval '120 days';
  end if;
  return null;
end;
$$;
drop trigger if exists historial_limpiar on public.asistencia_historial;
create trigger historial_limpiar after insert on public.asistencia_historial
  for each statement execute function public.historial_limpiar();

revoke execute on function public.historial_limpiar() from public, anon, authenticated;
revoke execute on function public.historial_clase(uuid, integer) from public, anon;
grant execute on function public.historial_clase(uuid, integer) to authenticated;
revoke execute on function public.deshacer_historial(uuid, bigint[]) from public, anon;
grant execute on function public.deshacer_historial(uuid, bigint[]) to authenticated;

notify pgrst, 'reload schema';

commit;
