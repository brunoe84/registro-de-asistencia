-- Class Roll de Wise: los alumnos nuevos que aparecen en Wise se suman solos a su clase de la app.
-- Requiere 0036 aplicada antes.
--
-- * La app (administrador, al leer el Class Roll) decide quiénes faltan comparando los nombres por sus
--   palabras (en cualquier orden) y llama a esta función con esos nombres.
-- * Solo agrega: nunca retira ni cambia a nadie. Si el nombre ya está en la clase (aunque esté retirado),
--   no se vuelve a agregar.

begin;

create or replace function public.sumar_alumnos_wise(clase uuid, nombres text[])
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  n integer;
begin
  if not public.es_admin() or not public.admin_ve_clase(sumar_alumnos_wise.clase) then
    raise exception 'Solo el administrador' using errcode = '42501';
  end if;
  with nuevos as (
    insert into public.clase_alumnos (clase_id, nombre, estaca, origen)
    select c.id, left(trim(x.nombre), 120), c.estaca, 'importado'
    from unnest(sumar_alumnos_wise.nombres) as x(nombre)
    join public.clases c on c.id = sumar_alumnos_wise.clase
    where trim(coalesce(x.nombre, '')) <> ''
    on conflict on constraint clase_alumnos_clave do nothing
    returning 1
  )
  select count(*) into n from nuevos;
  return n;
end;
$$;

revoke all on function public.sumar_alumnos_wise(uuid, text[]) from public, anon;
grant execute on function public.sumar_alumnos_wise(uuid, text[]) to authenticated;

commit;

notify pgrst, 'reload schema';
