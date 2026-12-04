-- Class Roll en varios Excel por rango de fechas ("SEM 1 (3 ago al 24 ago)", "SEM 2 (25 ago al 25 set)"…):
-- la app ahora junta la misma clase de todos los archivos en una sola fila de wise_clases. Antes cada archivo
-- quedaba aparte (clave, clave#2, clave#3…), con la asistencia partida y clases repetidas por crear o vincular.
--
-- limpiar_wise_fragmentos(bases): para cada clase que la app acaba de guardar completa, borra sus pedazos viejos
-- (clave#N con N mayor que las clases con esa misma clave dentro de un mismo Excel, que sí son distintas).
-- * La clase completa queda vinculada con la clase de la app que más se usa (con asistencia, con maestros que la
--   adoptaron) y, a igualdad, con el vínculo hecho a mano antes que el automático o el creado desde Wise.
-- * Otra clase de la app vinculada a un pedazo, que la app creó sola desde Wise y en la que nadie marcó asistencia
--   ni la adoptó, era una copia: se borra. Si tiene asistencia o maestros, no se toca (queda sin vincular y se avisa).
-- Requiere 0030 y 0038 aplicadas antes.

begin;

create or replace function public.limpiar_wise_fragmentos(bases jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  b record;
  r record;
  base_row public.wise_clases;
  frag text[];
  elegido uuid;
  elegido_vinculo text;
  mejor integer;
  puntos integer;
  n integer;
  borradas integer := 0;
  clases_borradas integer := 0;
  sueltas jsonb := '[]'::jsonb;
begin
  if not public.es_admin() then
    raise exception 'Solo el administrador' using errcode = '42501';
  end if;
  for b in
    select x ->> 'base' as base, greatest(coalesce(nullif(x ->> 'max', '')::integer, 1), 1) as mx
    from jsonb_array_elements(coalesce(bases, '[]'::jsonb)) x
    where coalesce(x ->> 'base', '') <> '' and position('#' in x ->> 'base') = 0
  loop
    select * into base_row from public.wise_clases w where w.clave = b.base;
    if not found or not public.admin_ve(base_row.estaca, base_row.programa) then
      continue;
    end if;
    -- Pedazos de esta misma clase guardados aparte que esta lectura ya no produce.
    select coalesce(array_agg(w.clave), '{}') into frag
    from public.wise_clases w
    where left(w.clave, length(b.base) + 1) = b.base || '#'
      and (case when substr(w.clave, length(b.base) + 2) ~ '^[0-9]{1,6}$'
                then substr(w.clave, length(b.base) + 2)::integer else 0 end) > b.mx;
    if cardinality(frag) = 0 then
      continue;
    end if;

    -- La clase de la app que se queda con el Class Roll completo.
    elegido := null; elegido_vinculo := ''; mejor := -1;
    for r in
      select w.clave, w.clase_id, w.vinculo from public.wise_clases w
      where w.clase_id is not null and (w.clave = b.base or w.clave = any(frag))
      order by w.clave
    loop
      puntos := (case when exists (select 1 from public.asistencia a where a.clase_id = r.clase_id) then 8 else 0 end)
              + (case when exists (select 1 from public.clase_accesos a where a.clase_id = r.clase_id) then 4 else 0 end)
              + (case r.vinculo when 'manual' then 3 when 'auto' then 2 when 'creada' then 1 else 0 end);
      if puntos > mejor then
        mejor := puntos; elegido := r.clase_id; elegido_vinculo := r.vinculo;
      end if;
    end loop;

    -- Las otras clases de la app vinculadas a esta clase de Wise.
    for r in
      select w.clave, w.clase_id, w.vinculo, w.maestro, w.horario, w.curso from public.wise_clases w
      where w.clase_id is not null and w.clase_id is distinct from elegido and (w.clave = b.base or w.clave = any(frag))
    loop
      update public.wise_clases w set clase_id = null, vinculo = '' where w.clave = r.clave;
      if r.vinculo = 'creada' and public.admin_ve_clase(r.clase_id)
         and not exists (select 1 from public.asistencia a where a.clase_id = r.clase_id)
         and not exists (select 1 from public.clase_accesos a where a.clase_id = r.clase_id) then
        begin
          delete from public.clases c where c.id = r.clase_id;
          clases_borradas := clases_borradas + 1;
        exception when others then
          sueltas := sueltas || jsonb_build_object('clase', r.clase_id, 'maestro', r.maestro, 'horario', r.horario, 'curso', r.curso,
            'codigo', (select c.codigo from public.clases c where c.id = r.clase_id));
        end;
      else
        sueltas := sueltas || jsonb_build_object('clase', r.clase_id, 'maestro', r.maestro, 'horario', r.horario, 'curso', r.curso,
          'codigo', (select c.codigo from public.clases c where c.id = r.clase_id));
      end if;
    end loop;

    -- Los pedazos se borran y la clase completa queda con el vínculo elegido.
    update public.wise_clases w set clase_id = null, vinculo = '' where w.clave = any(frag);
    delete from public.wise_clases w where w.clave = any(frag);
    get diagnostics n = row_count;
    borradas := borradas + n;
    if elegido is not null then
      update public.wise_clases w
         set clase_id = elegido, vinculo = coalesce(nullif(elegido_vinculo, ''), 'auto'), ignorada = false
       where w.clave = b.base;
    end if;
  end loop;
  return jsonb_build_object('borradas', borradas, 'clases_borradas', clases_borradas, 'sueltas', sueltas);
end;
$$;

revoke execute on function public.limpiar_wise_fragmentos(jsonb) from public, anon;
grant execute on function public.limpiar_wise_fragmentos(jsonb) to authenticated;

notify pgrst, 'reload schema';

commit;
