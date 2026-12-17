-- Progreso de maestro: los alumnos y los presentes de las clases de la app en un periodo, en una sola consulta.
--
-- Antes la app los leía de "clase_alumnos" y "asistencia" por páginas de 1000 filas, y el permiso (RLS)
-- se revisaba fila por fila (puede_usar_clase → tiene_acceso + admin_ve_clase, con varias uniones). Con
-- muchas clases en el periodo el servidor cortaba la consulta: "canceling statement due to statement timeout".
-- Aquí el permiso se revisa una sola vez por clase y el resultado llega junto:
--   { "alumnos": [ { id, clase_id, nombre, agregado_en, retirado_en } ], "marcas": { alumno_id: [fechas] } }
-- Solo el administrador que ve esas clases (admin_ve_clase); a los demás les llega vacío.

begin;

create or replace function public.progreso_asistencia(p_clases uuid[], p_desde date, p_hasta date)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  with ok as (
    select c.id from public.clases c
    where c.id = any(p_clases) and public.admin_ve_clase(c.id)
  )
  select jsonb_build_object(
    'alumnos', coalesce((
      select jsonb_agg(jsonb_build_object('id', a.id, 'clase_id', a.clase_id, 'nombre', a.nombre,
        'agregado_en', a.agregado_en, 'retirado_en', a.retirado_en) order by a.id)
      from public.clase_alumnos a join ok on ok.id = a.clase_id), '[]'::jsonb),
    'marcas', coalesce((
      select jsonb_object_agg(x.alumno_id, x.fechas)
      from (
        select m.alumno_id, jsonb_agg(m.fecha order by m.fecha) as fechas
        from public.asistencia m join ok on ok.id = m.clase_id
        where m.fecha between p_desde and p_hasta and m.estado in ('P', 'T', 'M')
        group by m.alumno_id
      ) x), '{}'::jsonb));
$$;

revoke all on function public.progreso_asistencia(uuid[], date, date) from public, anon;
grant execute on function public.progreso_asistencia(uuid[], date, date) to authenticated;

notify pgrst, 'reload schema';

commit;
