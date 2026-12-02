-- State 3915 — Migration 6: SVS scoreboard with player names.
-- Members cannot read other players' profiles, so this returns names only for
-- score rows the caller may already see (own; same VERIFIED alliance; admins all).
create or replace function public.svs_scoreboard(p_event_id uuid)
returns table (score_id uuid, user_id uuid, ingame_name text, alliance_tag text, day_number int, points bigint, version int)
language sql stable security definer set search_path = '' as $$
  select s.id, s.user_id, p.ingame_name, a.tag, s.day_number, s.points, s.version
  from public.svs_scores s
  join public.core_profiles p on p.user_id = s.user_id
  left join public.core_alliances a on a.id = s.alliance_id
  where s.event_id = p_event_id
    and (private.is_admin()
         or (private.is_member() and (s.user_id = auth.uid()
             or (s.alliance_id is not null and s.alliance_id = private.my_alliance()))))
  order by s.day_number, s.points desc
$$;
revoke execute on function public.svs_scoreboard(uuid) from public, anon, authenticated, service_role;
grant execute on function public.svs_scoreboard(uuid) to authenticated;
