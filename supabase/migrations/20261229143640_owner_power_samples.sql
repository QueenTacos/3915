create extension if not exists pg_cron;
create extension if not exists pg_net;
create table public.owner_power_samples (
 slot timestamptz not null, state_id integer not null check(state_id in (4593,4641)), 
 captured_at timestamptz not null default now(), roster jsonb not null check(jsonb_array_length(roster)=100),
 first_half jsonb, second_half jsonb, completed_at timestamptz,
 primary key(slot,state_id)
);
alter table public.owner_power_samples enable row level security;
revoke all on public.owner_power_samples from public,anon,authenticated;
grant select,insert,update on public.owner_power_samples to service_role;
create table private.power_worker_key (secret text not null default (gen_random_uuid()::text || gen_random_uuid()::text));
revoke all on private.power_worker_key from public,anon,authenticated;
insert into private.power_worker_key default values;
create function public.verify_power_worker(p_token text) returns boolean language sql security definer set search_path='' as $$
 select exists(select 1 from private.power_worker_key where secret=p_token)
$$;
revoke all on function public.verify_power_worker(text) from public,anon,authenticated;
grant execute on function public.verify_power_worker(text) to service_role;

create function private.pull_power_sample() returns bigint language plpgsql security definer set search_path='' as $$
declare bucket timestamptz:=date_bin(interval '6 hours',now(),'2020-01-01 00:00+00'::timestamptz);
begin
 if (select count(*) from public.owner_power_samples where slot=bucket and completed_at is not null)=2 then return null; end if;
 return net.http_post(url:='https://nlbjzekqvkwoyozepalv.supabase.co/functions/v1/owner-power-sample',
 headers:=jsonb_build_object('Content-Type','application/json','x-worker-token',(select secret from private.power_worker_key)),
 body:=jsonb_build_object('slot',bucket),timeout_milliseconds:=50000);
end $$;
revoke all on function private.pull_power_sample() from public,anon,authenticated;
create function public.owner_power_history() returns jsonb language plpgsql stable security definer set search_path='' as $$
begin
 perform private.require_owner();
 return (select coalesce(jsonb_agg(to_jsonb(t) order by slot desc,state_id),'[]'::jsonb)
 from (select * from public.owner_power_samples where slot>=now()-interval '8 days') t);
end $$;
revoke all on function public.owner_power_history() from public,anon;
grant execute on function public.owner_power_history() to authenticated;