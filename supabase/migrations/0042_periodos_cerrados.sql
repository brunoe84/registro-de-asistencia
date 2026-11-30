-- Periodos cerrados: el administrador cierra un periodo (Periodos y feriados → Cerrar periodo).
-- Requiere 0036 y 0038 aplicadas antes.
--
-- * El cierre se guarda en los ajustes del entorno: periods.S[i].c / periods.I[i].c = fecha y hora del cierre.
-- * Las clases siguen visibles (maestros y administrador, solo para consultar), pero la asistencia de las
--   fechas de un periodo cerrado ya no se puede marcar, cambiar ni borrar. Si una clase continúa en el
--   periodo siguiente, sus fechas nuevas se marcan normalmente.
-- * Para corregir algo, el administrador reabre el periodo.
-- * La limpieza de fin de año (se borran las clases del año) pasa por encima de este bloqueo.

begin;

-- ¿La fecha f de la clase cae en un periodo cerrado de su entorno?
create or replace function public.en_periodo_cerrado(clase uuid, f date)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.clases c
    join public.entornos e on e.id = public.entorno_de_clase(c.id)
    cross join lateral jsonb_array_elements(
      case when jsonb_typeof(e.ajustes -> 'periods' -> c.programa) = 'array' then e.ajustes -> 'periods' -> c.programa else '[]'::jsonb end) p
    where c.id = en_periodo_cerrado.clase
      and coalesce(p ->> 'c', '') <> ''
      and coalesce(p ->> 's', '') ~ '^\d{4}-\d\d-\d\d$'
      and coalesce(p ->> 'e', '') ~ '^\d{4}-\d\d-\d\d$'
      and en_periodo_cerrado.f between (p ->> 's')::date and (p ->> 'e')::date
  );
$$;

create or replace function public.asistencia_periodo_cerrado()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  -- La limpieza de fin de año borra las clases (y su asistencia) aunque el periodo esté cerrado.
  if coalesce(current_setting('app.limpieza_anio', true), '') = '1' then
    return coalesce(new, old);
  end if;
  if tg_op in ('UPDATE', 'DELETE') and public.en_periodo_cerrado(old.clase_id, old.fecha) then
    raise exception 'periodo_cerrado: el periodo de esta fecha está cerrado' using errcode = 'P0001';
  end if;
  if tg_op in ('INSERT', 'UPDATE') and public.en_periodo_cerrado(new.clase_id, new.fecha) then
    raise exception 'periodo_cerrado: el periodo de esta fecha está cerrado' using errcode = 'P0001';
  end if;
  return coalesce(new, old);
end;
$$;

drop trigger if exists asistencia_periodo_cerrado on public.asistencia;
create trigger asistencia_periodo_cerrado
  before insert or update or delete on public.asistencia
  for each row execute function public.asistencia_periodo_cerrado();

revoke all on function public.en_periodo_cerrado(uuid, date) from public, anon;
grant execute on function public.en_periodo_cerrado(uuid, date) to authenticated;

commit;

notify pgrst, 'reload schema';
