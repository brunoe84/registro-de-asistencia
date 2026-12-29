-- Director de Campus, y la firma de los boletines con el celular del coordinador.
-- Requiere 0065 aplicada antes. Si se ejecuta otra vez, no cambia nada.
--
-- * Un entorno es el programa de un Coordinador (Seminarios e Institutos) o un campus: solo Institutos, en un
--   edificio, a cargo de un Director de Campus. Se elige en "Crear nuevo administrador" y se guarda en entornos.tipo.
--   El nombre del campus va en programa, y quien está a cargo, en coordinador_nombre y coordinador_celular.
-- * De un campus solo se guardan estacas de Institutos. Si un programa también lleva Institutos en esa estaca, los
--   dos ven las clases, pero las atiende el campus: firma del boletín, inscripciones nuevas y periodos.
-- * La firma del boletín sale con el nombre y el celular que ya están en los datos del entorno, y los sigue si cambian.
--   En "Datos del programa" se puede escribir otra firma, quitar el celular o dejar que firme el maestro.
-- * Las fechas que faltó salen solo a quien debe compensar. Los ajustes ya guardados tenían "Mostrar a todos" porque
--   era lo que venía marcado: pasan a lo nuevo. Se puede volver a elegir en los Ajustes de cada clase.

begin;

-- ---------- 1. Tipo de entorno ----------
do $$
begin
  if exists (select 1 from information_schema.columns c where c.table_schema = 'public' and c.table_name = 'entornos' and c.column_name = 'tipo') then
    return;
  end if;
  alter table public.entornos add column tipo text not null default 'coordinador' check (tipo in ('coordinador', 'campus'));
  -- Quien se registró como Director de Campus antes de esta migración: lo que eligió quedó en su cuenta.
  update public.entornos e set tipo = 'campus' from auth.users u
  where u.id = e.solicitado_por and u.raw_user_meta_data -> 'solicitud_entorno' ->> 'tipo' = 'campus';
  delete from public.entorno_estacas s using public.entornos e
  where e.id = s.entorno_id and e.tipo = 'campus' and s.programa = 'S';
  update public.boletin_clases b set opciones = b.opciones - 'fechas' where b.opciones ->> 'fechas' = 'todos';
  -- "Datos del programa" que ya se guardó: lo que es igual a los datos del entorno, o quedó vacío (el celular del
  -- coordinador no salía solo), pasa a seguirlos. Si firma otra persona, lo suyo no se toca.
  update public.entorno_datos d set datos = (
    select jsonb_object_agg(t.k, t.v || jsonb_build_object('firma', jsonb_strip_nulls(jsonb_build_object(
      'nombre', case when not m.mismo then f.nombre end,
      'cargo', nullif(f.cargo, ''),
      'celular', case when m.mismo then nullif(nullif(f.celular, ''), public.dir_cel(e.coordinador_celular))
        when f.celular = '' and f.cargo ilike 'coordinador%' then null else f.celular end))))
    from jsonb_each(d.datos) t(k, v)
    cross join lateral (select coalesce(t.v #>> '{firma,nombre}', '') as nombre, coalesce(t.v #>> '{firma,cargo}', '') as cargo,
      coalesce(t.v #>> '{firma,celular}', '') as celular) f
    cross join lateral (select f.nombre in ('', public.dir_txt(e.coordinador_nombre, 80)) as mismo) m)
  from public.entornos e where e.id = d.entorno_id and d.datos <> '{}'::jsonb;
end;
$$;

-- ---------- 2. A qué entorno le toca cada cosa ----------
-- Una clase: el entorno activo que tiene su estaca y programa. En Institutos, primero el campus; si no, el más antiguo.
create or replace function public.entorno_de_clase(clase uuid)
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  select case when entorno_de_clase.clase is null then null else coalesce(
    (select x.entorno_id from public.clases c
      join public.entorno_estacas x on x.nucleo = public.nucleo_estaca(c.estaca) and x.programa = c.programa
      join public.entornos e on e.id = x.entorno_id and e.estado = 'activo'
      where c.id = entorno_de_clase.clase
      order by (x.programa = 'I' and e.tipo = 'campus') desc, e.creado_en, e.id limit 1),
    public.entorno_por_defecto()) end;
$$;

-- Un líder (ve Seminarios e Institutos): primero el programa del coordinador de su estaca.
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
  order by (e.tipo = 'campus'), e.creado_en, e.id limit 1;
$$;

-- ---------- 3. Registrar y corregir ----------
-- datos: { tipo, programa, asistente_nombre, asistente_celular, coordinador_nombre, coordinador_celular,
--          estacas: [{ estaca, S: true|false, I: true|false }] }. En un campus toda estaca es de Institutos.
create or replace function public.registrar_solicitud_entorno(p_usuario uuid, p_correo text, p_datos jsonb)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  e uuid;
  cel text := '[^0-9+]';
  campus boolean := coalesce(p_datos ->> 'tipo', '') = 'campus';
begin
  -- Una sola solicitud pendiente por cuenta: si ya hay una, se actualiza.
  select x.id into e from public.entornos x
  where x.solicitado_por = p_usuario and x.estado = 'pendiente'
  order by x.creado_en desc limit 1;
  if e is null then
    insert into public.entornos (programa, estado, solicitado_por, correo)
    values ('', 'pendiente', p_usuario, p_correo)
    returning id into e;
  end if;
  update public.entornos x set
    tipo = case when campus then 'campus' else 'coordinador' end,
    programa = left(btrim(coalesce(p_datos ->> 'programa', '')), 80),
    asistente_nombre = left(btrim(coalesce(p_datos ->> 'asistente_nombre', '')), 80),
    asistente_celular = left(regexp_replace(coalesce(p_datos ->> 'asistente_celular', ''), cel, '', 'g'), 16),
    coordinador_nombre = left(btrim(coalesce(p_datos ->> 'coordinador_nombre', '')), 80),
    coordinador_celular = left(regexp_replace(coalesce(p_datos ->> 'coordinador_celular', ''), cel, '', 'g'), 16),
    correo = p_correo
  where x.id = e;
  delete from public.entorno_estacas x where x.entorno_id = e;
  insert into public.entorno_estacas (entorno_id, estaca, programa)
  select distinct e, public.estaca_canonica(t ->> 'estaca'), p
  from jsonb_array_elements(case when jsonb_typeof(p_datos -> 'estacas') = 'array' then p_datos -> 'estacas' else '[]'::jsonb end) t
  cross join unnest(array['S', 'I']) p
  where public.estaca_canonica(t ->> 'estaca') is not null
    and case when campus then p = 'I' else coalesce(t ->> p, '') in ('true', 't', '1') end
  on conflict do nothing;
  return e;
end;
$$;

create or replace function public.guardar_entorno(entorno uuid, datos jsonb)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  cel text := '[^0-9+]';
  campus boolean;
begin
  if not public.es_general() then
    raise exception 'Solo el administrador general' using errcode = '42501';
  end if;
  select case when datos ->> 'tipo' in ('coordinador', 'campus') then datos ->> 'tipo' = 'campus' else e.tipo = 'campus' end
    into campus from public.entornos e where e.id = entorno;
  if campus is null then
    raise exception 'Ese entorno no existe';
  end if;
  if campus and entorno = public.entorno_por_defecto() then
    raise exception 'El entorno principal no puede ser un campus';
  end if;
  update public.entornos e set
    tipo = case when campus then 'campus' else 'coordinador' end,
    programa = case when datos ? 'programa' and btrim(datos ->> 'programa') <> '' then left(btrim(datos ->> 'programa'), 80) else e.programa end,
    asistente_nombre = case when datos ? 'asistente_nombre' then left(btrim(coalesce(datos ->> 'asistente_nombre', '')), 80) else e.asistente_nombre end,
    asistente_celular = case when datos ? 'asistente_celular' then left(regexp_replace(coalesce(datos ->> 'asistente_celular', ''), cel, '', 'g'), 16) else e.asistente_celular end,
    coordinador_nombre = case when datos ? 'coordinador_nombre' then left(btrim(coalesce(datos ->> 'coordinador_nombre', '')), 80) else e.coordinador_nombre end,
    coordinador_celular = case when datos ? 'coordinador_celular' then left(regexp_replace(coalesce(datos ->> 'coordinador_celular', ''), cel, '', 'g'), 16) else e.coordinador_celular end
  where e.id = entorno;
  if jsonb_typeof(datos -> 'estacas') = 'array' then
    delete from public.entorno_estacas s where s.entorno_id = entorno;
    insert into public.entorno_estacas (entorno_id, estaca, programa)
    select distinct entorno, public.estaca_canonica(t ->> 'estaca'), p
    from jsonb_array_elements(datos -> 'estacas') t
    cross join unnest(array['S', 'I']) p
    where public.estaca_canonica(t ->> 'estaca') is not null
      and case when campus then p = 'I' else coalesce(t ->> p, '') in ('true', 't', '1') end
    on conflict do nothing;
  elsif campus then
    delete from public.entorno_estacas s where s.entorno_id = entorno and s.programa = 'S';
  end if;
end;
$$;

-- ---------- 4. Lo que lee la app: además, el tipo ----------
create or replace function public.mi_solicitud_entorno()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object('id', x.id, 'programa', x.programa, 'tipo', x.tipo, 'estado', x.estado, 'creado_en', x.creado_en)
  from public.entornos x
  where x.solicitado_por = auth.uid()
  order by x.creado_en desc
  limit 1;
$$;

create or replace function public.entornos_admin()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.es_general() then
    raise exception 'Solo el administrador general' using errcode = '42501';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', x.id, 'programa', x.programa, 'tipo', x.tipo, 'estado', x.estado, 'correo', x.correo,
      'asistente_nombre', x.asistente_nombre, 'asistente_celular', x.asistente_celular,
      'coordinador_nombre', x.coordinador_nombre, 'coordinador_celular', x.coordinador_celular,
      'creado_en', x.creado_en, 'aprobado_en', x.aprobado_en,
      'principal', x.id = public.entorno_por_defecto(),
      'actual', x.id = public.entorno_actual(),
      'estacas', coalesce((select jsonb_agg(jsonb_build_object('estaca', s.estaca, 'programa', s.programa) order by s.estaca, s.programa)
                           from public.entorno_estacas s where s.entorno_id = x.id), '[]'::jsonb),
      'admins', coalesce((select jsonb_agg(jsonb_build_object('nombre', p.nombre, 'correo', coalesce(u.email, ''), 'general', p.general) order by a.creado_en)
                          from public.entorno_admins a
                          join public.perfiles p on p.id = a.usuario_id
                          left join auth.users u on u.id = a.usuario_id
                          where a.entorno_id = x.id), '[]'::jsonb),
      'clases', (select count(*) from public.clases c
                 where c.base = 'ica' and exists (select 1 from public.entorno_estacas s
                   where s.entorno_id = x.id and s.nucleo = public.nucleo_estaca(c.estaca) and s.programa = c.programa))
    ) order by (x.estado = 'pendiente') desc, x.creado_en)
    from public.entornos x), '[]'::jsonb);
end;
$$;

create or replace function public.entornos_publicos()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', x.id, 'programa', x.programa, 'tipo', x.tipo, 'ajustes', x.ajustes,
    'estacas', coalesce((select jsonb_agg(jsonb_build_object('estaca', s.estaca, 'programa', s.programa) order by s.estaca, s.programa)
                         from public.entorno_estacas s where s.entorno_id = x.id), '[]'::jsonb)
  ) order by x.creado_en, x.id), '[]'::jsonb)
  from public.entornos x
  where x.estado = 'activo';
$$;

create or replace function public.mi_entorno()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  ent uuid := public.entorno_actual();
  r jsonb;
begin
  if ent is null then
    return null;
  end if;
  select jsonb_build_object(
    'id', x.id, 'programa', x.programa, 'tipo', x.tipo, 'ajustes', x.ajustes, 'general', public.es_general(),
    'pendientes', case when public.es_general() then (select count(*) from public.entornos y where y.estado = 'pendiente') else 0 end,
    'estacas', coalesce((select jsonb_agg(jsonb_build_object('estaca', s.estaca, 'programa', s.programa) order by s.estaca, s.programa)
                         from public.entorno_estacas s where s.entorno_id = x.id), '[]'::jsonb),
    'entornos', coalesce((select jsonb_agg(jsonb_build_object('id', y.id, 'programa', y.programa, 'estado', y.estado) order by y.creado_en)
                          from public.entornos y
                          where public.es_general() or (y.estado = 'activo' and exists (
                            select 1 from public.entorno_admins a where a.entorno_id = y.id and a.usuario_id = auth.uid()))), '[]'::jsonb))
  into r
  from public.entornos x where x.id = ent;
  return r;
end;
$$;

-- ---------- 5. Boletines ----------
-- Quién firma los boletines de un entorno en Seminarios ('S') o Institutos ('I'): quien está a cargo, con su celular.
-- En "Datos del programa" (entorno_datos) solo se guarda lo que es distinto: lo que falta en "firma" sigue a los datos
-- del entorno, y si no hay "firma" se eligió que firme el maestro. Los cargos de siempre siguen al tipo de entorno.
create or replace function public.firma_de_entorno(p_entorno uuid, p_programa text)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select case when coalesce(f.v ->> 'nombre', '') = '' then null
    when coalesce(f.v ->> 'cargo', '') in ('', 'Coordinador Seminarios e Institutos', 'Director de Campus') then f.v || jsonb_build_object(
      'cargo', case when e.tipo = 'campus' then 'Director de Campus' else 'Coordinador Seminarios e Institutos' end)
    else f.v end
  from public.entornos e
  left join public.entorno_datos d on d.entorno_id = e.id
  cross join lateral (select case when d.datos ? p_programa and d.datos -> p_programa -> 'firma' is null then null
    else jsonb_build_object('nombre', e.coordinador_nombre, 'celular', e.coordinador_celular)
      || coalesce(d.datos -> p_programa -> 'firma', '{}'::jsonb) end as v) f
  where e.id = p_entorno;
$$;

-- Firma y textos del boletín para una clase.
create or replace function public.boletin_programa(p_clase uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select case when c.base = 'propia' or e.id is null then jsonb_build_object('nombre', '', 'firma', null, 'textos', '{}'::jsonb)
    else jsonb_build_object(
      'nombre', e.programa,
      'tipo', e.tipo,
      'firma', public.firma_de_entorno(e.id, c.programa),
      'textos', coalesce(d.datos -> c.programa -> 'textos', '{}'::jsonb)) end
  from public.clases c
  left join public.entornos e on e.id = public.entorno_de_clase(c.id)
  left join public.entorno_datos d on d.entorno_id = e.id
  where c.id = p_clase;
$$;

create or replace function public.programa_datos()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  ent uuid := public.entorno_actual();
begin
  if not public.es_admin() or ent is null then
    raise exception 'Solo el administrador' using errcode = '42501';
  end if;
  -- La firma va completa, como sale en el boletín.
  return (select jsonb_build_object('entorno', e.id, 'programa', e.programa, 'tipo', e.tipo,
      'datos', coalesce((select jsonb_object_agg(t.k, jsonb_strip_nulls(t.v || jsonb_build_object('firma', public.firma_de_entorno(e.id, t.k))))
        from jsonb_each(d.datos) t(k, v)), '{}'::jsonb), 'actualizado_en', d.actualizado_en,
      'sugerido', jsonb_build_object('nombre', e.coordinador_nombre, 'celular', e.coordinador_celular))
    from public.entornos e left join public.entorno_datos d on d.entorno_id = e.id where e.id = ent);
end;
$$;

-- Igual que en 0065, pero de la firma solo se guarda lo que es distinto a los datos del entorno.
create or replace function public.guardar_programa_datos(datos jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  ent uuid := public.entorno_actual();
  limpio jsonb := '{}'::jsonb;
  g text;
  f jsonb;
  t jsonb;
  su_nombre text;
  su_celular text;
  nom text;
  cel text;
begin
  if not public.es_admin() or ent is null then
    raise exception 'Solo el administrador' using errcode = '42501';
  end if;
  select public.dir_txt(e.coordinador_nombre, 80), public.dir_cel(e.coordinador_celular) into su_nombre, su_celular
  from public.entornos e where e.id = ent;
  foreach g in array array['S', 'I'] loop
    f := datos -> g -> 'firma';
    t := datos -> g -> 'textos';
    nom := public.dir_txt(f ->> 'nombre', 80);
    cel := public.dir_cel(f ->> 'celular');
    limpio := limpio || jsonb_build_object(g, jsonb_strip_nulls(jsonb_build_object(
      'firma', case when jsonb_typeof(f) = 'object' and (nom <> '' or su_nombre = '') then jsonb_build_object(
        'nombre', nullif(nom, su_nombre), 'cargo', public.dir_txt(f ->> 'cargo', 60),
        'celular', case when nom <> su_nombre or cel <> su_celular then cel end) end,
      'textos', case when jsonb_typeof(t) = 'object' then (
        select jsonb_object_agg(e.key, to_jsonb(left(btrim(e.value #>> '{}'), 1200)))
        from jsonb_each(t) e
        where jsonb_typeof(e.value) = 'string' and e.key in ('programa', 'brand', 'org', 'title', 'datePrefix', 'intro', 'readingLabel', 'readingText', 'evalLabel', 'evalText')) end)));
  end loop;
  insert into public.entorno_datos as d (entorno_id, datos, actualizado_por) values (ent, limpio, auth.uid())
  on conflict (entorno_id) do update set datos = d.datos || excluded.datos, actualizado_en = now(), actualizado_por = auth.uid();
  return public.programa_datos();
end;
$$;

-- La solicitud sin enlace (0065): la de Institutos le llega al campus, si su estaca tiene uno. Lo demás es igual.
create or replace function public.boletin_solicitar(programa text, estaca text, alumno text, tipo text, nombre text, celular text, pin text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  yo uuid := auth.uid();
  quien text := public.dir_txt(nombre, 80);
  busca text := public.dir_txt(alumno, 100);
  cel text := public.dir_cel(celular);
  granito text := public.boletin_clave_nueva();
  ent uuid;
  m record;
  m_clase uuid;
  m_alumno uuid;
  m_persona text;
  nuevo uuid;
begin
  if yo is null then raise exception 'Sesión no válida'; end if;
  if programa not in ('S', 'I') then raise exception 'Elige Seminarios o Institutos'; end if;
  if tipo not in ('alumno', 'tutor') then raise exception 'Indica si eres el alumno o su padre, madre o tutor'; end if;
  if length(busca) < 6 or position(' ' in busca) = 0 then raise exception 'Escribe el nombre y los apellidos del alumno'; end if;
  if tipo = 'alumno' then quien := busca;
  elsif length(quien) < 5 or position(' ' in quien) = 0 then raise exception 'Escribe tu nombre y tu apellido'; end if;
  if cel = '' then raise exception 'Escribe un celular válido'; end if;
  if coalesce(pin, '') !~ '^\d{4}$' then raise exception 'El PIN debe tener 4 números'; end if;
  select x.entorno_id into ent from public.entorno_estacas x join public.entornos e on e.id = x.entorno_id and e.estado = 'activo'
  where x.nucleo = public.nucleo_estaca(estaca) and x.programa = programa
  order by (x.programa = 'I' and e.tipo = 'campus') desc, e.creado_en, e.id limit 1;
  if ent is null then raise exception 'Elige tu estaca de la lista'; end if;
  if (select count(*) from public.boletin_accesos a join public.boletin_sesiones z on z.acceso_id = a.id
      where z.usuario_id = yo and a.via = 'solicitud' and a.creado_en > now() - interval '24 hours') >= 4 then
    raise exception 'Ya enviaste varias solicitudes hoy. Espera la respuesta o pide el enlace a tu maestro.';
  end if;
  -- El mejor resultado, si no empata con otra persona (la misma en dos clases cuenta como una: vale la más reciente).
  for m in
    select q.*, dense_rank() over (order by q.p desc) as puesto from (
      select s.id, s.clase_id, coalesce(s.persona_id::text, public.norm_nombre(s.nombre)) as persona, c.inicio,
        public.puntaje_nombre(public.norm_nombre(s.nombre), busca, false) as p
      from public.clases c join public.clase_alumnos s on s.clase_id = c.id and s.retirado_en is null
      where c.programa = programa and c.base = 'ica' and public.nucleo_estaca(c.estaca) = public.nucleo_estaca(estaca)
        and (c.fin is null or c.fin > public.hoy_lima() - 120)
    ) q where q.p is not null order by q.p desc, q.inicio desc nulls last, q.id
  loop
    exit when m.puesto > 1;
    if m_persona is null then m_alumno := m.id; m_clase := m.clase_id; m_persona := m.persona;
    elsif m.persona <> m_persona then m_alumno := null; m_clase := null; exit; end if;
  end loop;
  -- Las solicitudes viejas que nadie pudo atender no se guardan para siempre.
  delete from public.boletin_accesos a where a.via = 'solicitud' and a.clase_id is null and a.creado_en < now() - interval '180 days';
  insert into public.boletin_accesos (clase_id, alumno_id, tipo, nombre, celular, sal, pin, estado, via, programa, estaca, buscado, entorno_id)
  values (m_clase, m_alumno, tipo, quien, cel, granito, public.boletin_pin(granito, pin), 'pendiente', 'solicitud', programa, public.dir_txt(estaca, 80), busca, ent)
  returning id into nuevo;
  perform public.boletin_abrir_sesion(nuevo);
  return jsonb_build_object('estado', 'enviada');
end;
$$;

-- ---------- 6. Permisos (las demás funciones conservan los que tenían) ----------
revoke execute on function public.firma_de_entorno(uuid, text) from public, anon, authenticated;

notify pgrst, 'reload schema';

commit;
