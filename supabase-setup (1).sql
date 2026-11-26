-- Jam Koi FINAL supabase-setup.sql
-- Supabase > SQL Editor > New query > paste all > Run. Safe to run again.
-- Hide one report:     Table Editor > reports > hidden = true
-- Stop all reporting:  Table Editor > jk_config > reporting_enabled = false
-- Replaces submit_report, confirm_report, dispute_report, recent_reports. Leaves propose_area / area_proposals alone.

-- 1) TABLES
create table if not exists public.reports (
  id bigint generated always as identity primary key,
  area text not null,
  color text not null,
  cause text,
  alt text,
  device_id text,
  confirm_count integer not null default 0,
  dispute_count integer not null default 0,
  hidden boolean not null default false,
  created_at timestamptz not null default now()
);
alter table public.reports
  add column if not exists cause text,
  add column if not exists alt text,
  add column if not exists device_id text,
  add column if not exists confirm_count integer not null default 0,
  add column if not exists dispute_count integer not null default 0,
  add column if not exists hidden boolean not null default false;

-- old columns from earlier versions must not block inserts
do $$ declare c record; begin
  for c in select column_name from information_schema.columns
           where table_schema = 'public' and table_name = 'reports' and is_nullable = 'NO'
             and column_default is null and is_identity = 'NO' and column_name not in ('id', 'area', 'color')
  loop execute format('alter table public.reports alter column %I drop not null', c.column_name); end loop;
end $$;

create table if not exists public.jk_config (
  id integer primary key default 1 check (id = 1),
  reporting_enabled boolean not null default true
);
insert into public.jk_config (id) values (1) on conflict (id) do nothing;

create table if not exists public.jk_votes (
  device_id text not null,
  area text not null,
  kind text not null,
  created_at timestamptz not null default now()
);

create index if not exists reports_created_idx on public.reports (created_at desc);
create index if not exists reports_device_idx on public.reports (device_id, created_at desc);
create index if not exists reports_area_idx on public.reports (area, created_at desc);
create index if not exists jk_votes_idx on public.jk_votes (device_id, kind, created_at desc);

-- 2) LOCK TABLES: nobody reads or writes tables directly, only through the functions below
alter table public.reports enable row level security;
alter table public.jk_config enable row level security;
alter table public.jk_votes enable row level security;
do $$ declare p record; begin
  for p in select policyname, tablename from pg_policies
           where schemaname = 'public' and tablename in ('reports', 'jk_config', 'jk_votes')
  loop execute format('drop policy %I on public.%I', p.policyname, p.tablename); end loop;
end $$;
revoke all on table public.reports, public.jk_config, public.jk_votes from anon, authenticated;

-- 3) REMOVE OLD FUNCTIONS
do $$ declare f record; begin
  for f in select p.oid::regprocedure as sig from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public'
             and p.proname in ('submit_report', 'confirm_report', 'dispute_report', 'recent_reports', 'jk_live', 'jk_ts')
  loop execute 'drop function ' || f.sig::text || ' cascade'; end loop;
end $$;
drop table if exists public.jk_report_log;

-- 4) HELPERS
create or replace function public.jk_ts(t timestamptz) returns text
language sql stable set search_path = public, pg_temp as
$$ select to_char(t at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"') $$;

-- live = not hidden, inside its lifetime (jam/green/accident 2h, others 3h), not cleared early by disputes
create or replace function public.jk_live(p_cause text, p_at timestamptz, p_conf bigint, p_disp bigint, p_hidden boolean)
returns boolean language sql stable set search_path = public, pg_temp as
$$ select not p_hidden
      and p_at > now() - (case when p_cause is null or p_cause in ('jam', 'accident') then interval '2 hours' else interval '3 hours' end)
      and p_disp < (case when p_conf >= 2 then p_conf + 3 else 2 end) $$;

-- 5) SUBMIT (limits: 1 per area per 10 min, 3 per 15 min, 10 per 24h, per device)
create or replace function public.submit_report(p_area text, p_color text, p_cause text, p_alt text, p_device text)
returns text language plpgsql security definer set search_path = public, pg_temp as $$
declare c text := nullif(p_cause, ''); a text := nullif(p_alt, ''); t timestamptz := clock_timestamp();
begin
  if p_device is null or p_device !~ '^[A-Za-z0-9_-]{8,80}$' then raise exception 'bad_device'; end if;
  if p_area is null or p_area !~ '^[a-z0-9_]{2,40}$' then raise exception 'bad_area'; end if;
  if p_color is null or p_color not in ('green', 'yellow', 'red') then raise exception 'bad_report'; end if;
  if c is not null and c not in ('jam', 'accident', 'closed', 'waterlogging', 'construction', 'protest') then raise exception 'bad_report'; end if;
  if a is not null and a !~ '^[a-z0-9_]{1,40}$' then raise exception 'bad_report'; end if;
  if p_color = 'green' then
    if c is not null and c <> 'jam' then raise exception 'bad_report'; end if;
    c := null; a := null;
  else
    c := coalesce(c, 'jam');   -- yellow/red always carry a cause
  end if;
  if not coalesce((select reporting_enabled from public.jk_config where id = 1), true) then raise exception 'reporting_disabled'; end if;
  perform pg_advisory_xact_lock(hashtextextended('jk:' || p_device, 0));
  if exists (select 1 from public.reports where device_id = p_device and area = p_area and created_at > t - interval '10 minutes') then raise exception 'rate_limited'; end if;
  if (select count(*) from public.reports where device_id = p_device and created_at > t - interval '15 minutes') >= 3 then raise exception 'burst_limit'; end if;
  if (select count(*) from public.reports where device_id = p_device and created_at > t - interval '24 hours') >= 10 then raise exception 'daily_limit'; end if;
  insert into public.reports (area, color, cause, alt, device_id, created_at) values (p_area, p_color, c, a, p_device, t);
  if random() < 0.02 then
    delete from public.reports where created_at < t - interval '30 days';
    delete from public.jk_votes where created_at < t - interval '2 days';
  end if;
  return public.jk_ts(t);
end $$;

-- 6) CONFIRM (+1 on another device's live report; once per device per area per 3h)
create or replace function public.confirm_report(p_area text, p_color text, p_cause text, p_device text)
returns integer language plpgsql security definer set search_path = public, pg_temp as $$
declare c text := coalesce(nullif(p_cause, ''), 'jam'); v_id text; n integer;
begin
  if p_device is null or p_device !~ '^[A-Za-z0-9_-]{8,80}$' then raise exception 'bad_device'; end if;
  if p_area is null or p_area !~ '^[a-z0-9_]{2,40}$' then raise exception 'bad_area'; end if;
  if p_color is null or p_color not in ('green', 'yellow', 'red') then raise exception 'bad_report'; end if;
  if not coalesce((select reporting_enabled from public.jk_config where id = 1), true) then raise exception 'reporting_disabled'; end if;
  perform pg_advisory_xact_lock(hashtextextended('jk:' || p_device, 0));
  if exists (select 1 from public.jk_votes where device_id = p_device and area = p_area and kind = 'confirm' and created_at > now() - interval '3 hours') then raise exception 'already_voted'; end if;
  select r.id::text into v_id from public.reports r
   where r.area = p_area and r.color = p_color and coalesce(r.cause, 'jam') = c
     and r.created_at > now() - interval '3 hours'
     and r.device_id is distinct from p_device
     and r.created_at = (select max(x.created_at) from public.reports x where x.area = r.area and x.device_id is not distinct from r.device_id)
     and public.jk_live(r.cause, r.created_at, r.confirm_count, r.dispute_count, r.hidden)
   order by r.created_at desc limit 1;
  if v_id is null then
    if exists (select 1 from public.reports r where r.area = p_area and r.color = p_color and coalesce(r.cause, 'jam') = c
                  and r.device_id = p_device and r.created_at > now() - interval '3 hours') then raise exception 'own_report'; end if;
    raise exception 'not_found';
  end if;
  update public.reports set confirm_count = confirm_count + 1 where id::text = v_id returning confirm_count into n;
  insert into public.jk_votes (device_id, area, kind) values (p_device, p_area, 'confirm');
  return n;
end $$;

-- 7) DISPUTE "road is clear now" (once per device per area per 3h, max 10 per 24h)
create or replace function public.dispute_report(p_area text, p_device text)
returns integer language plpgsql security definer set search_path = public, pg_temp as $$
declare n integer;
begin
  if p_device is null or p_device !~ '^[A-Za-z0-9_-]{8,80}$' then raise exception 'bad_device'; end if;
  if p_area is null or p_area !~ '^[a-z0-9_]{2,40}$' then raise exception 'bad_area'; end if;
  if not coalesce((select reporting_enabled from public.jk_config where id = 1), true) then raise exception 'reporting_disabled'; end if;
  perform pg_advisory_xact_lock(hashtextextended('jk:' || p_device, 0));
  if exists (select 1 from public.jk_votes where device_id = p_device and area = p_area and kind = 'dispute' and created_at > now() - interval '3 hours') then raise exception 'already_voted'; end if;
  if (select count(*) from public.jk_votes where device_id = p_device and kind = 'dispute' and created_at > now() - interval '24 hours') >= 10 then raise exception 'daily_limit'; end if;
  with u as (
    update public.reports r set dispute_count = r.dispute_count + 1
     where r.area = p_area and r.color <> 'green' and r.created_at > now() - interval '3 hours'
       and public.jk_live(r.cause, r.created_at, r.confirm_count, r.dispute_count, r.hidden)
     returning r.dispute_count)
  select max(dispute_count) into n from u;
  if n is null then raise exception 'not_found'; end if;
  insert into public.jk_votes (device_id, area, kind) values (p_device, p_area, 'dispute');
  return n;
end $$;

-- 8) PUBLIC READ: last 3h, hidden rows removed, one row per device per area, spike breaker,
--    only area/color/cause/alt/confirm_count/badge/created_at, never device_id or internal id
create or replace function public.recent_reports(p_hash text default null)
returns jsonb language plpgsql stable security definer set search_path = public, pg_temp as $$
declare v_now timestamptz := now(); v_rows jsonb; v_today integer; v_rep boolean; v_h text;
begin
  v_rep := coalesce((select reporting_enabled from public.jk_config where id = 1), true);
  select count(*) into v_today from public.reports
   where not hidden and created_at >= ((date_trunc('day', v_now at time zone 'Asia/Dhaka')) at time zone 'Asia/Dhaka');
  with spike as (   -- more than 15 reports in one area within 5 min: unconfirmed rows wait until 2 confirms
    select area from public.reports where created_at > v_now - interval '5 minutes' group by area having count(*) > 15
  ), last_per_dev as (
    select distinct on (r.area, coalesce(r.device_id, '-')) r.*
      from public.reports r where r.created_at > v_now - interval '3 hours'
     order by r.area, coalesce(r.device_id, '-'), r.created_at desc
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'area', l.area, 'color', l.color, 'cause', l.cause, 'alt', l.alt,
           'confirm_count', l.confirm_count,
           'badge', case when l.confirm_count >= 5 then 'high' when l.confirm_count >= 2 then 'verified' else 'unverified' end,
           'created_at', public.jk_ts(l.created_at))
         order by l.created_at desc, l.area, l.color, l.cause nulls first), '[]'::jsonb)
    into v_rows
    from last_per_dev l
   where public.jk_live(l.cause, l.created_at, l.confirm_count, l.dispute_count, l.hidden)
     and (l.confirm_count >= 2 or l.area not in (select area from spike));
  v_h := md5(v_rows::text || ':' || v_today::text || ':' || v_rep::text);
  if p_hash is not null and p_hash = v_h then
    return jsonb_build_object('now', public.jk_ts(v_now), 'hash', v_h, 'unchanged', true);
  end if;
  return jsonb_build_object('now', public.jk_ts(v_now), 'hash', v_h, 'today', v_today, 'reporting', v_rep, 'reports', v_rows);
end $$;

-- 9) PERMISSIONS
revoke all on function public.submit_report(text, text, text, text, text), public.confirm_report(text, text, text, text),
  public.dispute_report(text, text), public.recent_reports(text),
  public.jk_live(text, timestamptz, bigint, bigint, boolean), public.jk_ts(timestamptz)
  from public, anon, authenticated;
grant execute on function public.submit_report(text, text, text, text, text), public.confirm_report(text, text, text, text),
  public.dispute_report(text, text), public.recent_reports(text) to anon, authenticated;

notify pgrst, 'reload schema';
