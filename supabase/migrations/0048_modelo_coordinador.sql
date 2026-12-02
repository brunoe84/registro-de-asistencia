-- Informe «Modelo Coordinador» (Informes): seguimiento mensual de capacitaciones (semanas 1 a 4) y
-- conversaciones con maestros y supervisores. Los maestros salen del Class Roll de Wise (siempre al día);
-- aquí se guardan solo las marcas de cada mes y los datos que agrega el administrador (supervisores,
-- barrio, celular, quién es supervisor, quién no va en la lista). Cada entorno, lo suyo; solo administradores.

begin;

create table if not exists public.modelo_cr (
  entorno_id uuid not null default public.entorno_actual() references public.entornos (id) on delete cascade,
  mes text not null check (mes ~ '^\d{4}-\d{2}$'),
  clave text not null,                       -- persona: programa|nombre normalizado
  marcas jsonb not null default '{}'::jsonb, -- { s1, s2, s3, s4, coord, sup }
  actualizado_en timestamptz not null default now(),
  primary key (entorno_id, mes, clave)
);

create table if not exists public.modelo_cr_personas (
  entorno_id uuid not null default public.entorno_actual() references public.entornos (id) on delete cascade,
  clave text not null,
  nombre text not null default '',
  estaca text not null default '',
  barrio text not null default '',
  programa text not null default '' check (programa in ('', 'S', 'I')),
  maestro boolean not null default false,
  supervisor boolean not null default false,
  celular text not null default '',
  manual boolean not null default false,     -- agregado a mano (no viene del Class Roll)
  oculto boolean not null default false,     -- no va en la lista
  actualizado_en timestamptz not null default now(),
  primary key (entorno_id, clave)
);

alter table public.modelo_cr enable row level security;
alter table public.modelo_cr_personas enable row level security;
revoke all on public.modelo_cr, public.modelo_cr_personas from anon;
grant select, insert, update, delete on public.modelo_cr, public.modelo_cr_personas to authenticated;

drop policy if exists "admin modelo cr" on public.modelo_cr;
create policy "admin modelo cr" on public.modelo_cr for all to authenticated
  using (public.es_admin() and entorno_id = public.entorno_actual())
  with check (public.es_admin() and entorno_id = public.entorno_actual());
drop policy if exists "admin modelo cr personas" on public.modelo_cr_personas;
create policy "admin modelo cr personas" on public.modelo_cr_personas for all to authenticated
  using (public.es_admin() and entorno_id = public.entorno_actual())
  with check (public.es_admin() and entorno_id = public.entorno_actual());

notify pgrst, 'reload schema';

commit;
