-- Informe para presidentes: enlaces para compartir, de solo lectura.
-- Requiere 0034 y 0036 aplicadas antes.
--
-- * Cada entorno tiene un enlace fijo por estaca y uno de todo el programa (estaca '*').
-- * El enlace siempre muestra la última cuenta guardada en informe_estacas: al tocar Actualizar,
--   quien lo tenga abierto ve los números nuevos.
-- * Lleva una clave al azar: sin ella no se puede ver el informe (no basta con el nombre de la estaca).
-- * Solo entrega los totales y el encabezado. La columna "nombres" nunca sale por el enlace.
-- * El administrador puede cambiar un enlace: el anterior deja de funcionar.

begin;

create table if not exists public.informe_enlaces (
  entorno_id uuid not null references public.entornos (id) on delete cascade,
  estaca text not null,                     -- '*' = todas las estacas del programa
  clave text not null unique,
  creado_en timestamptz not null default now(),
  primary key (entorno_id, estaca)
);

alter table public.informe_enlaces enable row level security;
revoke all on public.informe_enlaces from anon, authenticated;

-- Administrador: los enlaces de su entorno actual (crea los que falten). Con "renovar" = estaca,
-- cambia la clave de ese enlace y el anterior deja de funcionar.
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
      'enlaces', coalesce((select jsonb_object_agg(l.estaca, l.clave) from public.informe_enlaces l where l.entorno_id = e), '{}'::jsonb))
    from public.entornos en where en.id = e
  );
end;
$$;

-- Cualquiera con la clave: el informe de esa estaca (o de todas), sin nombres.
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
    'filas', coalesce((
      select jsonb_agg(jsonb_build_object('estaca', i.estaca, 'datos', i.datos, 'cabecera', i.cabecera, 'actualizado_en', i.actualizado_en))
      from public.informe_estacas i
      where i.entorno_id = l.entorno_id and (l.estaca = '*' or i.estaca = l.estaca or i.estaca = '*')
    ), '[]'::jsonb))
  from public.informe_enlaces l
  join public.entornos en on en.id = l.entorno_id and en.estado = 'activo'
  where l.clave = clave_enlace;
$$;

revoke all on function public.enlaces_informe(text) from public, anon;
grant execute on function public.enlaces_informe(text) to authenticated;
revoke all on function public.informe_publico(text) from public;
grant execute on function public.informe_publico(text) to anon, authenticated;

commit;

notify pgrst, 'reload schema';
