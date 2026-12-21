-- Mis datos para el directorio: los envían los maestros, supervisores y líderes al entrar a la app.
-- Requiere 0056, 0057, 0059, 0062 y 0063 aplicadas antes.
--
-- * El maestro escribe su nombre, celular, estaca y barrio mientras busca y adopta su clase; el supervisor, al pedir
--   acceso a sus clases; el líder, al enviar sus datos, y además los de sus consejeros y su secretario (si quiere).
--   Quien ya usaba la app los envía una vez desde su inicio. Quedan en directorio_envios (uno por persona y rol).
-- * Maestros y supervisores: la app del administrador los pasa a su directorio de maestros cuando lo abre (los une
--   con el que ya está por su nombre y su clase). También pasa lo que ya habían dejado antes: las solicitudes de
--   supervisión, las solicitudes de acceso del maestro a su propia clase y los formatos OMSE y de reembolso que
--   firmaron. Cada dato se pasa una sola vez (directorio_aplicados), así lo que el administrador corrija después
--   no se vuelve a cambiar.
-- * Líderes: si ya está aprobado, sus datos y los de sus consejeros pasan en el acto a su unidad del directorio de
--   líderes; si no, cuando el administrador lo aprueba. A los líderes ya aprobados se les completa ahora lo que
--   falte de su unidad (sin cambiar lo que ya estaba escrito).
--
-- Se aplica una sola vez, completa (va dentro de una transacción: si algo falla, no cambia nada).

begin;

-- ---------- 1. Tablas ----------
create table if not exists public.directorio_envios (
  usuario_id uuid not null references public.perfiles (id) on delete cascade,
  rol text not null check (rol in ('maestro', 'supervisor', 'lider')),
  estaca text not null default '',
  nombre text not null default '',
  datos jsonb not null default '{}'::jsonb,
  creado_en timestamptz not null default now(),
  actualizado_en timestamptz not null default now(),
  primary key (usuario_id, rol)
);
alter table public.directorio_envios enable row level security;
revoke all on public.directorio_envios from public, anon, authenticated;

-- Datos ya pasados al directorio: "e:<usuario>:<rol>" (enviados desde la app), "s:<solicitud>" (supervisión),
-- "a:<solicitud>" (acceso a su clase), "f:<formato>" (OMSE o reembolso), "l:<usuario>" (líder).
create table if not exists public.directorio_aplicados (
  ref text primary key,
  version timestamptz not null,
  aplicado_en timestamptz not null default now()
);
alter table public.directorio_aplicados enable row level security;
revoke all on public.directorio_aplicados from public, anon, authenticated;

-- ---------- 2. Ayudas ----------
-- Correo en minúsculas, o '' si no parece un correo.
create or replace function public.dir_correo(t text)
returns text
language sql
immutable
set search_path = ''
as $$
  select case when lower(public.dir_txt(t, 120)) ~ '^[^\s@]+@[^\s@]+\.[^\s@]+$' then lower(public.dir_txt(t, 120)) else '' end;
$$;

-- Celular como lo escribió (con espacios), solo si tiene de 9 a 15 dígitos.
create or replace function public.dir_cel(t text)
returns text
language sql
immutable
set search_path = ''
as $$
  select case when length(regexp_replace(coalesce(t, ''), '\D', '', 'g')) between 9 and 15 then public.dir_txt(t, 30) else '' end;
$$;

-- ¿Ya se pasó al directorio esa versión del dato?
create or replace function public.dir_aplicado(p_ref text, p_version timestamptz)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (select 1 from public.directorio_aplicados a where a.ref = p_ref and a.version >= p_version);
$$;

-- Pasa al directorio de líderes al líder aprobado y lo que envió (su correo, sus consejeros y su secretario).
--   p_forzar: él queda como líder de su unidad (al aprobarlo o cuando él mismo envía sus datos).
--   Sin p_forzar: solo se completa lo que falte (los líderes que ya estaban aprobados antes de esta migración).
-- Los consejeros que envió pasan una sola vez: si después se corrigen en el directorio, no se vuelven a poner.
create or replace function public.dir_aplicar_lider(p_uid uuid, p_forzar boolean)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  l public.lideres;
  e public.directorio_envios;
  dl public.directorio_lideres;
  n text;
  nb text;
  d jsonb;
  yo jsonb;
  ant jsonb;
  x jsonb;
  r text;
  cg text;
  cons_pend boolean;
begin
  select * into l from public.lideres y where y.usuario_id = p_uid and y.estado = 'aprobado';
  if l.usuario_id is null then return false; end if;
  select * into e from public.directorio_envios y where y.usuario_id = p_uid and y.rol = 'lider';
  n := public.nucleo_estaca(l.estaca);
  nb := case when l.cargo = 'estaca' then '' else public.nucleo_barrio(l.barrio) end;
  if n = '' or (l.cargo <> 'estaca' and nb = '') then return false; end if;
  select * into dl from public.directorio_lideres y where y.nucleo = n and y.nbarrio = nb;
  d := coalesce(dl.datos, '{}'::jsonb);
  ant := coalesce(d -> 'lider', '{}'::jsonb);
  yo := jsonb_build_object('n', public.dir_txt(l.nombres || ' ' || l.apellidos, 120), 'c', public.dir_txt(l.celular, 30),
                           'e', coalesce(nullif(public.dir_correo(e.datos ->> 'correo'), ''), ant ->> 'e', ''));
  if p_forzar then
    d := d || jsonb_build_object('lider', yo);
  else
    d := d || jsonb_build_object('lider', jsonb_build_object(
      'n', coalesce(nullif(ant ->> 'n', ''), yo ->> 'n'),
      'c', coalesce(nullif(ant ->> 'c', ''), yo ->> 'c'),
      'e', coalesce(nullif(ant ->> 'e', ''), yo ->> 'e')));
  end if;
  cons_pend := e.usuario_id is not null and not public.dir_aplicado('l:' || p_uid, e.actualizado_en);
  if cons_pend then
    foreach r in array array['c1', 'c2', 'sec'] loop
      x := e.datos -> 'consejeros' -> r;
      if jsonb_typeof(x) = 'object' and (coalesce(x ->> 'n', '') <> '' or coalesce(x ->> 'c', '') <> '') then
        -- Sin p_forzar, solo si ese puesto está vacío.
        if p_forzar or coalesce(d -> r ->> 'n', '') || coalesce(d -> r ->> 'c', '') = '' then
          d := d || jsonb_build_object(r, x);
        end if;
      end if;
    end loop;
  end if;
  d := public.dir_lider_datos(d);
  if cons_pend then
    insert into public.directorio_aplicados as a (ref, version) values ('l:' || p_uid, e.actualizado_en)
    on conflict (ref) do update set version = excluded.version, aplicado_en = now();
  end if;
  -- Llamamiento de la unidad: el de la estaca (o distrito) no cambia; el del barrio o rama es el del líder aprobado.
  cg := case when dl.nucleo is not null and (nb = '' or not p_forzar) then dl.cargo
             when nb = '' then case when l.estaca ~* '(district|distrito)' then 'distrito' else 'estaca' end
             else l.cargo end;
  if dl.nucleo is not null and dl.datos = d and dl.cargo = cg then return false; end if;
  insert into public.directorio_lideres as y (nucleo, nbarrio, estaca, barrio, cargo, datos, actualizado_en, actualizado_por)
  values (n, nb, coalesce(dl.estaca, l.estaca), case when nb = '' then '' else coalesce(nullif(dl.barrio, ''), l.barrio) end,
          cg, d, now(), public.dir_txt(l.nombres || ' ' || l.apellidos, 80))
  on conflict (nucleo, nbarrio) do update set
    cargo = excluded.cargo, datos = excluded.datos, actualizado_en = now(), actualizado_por = excluded.actualizado_por;
  return true;
end;
$$;

-- Al aprobar a un líder (o al cambiarle el llamamiento o el barrio ya aprobado), pasa a su unidad del directorio.
create or replace function public.dir_lider_aprobado()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.estado = 'aprobado' and (tg_op = 'INSERT' or old.estado is distinct from 'aprobado'
      or old.cargo is distinct from new.cargo or old.barrio is distinct from new.barrio or old.estaca is distinct from new.estaca) then
    -- Si algo falla con el directorio, el líder igual queda aprobado.
    begin
      perform public.dir_aplicar_lider(new.usuario_id, true);
    exception when others then
      raise warning 'Directorio de líderes: %', sqlerrm;
    end;
  end if;
  return null;
end;
$$;
drop trigger if exists lideres_al_directorio on public.lideres;
create trigger lideres_al_directorio after insert or update on public.lideres
  for each row execute function public.dir_lider_aprobado();

-- ---------- 3. Lo que hace cada persona ----------
-- Envía (o vuelve a enviar) sus datos para el directorio.
--   p_rol 'maestro':    { nombres, apellidos, celular, estaca, barrio, programa?, periodo?, clases: [id de sus clases] }
--   p_rol 'supervisor': { nombres, apellidos, celular, estaca, barrio, programas: ["S","I"], periodo? }
--   p_rol 'lider':      { correo?, consejeros: { c1:{ n, c, e }, c2:{…}, sec:{…} } } (sus datos ya están en su solicitud)
create or replace function public.directorio_enviar(p_rol text, p_datos jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  d jsonb;
  l public.lideres;
  x jsonb;
  r text;
  cons jsonb := '{}'::jsonb;
  v_nom text;
  v_ape text;
  v_cel text;
  v_est text;
  v_bar text;
  v_prog text;
  v_per text;
  v_clases jsonb := '[]'::jsonb;
  v_progs jsonb := '[]'::jsonb;
  v_apl boolean := false;
begin
  if auth.uid() is null then raise exception 'Sin sesión'; end if;
  if coalesce(p_rol, '') not in ('maestro', 'supervisor', 'lider') then raise exception 'Datos no válidos'; end if;
  if jsonb_typeof(p_datos) is distinct from 'object' or octet_length(p_datos::text) > 20000 then raise exception 'Datos no válidos'; end if;
  if p_rol = 'lider' then
    select * into l from public.lideres y where y.usuario_id = auth.uid();
    if l.usuario_id is null then raise exception 'Primero envía tus datos de líder'; end if;
    foreach r in array array['c1', 'c2', 'sec'] loop
      x := p_datos -> 'consejeros' -> r;
      if jsonb_typeof(x) = 'object' then
        x := jsonb_build_object('n', public.dir_txt(x ->> 'n', 120), 'c', public.dir_cel(x ->> 'c'), 'e', public.dir_correo(x ->> 'e'));
        if x ->> 'n' <> '' or x ->> 'c' <> '' then cons := cons || jsonb_build_object(r, x); end if;
      end if;
    end loop;
    d := jsonb_build_object('nombres', l.nombres, 'apellidos', l.apellidos, 'celular', l.celular,
                            'correo', public.dir_correo(p_datos ->> 'correo'), 'consejeros', cons);
    insert into public.directorio_envios as y (usuario_id, rol, estaca, nombre, datos)
    values (auth.uid(), 'lider', l.estaca, public.dir_txt(l.nombres || ' ' || l.apellidos, 120), d)
    on conflict (usuario_id, rol) do update set estaca = excluded.estaca, nombre = excluded.nombre, datos = excluded.datos, actualizado_en = now();
    if l.estado = 'aprobado' then v_apl := public.dir_aplicar_lider(auth.uid(), true); end if;
    return jsonb_build_object('ok', true, 'aprobado', l.estado = 'aprobado');
  end if;
  v_nom := public.dir_txt(p_datos ->> 'nombres', 60);
  v_ape := public.dir_txt(p_datos ->> 'apellidos', 60);
  v_cel := public.dir_cel(p_datos ->> 'celular');
  v_est := public.dir_txt(p_datos ->> 'estaca', 80);
  v_bar := public.dir_txt(p_datos ->> 'barrio', 80);
  if v_nom = '' or v_ape = '' then raise exception 'Faltan nombres o apellidos'; end if;
  if v_cel = '' then raise exception 'Escribe tu número de celular (9 dígitos)'; end if;
  if v_est = '' or v_bar = '' then raise exception 'Faltan la estaca o el barrio'; end if;
  if public.entorno_de_estaca(v_est) is null then raise exception 'Esa estaca todavía no está en ningún programa de la app'; end if;
  v_prog := case when p_datos ->> 'programa' in ('S', 'I') then p_datos ->> 'programa' else '' end;
  v_per := case when coalesce(p_datos ->> 'periodo', '') ~ '^\d{4}-[1-6]$' then p_datos ->> 'periodo' else '' end;
  if p_rol = 'maestro' then
    -- Sus clases: solo las que de verdad puede usar.
    select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'programa', c.programa, 'estaca', c.estaca, 'maestro', c.maestro_nombre,
             'curso', c.curso, 'barrio', c.barrio, 'inicio', c.inicio, 'fin', c.fin) order by c.inicio desc nulls last), '[]'::jsonb)
    into v_clases
    from public.clases c
    where c.id in (
        select t::uuid from jsonb_array_elements_text(case when jsonb_typeof(p_datos -> 'clases') = 'array' then p_datos -> 'clases' else '[]'::jsonb end) t
        where t ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' limit 40)
      and exists (select 1 from public.clase_accesos a where a.clase_id = c.id and a.usuario_id = auth.uid());
    if v_prog = '' and jsonb_array_length(v_clases) > 0 then v_prog := v_clases -> 0 ->> 'programa'; end if;
  else
    select coalesce(jsonb_agg(distinct t), '[]'::jsonb) into v_progs
    from jsonb_array_elements_text(case when jsonb_typeof(p_datos -> 'programas') = 'array' then p_datos -> 'programas' else '[]'::jsonb end) t
    where t in ('S', 'I');
  end if;
  d := jsonb_build_object('nombres', v_nom, 'apellidos', v_ape, 'celular', v_cel, 'estaca', v_est, 'barrio', v_bar,
                          'programa', v_prog, 'periodo', v_per, 'clases', v_clases, 'programas', v_progs);
  insert into public.directorio_envios as y (usuario_id, rol, estaca, nombre, datos)
  values (auth.uid(), p_rol, v_est, public.dir_txt(v_nom || ' ' || v_ape, 120), d)
  on conflict (usuario_id, rol) do update set estaca = excluded.estaca, nombre = excluded.nombre, datos = excluded.datos, actualizado_en = now();
  update public.perfiles p set nombre = left(v_nom || ' ' || v_ape, 80) where p.id = auth.uid() and p.nombre = '';
  return jsonb_build_object('ok', true);
end;
$$;

-- Lo que esta persona ya envió: { maestro:{…}, supervisor:{…}, lider:{…} } (con su fecha).
create or replace function public.directorio_mis_datos()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_object_agg(e.rol, e.datos || jsonb_build_object('actualizado_en', e.actualizado_en)), '{}'::jsonb)
  from public.directorio_envios e
  where e.usuario_id = auth.uid();
$$;

-- ---------- 4. Lo que hace el administrador ----------
-- Datos de maestros y supervisores de su programa que todavía no pasan a su directorio (los más antiguos primero):
-- [{ ref, version, origen: app|supervision|acceso|omse|reembolso, rol: maestro|supervisor, datos }].
create or replace function public.directorio_fuentes_admin()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.es_admin() then raise exception 'Solo el administrador' using errcode = '42501'; end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('ref', t.ref, 'version', t.version, 'origen', t.origen, 'rol', t.rol, 'datos', t.datos) order by t.version)
    from (
      -- 1. Enviados desde la app.
      select 'e:' || e.usuario_id || ':' || e.rol as ref, e.actualizado_en as version, 'app' as origen, e.rol, e.datos
      from public.directorio_envios e
      where e.rol in ('maestro', 'supervisor')
        and (public.en_entorno(e.estaca, '')
             or exists (select 1 from jsonb_array_elements(case when jsonb_typeof(e.datos -> 'clases') = 'array' then e.datos -> 'clases' else '[]'::jsonb end) c
                        where public.en_entorno(c ->> 'estaca', c ->> 'programa')))
      union all
      -- 2. Solicitudes de supervisión: la última de cada persona y programa.
      select 's:' || s.id, s.creado_en, 'supervision', 'supervisor',
             jsonb_build_object('nombres', s.nombres, 'apellidos', s.apellidos, 'celular', s.celular, 'estaca', s.estaca, 'barrio', s.barrio, 'programa', s.programa)
      from (select distinct on (x.usuario_id, x.programa) x.* from public.solicitudes_acceso x
            where x.rol = 'supervisor' and x.estado <> 'rechazada'
            order by x.usuario_id, x.programa, x.creado_en desc) s
      where public.en_entorno(s.estaca, s.programa)
      union all
      -- 3. Pedidos de acceso a una clase con el barrio de quien la pide (la app solo los usa si es el maestro de la clase).
      select 'a:' || s.id, s.creado_en, 'acceso', 'maestro',
             jsonb_build_object('nombres', s.nombres, 'apellidos', s.apellidos, 'barrio', s.barrio, 'programa', c.programa, 'estaca', c.estaca, 'maestro', c.maestro_nombre)
      from public.solicitudes_acceso s join public.clases c on c.id = s.clase_id
      where s.rol = 'colaborador' and s.estado <> 'rechazada' and btrim(coalesce(s.barrio, '')) <> '' and public.en_entorno(c.estaca, c.programa)
      union all
      -- 4. Formatos firmados del programa: OMSE (nombre, teléfono, barrio o estaca, tipo de voluntariado) y solicitud de
      --    reembolso (nombre, estaca, barrio, teléfono). Sin la firma.
      select 'f:' || f.id, f.actualizado_en, f.tipo,
             case when f.tipo = 'omse' and f.datos -> 'valores' -> 'o9' = 'true'::jsonb then 'supervisor' else 'maestro' end,
             case when f.tipo = 'omse' then jsonb_build_object(
                    'nombre', f.datos -> 'valores' ->> 'o1', 'celular', f.datos -> 'valores' ->> 'o4', 'ubicacion', f.datos -> 'valores' ->> 'o5',
                    'correo', f.datos -> 'valores' ->> 'o6', 'monto', f.datos -> 'valores' ->> 'o12',
                    'programa', case when f.datos -> 'valores' -> 'o7' = 'true'::jsonb then 'S' when f.datos -> 'valores' -> 'o8' = 'true'::jsonb then 'I' else '' end,
                    'otro', f.datos -> 'valores' -> 'o10' = 'true'::jsonb)
                  else jsonb_build_object(
                    'nombre', f.datos -> 'valores' ->> 'pf0', 'estaca', f.datos -> 'valores' ->> 'pf1', 'barrio', f.datos -> 'valores' ->> 'pf2',
                    'celular', f.datos -> 'valores' ->> 'pf3', 'correo', f.datos -> 'valores' ->> 'pf4') end
      from public.formatos_recibidos f
      where f.entorno_id = public.entorno_actual() and jsonb_typeof(f.datos -> 'valores') = 'object'
    ) t(ref, version, origen, rol, datos)
    where not public.dir_aplicado(t.ref, t.version)
  ), '[]'::jsonb);
end;
$$;

-- Marca datos como ya pasados al directorio: items = [{ ref, version }].
create or replace function public.directorio_fuentes_aplicadas(items jsonb)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  x jsonb;
  c integer := 0;
begin
  if not public.es_admin() then raise exception 'Solo el administrador' using errcode = '42501'; end if;
  if jsonb_typeof(items) is distinct from 'array' or jsonb_array_length(items) > 5000 then raise exception 'Datos no válidos'; end if;
  for x in select * from jsonb_array_elements(items) loop
    if coalesce(x ->> 'ref', '') !~ '^[esaf]:[0-9a-f-]{36}(:(maestro|supervisor))?$'
       or coalesce(x ->> 'version', '') !~ '^\d{4}-\d{2}-\d{2}' then continue; end if;
    insert into public.directorio_aplicados as a (ref, version) values (x ->> 'ref', (x ->> 'version')::timestamptz)
    on conflict (ref) do update set version = greatest(a.version, excluded.version), aplicado_en = now();
    c := c + 1;
  end loop;
  return c;
end;
$$;

-- Igual que en 0059, y además los consejeros y el correo que envió cada líder (para revisarlos antes de aprobarlo).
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
      'celular', l.celular, 'estaca', l.estaca, 'barrio', l.barrio, 'estado', l.estado, 'creado_en', l.creado_en, 'resuelto_en', l.resuelto_en,
      'correo', coalesce(e.datos ->> 'correo', ''), 'consejeros', coalesce(e.datos -> 'consejeros', '{}'::jsonb))
      order by (l.estado = 'pendiente') desc, l.estaca, l.barrio, l.apellidos)
    from public.lideres l
    left join public.directorio_envios e on e.usuario_id = l.usuario_id and e.rol = 'lider'
    where public.admin_ve(l.estaca, '') or exists (select 1 from public.entorno_admins a where a.usuario_id = auth.uid() and a.entorno_id = l.entorno_id)
  ), '[]'::jsonb);
end;
$$;

-- ---------- 5. Líderes ya aprobados: se completa lo que falte de su unidad ----------
select public.dir_aplicar_lider(l.usuario_id, false) from public.lideres l where l.estado = 'aprobado';

-- ---------- 6. Permisos de ejecución ----------
revoke execute on function public.dir_correo(text) from public, anon, authenticated;
revoke execute on function public.dir_cel(text) from public, anon, authenticated;
revoke execute on function public.dir_aplicado(text, timestamptz) from public, anon, authenticated;
revoke execute on function public.dir_aplicar_lider(uuid, boolean) from public, anon, authenticated;
revoke execute on function public.dir_lider_aprobado() from public, anon, authenticated;
revoke execute on function public.directorio_enviar(text, jsonb) from public, anon;
grant execute on function public.directorio_enviar(text, jsonb) to authenticated;
revoke execute on function public.directorio_mis_datos() from public, anon;
grant execute on function public.directorio_mis_datos() to authenticated;
revoke execute on function public.directorio_fuentes_admin() from public, anon;
grant execute on function public.directorio_fuentes_admin() to authenticated;
revoke execute on function public.directorio_fuentes_aplicadas(jsonb) from public, anon;
grant execute on function public.directorio_fuentes_aplicadas(jsonb) to authenticated;
revoke execute on function public.lideres_admin() from public, anon;
grant execute on function public.lideres_admin() to authenticated;

commit;

notify pgrst, 'reload schema';
