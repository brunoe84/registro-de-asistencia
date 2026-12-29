-- Enlace para los maestros de una estaca, y "Entran solos" como opción inicial de los boletines.
-- Requiere 0065 aplicada antes (funciona con la 0066 o sin ella). Si se ejecuta otra vez, no cambia nada.
--
-- * Cada estaca de un entorno tiene un enlace para sus maestros, con una clave larga al azar. Solo el administrador lo
--   ve, lo cambia o lo apaga. El maestro lo abre, toca su clase y le sale el enlace de esa clase, listo para enviarlo
--   por WhatsApp a sus alumnos y padres. No necesita adoptar la clase ni registrarse.
-- * Con él se ven las clases de la estaca (maestro, programa, horario, curso, fechas y cuántos alumnos tiene), nunca
--   los nombres de los alumnos. Si el enlace de una clase se apagó, aquí no se vuelve a encender.
-- * El enlace nuevo de una clase deja entrar solos a 1 alumno y 2 padres o tutores por alumno; los demás esperan, y en
--   Institutos el padre o tutor siempre espera, como hasta ahora. Los enlaces que ya existían quedan como estaban: el
--   administrador puede pasar los de una estaca a "Entran solos", y entonces entran también quienes ya esperaban.

begin;

-- ---------- 1. "Entran solos" viene marcado ----------
alter table public.boletin_clases alter column aprobar set default false;
-- Clases con ajustes guardados que todavía no comparten: su enlace también empieza así.
update public.boletin_clases b set aprobar = false where b.clave is null and b.aprobar;

-- Pasa estas clases a "Entran solos" y deja entrar a quienes ya esperaban, con las mismas reglas que al registrarse
-- (boletin_registrar): por orden de llegada, 1 alumno y 2 padres o tutores por alumno. Siguen esperando el padre o tutor
-- en Institutos, quien pidió el boletín sin tener el enlace y quien ya fue quitado de la clase con ese mismo celular.
create or replace function public.boletin_entran_solos(p_clases uuid[])
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.boletin_clases b set aprobar = false, cambiado_en = now() where b.clase_id = any (p_clases) and b.aprobar;
  -- Un cambio a la vez por alumno: así no entra nadie de más si alguien se registra en ese momento.
  perform 1 from public.clase_alumnos s
  where s.id in (select a.alumno_id from public.boletin_accesos a where a.clase_id = any (p_clases) and a.estado = 'pendiente')
  order by s.id for update;
  update public.boletin_accesos x set estado = 'activo', resuelto_en = now()
  from (select a.id, a.tipo,
      row_number() over (partition by a.alumno_id, a.tipo order by a.creado_en, a.id)
        + (select count(*) from public.boletin_accesos v where v.alumno_id = a.alumno_id and v.tipo = a.tipo and v.estado = 'activo') as lugar
    from public.boletin_accesos a
    join public.clases c on c.id = a.clase_id
    join public.clase_alumnos s on s.id = a.alumno_id and s.clase_id = a.clase_id and s.retirado_en is null
    where a.clase_id = any (p_clases) and a.estado = 'pendiente' and a.via = 'enlace' and not (c.programa = 'I' and a.tipo = 'tutor')
      and not exists (select 1 from public.boletin_sesiones z
        join public.boletin_sesiones w on w.usuario_id = z.usuario_id
        join public.boletin_accesos y on y.id = w.acceso_id and y.clase_id = a.clase_id and y.estado = 'quitado'
        where z.acceso_id = a.id)) q
  where x.id = q.id and q.lugar <= case when q.tipo = 'alumno' then 1 else 2 end;
end;
$$;

-- La de 0065, igual; solo que al elegir "Entran solos" entran también quienes ya esperaban.
-- accion: crear (o volver a encender) · cambiar (clave nueva; quien ya entró sigue viendo) · apagar · aprobar_si · aprobar_no
create or replace function public.boletin_enlace(clase uuid, accion text default 'crear')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not public.puede_editar_clase(clase) then
    raise exception 'Solo el maestro de la clase o el administrador' using errcode = '42501';
  end if;
  if accion not in ('crear', 'cambiar', 'apagar', 'aprobar_si', 'aprobar_no') then
    raise exception 'Acción no válida';
  end if;
  insert into public.boletin_clases (clase_id, creado_por) values (clase, auth.uid()) on conflict (clase_id) do nothing;
  update public.boletin_clases b set
    clave = case when accion = 'cambiar' or (accion = 'crear' and b.clave is null) then public.boletin_clave_nueva() else b.clave end,
    activo = case when accion in ('crear', 'cambiar') then true when accion = 'apagar' then false else b.activo end,
    aprobar = case when accion = 'aprobar_si' then true when accion = 'aprobar_no' then false else b.aprobar end,
    cambiado_en = now()
  where b.clase_id = clase;
  if accion = 'aprobar_no' then perform public.boletin_entran_solos(array[clase]); end if;
  return (select jsonb_build_object('clave', b.clave, 'activo', b.activo, 'aprobar', b.aprobar) from public.boletin_clases b where b.clase_id = clase);
end;
$$;

-- ---------- 2. Un enlace por estaca ----------
create table if not exists public.boletin_estacas (
  entorno_id uuid not null references public.entornos (id) on delete cascade,
  nucleo text not null,                           -- nucleo_estaca(estaca): la misma para Seminarios e Institutos
  clave text not null unique,                     -- la del enlace
  activo boolean not null default true,           -- false = apagado: los maestros no lo pueden abrir
  creado_en timestamptz not null default now(),
  cambiado_en timestamptz not null default now(),
  primary key (entorno_id, nucleo)
);
alter table public.boletin_estacas enable row level security;
revoke all on public.boletin_estacas from public, anon, authenticated;

-- Clases de una estaca que lleva el entorno: las que siguen y las que terminaron hace menos de cuatro meses (el
-- boletín final también se comparte).
create or replace function public.boletin_clases_estaca(p_entorno uuid, p_nucleo text)
returns setof uuid
language sql
stable
security definer
set search_path = ''
as $$
  select c.id from public.clases c
  where c.base = 'ica' and public.nucleo_estaca(c.estaca) = p_nucleo and public.par_de(p_entorno, c.estaca, c.programa)
    and coalesce(c.fin, c.inicio + 300, public.hoy_lima()) > public.hoy_lima() - 120;
$$;

-- El enlace que corresponde a una clave, si el entorno sigue activo y todavía lleva esa estaca.
create or replace function public.boletin_estaca_de(p_clave text)
returns public.boletin_estacas
language sql
stable
security definer
set search_path = ''
as $$
  select m from public.boletin_estacas m
  join public.entornos e on e.id = m.entorno_id and e.estado = 'activo'
  where m.clave = p_clave
    and exists (select 1 from public.entorno_estacas x where x.entorno_id = m.entorno_id and x.nucleo = m.nucleo);
$$;

-- Administrador: los enlaces de sus estacas (crea los que falten). accion: ver · cambiar · apagar · encender · solos
-- (en todas las clases de esa estaca entran solos, también quienes ya esperaban).
create or replace function public.boletin_enlaces_maestros(estaca text default null, accion text default 'ver')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  e uuid := public.entorno_actual();
  n text := public.nucleo_estaca(estaca);
begin
  if not public.es_admin() or e is null then
    raise exception 'Solo el administrador' using errcode = '42501';
  end if;
  if accion not in ('ver', 'cambiar', 'apagar', 'encender', 'solos') then
    raise exception 'Acción no válida';
  end if;
  insert into public.boletin_estacas (entorno_id, nucleo, clave)
  select e, q.nucleo, public.boletin_clave_nueva()
  from (select distinct x.nucleo from public.entorno_estacas x where x.entorno_id = e and x.nucleo <> '') q
  on conflict (entorno_id, nucleo) do nothing;
  if accion <> 'ver' then
    if not public.par_de(e, estaca, null) then
      raise exception 'Esa estaca no es de tu programa';
    end if;
    if accion = 'solos' then
      perform public.boletin_entran_solos(array(select public.boletin_clases_estaca(e, n)));
    else
      update public.boletin_estacas m set
        clave = case when accion = 'cambiar' then public.boletin_clave_nueva() else m.clave end,
        activo = accion <> 'apagar', cambiado_en = now()
      where m.entorno_id = e and m.nucleo = n;
    end if;
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('estaca', q.estaca, 'clave', m.clave, 'activo', m.activo,
      -- Clases ya compartidas donde alguien tiene que aprobar a cada persona.
      'aprueban', (select count(*) from public.boletin_clases b where b.clave is not null and b.activo and b.aprobar
        and b.clase_id in (select public.boletin_clases_estaca(e, q.nucleo)))) order by q.estaca)
    from (select x.nucleo, (array_agg(x.estaca order by length(x.estaca) desc, x.estaca))[1] as estaca
      from public.entorno_estacas x where x.entorno_id = e group by x.nucleo) q
    join public.boletin_estacas m on m.entorno_id = e and m.nucleo = q.nucleo), '[]'::jsonb);
end;
$$;

-- Maestro: al abrir el enlace, las clases de su estaca para que toque la suya. Sin nombres de alumnos.
create or replace function public.boletin_para_maestros(clave text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  m public.boletin_estacas%rowtype;
begin
  if auth.uid() is null then raise exception 'Sesión no válida'; end if;
  select * into m from public.boletin_estaca_de(clave);
  if m.clave is null then return jsonb_build_object('estado', 'no'); end if;
  if not m.activo then return jsonb_build_object('estado', 'apagado'); end if;
  return jsonb_build_object('estado', 'ok',
    'estaca', (select x.estaca from public.entorno_estacas x where x.entorno_id = m.entorno_id and x.nucleo = m.nucleo
      order by length(x.estaca) desc, x.estaca limit 1),
    'clases', coalesce((select jsonb_agg(jsonb_build_object('id', c.id, 'maestro', c.maestro_nombre, 'titulo', c.titulo, 'programa', c.programa,
        'barrio', c.barrio, 'horario', c.horario, 'curso', c.curso, 'inicio', c.inicio, 'fin', c.fin,
        'alumnos', (select count(*) from public.clase_alumnos s where s.clase_id = c.id and s.retirado_en is null),
        'compartido', b.clave is not null and b.activo,
        'mia', exists (select 1 from public.clase_accesos t where t.clase_id = c.id and t.usuario_id = auth.uid() and (t.vence_en is null or t.vence_en > now())))
        order by c.maestro_nombre, c.horario, c.id)
      from public.clases c
      left join public.boletin_clases b on b.clase_id = c.id
      where c.id in (select public.boletin_clases_estaca(m.entorno_id, m.nucleo))), '[]'::jsonb));
end;
$$;

-- El maestro tocó su clase: el enlace para sus alumnos y padres (se crea si todavía no tenía) y en cuántos alumnos ya
-- entró alguien.
create or replace function public.boletin_elegir_clase(clave text, clase uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  m public.boletin_estacas%rowtype;
begin
  if auth.uid() is null then raise exception 'Sesión no válida'; end if;
  select * into m from public.boletin_estaca_de(clave);
  if m.clave is null then return jsonb_build_object('estado', 'no'); end if;
  if not m.activo then return jsonb_build_object('estado', 'apagado'); end if;
  if not exists (select 1 from public.boletin_clases_estaca(m.entorno_id, m.nucleo) t(id) where t.id = clase) then
    return jsonb_build_object('estado', 'sin_clase');
  end if;
  insert into public.boletin_clases (clase_id, clave, aprobar, creado_por)
  values (clase, public.boletin_clave_nueva(), false, auth.uid()) on conflict (clase_id) do nothing;
  update public.boletin_clases b set clave = public.boletin_clave_nueva(), aprobar = false, cambiado_en = now()
  where b.clase_id = clase and b.clave is null and b.activo;
  return (select jsonb_build_object('estado', 'ok',
      'clase', jsonb_build_object('id', c.id, 'maestro', c.maestro_nombre, 'titulo', c.titulo, 'programa', c.programa, 'estaca', c.estaca, 'horario', c.horario, 'curso', c.curso),
      'enlace', jsonb_build_object('clave', case when b.activo then b.clave end, 'activo', b.activo, 'aprobar', b.aprobar),
      'alumnos', (select count(*) from public.clase_alumnos s where s.clase_id = c.id and s.retirado_en is null),
      'con', (select count(distinct a.alumno_id) from public.boletin_accesos a
        join public.clase_alumnos s on s.id = a.alumno_id and s.retirado_en is null where a.clase_id = c.id and a.estado = 'activo'))
    from public.clases c join public.boletin_clases b on b.clase_id = c.id where c.id = clase);
end;
$$;

-- ---------- 3. Permisos ----------
revoke execute on function public.boletin_entran_solos(uuid[]) from public, anon, authenticated;
revoke execute on function public.boletin_clases_estaca(uuid, text) from public, anon, authenticated;
revoke execute on function public.boletin_estaca_de(text) from public, anon, authenticated;
revoke execute on function public.boletin_enlaces_maestros(text, text) from public, anon;
revoke execute on function public.boletin_para_maestros(text) from public, anon;
revoke execute on function public.boletin_elegir_clase(text, uuid) from public, anon;
grant execute on function public.boletin_enlaces_maestros(text, text) to authenticated;
grant execute on function public.boletin_para_maestros(text) to authenticated;
grant execute on function public.boletin_elegir_clase(text, uuid) to authenticated;

notify pgrst, 'reload schema';

commit;
