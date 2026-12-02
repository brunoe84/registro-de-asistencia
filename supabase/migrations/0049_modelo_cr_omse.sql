-- Modelo Coordinador: OMSE (documento interno) por persona; se mantiene de un mes a otro.
-- Requiere 0048 aplicada antes.

begin;
alter table public.modelo_cr_personas add column if not exists omse boolean not null default false;
notify pgrst, 'reload schema';
commit;
