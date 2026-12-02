-- Modelo Coordinador: enlace de Google Maps por persona (ubicación del maestro o supervisor).
-- Requiere 0048 aplicada antes.

begin;
alter table public.modelo_cr_personas add column if not exists maps text not null default '';
notify pgrst, 'reload schema';
commit;
