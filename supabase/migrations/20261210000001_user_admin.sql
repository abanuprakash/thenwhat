-- Looking after people: suspensions, and an admin view of one person.
--
-- A suspended person can still sign in and read, but can't write, edit, start stories, vote,
-- follow, report, invite, ask for more room, review or manage their stories, or change their
-- profile. The checks sit where every one of those paths already passes (plan features and
-- story management), so nothing can get around them. Admins can't be suspended: change their
-- role first. Suspensions can end on a date or last until an admin lifts them.

---------------------------------------------------------------------------
-- Suspension state (private columns: not granted to anon or authenticated)
---------------------------------------------------------------------------

alter table public.profiles
  add column suspended_at timestamptz,
  add column suspended_until timestamptz,
  add column suspended_reason text
    check (suspended_reason is null or (char_length(suspended_reason) between 3 and 300 and public.text_is_clean(suspended_reason))),
  add column suspended_by uuid references public.profiles on delete set null;

-- Lines hidden as part of a suspension, so lifting it can bring back exactly those.
create table public.suspension_hidden_lines (
  user_id uuid not null references public.profiles on delete cascade,
  line_id uuid not null references public.lines on delete cascade,
  primary key (user_id, line_id)
);
alter table public.suspension_hidden_lines enable row level security; -- no policies: only the functions below touch it
revoke all on public.suspension_hidden_lines from anon, authenticated;

create or replace function public._is_suspended(p_uid uuid)
returns boolean
language sql stable security definer
set search_path = public
as $$
  select coalesce((
    select suspended_at is not null and (suspended_until is null or suspended_until > now())
    from public.profiles where id = p_uid
  ), false)
$$;
revoke execute on function public._is_suspended(uuid) from public, anon, authenticated;

-- The same question about yourself (the profile guard below runs as the caller, so it needs this).
create or replace function public.is_suspended()
returns boolean language sql stable security definer set search_path = public
as $$ select public._is_suspended(auth.uid()) $$;
revoke execute on function public.is_suspended() from public, anon;
grant execute on function public.is_suspended() to authenticated;

---------------------------------------------------------------------------
-- Enforcement
---------------------------------------------------------------------------

-- Every plan feature is off while suspended (writing, editing, starting stories, voting,
-- following, reporting, invites, requests, approvals). Same as migration 5 plus the first check.
create or replace function public._has_feature(p_feature text, p_uid uuid)
returns boolean
language sql stable security definer
set search_path = public
as $$
  select case
    when p_uid is null then false
    when public._is_suspended(p_uid) then false
    when (select role from public.profiles where id = p_uid) = 'admin' then true
    else coalesce((
      select pf.enabled from public.plan_features pf
      where pf.plan_id = public._effective_plan(p_uid) and pf.feature = p_feature
    ), false)
  end
$$;

-- Managing a story (endings, limits, approvals setting, requests) needs an active account.
create or replace function public.can_manage_story(p_story uuid)
returns boolean
language sql stable security definer
set search_path = public
as $$
  select public.is_admin()
      or (not public._is_suspended(auth.uid())
          and exists (select 1 from public.stories where id = p_story and author_id = auth.uid()))
$$;

-- Same as migration 5, plus: a suspended person can't change their handle, name, bio or photo.
create or replace function public.guard_profile_update()
returns trigger
language plpgsql
as $$
begin
  if public.is_api_request() and (
       new.role is distinct from old.role
    or new.invited_by is distinct from old.invited_by
    or new.id is distinct from old.id
    or new.plan_id is distinct from old.plan_id
    or new.plan_expires_at is distinct from old.plan_expires_at
    or new.onboarded is distinct from old.onboarded
    or new.avatar_url is distinct from old.avatar_url
  ) then
    raise exception 'That can''t be changed here' using errcode = '42501';
  end if;
  if auth.uid() = old.id and public.is_suspended() and (
       new.handle is distinct from old.handle
    or new.display_name is distinct from old.display_name
    or new.bio is distinct from old.bio
    or new.avatar_url is distinct from old.avatar_url
  ) then
    raise exception 'Your account is suspended, so your profile can''t be changed for now' using errcode = '42501';
  end if;
  return new;
end;
$$;

---------------------------------------------------------------------------
-- Your own profile, with your suspension if there is one (used to tell you why)
---------------------------------------------------------------------------

create or replace function public.my_profile()
returns jsonb
language sql stable security definer
set search_path = public
as $$
  select jsonb_build_object(
    'id', p.id, 'handle', p.handle, 'display_name', p.display_name, 'bio', p.bio,
    'avatar_url', p.avatar_url, 'role', p.role, 'invited_by', p.invited_by,
    'created_at', p.created_at, 'onboarded', p.onboarded, 'tours_seen', p.tours_seen,
    'suspension', case when public._is_suspended(p.id)
      then jsonb_build_object('since', p.suspended_at, 'until', p.suspended_until, 'reason', p.suspended_reason)
    end
  )
  from public.profiles p
  where p.id = auth.uid()
$$;

---------------------------------------------------------------------------
-- Suspend and lift
---------------------------------------------------------------------------

create or replace function public.admin_suspend_user(
  p_handle text, p_reason text, p_until timestamptz default null, p_hide_lines boolean default false
)
returns int
language plpgsql security definer
set search_path = public
as $$
declare
  target public.profiles;
  reason text := trim(coalesce(p_reason, ''));
  hidden_count int := 0;
begin
  if not public.is_admin() then raise exception 'Admins only' using errcode = '42501'; end if;
  select * into target from public.profiles where handle = lower(p_handle);
  if not found then raise exception 'No user with that handle'; end if;
  if target.id = auth.uid() then raise exception 'You can''t suspend yourself' using errcode = '42501'; end if;
  if target.role = 'admin' then
    raise exception 'Admins can''t be suspended. Change their role first.' using errcode = '42501';
  end if;
  if p_until is not null and p_until <= now() then
    raise exception 'Pick an end date in the future' using errcode = '22023';
  end if;
  if char_length(reason) < 3 then
    raise exception 'Say why in a few words. They''ll see it.' using errcode = '22023';
  end if;

  update public.profiles
  set suspended_at = now(), suspended_until = p_until, suspended_reason = reason, suspended_by = auth.uid()
  where id = target.id;

  if p_hide_lines then
    with h as (
      update public.lines set hidden = true
      where author_id = target.id and not hidden
      returning id
    )
    insert into public.suspension_hidden_lines (user_id, line_id)
    select target.id, id from h
    on conflict do nothing;
    get diagnostics hidden_count = row_count;
  end if;

  perform public.log_activity('user.suspended', null, null, target.id,
    jsonb_build_object('until', p_until, 'reason', reason, 'lines_hidden', hidden_count));
  return hidden_count;
end;
$$;

create or replace function public.admin_unsuspend_user(p_handle text, p_restore_lines boolean default true)
returns int
language plpgsql security definer
set search_path = public
as $$
declare
  target public.profiles;
  restored int := 0;
begin
  if not public.is_admin() then raise exception 'Admins only' using errcode = '42501'; end if;
  select * into target from public.profiles where handle = lower(p_handle);
  if not found then raise exception 'No user with that handle'; end if;
  if target.suspended_at is null then raise exception 'They aren''t suspended' using errcode = '23514'; end if;

  update public.profiles
  set suspended_at = null, suspended_until = null, suspended_reason = null, suspended_by = null
  where id = target.id;

  if p_restore_lines then
    update public.lines set hidden = false
    where hidden and id in (select line_id from public.suspension_hidden_lines where user_id = target.id);
    get diagnostics restored = row_count;
  end if;
  delete from public.suspension_hidden_lines where user_id = target.id;

  perform public.log_activity('user.unsuspended', null, null, target.id, jsonb_build_object('lines_restored', restored));
  return restored;
end;
$$;

---------------------------------------------------------------------------
-- Everything about one person, for admins. Reading it is logged (at most once an hour per
-- admin and person), because it includes their email address.
---------------------------------------------------------------------------

create or replace function public.admin_user_detail(p_handle text)
returns jsonb
language plpgsql volatile security definer
set search_path = public
as $$
declare
  p public.profiles;
  account jsonb;
  sign_ins jsonb := '[]'::jsonb;
  sign_ins_known boolean := false;
begin
  if not public.is_admin() then raise exception 'Admins only' using errcode = '42501'; end if;
  select * into p from public.profiles where handle = lower(p_handle);
  if not found then return null; end if;

  select jsonb_build_object(
    'email', u.email,
    'provider', coalesce(u.raw_app_meta_data ->> 'provider', 'email'),
    'signed_up_at', u.created_at,
    'last_sign_in_at', u.last_sign_in_at,
    'email_confirmed_at', u.email_confirmed_at
  ) into account
  from auth.users u where u.id = p.id;

  -- Recent sign-ins from Supabase's auth log, where it exists and can be read. Times and kind
  -- only: no network addresses. (The log isn't indexed by person; it's read only here, by admins,
  -- one person at a time. If it ever gets slow, this is the part to drop.)
  if to_regclass('auth.audit_log_entries') is not null then
    begin
      execute $q$
        select coalesce(jsonb_agg(jsonb_build_object('at', created_at, 'action', action) order by created_at desc), '[]'::jsonb)
        from (
          select created_at, payload ->> 'action' as action
          from auth.audit_log_entries
          where payload ->> 'actor_id' = $1::text
            and payload ->> 'action' in ('login', 'logout', 'user_signedup')
          order by created_at desc
          limit 20
        ) e
      $q$ into sign_ins using p.id;
      sign_ins_known := true;
    exception when others then
      sign_ins := '[]'::jsonb;
    end;
  end if;

  if not exists (
    select 1 from public.activity
    where action = 'user.viewed' and actor_id = auth.uid() and subject_id = p.id
      and created_at > now() - interval '1 hour'
  ) then
    perform public.log_activity('user.viewed', null, null, p.id, '{}'::jsonb);
  end if;

  return jsonb_build_object(
    'id', p.id,
    'handle', p.handle,
    'display_name', p.display_name,
    'bio', p.bio,
    'avatar_url', p.avatar_url,
    'role', p.role,
    'onboarded', p.onboarded,
    'joined_at', p.created_at,
    'plan_id', p.plan_id,
    'plan_name', (select name from public.plans where id = public._effective_plan(p.id)),
    'plan_expires_at', p.plan_expires_at,
    'account', account,
    'sign_ins', sign_ins,
    'sign_ins_known', sign_ins_known,
    'invited_by', (select handle from public.profiles where id = p.invited_by),
    'suspension', case when p.suspended_at is not null then jsonb_build_object(
      'active', public._is_suspended(p.id),
      'since', p.suspended_at,
      'until', p.suspended_until,
      'reason', p.suspended_reason,
      'by', (select handle from public.profiles where id = p.suspended_by),
      'lines_hidden', (select count(*) from public.suspension_hidden_lines where user_id = p.id)
    ) end,
    'counts', jsonb_build_object(
      'lines_written', (select count(*) from public.lines where author_id = p.id and parent_id is not null),
      'stories_started', (select count(*) from public.stories where author_id = p.id),
      'lines_pending', (select count(*) from public.lines where author_id = p.id and status = 'pending'),
      'lines_hidden', (select count(*) from public.lines where author_id = p.id and hidden),
      'lines_visible', (select count(*) from public.lines where author_id = p.id and not hidden),
      'votes_cast', (select count(*) from public.votes where user_id = p.id),
      'following', (select count(*) from public.follows where user_id = p.id),
      'reports_made', (select count(*) from public.reports where reporter_id = p.id),
      'reports_against', (select count(*) from public.reports r join public.lines l on l.id = r.line_id where l.author_id = p.id),
      'invites_sent', (select count(*) from public.invites where inviter_id = p.id)
    ),
    'invitees', coalesce((
      select jsonb_agg(jsonb_build_object('handle', q.handle, 'joined_at', q.created_at) order by q.created_at desc)
      from (select handle, created_at from public.profiles where invited_by = p.id order by created_at desc limit 50) q
    ), '[]'::jsonb)
  );
end;
$$;

---------------------------------------------------------------------------
-- The users list shows who's suspended
---------------------------------------------------------------------------

create or replace view public.dashboard_users
as
select
  p.id, p.handle, p.display_name, p.avatar_url, p.role, p.created_at,
  inv.handle as invited_by_handle,
  (select count(*) from public.lines l where l.author_id = p.id and l.parent_id is not null)::int as lines_written,
  (select count(*) from public.stories s where s.author_id = p.id)::int as stories_started,
  (select max(a.created_at) from public.activity a where a.actor_id = p.id and a.action <> 'user.viewed') as last_active,
  p.plan_id,
  p.plan_expires_at,
  p.onboarded,
  (p.suspended_at is not null and (p.suspended_until is null or p.suspended_until > now())) as suspended,
  p.suspended_until
from public.profiles p
left join public.profiles inv on inv.id = p.invited_by
where public.is_admin();

revoke all on public.dashboard_users from anon;
grant select on public.dashboard_users to authenticated;

---------------------------------------------------------------------------
-- Grants
---------------------------------------------------------------------------

revoke execute on function public.my_profile() from public, anon;
revoke execute on function public.admin_suspend_user(text, text, timestamptz, boolean) from public, anon;
revoke execute on function public.admin_unsuspend_user(text, boolean) from public, anon;
revoke execute on function public.admin_user_detail(text) from public, anon;
grant execute on function public.my_profile() to authenticated;
grant execute on function public.admin_suspend_user(text, text, timestamptz, boolean) to authenticated;
grant execute on function public.admin_unsuspend_user(text, boolean) to authenticated;
grant execute on function public.admin_user_detail(text) to authenticated;
