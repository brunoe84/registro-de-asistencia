-- Líderes (presidente de estaca, obispo, presidente de rama) y permisos de informes por acceso.
-- Requiere 0036, 0038, 0040, 0041 y 0055 aplicadas antes.
--
-- * El líder se registra (cargo, nombres, apellidos, celular, estaca y barrio o rama) y queda PENDIENTE.
--   El administrador del entorno de esa estaca lo aprueba (puede corregir el cargo y el barrio) o lo rechaza.
-- * Qué informe ve cada acceso lo decide el administrador en Ajustes → Accesos e informes. Se guarda en
--   entornos.ajustes -> 'permisos' -> <acceso> -> <informe> = 'no' | 'ver' (más adelante 'comentar' y 'editar').
--   Accesos: maestro (estacas de sus clases), supervisor (estacas de las clases que supervisa),
--   lider_estaca (su estaca) y lider_barrio (obispo o presidente de rama: su barrio).
-- * Informes de esta parte: Graduados (con nombres: al obispo solo le llegan los de su barrio) y Presidentes
--   de estaca (solo totales, sin nombres). Todo se revisa aquí en el servidor, no en el navegador.
--
-- Se aplica una sola vez, completa (va dentro de una transacción: si algo falla, no cambia nada).

begin;

-- ---------- 1. Líderes ----------
create table if not exists public.lideres (
  usuario_id uuid primary key references public.perfiles (id) on delete cascade,
  entorno_id uuid not null references public.entornos (id) on delete cascade,
  cargo text not null check (cargo in ('estaca', 'obispo', 'rama')),
  nombres text not null,
  apellidos text not null,
  celular text not null,
  estaca text not null,
  barrio text not null default '',
  estado text not null default 'pendiente' check (estado in ('pendiente', 'aprobado', 'rechazado')),
  creado_en timestamptz not null default now(),
  resuelto_en timestamptz
);
create index if not exists lideres_entorno on public.lideres (entorno_id, estado);
alter table public.lideres enable row level security;
revoke all on public.lideres from public, anon, authenticated;

-- Núcleo de un barrio o rama para compararlos ("Barrio Los Álamos" = "los alamos" = "LOS ALAMOS WARD").
create or replace function public.nucleo_barrio(t text)
returns text
language sql
immutable
parallel safe
set search_path = ''
as $$
  select btrim(regexp_replace(regexp_replace(
           translate(lower(coalesce(t, '')), 'áéíóúüñàèìòùâêîôû', 'aeiouunaeiouaeiou'),
           '\m(barrio|rama|ward|branch|del|de|la|el|los|las)\M', ' ', 'g'),
           '[^a-z0-9]+', ' ', 'g'));
$$;

-- Entorno activo (el más antiguo) que tiene esa estaca.
create or replace function public.entorno_de_estaca(estaca text)
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  select e.id from public.entornos e
  join public.entorno_estacas x on x.entorno_id = e.id
  where e.estado = 'activo' and public.nucleo_estaca(x.estaca) = public.nucleo_estaca(entorno_de_estaca.estaca)
  order by e.creado_en, e.id limit 1;
$$;

-- El líder envía (o vuelve a enviar) su solicitud: queda pendiente.
create or replace function public.solicitar_lider(cargo text, nombres text, apellidos text, celular text, estaca text, barrio text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_cel text := regexp_replace(coalesce(celular, ''), '\D', '', 'g');
  v_ent uuid;
  v_est text;
begin
  if auth.uid() is null then raise exception 'Sin sesión'; end if;
  if cargo not in ('estaca', 'obispo', 'rama') then raise exception 'Elige tu llamamiento'; end if;
  if btrim(coalesce(nombres, '')) = '' or btrim(coalesce(apellidos, '')) = '' then raise exception 'Faltan nombres o apellidos'; end if;
  if length(v_cel) < 9 then raise exception 'Escribe tu número de celular'; end if;
  if btrim(coalesce(estaca, '')) = '' then raise exception 'Elige tu estaca'; end if;
  if cargo <> 'estaca' and btrim(coalesce(barrio, '')) = '' then raise exception 'Escribe tu barrio o rama'; end if;
  v_ent := public.entorno_de_estaca(estaca);
  if v_ent is null then raise exception 'Esa estaca todavía no está en ningún programa de la app'; end if;
  select x.estaca into v_est from public.entorno_estacas x
  where x.entorno_id = v_ent and public.nucleo_estaca(x.estaca) = public.nucleo_estaca(estaca) limit 1;
  insert into public.lideres (usuario_id, entorno_id, cargo, nombres, apellidos, celular, estaca, barrio, estado, creado_en, resuelto_en)
  values (auth.uid(), v_ent, cargo, left(btrim(nombres), 60), left(btrim(apellidos), 60), left(v_cel, 15), coalesce(v_est, estaca),
          case when cargo = 'estaca' then '' else left(btrim(barrio), 80) end, 'pendiente', now(), null)
  on conflict (usuario_id) do update set
    entorno_id = excluded.entorno_id, cargo = excluded.cargo, nombres = excluded.nombres, apellidos = excluded.apellidos,
    celular = excluded.celular, estaca = excluded.estaca, barrio = excluded.barrio, estado = 'pendiente', creado_en = now(), resuelto_en = null;
  update public.perfiles p set nombre = left(btrim(nombres || ' ' || apellidos), 80) where p.id = auth.uid() and p.nombre = '';
  return jsonb_build_object('estado', 'pendiente', 'entorno', v_ent, 'estaca', coalesce(v_est, estaca));
end;
$$;

-- Mi registro de líder (o null).
create or replace function public.mi_lider()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object('cargo', l.cargo, 'nombres', l.nombres, 'apellidos', l.apellidos, 'celular', l.celular,
    'estaca', l.estaca, 'barrio', l.barrio, 'estado', l.estado, 'entorno', l.entorno_id, 'programa', e.programa)
  from public.lideres l join public.entornos e on e.id = l.entorno_id
  where l.usuario_id = auth.uid();
$$;

-- Administrador: los líderes de las estacas que ve (pendientes primero).
create or replace function public.lideres_admin()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.es_admin() then raise exception 'Solo el administrador' using errcode = '42501'; end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('usuario', l.usuario_id, 'cargo', l.cargo, 'nombres', l.nombres, 'apellidos', l.apellidos,
      'celular', l.celular, 'estaca', l.estaca, 'barrio', l.barrio, 'estado', l.estado, 'creado_en', l.creado_en, 'resuelto_en', l.resuelto_en)
      order by (l.estado = 'pendiente') desc, l.estaca, l.barrio, l.apellidos)
    from public.lideres l
    where public.admin_ve(l.estaca, '') or exists (select 1 from public.entorno_admins a where a.usuario_id = auth.uid() and a.entorno_id = l.entorno_id)
  ), '[]'::jsonb);
end;
$$;

-- Administrador: aprueba o rechaza (y corrige cargo o barrio). Rechazar a uno aprobado le quita el acceso.
create or replace function public.resolver_lider(usuario uuid, aprobar boolean, cargo text default null, barrio text default null)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  l public.lideres;
begin
  select * into l from public.lideres x where x.usuario_id = usuario;
  if l.usuario_id is null then return false; end if;
  if not public.es_admin() or not (public.admin_ve(l.estaca, '')
     or exists (select 1 from public.entorno_admins a where a.usuario_id = auth.uid() and a.entorno_id = l.entorno_id)) then
    raise exception 'Solo el administrador de esa estaca' using errcode = '42501';
  end if;
  if cargo is not null and cargo not in ('estaca', 'obispo', 'rama') then raise exception 'Llamamiento no válido'; end if;
  update public.lideres x set
    estado = case when aprobar then 'aprobado' else 'rechazado' end,
    resuelto_en = now(),
    cargo = coalesce(resolver_lider.cargo, x.cargo),
    barrio = case when coalesce(resolver_lider.cargo, x.cargo) = 'estaca' then '' else left(btrim(coalesce(resolver_lider.barrio, x.barrio)), 80) end
  where x.usuario_id = usuario;
  return true;
end;
$$;

-- ---------- 2. Permisos de informes ----------
-- Lo que ve cada acceso si el administrador todavía no lo cambió.
create or replace function public.permisos_por_defecto()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{
    "maestro":      { "graduados": "ver", "presidentes": "no",  "progreso": "no",  "jas": "no"  },
    "supervisor":   { "graduados": "ver", "presidentes": "ver", "progreso": "ver", "jas": "ver" },
    "lider_estaca": { "graduados": "ver", "presidentes": "ver", "progreso": "ver", "jas": "ver" },
    "lider_barrio": { "graduados": "ver", "presidentes": "ver", "progreso": "ver", "jas": "ver" }
  }'::jsonb;
$$;

create or replace function public.permiso_informe(e uuid, acceso text, informe text)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(
    (select x.ajustes -> 'permisos' -> acceso ->> informe from public.entornos x where x.id = e),
    public.permisos_por_defecto() -> acceso ->> informe,
    'no');
$$;

-- Lo que puede ver quien entra: una fila por acceso, entorno y estaca (y barrio para el obispo).
create or replace function public.mis_alcances()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  with a as (
    -- Líder aprobado: todos los programas activos que tienen su estaca (Seminario e Instituto)
    select case when l.cargo = 'estaca' then 'lider_estaca' else 'lider_barrio' end as acceso, l.cargo,
           e.id as entorno, l.estaca, l.barrio
    from public.lideres l
    join public.entorno_estacas x on public.nucleo_estaca(x.estaca) = public.nucleo_estaca(l.estaca)
    join public.entornos e on e.id = x.entorno_id and e.estado = 'activo'
    where l.usuario_id = auth.uid() and l.estado = 'aprobado'
    union
    -- Supervisor: clases con su solicitud de supervisor aprobada y a las que todavía tiene acceso
    select 'supervisor', '', e.id, c.estaca, ''
    from public.solicitudes_acceso s
    join public.clases c on c.id = s.clase_id
    join public.clase_accesos ca on ca.clase_id = c.id and ca.usuario_id = auth.uid()
    join public.entornos e on e.estado = 'activo' and public.par_de(e.id, c.estaca, c.programa)
    where s.usuario_id = auth.uid() and s.rol = 'supervisor' and s.estado = 'aprobada'
    union
    -- Maestro titular
    select 'maestro', '', e.id, c.estaca, ''
    from public.clase_accesos ca
    join public.clases c on c.id = ca.clase_id
    join public.entornos e on e.estado = 'activo' and public.par_de(e.id, c.estaca, c.programa)
    where ca.usuario_id = auth.uid() and ca.tipo = 'titular'
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'acceso', a.acceso, 'cargo', a.cargo, 'entorno', a.entorno, 'programa', en.programa, 'estaca', a.estaca, 'barrio', a.barrio,
      'informes', jsonb_build_object(
        'graduados', public.permiso_informe(a.entorno, a.acceso, 'graduados'),
        'presidentes', public.permiso_informe(a.entorno, a.acceso, 'presidentes'),
        'progreso', public.permiso_informe(a.entorno, a.acceso, 'progreso'),
        'jas', public.permiso_informe(a.entorno, a.acceso, 'jas')))
    order by a.acceso, a.estaca), '[]'::jsonb)
  from a join public.entornos en on en.id = a.entorno;
$$;

-- ¿Qué parte de esa estaca puede ver en ese informe? '' = toda la estaca; un barrio = solo ese barrio;
-- null = nada. El administrador que ve la estaca, toda.
create or replace function public.alcance_de(p_entorno uuid, p_estaca text, p_informe text)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  r jsonb;
  mejor text := null;
begin
  if public.es_admin() and public.admin_ve(p_estaca, '') then return ''; end if;
  for r in select * from jsonb_array_elements(public.mis_alcances()) loop
    if (r ->> 'entorno')::uuid = p_entorno
       and public.nucleo_estaca(r ->> 'estaca') = public.nucleo_estaca(p_estaca)
       and coalesce(r -> 'informes' ->> p_informe, 'no') <> 'no' then
      if coalesce(r ->> 'barrio', '') = '' then return ''; end if;
      mejor := r ->> 'barrio';
    end if;
  end loop;
  return mejor;
end;
$$;

-- ---------- 3. Informes según el acceso ----------
-- Graduados de una estaca (al obispo o presidente de rama, solo su barrio). Sin las notas del administrador.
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
begin
  if b is null then raise exception 'No tienes acceso a este informe' using errcode = '42501'; end if;
  nb := public.nucleo_barrio(b);
  a := coalesce(su_anio, (select max(g.anio) from public.graduados g where g.entorno_id = p_entorno and g.nucleo = n));
  return jsonb_build_object(
    'programa', (select x.programa from public.entornos x where x.id = p_entorno), 'estaca', p_estaca, 'barrio', b, 'anio', a,
    'anios', coalesce((select jsonb_agg(distinct g.anio order by g.anio) from public.graduados g where g.entorno_id = p_entorno and g.nucleo = n), '[]'::jsonb),
    'actualizado', (select max(g.actualizado_en) from public.graduados g where g.entorno_id = p_entorno and g.anio = a and g.nucleo = n),
    'filas', coalesce((select jsonb_agg(public.graduados_json(g, false) order by g.programa, g.nucleo, g.orden, g.apellidos, g.nombres)
                       from public.graduados g
                       where g.entorno_id = p_entorno and g.anio = a and g.nucleo = n
                         and (b = '' or public.nucleo_barrio(g.barrio) = nb)), '[]'::jsonb));
end;
$$;

-- Informe para presidentes de una estaca: solo totales (nunca nombres), como el enlace sin nombres.
create or replace function public.informe_alcance(p_entorno uuid, p_estaca text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  b text := public.alcance_de(p_entorno, p_estaca, 'presidentes');
  k text;
begin
  if b is null then raise exception 'No tienes acceso a este informe' using errcode = '42501'; end if;
  select i.estaca into k from public.informe_estacas i
  where i.entorno_id = p_entorno and i.estaca <> '*' and public.nucleo_estaca(i.estaca) = public.nucleo_estaca(p_estaca) limit 1;
  return jsonb_build_object(
    'entorno', p_entorno,
    'programa', (select x.programa from public.entornos x where x.id = p_entorno),
    'estaca', coalesce(k, p_estaca), 'barrio', b, 'con_nombres', false,
    'filas', coalesce((
      select jsonb_agg(jsonb_build_object('estaca', i.estaca,
        -- Obispo o presidente de rama: de los barrios de la estaca, solo el suyo.
        'datos', case when b = '' or i.estaca = '*' or jsonb_typeof(i.datos -> 'barrios') is distinct from 'array' then i.datos
                      else jsonb_set(i.datos, '{barrios}', coalesce((
                        select jsonb_agg(x.value) from jsonb_array_elements(i.datos -> 'barrios') x
                        where public.nucleo_barrio(x.value ->> 'b') = public.nucleo_barrio(b)), '[]'::jsonb)) end,
        'cabecera', i.cabecera, 'actualizado_en', i.actualizado_en))
      from public.informe_estacas i
      where i.entorno_id = p_entorno and (i.estaca = coalesce(k, p_estaca) or i.estaca = '*')
    ), '[]'::jsonb));
end;
$$;

-- ---------- 4. Permisos de ejecución ----------
revoke execute on function public.nucleo_barrio(text) from public;
grant execute on function public.nucleo_barrio(text) to anon, authenticated;
revoke execute on function public.entorno_de_estaca(text) from public, anon;
grant execute on function public.entorno_de_estaca(text) to authenticated;
revoke execute on function public.solicitar_lider(text, text, text, text, text, text) from public, anon;
grant execute on function public.solicitar_lider(text, text, text, text, text, text) to authenticated;
revoke execute on function public.mi_lider() from public, anon;
grant execute on function public.mi_lider() to authenticated;
revoke execute on function public.lideres_admin() from public, anon;
grant execute on function public.lideres_admin() to authenticated;
revoke execute on function public.resolver_lider(uuid, boolean, text, text) from public, anon;
grant execute on function public.resolver_lider(uuid, boolean, text, text) to authenticated;
revoke execute on function public.permisos_por_defecto() from public, anon;
grant execute on function public.permisos_por_defecto() to authenticated;
revoke execute on function public.permiso_informe(uuid, text, text) from public, anon, authenticated;
revoke execute on function public.mis_alcances() from public, anon;
grant execute on function public.mis_alcances() to authenticated;
revoke execute on function public.alcance_de(uuid, text, text) from public, anon, authenticated;
revoke execute on function public.graduados_alcance(uuid, text, integer) from public, anon;
grant execute on function public.graduados_alcance(uuid, text, integer) to authenticated;
revoke execute on function public.informe_alcance(uuid, text) from public, anon;
grant execute on function public.informe_alcance(uuid, text) to authenticated;

commit;

notify pgrst, 'reload schema';
