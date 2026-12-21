-- Resumen de reembolsos a maestros y supervisores (Informes → Resumen de reembolsos).
-- Requiere 0036, 0038 y 0062 aplicadas antes.
--
-- * Las personas son las del directorio de maestros (0062). Ahora el directorio también guarda supervisores
--   (cargo 'supervisor'): se agregan desde el directorio o desde este informe y se ven en los dos.
-- * Registro por año: para cada persona, su nombre como va en el registro, el monto aprobado en OMSE (mensual)
--   y si se quitó del registro de ese año. Lo pagado de cada mes es la suma de sus pagos.
-- * Planillas: los pagos que se registran un día van a la planilla de ese día (una por programa y fecha; se crea
--   sola). Cuando llega el aviso del depósito se marca como depositada y se avisa por WhatsApp solo a quienes
--   están en ella. Los pagos traídos del Excel no son de ninguna planilla.
--
-- Se aplica una sola vez, completa (va dentro de una transacción: si algo falla, no cambia nada).

begin;

-- ---------- 1. Supervisores en el directorio ----------
alter table public.directorio_maestros add column if not exists cargo text not null default 'maestro';
do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'directorio_maestros_cargo_check') then
    alter table public.directorio_maestros add constraint directorio_maestros_cargo_check check (cargo in ('maestro', 'supervisor'));
  end if;
end;
$$;

create or replace function public.dir_maestro_json(d public.directorio_maestros, con_control boolean)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select jsonb_build_object('id', d.id, 'programa', d.programa, 'estaca', d.estaca, 'clave', d.clave, 'nombre', d.nombre,
           'celular', d.celular, 'barrio', d.barrio, 'periodos', d.periodos, 'cargo', d.cargo)
         || case when con_control then jsonb_build_object('manual', d.manual, 'oculto', d.oculto, 'actualizado_en', d.actualizado_en)
                 else '{}'::jsonb end;
$$;

-- Igual que en 0062, y además guarda el cargo (maestro o supervisor) en el modo 'editar'.
-- El llenado automático ('sync') nunca cambia el cargo.
create or replace function public.directorio_maestros_guardar(filas jsonb, modo text default 'sync')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  f jsonb;
  p text;
  k text;
  n text;
  cl text;
  nom text;
  cg text;
  v_id uuid;
  r public.directorio_maestros;
  salida jsonb := '[]'::jsonb;
  c integer := 0;
begin
  if not public.es_admin() then raise exception 'Solo el administrador' using errcode = '42501'; end if;
  if coalesce(modo, '') not in ('sync', 'editar') then raise exception 'Modo no válido'; end if;
  if jsonb_typeof(filas) is distinct from 'array' or jsonb_array_length(filas) > 3000 or octet_length(filas::text) > 4000000 then
    raise exception 'Datos no válidos';
  end if;
  for f in select * from jsonb_array_elements(filas) loop
    p := coalesce(f ->> 'programa', '');
    k := public.dir_txt(f ->> 'estaca', 80);
    n := public.nucleo_estaca(k);
    cl := public.dir_txt(f ->> 'clave', 160);
    nom := public.dir_txt(f ->> 'nombre', 120);
    cg := case when f ->> 'cargo' in ('maestro', 'supervisor') then f ->> 'cargo' end;
    if p not in ('S', 'I') or n = '' or cl = '' or nom = '' then continue; end if;
    if not public.admin_ve(k, p) then continue; end if;
    if modo = 'sync' then
      insert into public.directorio_maestros as d (programa, estaca, nucleo, clave, nombre, celular, barrio, periodos)
      values (p, k, n, cl, nom, public.dir_txt(f ->> 'celular', 30), public.dir_txt(f ->> 'barrio', 80), public.dir_periodos(f -> 'periodos'))
      on conflict (programa, nucleo, clave) do update set
        celular = case when d.manual ? 'celular' or excluded.celular = '' then d.celular else excluded.celular end,
        barrio = case when d.manual ? 'barrio' or excluded.barrio = '' then d.barrio else excluded.barrio end,
        periodos = d.periodos || coalesce((
          select jsonb_object_agg(e.k, e.v) from jsonb_each(excluded.periodos) e(k, v)
          -- Sin curso conocido solo se agrega el periodo (no borra los cursos que ya tenía).
          where not (d.manual ? ('p:' || e.k)) and (jsonb_array_length(e.v) > 0 or not (d.periodos ? e.k))), '{}'::jsonb),
        actualizado_en = now();
      c := c + 1;
    else
      v_id := case when coalesce(f ->> 'id', '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then (f ->> 'id')::uuid end;
      if v_id is not null then
        select * into r from public.directorio_maestros d where d.id = v_id;
        if r.id is null or not public.admin_ve(r.estaca, r.programa) then continue; end if;
        update public.directorio_maestros d set
          programa = p, estaca = k, nucleo = n, clave = cl, nombre = nom,
          celular = public.dir_txt(f ->> 'celular', 30), barrio = public.dir_txt(f ->> 'barrio', 80),
          periodos = public.dir_periodos(f -> 'periodos'), manual = public.dir_manual(f -> 'manual'),
          oculto = coalesce(f -> 'oculto' = 'true'::jsonb, false), cargo = coalesce(cg, d.cargo), actualizado_en = now()
        where d.id = v_id
        returning * into r;
      else
        insert into public.directorio_maestros as d (programa, estaca, nucleo, clave, nombre, celular, barrio, periodos, manual, oculto, cargo)
        values (p, k, n, cl, nom, public.dir_txt(f ->> 'celular', 30), public.dir_txt(f ->> 'barrio', 80),
                public.dir_periodos(f -> 'periodos'), public.dir_manual(f -> 'manual'), coalesce(f -> 'oculto' = 'true'::jsonb, false),
                coalesce(cg, 'maestro'))
        on conflict (programa, nucleo, clave) do update set
          nombre = excluded.nombre, celular = excluded.celular, barrio = excluded.barrio,
          periodos = d.periodos || excluded.periodos, manual = d.manual || excluded.manual, oculto = excluded.oculto,
          cargo = case when cg is null then d.cargo else excluded.cargo end, actualizado_en = now()
        returning * into r;
      end if;
      salida := salida || jsonb_build_array(public.dir_maestro_json(r, true));
      c := c + 1;
    end if;
  end loop;
  return jsonb_build_object('n', c, 'filas', salida);
end;
$$;

-- ---------- 2. Tablas ----------
-- Registro de cada persona en un año.
create table if not exists public.reembolsos_anual (
  persona uuid not null references public.directorio_maestros(id) on delete cascade,
  anio integer not null check (anio between 2000 and 2100),
  nombre text not null default '',                -- como va en el registro ("Apellidos, Nombres"); '' = el del directorio
  mensual numeric(10, 2) check (mensual is null or mensual >= 0),   -- monto aprobado en OMSE (mensual)
  quitado boolean not null default false,         -- no va en el registro de ese año
  actualizado_en timestamptz not null default now(),
  primary key (persona, anio)
);
alter table public.reembolsos_anual enable row level security;
revoke all on public.reembolsos_anual from public, anon, authenticated;

-- Planillas: una por programa (entorno) y fecha.
create table if not exists public.reembolsos_planillas (
  id uuid primary key default gen_random_uuid(),
  entorno_id uuid not null references public.entornos(id) on delete cascade,
  fecha date not null,
  nota text not null default '',
  depositado date,                                -- día en que llegó el aviso del depósito
  avisados jsonb not null default '{}'::jsonb,    -- { "<persona>": "<cuándo se le avisó por WhatsApp>" }
  creado_en timestamptz not null default now(),
  creado_por uuid,
  unique (entorno_id, fecha)
);
alter table public.reembolsos_planillas enable row level security;
revoke all on public.reembolsos_planillas from public, anon, authenticated;

-- Pagos: lo reembolsado a una persona por un mes (de un año), en una planilla (o traído del Excel: planilla null).
create table if not exists public.reembolsos_pagos (
  id uuid primary key default gen_random_uuid(),
  persona uuid not null references public.directorio_maestros(id) on delete cascade,
  anio integer not null check (anio between 2000 and 2100),
  mes integer not null check (mes between 1 and 12),
  monto numeric(10, 2) not null check (monto > 0),
  planilla uuid references public.reembolsos_planillas(id) on delete cascade,
  creado_en timestamptz not null default now(),
  actualizado_en timestamptz not null default now()
);
create unique index if not exists reembolsos_pagos_planilla_uk on public.reembolsos_pagos (persona, anio, mes, planilla) where planilla is not null;
create unique index if not exists reembolsos_pagos_excel_uk on public.reembolsos_pagos (persona, anio, mes) where planilla is null;
create index if not exists reembolsos_pagos_planilla_ix on public.reembolsos_pagos (planilla);
alter table public.reembolsos_pagos enable row level security;
revoke all on public.reembolsos_pagos from public, anon, authenticated;

-- ---------- 3. Ayudas ----------
create or replace function public.rmb_planilla_json(p public.reembolsos_planillas)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select jsonb_build_object('id', p.id, 'fecha', p.fecha, 'nota', p.nota, 'depositado', p.depositado,
    'avisados', p.avisados, 'creado_en', p.creado_en);
$$;

create or replace function public.rmb_pago_json(x public.reembolsos_pagos)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select jsonb_build_object('id', x.id, 'persona', x.persona, 'anio', x.anio, 'mes', x.mes, 'monto', x.monto, 'planilla', x.planilla);
$$;

-- ¿Puede cambiar esa planilla? La del programa en el que trabaja (el general, cualquiera).
create or replace function public.rmb_puede_planilla(e uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select public.es_admin() and (e = public.entorno_actual()
    or exists (select 1 from public.perfiles p where p.id = auth.uid() and p.rol = 'admin' and p.general));
$$;

-- La persona, si el administrador puede verla (si no, error).
create or replace function public.rmb_persona(p_persona uuid)
returns public.directorio_maestros
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  m public.directorio_maestros;
begin
  select * into m from public.directorio_maestros d where d.id = p_persona;
  if m.id is null or not public.admin_ve(m.estaca, m.programa) then
    raise exception 'No se encontró a esa persona en tu directorio' using errcode = '42501';
  end if;
  return m;
end;
$$;

-- ---------- 4. Funciones del administrador ----------
-- Todo lo del informe: personas del directorio de su programa, su registro por año, sus pagos y las planillas.
create or replace function public.reembolsos_datos()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  e uuid := public.entorno_actual();
begin
  if not public.es_admin() then raise exception 'Solo el administrador' using errcode = '42501'; end if;
  return jsonb_build_object(
    'hoy', (now() at time zone 'America/Lima')::date,
    'personas', coalesce((
      select jsonb_agg(public.dir_maestro_json(d, true) order by d.nucleo, d.programa, d.nombre)
      from public.directorio_maestros d where public.en_entorno(d.estaca, d.programa)), '[]'::jsonb),
    'anual', coalesce((
      select jsonb_agg(jsonb_build_object('persona', a.persona, 'anio', a.anio, 'nombre', a.nombre, 'mensual', a.mensual, 'quitado', a.quitado))
      from public.reembolsos_anual a join public.directorio_maestros d on d.id = a.persona
      where public.en_entorno(d.estaca, d.programa)), '[]'::jsonb),
    'pagos', coalesce((
      select jsonb_agg(public.rmb_pago_json(x) order by x.anio, x.mes)
      from public.reembolsos_pagos x join public.directorio_maestros d on d.id = x.persona
      where public.en_entorno(d.estaca, d.programa)), '[]'::jsonb),
    'planillas', coalesce((
      select jsonb_agg(public.rmb_planilla_json(p) order by p.fecha desc)
      from public.reembolsos_planillas p where p.entorno_id = e), '[]'::jsonb));
end;
$$;

-- Pone lo reembolsado a una persona por un mes en una planilla (0 = lo quita). Sin planilla: la de hoy del
-- programa en el que trabaja (se crea sola). Una planilla que se queda sin pagos se borra.
-- p_excel: cambia lo traído del Excel (no es de ninguna planilla).
create or replace function public.reembolsos_pago(p_persona uuid, p_anio integer, p_mes integer, p_monto numeric,
                                                  p_planilla uuid default null, p_excel boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  m public.directorio_maestros;
  pl public.reembolsos_planillas;
  x public.reembolsos_pagos;
  e uuid := public.entorno_actual();
  hoy date := (now() at time zone 'America/Lima')::date;
  v numeric(10, 2) := round(coalesce(p_monto, 0), 2);
begin
  if not public.es_admin() then raise exception 'Solo el administrador' using errcode = '42501'; end if;
  if p_anio is null or p_anio not between 2000 and 2100 or p_mes is null or p_mes not between 1 and 12 or v < 0 or v > 1000000 then
    raise exception 'Datos no válidos';
  end if;
  m := public.rmb_persona(p_persona);
  if coalesce(p_excel, false) then
    if v = 0 then
      delete from public.reembolsos_pagos y where y.persona = m.id and y.anio = p_anio and y.mes = p_mes and y.planilla is null;
      return jsonb_build_object('planilla', null, 'pago', null, 'borrada', null);
    end if;
    insert into public.reembolsos_pagos as y (persona, anio, mes, monto, planilla) values (m.id, p_anio, p_mes, v, null)
    on conflict (persona, anio, mes) where planilla is null do update set monto = excluded.monto, actualizado_en = now()
    returning * into x;
    return jsonb_build_object('planilla', null, 'pago', public.rmb_pago_json(x), 'borrada', null);
  end if;
  if p_planilla is null then
    if e is null then raise exception 'No hay un programa activo'; end if;
    select * into pl from public.reembolsos_planillas p where p.entorno_id = e and p.fecha = hoy;
    if pl.id is null then
      if v = 0 then return jsonb_build_object('planilla', null, 'pago', null, 'borrada', null); end if;
      insert into public.reembolsos_planillas as p (entorno_id, fecha, creado_por) values (e, hoy, auth.uid())
      on conflict (entorno_id, fecha) do update set nota = p.nota
      returning * into pl;
    end if;
  else
    select * into pl from public.reembolsos_planillas p where p.id = p_planilla;
    if pl.id is null or not public.rmb_puede_planilla(pl.entorno_id) then raise exception 'No se encontró la planilla'; end if;
  end if;
  if v = 0 then
    delete from public.reembolsos_pagos y where y.planilla = pl.id and y.persona = m.id and y.anio = p_anio and y.mes = p_mes;
    if not exists (select 1 from public.reembolsos_pagos y where y.planilla = pl.id) then
      delete from public.reembolsos_planillas p where p.id = pl.id;
      return jsonb_build_object('planilla', null, 'pago', null, 'borrada', pl.id);
    end if;
    -- Ya no tiene pagos en la planilla: tampoco hay que avisarle.
    if not exists (select 1 from public.reembolsos_pagos y where y.planilla = pl.id and y.persona = m.id) then
      update public.reembolsos_planillas p set avisados = p.avisados - m.id::text where p.id = pl.id returning * into pl;
    end if;
    return jsonb_build_object('planilla', public.rmb_planilla_json(pl), 'pago', null, 'borrada', null);
  end if;
  insert into public.reembolsos_pagos as y (persona, anio, mes, monto, planilla) values (m.id, p_anio, p_mes, v, pl.id)
  on conflict (persona, anio, mes, planilla) where planilla is not null do update set monto = excluded.monto, actualizado_en = now()
  returning * into x;
  return jsonb_build_object('planilla', public.rmb_planilla_json(pl), 'pago', public.rmb_pago_json(x), 'borrada', null);
end;
$$;

-- Registro de una persona en un año: cambios = { nombre?, mensual? (número o null), quitado? }.
create or replace function public.reembolsos_anual_guardar(p_persona uuid, p_anio integer, cambios jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  m public.directorio_maestros;
  a public.reembolsos_anual;
  v_m numeric(10, 2);
  v_q boolean := coalesce(cambios -> 'quitado' = 'true'::jsonb, false);
begin
  if not public.es_admin() then raise exception 'Solo el administrador' using errcode = '42501'; end if;
  if p_anio is null or p_anio not between 2000 and 2100 or jsonb_typeof(cambios) is distinct from 'object' then raise exception 'Datos no válidos'; end if;
  m := public.rmb_persona(p_persona);
  if jsonb_typeof(cambios -> 'mensual') = 'number' then
    v_m := round((cambios ->> 'mensual')::numeric, 2);
    if v_m < 0 or v_m > 1000000 then raise exception 'Monto no válido'; end if;
  end if;
  if v_q and exists (select 1 from public.reembolsos_pagos y where y.persona = m.id and y.anio = p_anio) then
    raise exception 'Tiene reembolsos en %: no se puede quitar del registro de ese año', p_anio;
  end if;
  insert into public.reembolsos_anual as x (persona, anio, nombre, mensual, quitado)
  values (m.id, p_anio, public.dir_txt(cambios ->> 'nombre', 160), v_m, v_q)
  on conflict (persona, anio) do update set
    nombre = case when cambios ? 'nombre' then excluded.nombre else x.nombre end,
    mensual = case when cambios ? 'mensual' then excluded.mensual else x.mensual end,
    quitado = case when cambios ? 'quitado' then excluded.quitado else x.quitado end,
    actualizado_en = now()
  returning * into a;
  return jsonb_build_object('persona', a.persona, 'anio', a.anio, 'nombre', a.nombre, 'mensual', a.mensual, 'quitado', a.quitado);
end;
$$;

-- Cambia una planilla: cambios = { nota?, fecha?, depositado? (fecha o null), aviso?: { persona, si } }.
create or replace function public.reembolsos_planilla_editar(p_id uuid, cambios jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  pl public.reembolsos_planillas;
  f date;
  per text;
begin
  if not public.es_admin() then raise exception 'Solo el administrador' using errcode = '42501'; end if;
  if jsonb_typeof(cambios) is distinct from 'object' then raise exception 'Datos no válidos'; end if;
  select * into pl from public.reembolsos_planillas p where p.id = p_id;
  if pl.id is null or not public.rmb_puede_planilla(pl.entorno_id) then raise exception 'No se encontró la planilla'; end if;
  if cambios ? 'nota' then
    update public.reembolsos_planillas p set nota = public.dir_txt(cambios ->> 'nota', 200) where p.id = pl.id;
  end if;
  if coalesce(cambios ->> 'fecha', '') ~ '^\d{4}-\d{2}-\d{2}$' then
    f := (cambios ->> 'fecha')::date;
    if f <> pl.fecha then
      if exists (select 1 from public.reembolsos_planillas p where p.entorno_id = pl.entorno_id and p.fecha = f) then
        raise exception 'Ya hay una planilla del %', to_char(f, 'DD/MM/YYYY');
      end if;
      update public.reembolsos_planillas p set fecha = f where p.id = pl.id;
    end if;
  end if;
  if cambios ? 'depositado' then
    update public.reembolsos_planillas p
    set depositado = case when coalesce(cambios ->> 'depositado', '') ~ '^\d{4}-\d{2}-\d{2}$' then (cambios ->> 'depositado')::date end
    where p.id = pl.id;
  end if;
  if jsonb_typeof(cambios -> 'aviso') = 'object' then
    per := cambios -> 'aviso' ->> 'persona';
    if coalesce(per, '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
      if coalesce(cambios -> 'aviso' -> 'si' = 'true'::jsonb, false) then
        if exists (select 1 from public.reembolsos_pagos y where y.planilla = pl.id and y.persona = per::uuid) then
          update public.reembolsos_planillas p set avisados = p.avisados || jsonb_build_object(per, now()) where p.id = pl.id;
        end if;
      else
        update public.reembolsos_planillas p set avisados = p.avisados - per where p.id = pl.id;
      end if;
    end if;
  end if;
  select * into pl from public.reembolsos_planillas p where p.id = pl.id;
  return public.rmb_planilla_json(pl);
end;
$$;

-- Borra una planilla con sus pagos.
create or replace function public.reembolsos_planilla_borrar(p_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  pl public.reembolsos_planillas;
begin
  if not public.es_admin() then raise exception 'Solo el administrador' using errcode = '42501'; end if;
  select * into pl from public.reembolsos_planillas p where p.id = p_id;
  if pl.id is null or not public.rmb_puede_planilla(pl.entorno_id) then raise exception 'No se encontró la planilla'; end if;
  delete from public.reembolsos_planillas p where p.id = pl.id;
  return true;
end;
$$;

-- Trae el registro de un año desde el Excel: filas = [{ persona, nombre?, mensual?, meses: { "1": 120, … } }].
-- Lo traído del Excel por mes es lo que falta para llegar a la cifra del Excel después de lo que ya está en
-- planillas (si el Excel ya lo incluye, no se cuenta dos veces). Volver a traerlo reemplaza lo traído antes.
create or replace function public.reembolsos_importar(p_anio integer, filas jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  f jsonb;
  m public.directorio_maestros;
  mm integer;
  v numeric(10, 2);
  s numeric(10, 2);
  v_m numeric(10, 2);
  n integer := 0;
  np integer := 0;
begin
  if not public.es_admin() then raise exception 'Solo el administrador' using errcode = '42501'; end if;
  if p_anio is null or p_anio not between 2000 and 2100 or jsonb_typeof(filas) is distinct from 'array'
     or jsonb_array_length(filas) > 2000 or octet_length(filas::text) > 2000000 then
    raise exception 'Datos no válidos';
  end if;
  for f in select * from jsonb_array_elements(filas) loop
    if coalesce(f ->> 'persona', '') !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then continue; end if;
    m := public.rmb_persona((f ->> 'persona')::uuid);
    v_m := case when jsonb_typeof(f -> 'mensual') = 'number' then round((f ->> 'mensual')::numeric, 2) end;
    if v_m is not null and (v_m < 0 or v_m > 1000000) then v_m := null; end if;
    insert into public.reembolsos_anual as x (persona, anio, nombre, mensual, quitado)
    values (m.id, p_anio, public.dir_txt(f ->> 'nombre', 160), v_m, false)
    on conflict (persona, anio) do update set
      nombre = case when excluded.nombre <> '' then excluded.nombre else x.nombre end,
      mensual = case when f ? 'mensual' then excluded.mensual else x.mensual end,
      quitado = false, actualizado_en = now();
    n := n + 1;
    for mm in 1..12 loop
      v := case when jsonb_typeof(f -> 'meses' -> (mm::text)) = 'number' then round((f -> 'meses' ->> (mm::text))::numeric, 2) else 0 end;
      if v > 1000000 then v := 0; end if;
      select coalesce(sum(y.monto), 0) into s from public.reembolsos_pagos y
      where y.persona = m.id and y.anio = p_anio and y.mes = mm and y.planilla is not null;
      if v - s > 0 then
        insert into public.reembolsos_pagos as y (persona, anio, mes, monto, planilla) values (m.id, p_anio, mm, v - s, null)
        on conflict (persona, anio, mes) where planilla is null do update set monto = excluded.monto, actualizado_en = now();
        np := np + 1;
      else
        delete from public.reembolsos_pagos y where y.persona = m.id and y.anio = p_anio and y.mes = mm and y.planilla is null;
      end if;
    end loop;
  end loop;
  return jsonb_build_object('n', n, 'pagos', np);
end;
$$;

-- ---------- 5. Permisos de ejecución ----------
revoke execute on function public.rmb_planilla_json(public.reembolsos_planillas) from public, anon, authenticated;
revoke execute on function public.rmb_pago_json(public.reembolsos_pagos) from public, anon, authenticated;
revoke execute on function public.rmb_puede_planilla(uuid) from public, anon, authenticated;
revoke execute on function public.rmb_persona(uuid) from public, anon, authenticated;
revoke execute on function public.dir_maestro_json(public.directorio_maestros, boolean) from public, anon, authenticated;
revoke execute on function public.directorio_maestros_guardar(jsonb, text) from public, anon;
grant execute on function public.directorio_maestros_guardar(jsonb, text) to authenticated;
revoke execute on function public.reembolsos_datos() from public, anon;
grant execute on function public.reembolsos_datos() to authenticated;
revoke execute on function public.reembolsos_pago(uuid, integer, integer, numeric, uuid, boolean) from public, anon;
grant execute on function public.reembolsos_pago(uuid, integer, integer, numeric, uuid, boolean) to authenticated;
revoke execute on function public.reembolsos_anual_guardar(uuid, integer, jsonb) from public, anon;
grant execute on function public.reembolsos_anual_guardar(uuid, integer, jsonb) to authenticated;
revoke execute on function public.reembolsos_planilla_editar(uuid, jsonb) from public, anon;
grant execute on function public.reembolsos_planilla_editar(uuid, jsonb) to authenticated;
revoke execute on function public.reembolsos_planilla_borrar(uuid) from public, anon;
grant execute on function public.reembolsos_planilla_borrar(uuid) to authenticated;
revoke execute on function public.reembolsos_importar(integer, jsonb) from public, anon;
grant execute on function public.reembolsos_importar(integer, jsonb) to authenticated;

commit;

notify pgrst, 'reload schema';
