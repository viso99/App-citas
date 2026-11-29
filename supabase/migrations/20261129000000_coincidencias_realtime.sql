-- Revisión de seguridad 2026-11-29 (S-9, docs/seguridad.md).
-- Realtime no aplica RLS a los borrados: a quien escucha "DELETE" en matches le manda la
-- identidad de la fila borrada. Hasta ahora esa identidad era la clave (user_a, user_b), es
-- decir, los ids de las dos personas de cualquier coincidencia que se deshacía.
-- Arreglo: la identidad que viaja en los cambios pasa a ser un uuid al azar sin significado.
-- No toca la clave, las referencias desde messages ni los datos que ya hay: solo añade una
-- columna (se rellena sola) y cambia qué columnas se copian al registro de cambios.

alter table public.matches
  add column realtime_id uuid not null default gen_random_uuid();

alter table public.matches
  add constraint matches_realtime_id_key unique (realtime_id);

alter table public.matches replica identity using index matches_realtime_id_key;
