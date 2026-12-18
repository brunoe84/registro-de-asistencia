-- Comentarios en el informe Graduados: el acceso con permiso «Comentar» (Ajustes → Accesos e informes)
-- deja una nota sobre un joven; el administrador la ve en Informes → Graduados y la marca como atendida.
-- Requiere 0055 y 0059 aplicadas antes.
--
-- * La nota sigue al joven por su nombre (año, programa, estaca y clave del nombre), así no se pierde
--   cuando el administrador vuelve a importar el Excel de la estaca (las filas cambian de id).
-- * Quién puede comentar se revisa aquí: permiso «comentar» (o «editar») en ese entorno y, para el
--   obispo o presidente de rama, solo jóvenes de su barrio.
-- * Las notas las ven el administrador y quienes pueden comentar en esa estaca o barrio. Nunca el enlace público.
--
-- Se aplica una sola vez, completa (va dentro de una transacción: si algo falla, no cambia nada).

begin;

create table if not exists public.graduados_comentarios (
  id uuid primary key default gen_random_uuid(),
  entorno_id uuid not null references public.entornos (id) on delete cascade,
  anio smallint not null,
  programa text not null,
  nucleo text not null,                       -- nucleo_estaca(estaca)
  clave text not null,                        -- clave_joven(apellidos, nombres)
  joven text not null default '',             -- "Apellidos, Nombres" al momento de comentar
  estaca text not null default '',
  barrio text not null default '',
  usuario_id uuid references public.perfiles (id) on delete set null,
  autor text not null default '',
  cargo text not null default '',             -- "Obispo · Los Álamos", "Presidente de estaca", "Supervisor"…
  celular text not null default '',
  texto text not null check (length(texto) between 1 and 1000),
  creado_en timestamptz not null default now(),
  atendido_en timestamptz
);
create index if not exists graduados_comentarios_joven on public.graduados_comentarios (entorno_id, anio, programa, nucleo, clave);
create index if not exists graduados_comentarios_pend on public.graduados_comentarios (entorno_id, atendido_en);
alter table public.graduados_comentarios enable row level security;
revoke all on public.graduados_comentarios from public, anon, authenticated;

-- Clave del nombre de un joven ("Pérez Soto", "Ana María" = "perez soto ana maria").
create or replace function public.clave_joven(apellidos text, nombres text)
returns text
language sql
immutable
parallel safe
set search_path = ''
as $$
  select btrim(regexp_replace(
           translate(lower(coalesce(apellidos, '') || ' ' || coalesce(nombres, '')), 'áéíóúüñàèìòùâêîôû', 'aeiouunaeiouaeiou'),
           '[^a-z0-9]+', ' ', 'g'));
$$;

-- ¿Puede comentar sobre un joven de esa estaca y barrio? Devuelve { acceso, cargo } o null.
-- Si tiene varios accesos, gana el de toda la estaca.
create or replace function public.puede_comentar_graduado(p_entorno uuid, p_estaca text, p_barrio text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  r jsonb;
  mejor jsonb := null;
  etiqueta text;
begin
  for r in select * from jsonb_array_elements(public.mis_alcances()) loop
    if (r ->> 'entorno')::uuid = p_entorno
       and public.nucleo_estaca(r ->> 'estaca') = public.nucleo_estaca(p_estaca)
       and coalesce(r -> 'informes' ->> 'graduados', 'no') in ('comentar', 'editar')
       and (coalesce(r ->> 'barrio', '') = '' or public.nucleo_barrio(r ->> 'barrio') = public.nucleo_barrio(p_barrio)) then
      etiqueta := case r ->> 'acceso'
        when 'lider_estaca' then 'Presidente de estaca'
        when 'lider_barrio' then (case when r ->> 'cargo' = 'rama' then 'Presidente de rama' else 'Obispo' end) || ' · ' || (r ->> 'barrio')
        when 'supervisor' then 'Supervisor'
        else 'Maestro' end;
      if mejor is null or (coalesce(r ->> 'barrio', '') = '' and r ->> 'acceso' in ('lider_estaca', 'supervisor')) then
        mejor := jsonb_build_object('acceso', r ->> 'acceso', 'cargo', etiqueta);
      end if;
    end if;
  end loop;
  return mejor;
end;
$$;

-- Comentarios de un joven (para quien puede comentar); "mio" marca los suyos.
create or replace function public.comentarios_de_joven(g public.graduados)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'autor', c.autor, 'cargo', c.cargo, 'texto', c.texto,
      'creado_en', c.creado_en, 'atendido', c.atendido_en is not null, 'mio', c.usuario_id = auth.uid())
    order by c.creado_en), '[]'::jsonb)
  from public.graduados_comentarios c
  where c.entorno_id = g.entorno_id and c.anio = g.anio and c.programa = g.programa and c.nucleo = g.nucleo
    and c.clave = public.clave_joven(g.apellidos, g.nombres);
$$;

-- Deja un comentario sobre un joven. Devuelve los comentarios de ese joven.
create or replace function public.comentar_graduado(p_graduado uuid, p_texto text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  g public.graduados;
  p jsonb;
  t text := btrim(coalesce(p_texto, ''));
  l public.lideres;
begin
  if auth.uid() is null then raise exception 'Sin sesión'; end if;
  select * into g from public.graduados x where x.id = p_graduado;
  if g.id is null then raise exception 'Ese joven ya no está en la lista. Vuelve a abrir el informe.'; end if;
  p := public.puede_comentar_graduado(g.entorno_id, g.estaca, g.barrio);
  if p is null then raise exception 'No puedes comentar en este informe' using errcode = '42501'; end if;
  if t = '' then raise exception 'Escribe tu comentario'; end if;
  if (select count(*) from public.graduados_comentarios c where c.usuario_id = auth.uid() and c.creado_en > now() - interval '1 hour') >= 40 then
    raise exception 'Demasiados comentarios seguidos. Inténtalo más tarde.';
  end if;
  select * into l from public.lideres x where x.usuario_id = auth.uid() and x.estado = 'aprobado';
  insert into public.graduados_comentarios (entorno_id, anio, programa, nucleo, clave, joven, estaca, barrio, usuario_id, autor, cargo, celular, texto)
  values (g.entorno_id, g.anio, g.programa, g.nucleo, public.clave_joven(g.apellidos, g.nombres),
          left(btrim(g.apellidos || ', ' || g.nombres, ' ,'), 120), g.estaca, g.barrio, auth.uid(),
          left(coalesce(nullif(btrim(coalesce(l.nombres, '') || ' ' || coalesce(l.apellidos, '')), ''),
                        (select pf.nombre from public.perfiles pf where pf.id = auth.uid()), ''), 80),
          p ->> 'cargo', coalesce(l.celular, ''), left(t, 1000));
  return public.comentarios_de_joven(g);
end;
$$;

-- Borra un comentario: el autor, mientras no esté atendido; o el administrador de ese entorno.
create or replace function public.borrar_comentario_graduado(p_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  n integer;
begin
  delete from public.graduados_comentarios c
  where c.id = p_id
    and ((c.usuario_id = auth.uid() and c.atendido_en is null)
         or (public.es_admin() and c.entorno_id = public.entorno_actual()));
  get diagnostics n = row_count;
  return n > 0;
end;
$$;

-- Administrador: los comentarios de su entorno (de un año, o de todos con null), sin atender primero.
-- "graduado" es el id actual de la fila de ese joven en la lista (null si ya no está).
create or replace function public.graduados_comentarios_admin(su_anio integer default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  e uuid := public.entorno_actual();
begin
  if not public.es_admin() or e is null then raise exception 'Solo el administrador' using errcode = '42501'; end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', c.id, 'anio', c.anio, 'programa', c.programa, 'joven', c.joven, 'estaca', c.estaca,
        'barrio', c.barrio, 'autor', c.autor, 'cargo', c.cargo, 'celular', c.celular, 'texto', c.texto, 'creado_en', c.creado_en,
        'atendido_en', c.atendido_en,
        'graduado', (select g.id from public.graduados g where g.entorno_id = c.entorno_id and g.anio = c.anio and g.programa = c.programa
                       and g.nucleo = c.nucleo and public.clave_joven(g.apellidos, g.nombres) = c.clave limit 1))
      order by (c.atendido_en is null) desc, c.creado_en desc)
    from public.graduados_comentarios c
    where c.entorno_id = e and (su_anio is null or c.anio = su_anio)
  ), '[]'::jsonb);
end;
$$;

create or replace function public.atender_comentario_graduado(p_id uuid, atendido boolean)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  n integer;
begin
  if not public.es_admin() then raise exception 'Solo el administrador' using errcode = '42501'; end if;
  update public.graduados_comentarios c set atendido_en = case when atendido then now() else null end
  where c.id = p_id and c.entorno_id = public.entorno_actual();
  get diagnostics n = row_count;
  return n > 0;
end;
$$;

-- Cuántos comentarios sin atender tiene el entorno del administrador (aviso en el menú).
create or replace function public.graduados_comentarios_pendientes()
returns integer
language sql
stable
security definer
set search_path = ''
as $$
  select case when public.es_admin() then
    (select count(*)::integer from public.graduados_comentarios c where c.entorno_id = public.entorno_actual() and c.atendido_en is null)
  else 0 end;
$$;

-- Graduados por alcance (0059) + si puede comentar y, en ese caso, los comentarios de cada joven.
create or replace function public.graduados_alcance(p_entorno uuid, p_estaca text, su_anio integer default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  b text := public.alcance_de(p_entorno, p_estaca, 'graduados');
  n text := public.nucleo_estaca(p_estaca);
  nb text;
  a integer;
  com boolean;
begin
  if b is null then raise exception 'No tienes acceso a este informe' using errcode = '42501'; end if;
  nb := public.nucleo_barrio(b);
  com := public.puede_comentar_graduado(p_entorno, p_estaca, b) is not null
         or (b = '' and exists (select 1 from jsonb_array_elements(public.mis_alcances()) r
                                where (r ->> 'entorno')::uuid = p_entorno
                                  and public.nucleo_estaca(r ->> 'estaca') = n
                                  and coalesce(r -> 'informes' ->> 'graduados', 'no') in ('comentar', 'editar')));
  a := coalesce(su_anio, (select max(g.anio) from public.graduados g where g.entorno_id = p_entorno and g.nucleo = n));
  return jsonb_build_object(
    'programa', (select x.programa from public.entornos x where x.id = p_entorno), 'estaca', p_estaca, 'barrio', b, 'anio', a,
    'comentar', com,
    'anios', coalesce((select jsonb_agg(distinct g.anio order by g.anio) from public.graduados g where g.entorno_id = p_entorno and g.nucleo = n), '[]'::jsonb),
    'actualizado', (select max(g.actualizado_en) from public.graduados g where g.entorno_id = p_entorno and g.anio = a and g.nucleo = n),
    'filas', coalesce((select jsonb_agg(public.graduados_json(g, false)
                                        || case when com and public.puede_comentar_graduado(p_entorno, p_estaca, g.barrio) is not null
                                                then jsonb_build_object('comentarios', public.comentarios_de_joven(g), 'comentar', true)
                                                else '{}'::jsonb end
                                        order by g.programa, g.nucleo, g.orden, g.apellidos, g.nombres)
                       from public.graduados g
                       where g.entorno_id = p_entorno and g.anio = a and g.nucleo = n
                         and (b = '' or public.nucleo_barrio(g.barrio) = nb)), '[]'::jsonb));
end;
$$;

-- ---------- Permisos de ejecución ----------
revoke execute on function public.clave_joven(text, text) from public;
grant execute on function public.clave_joven(text, text) to anon, authenticated;
revoke execute on function public.puede_comentar_graduado(uuid, text, text) from public, anon, authenticated;
revoke execute on function public.comentarios_de_joven(public.graduados) from public, anon, authenticated;
revoke execute on function public.comentar_graduado(uuid, text) from public, anon;
grant execute on function public.comentar_graduado(uuid, text) to authenticated;
revoke execute on function public.borrar_comentario_graduado(uuid) from public, anon;
grant execute on function public.borrar_comentario_graduado(uuid) to authenticated;
revoke execute on function public.graduados_comentarios_admin(integer) from public, anon;
grant execute on function public.graduados_comentarios_admin(integer) to authenticated;
revoke execute on function public.atender_comentario_graduado(uuid, boolean) from public, anon;
grant execute on function public.atender_comentario_graduado(uuid, boolean) to authenticated;
revoke execute on function public.graduados_comentarios_pendientes() from public, anon;
grant execute on function public.graduados_comentarios_pendientes() to authenticated;
revoke execute on function public.graduados_alcance(uuid, text, integer) from public, anon;
grant execute on function public.graduados_alcance(uuid, text, integer) to authenticated;

commit;

notify pgrst, 'reload schema';
