-- Revisión de seguridad 2026-12-13 (S-16): una coincidencia deshecha (o rota por un bloqueo)
-- no puede volver a crearse. Antes, como los dos "me gusta" se quedan, quien fue descartado podía
-- dar otro "me gusta" llamando directamente a swipe() y la coincidencia y el chat volvían.
-- Solo agrega una tabla y cambia funciones: no borra ni cambia datos existentes.

-- Parejas cuya coincidencia se deshizo o se rompió por un bloqueo. Uso interno: nadie la lee ni
-- la escribe directamente (RLS sin políticas).
create table public.ended_matches (
  user_a uuid not null references auth.users (id) on delete cascade,
  user_b uuid not null references auth.users (id) on delete cascade,
  ended_at timestamptz not null default now(),
  primary key (user_a, user_b),
  check (user_a < user_b)
);
create index ended_matches_user_b_idx on public.ended_matches (user_b);

alter table public.ended_matches enable row level security;
revoke all on table public.ended_matches from anon, authenticated;

-- Las coincidencias deshechas antes de esta migración: dos "me gusta" mutuos sin coincidencia
-- vienen de deshacer o de bloquear (o de pruebas del 2026-11-09, antes de que existieran las
-- coincidencias: conviene mirar cuántas filas entran antes de aplicarla).
insert into public.ended_matches (user_a, user_b)
select least(s.swiper_id, s.target_id), greatest(s.swiper_id, s.target_id)
from public.swipes s
join public.swipes r on r.swiper_id = s.target_id and r.target_id = s.swiper_id and r.action = 'me_gusta'
where s.action = 'me_gusta'
  and s.swiper_id < s.target_id
  and not exists (
    select 1 from public.matches m
    where m.user_a = least(s.swiper_id, s.target_id) and m.user_b = greatest(s.swiper_id, s.target_id)
  )
on conflict do nothing;

-- Deshace una coincidencia propia: se borra con su chat y la pareja queda apuntada para que no
-- vuelva. Los "me gusta" se quedan, así que no volvéis a salir en Descubrir. La otra persona no
-- recibe aviso.
create or replace function public.unmatch(other uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := (select auth.uid());
  found_rows integer;
begin
  if me is null then
    raise exception 'Hace falta iniciar sesión.' using errcode = 'insufficient_privilege';
  end if;
  perform pg_advisory_xact_lock(hashtext(least(me, other)::text || greatest(me, other)::text));
  delete from public.matches where user_a = least(me, other) and user_b = greatest(me, other);
  get diagnostics found_rows = row_count;
  if found_rows > 0 then
    insert into public.ended_matches (user_a, user_b)
    values (least(me, other), greatest(me, other))
    on conflict do nothing;
  end if;
end;
$$;

revoke execute on function public.unmatch(uuid) from public, anon;
grant execute on function public.unmatch(uuid) to authenticated;

-- Guarda el bloqueo y borra la coincidencia (sus mensajes se borran con ella). Si había
-- coincidencia, la pareja queda apuntada: al desbloquear no vuelve. Uso interno.
create or replace function public.apply_block(me uuid, target uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  found_rows integer;
begin
  -- El mismo candado que swipe(), para que no se cree una coincidencia a la vez.
  perform pg_advisory_xact_lock(hashtext(least(me, target)::text || greatest(me, target)::text));
  insert into public.blocks (blocker_id, blocked_id) values (me, target) on conflict do nothing;
  delete from public.matches where user_a = least(me, target) and user_b = greatest(me, target);
  get diagnostics found_rows = row_count;
  if found_rows > 0 then
    insert into public.ended_matches (user_a, user_b)
    values (least(me, target), greatest(me, target))
    on conflict do nothing;
  end if;
end;
$$;

revoke execute on function public.apply_block(uuid, uuid) from public, anon, authenticated;

-- Igual que antes, pero no rehace una coincidencia deshecha y solo devuelve "sí" si la
-- coincidencia es nueva.
create or replace function public.record_swipe(me uuid, target uuid, choice public.swipe_action, is_super boolean, note text default null)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  clean_note text := nullif(btrim(note), '');
  new_match boolean;
begin
  if me is null then
    raise exception 'Hace falta iniciar sesión.' using errcode = 'insufficient_privilege';
  end if;
  if not public.can_see_profile(target::text) then
    raise exception 'Perfil no disponible.' using errcode = 'insufficient_privilege';
  end if;
  if clean_note is not null and choice <> 'me_gusta' then
    raise exception 'Solo un "me gusta" lleva mensaje.' using errcode = 'check_violation';
  end if;

  if is_super then
    -- Un candado por persona, para que dos superlikes a la vez no se salten el límite.
    perform pg_advisory_xact_lock(hashtext('superlike:' || me::text));
    if exists (
      select 1 from public.swipes
      where swiper_id = me and super and created_at >= public.madrid_day_start()
    ) then
      raise exception 'Ya has usado tu superlike de hoy.' using errcode = 'check_violation';
    end if;
    if exists (select 1 from public.swipes where swiper_id = me and target_id = target and action = 'me_gusta') then
      raise exception 'Ya te gusta este perfil.' using errcode = 'check_violation';
    end if;
  end if;

  -- Un candado por pareja, para que dos "me gusta" a la vez no se pierdan la coincidencia.
  perform pg_advisory_xact_lock(hashtext(least(me, target)::text || greatest(me, target)::text));

  insert into public.swipes (swiper_id, target_id, action, super, note)
  values (me, target, choice, is_super, clean_note)
  on conflict (swiper_id, target_id) do update
    set action = excluded.action, super = excluded.super, note = excluded.note, created_at = now()
    where public.swipes.action = 'paso';

  if choice = 'me_gusta'
    and not exists (
      select 1 from public.ended_matches e
      where e.user_a = least(me, target) and e.user_b = greatest(me, target)
    )
    and exists (select 1 from public.swipes where swiper_id = me and target_id = target and action = 'me_gusta')
    and exists (select 1 from public.swipes where swiper_id = target and target_id = me and action = 'me_gusta')
  then
    -- Quien da el segundo "me gusta" ve el aviso en ese momento: para esa persona ya está vista.
    with created as (
      insert into public.matches (user_a, user_b, a_seen_at, b_seen_at)
      values (
        least(me, target), greatest(me, target),
        case when me < target then now() end,
        case when me > target then now() end
      )
      on conflict do nothing
      returning 1
    )
    select exists (select 1 from created) into new_match;

    -- Los mensajes de los "me gusta" abren el chat: primero el más antiguo.
    if new_match then
      insert into public.messages (user_a, user_b, sender_id, body)
      select least(me, target), greatest(me, target), s.swiper_id, s.note
      from public.swipes s
      where s.note is not null
        and ((s.swiper_id = me and s.target_id = target) or (s.swiper_id = target and s.target_id = me))
      order by s.created_at;
    end if;
    -- Solo "sí" si la coincidencia es nueva, para no repetir el aviso de coincidencia.
    return new_match;
  end if;
  return false;
end;
$$;

revoke execute on function public.record_swipe(uuid, uuid, public.swipe_action, boolean, text) from public, anon, authenticated;
