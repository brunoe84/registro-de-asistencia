-- Año nuevo: la limpieza conserva los periodos que el administrador ya creó para el año siguiente
-- (Periodos y feriados → Agregar periodo). Requiere 0043 aplicada antes.
--
-- * Se quitan solo los periodos que terminaron en el año que se limpia (o antes).
-- * Si a un programa no le queda ningún periodo, quedan sus nombres en blanco (como hacía 0043).
-- * Todo lo demás es igual que en 0043.

begin;

create or replace function public.limpiar_anio(anio integer)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  ent uuid := public.entorno_actual();
  fin_anio date := make_date(anio, 12, 31);
  pend integer;
  n_clases integer;
  n_wise integer;
begin
  if not public.es_admin() or ent is null then
    raise exception 'Solo el administrador' using errcode = '42501';
  end if;
  if anio >= extract(year from now())::integer then
    raise exception 'Solo se puede limpiar un año que ya terminó';
  end if;
  select count(*) into pend from public.inscripciones i join public.clases c on c.id = i.clase_id
    where i.atendida_en is null and public.en_entorno(c.estaca, c.programa) and coalesce(c.fin, c.inicio, c.creado_en::date) <= fin_anio;
  if pend > 0 then
    return jsonb_build_object('estado', 'inscripciones', 'pendientes', pend);
  end if;

  -- El bloqueo de periodos cerrados (0042) no impide borrar la asistencia del año.
  perform set_config('app.limpieza_anio', '1', true);

  delete from public.wise_clases w
    where public.en_entorno(w.estaca, w.programa) and coalesce((select max(f) from unnest(w.fechas) f), w.actualizado_en::date) <= fin_anio;
  get diagnostics n_wise = row_count;

  delete from public.clases c
    where public.en_entorno(c.estaca, c.programa) and coalesce(c.fin, c.inicio, c.creado_en::date) <= fin_anio;
  get diagnostics n_clases = row_count;

  -- Periodos: se conservan los del año nuevo (inicio después del año limpiado). Si no queda ninguno,
  -- los nombres en blanco. Los feriados propios del año que terminó se quitan.
  update public.entornos e set ajustes = jsonb_set(
      jsonb_set(coalesce(e.ajustes, '{}'::jsonb), '{periods}', (
        select coalesce(jsonb_object_agg(pr.key, coalesce(
          (select jsonb_agg(p order by p ->> 's')
             from jsonb_array_elements(case when jsonb_typeof(pr.value) = 'array' then pr.value else '[]'::jsonb end) p
             where coalesce(p ->> 's', '') > fin_anio::text),
          (select coalesce(jsonb_agg(jsonb_build_object('n', coalesce(p ->> 'n', ''), 's', '', 'e', '')), '[]'::jsonb)
             from jsonb_array_elements(case when jsonb_typeof(pr.value) = 'array' then pr.value else '[]'::jsonb end) p
             where coalesce(p ->> 's', '') <= fin_anio::text))), '{}'::jsonb)
        from jsonb_each(case when jsonb_typeof(e.ajustes -> 'periods') = 'object' then e.ajustes -> 'periods' else '{}'::jsonb end) pr)),
      '{holidays}', coalesce((select jsonb_agg(h) from jsonb_array_elements(case when jsonb_typeof(e.ajustes -> 'holidays') = 'array' then e.ajustes -> 'holidays' else '[]'::jsonb end) h
        where coalesce(h ->> 'd', '') > fin_anio::text), '[]'::jsonb))
    where e.id = ent;

  perform set_config('app.limpieza_anio', '', true);
  return jsonb_build_object('estado', 'ok', 'clases', n_clases, 'wise', n_wise,
    'ajustes', (select e.ajustes from public.entornos e where e.id = ent));
end;
$$;

revoke all on function public.limpiar_anio(integer) from public, anon;
grant execute on function public.limpiar_anio(integer) to authenticated;

commit;

notify pgrst, 'reload schema';
