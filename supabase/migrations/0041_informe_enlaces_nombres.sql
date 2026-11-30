-- Informe para presidentes: el administrador decide, enlace por enlace, si muestra los nombres
-- detrás de cada número (tocar un número o una barra). Requiere 0040 aplicada antes.
--
-- * Por defecto los enlaces NO muestran nombres.
-- * El enlace de una estaca solo entrega los nombres de esa estaca; el del programa, los de todas.
-- * Solo nombres (sin edades ni fechas), los mismos que ve el administrador.
-- * Al cambiar el enlace (renovar), el nuevo vuelve a empezar sin nombres.

begin;

alter table public.informe_enlaces add column if not exists con_nombres boolean not null default false;

-- Igual que en 0040, y además "nombres": { estaca: true/false }.
create or replace function public.enlaces_informe(renovar text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  e uuid := public.entorno_actual();
  k text;
begin
  if not public.es_admin() or e is null then
    raise exception 'Solo el administrador puede ver los enlaces del informe';
  end if;
  if renovar is not null then
    delete from public.informe_enlaces l where l.entorno_id = e and l.estaca = renovar;
  end if;
  for k in
    select '*'
    union select es.estaca from public.entorno_estacas es where es.entorno_id = e
    union select i.estaca from public.informe_estacas i where i.entorno_id = e and i.estaca <> '*'
  loop
    insert into public.informe_enlaces (entorno_id, estaca, clave)
    values (e, k, substr(replace(pg_catalog.gen_random_uuid()::text, '-', ''), 1, 16))
    on conflict (entorno_id, estaca) do nothing;
  end loop;
  return (
    select jsonb_build_object('programa', en.programa,
      'enlaces', coalesce((select jsonb_object_agg(l.estaca, l.clave) from public.informe_enlaces l where l.entorno_id = e), '{}'::jsonb),
      'nombres', coalesce((select jsonb_object_agg(l.estaca, l.con_nombres) from public.informe_enlaces l where l.entorno_id = e), '{}'::jsonb))
    from public.entornos en where en.id = e
  );
end;
$$;

-- Administrador: activa o quita los nombres de un enlace de su entorno.
create or replace function public.nombres_enlace_informe(estaca_enlace text, activar boolean)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  e uuid := public.entorno_actual();
begin
  if not public.es_admin() or e is null then
    raise exception 'Solo el administrador puede cambiar los enlaces del informe';
  end if;
  update public.informe_enlaces l set con_nombres = activar where l.entorno_id = e and l.estaca = estaca_enlace;
  return found;
end;
$$;

-- Con la clave: el informe de esa estaca (o de todas). Los nombres solo si el enlace los tiene activados,
-- y solo los de las estacas que cubre el enlace.
create or replace function public.informe_publico(clave_enlace text)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'entorno', l.entorno_id,
    'programa', en.programa,
    'estaca', l.estaca,
    'con_nombres', l.con_nombres,
    'filas', coalesce((
      select jsonb_agg(
        jsonb_build_object('estaca', i.estaca, 'datos', i.datos, 'cabecera', i.cabecera, 'actualizado_en', i.actualizado_en)
        || (case when l.con_nombres and i.estaca <> '*' then jsonb_build_object('nombres', i.nombres) else '{}'::jsonb end))
      from public.informe_estacas i
      where i.entorno_id = l.entorno_id and (l.estaca = '*' or i.estaca = l.estaca or i.estaca = '*')
    ), '[]'::jsonb))
  from public.informe_enlaces l
  join public.entornos en on en.id = l.entorno_id and en.estado = 'activo'
  where l.clave = clave_enlace;
$$;

revoke all on function public.nombres_enlace_informe(text, boolean) from public, anon;
grant execute on function public.nombres_enlace_informe(text, boolean) to authenticated;
revoke all on function public.enlaces_informe(text) from public, anon;
grant execute on function public.enlaces_informe(text) to authenticated;
revoke all on function public.informe_publico(text) from public;
grant execute on function public.informe_publico(text) to anon, authenticated;

commit;

notify pgrst, 'reload schema';
