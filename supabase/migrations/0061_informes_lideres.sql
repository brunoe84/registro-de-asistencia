-- Progreso de maestro y Centros JAS para líderes, supervisores y maestros (según Ajustes → Accesos e informes).
-- Requiere 0038 y 0059 aplicadas antes.
--
-- * Estos dos informes se calculan en la app del administrador (Class Roll de Wise + asistencia de la app).
--   Al abrirlos, y cada pocas horas en segundo plano, su app guarda aquí SOLO los totales: por estaca (barrio '')
--   y por barrio. Nunca nombres de jóvenes; en Progreso, el nombre de cada maestro y sus números.
-- * Cada fila guarda varios periodos (datos.periodos.<clave>); al publicar se reemplaza solo el periodo enviado.
-- * Quien entra con un acceso ve la fila de su estaca o, si es obispo o presidente de rama, la de su barrio.
--
-- Se aplica una sola vez, completa (va dentro de una transacción: si algo falla, no cambia nada).

begin;

create table if not exists public.informes_lideres (
  entorno_id uuid not null references public.entornos (id) on delete cascade,
  informe text not null check (informe in ('progreso', 'jas')),
  estaca text not null,
  nucleo text not null,                         -- nucleo_estaca(estaca)
  barrio text not null default '',              -- '' = toda la estaca
  nbarrio text not null default '',             -- nucleo_barrio(barrio)
  datos jsonb not null default '{}'::jsonb,
  actualizado_en timestamptz not null default now(),
  primary key (entorno_id, informe, nucleo, nbarrio)
);
alter table public.informes_lideres enable row level security;
revoke all on public.informes_lideres from public, anon, authenticated;

-- Administrador: guarda los totales de su entorno. filas = [{ estaca, barrio, datos:{ periodos:{ <clave>:{…} } } }].
create or replace function public.publicar_informe_lideres(p_informe text, filas jsonb)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  e uuid := public.entorno_actual();
  f jsonb;
  k text;
  n text;
  b text;
  nb text;
  c integer := 0;
begin
  if not public.es_admin() or e is null then raise exception 'Solo el administrador' using errcode = '42501'; end if;
  if p_informe not in ('progreso', 'jas') then raise exception 'Informe no válido'; end if;
  if jsonb_typeof(filas) <> 'array' or jsonb_array_length(filas) > 3000 or octet_length(filas::text) > 8000000 then
    raise exception 'Datos no válidos';
  end if;
  for f in select * from jsonb_array_elements(filas) loop
    k := btrim(coalesce(f ->> 'estaca', ''));
    n := public.nucleo_estaca(k);
    if n = '' or not exists (select 1 from public.entorno_estacas x where x.entorno_id = e and x.nucleo = n) then continue; end if;
    b := left(btrim(coalesce(f ->> 'barrio', '')), 80);
    nb := case when b = '' then '' else public.nucleo_barrio(b) end;
    if b <> '' and nb = '' then continue; end if;
    if jsonb_typeof(f -> 'datos' -> 'periodos') is distinct from 'object' then continue; end if;
    insert into public.informes_lideres as il (entorno_id, informe, estaca, nucleo, barrio, nbarrio, datos, actualizado_en)
    values (e, p_informe, k, n, b, nb, jsonb_build_object('periodos', f -> 'datos' -> 'periodos'), now())
    on conflict (entorno_id, informe, nucleo, nbarrio) do update set
      estaca = excluded.estaca, barrio = excluded.barrio,
      datos = jsonb_build_object('periodos', coalesce(il.datos -> 'periodos', '{}'::jsonb) || (excluded.datos -> 'periodos')),
      actualizado_en = now();
    c := c + 1;
  end loop;
  return c;
end;
$$;

-- Quien tiene acceso: los totales de su estaca (o de su barrio). Sin datos todavía: datos null.
create or replace function public.informe_lider(p_entorno uuid, p_estaca text, p_informe text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  b text;
  r public.informes_lideres;
begin
  if p_informe not in ('progreso', 'jas') then raise exception 'Informe no válido'; end if;
  b := public.alcance_de(p_entorno, p_estaca, p_informe);
  if b is null then raise exception 'No tienes acceso a este informe' using errcode = '42501'; end if;
  select * into r from public.informes_lideres il
  where il.entorno_id = p_entorno and il.informe = p_informe and il.nucleo = public.nucleo_estaca(p_estaca)
    and il.nbarrio = case when b = '' then '' else public.nucleo_barrio(b) end;
  return jsonb_build_object(
    'programa', (select x.programa from public.entornos x where x.id = p_entorno),
    'estaca', coalesce(r.estaca, p_estaca), 'barrio', b,
    'actualizado_en', r.actualizado_en, 'datos', r.datos);
end;
$$;

revoke execute on function public.publicar_informe_lideres(text, jsonb) from public, anon;
grant execute on function public.publicar_informe_lideres(text, jsonb) to authenticated;
revoke execute on function public.informe_lider(uuid, text, text) from public, anon;
grant execute on function public.informe_lider(uuid, text, text) to authenticated;

commit;

notify pgrst, 'reload schema';
