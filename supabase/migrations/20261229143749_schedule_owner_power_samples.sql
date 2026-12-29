alter table public.owner_power_samples add column attempts integer not null default 0;
select cron.schedule('owner-power-six-hour','0-14 0,6,12,18 * * *','select private.pull_power_sample()');