-- Tests for suspensions and the admin view of one person.

create function pg_temp.expect_fail(sql text, label text) returns void language plpgsql as $$
begin
  begin
    execute sql;
  exception when others then
    return;
  end;
  raise exception 'Expected failure but it succeeded: %', label;
end $$;
grant execute on function pg_temp.expect_fail(text, text) to anon, authenticated;

create function pg_temp.as_user(handle text) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claim.sub', (select id::text from public.profiles p where p.handle = as_user.handle), false);
end $$;
grant execute on function pg_temp.as_user(text) to anon, authenticated;

create function pg_temp.write(parent_text text, new_text text) returns void language plpgsql as $$
begin
  insert into public.lines (story_id, parent_id, author_id, text, path)
  select story_id, id, auth.uid(), new_text, 'x' from public.lines where text = parent_text;
end $$;
grant execute on function pg_temp.write(text, text) to authenticated;

insert into auth.users (id, email, raw_app_meta_data, last_sign_in_at) values
  ('a1000000-0000-0000-0000-000000000001', 'ada@example.com', '{"provider":"google"}', now() - interval '1 day'),
  ('b1000000-0000-0000-0000-000000000002', 'ben@example.com', '{"provider":"google"}', now() - interval '2 hours'),
  ('c1000000-0000-0000-0000-000000000003', 'cyra@example.com', '{}', null),
  ('d1000000-0000-0000-0000-000000000004', 'dee@example.com', '{}', null);
update public.profiles set role = 'admin', onboarded = true where handle in ('ada', 'dee');
update public.profiles set role = 'author', plan_id = 'author_pro', onboarded = true where handle in ('ben', 'cyra');

-- Ben starts a story and writes a line; Cy continues it; Cy votes on Ben's line and follows.
select pg_temp.as_user('ben');
set role authenticated;
select public.create_story('Lighthouse', 'Drama', 'The lamp went out at midnight.');
reset role;
select pg_temp.as_user('cyra');
set role authenticated;
select pg_temp.write('The lamp went out at midnight.', 'Cy: someone was on the stairs.');
reset role;
select pg_temp.as_user('ben');
set role authenticated;
select pg_temp.write('The lamp went out at midnight.', 'Ben: the keeper lit a candle.');
reset role;

------------------------------------------------------------------ who can suspend
select pg_temp.as_user('cyra');
set role authenticated;
select pg_temp.expect_fail($$ select public.admin_suspend_user('ben', 'spam') $$, 'an author suspends someone');
select pg_temp.expect_fail($$ select public.admin_user_detail('ben') $$, 'an author reads someone''s details');
select pg_temp.expect_fail($$ select suspended_reason from public.profiles limit 1 $$, 'suspension columns are private');
reset role;
set role anon;
select pg_temp.expect_fail($$ select public.admin_suspend_user('ben', 'spam') $$, 'a guest suspends someone');
select pg_temp.expect_fail($$ select public.my_profile() $$, 'a guest asks for their profile');
reset role;

select pg_temp.as_user('ada');
set role authenticated;
select pg_temp.expect_fail($$ select public.admin_suspend_user('ada', 'testing') $$, 'an admin suspends herself');
select pg_temp.expect_fail($$ select public.admin_suspend_user('dee', 'testing') $$, 'an admin suspends another admin');
select pg_temp.expect_fail($$ select public.admin_suspend_user('ben', '') $$, 'no reason given');
select pg_temp.expect_fail($$ select public.admin_suspend_user('ben', 'spam', now() - interval '1 day') $$, 'end date in the past');
select pg_temp.expect_fail($$ select public.admin_suspend_user('nobody', 'spam') $$, 'no such person');
select pg_temp.expect_fail($$ select public.admin_unsuspend_user('ben') $$, 'lifting a suspension that isn''t there');

------------------------------------------------------------------ suspend Ben, hiding his lines
do $$ begin assert public.admin_suspend_user('ben', 'Posting spam links', null, true) = 2, 'both of Ben''s lines hidden'; end $$;
reset role;

do $$ begin
  assert (select count(*) from public.lines where author_id = 'b1000000-0000-0000-0000-000000000002' and hidden) = 2, 'Ben''s lines are hidden';
  assert (select count(*) from public.lines where author_id = 'c1000000-0000-0000-0000-000000000003' and hidden) = 0, 'Cy''s line is not';
  assert exists (select 1 from public.activity where action = 'user.suspended' and subject_id = 'b1000000-0000-0000-0000-000000000002'
                 and details ->> 'reason' = 'Posting spam links' and (details ->> 'lines_hidden')::int = 2), 'suspension logged';
end $$;

------------------------------------------------------------------ what a suspended person can't do
select pg_temp.as_user('ben');
set role authenticated;
do $$ begin
  assert (public.my_profile() -> 'suspension' ->> 'reason') = 'Posting spam links', 'Ben can see why';
  assert not public.has_feature('write_lines'), 'no writing';
  assert not public.has_feature('vote'), 'no voting';
end $$;
select pg_temp.expect_fail($$ select pg_temp.write('Cy: someone was on the stairs.', 'Ben again') $$, 'suspended person writes a line');
select pg_temp.expect_fail($$ select public.create_story('Another', 'Drama', 'Opening.') $$, 'suspended person starts a story');
select pg_temp.expect_fail($$ insert into public.votes (user_id, line_id, value)
  select auth.uid(), id, 1 from public.lines where text = 'Cy: someone was on the stairs.' $$, 'suspended person votes');
select pg_temp.expect_fail($$ insert into public.follows (user_id, story_id) select auth.uid(), id from public.stories limit 1 $$, 'suspended person follows');
select pg_temp.expect_fail($$ insert into public.reports (line_id, reporter_id, reason)
  select id, auth.uid(), 'x' from public.lines where text = 'Cy: someone was on the stairs.' $$, 'suspended person reports');
select pg_temp.expect_fail($$ select public.create_invite() $$, 'suspended person invites');
select pg_temp.expect_fail($$ select public.mark_complete((select id from public.lines where text = 'Cy: someone was on the stairs.')) $$, 'suspended starter marks an ending');
select pg_temp.expect_fail($$ select public.set_story_moderation((select id from public.stories limit 1), false) $$, 'suspended starter changes approvals');
select pg_temp.expect_fail($$ update public.profiles set bio = 'buy now' where id = auth.uid() $$, 'suspended person edits their bio');
select pg_temp.expect_fail($$ select public.set_avatar_url('https://lh3.googleusercontent.com/a/photo') $$, 'suspended person changes their photo');
-- Reading still works.
do $$ begin assert (select count(*) from public.stories) = 1, 'Ben can still read'; end $$;
reset role;

------------------------------------------------------------------ admins see the details, and it's logged once an hour
select pg_temp.as_user('ada');
set role authenticated;
do $$
declare d jsonb := public.admin_user_detail('ben');
begin
  assert d -> 'account' ->> 'email' = 'ben@example.com', 'email shown to admins';
  assert d -> 'account' ->> 'provider' = 'google', 'sign-in method';
  assert d -> 'account' ->> 'last_sign_in_at' is not null, 'last sign-in';
  assert (d -> 'suspension' ->> 'active')::boolean, 'suspension shown as active';
  assert d -> 'suspension' ->> 'by' = 'ada', 'who suspended';
  assert (d -> 'suspension' ->> 'lines_hidden')::int = 2, 'hidden lines counted';
  assert (d -> 'counts' ->> 'stories_started')::int = 1, 'stories counted';
  assert (d -> 'counts' ->> 'lines_written')::int = 1, 'lines counted (not the opening line)';
  assert d -> 'sign_ins_known' = 'false'::jsonb, 'no auth log in the test database';
  assert public.admin_user_detail('nobody') is null, 'unknown handle';
end $$;
select public.admin_user_detail('ben');
reset role;
do $$ begin
  assert (select count(*) from public.activity where action = 'user.viewed'
          and subject_id = 'b1000000-0000-0000-0000-000000000002') = 1, 'viewing logged once, not every time';
end $$;

------------------------------------------------------------------ users list
select pg_temp.as_user('ada');
set role authenticated;
do $$ begin
  assert (select suspended from public.dashboard_users where handle = 'ben'), 'list marks Ben suspended';
  assert not (select suspended from public.dashboard_users where handle = 'cyra'), 'Cy is not';
end $$;
reset role;

------------------------------------------------------------------ a suspension that has ended stops applying
update public.profiles set suspended_until = now() - interval '1 minute' where handle = 'ben';
select pg_temp.as_user('ben');
set role authenticated;
do $$ begin
  assert public.my_profile() -> 'suspension' = 'null'::jsonb or public.my_profile() ->> 'suspension' is null, 'expired suspension not shown';
  assert public.has_feature('write_lines'), 'expired suspension: writing is back';
end $$;
reset role;
update public.profiles set suspended_until = null where handle = 'ben';

------------------------------------------------------------------ lifting it brings back exactly the lines it hid
-- One of Ben's lines was also hidden for another reason later: it should come back too, since
-- the suspension hid it first; a line hidden *before* the suspension must stay hidden.
update public.lines set hidden = true where text = 'Cy: someone was on the stairs.';
select pg_temp.as_user('ada');
set role authenticated;
do $$ begin assert public.admin_unsuspend_user('ben', true) = 2, 'two lines restored'; end $$;
reset role;
do $$ begin
  assert (select count(*) from public.lines where author_id = 'b1000000-0000-0000-0000-000000000002' and hidden) = 0, 'Ben''s lines are back';
  assert (select hidden from public.lines where text = 'Cy: someone was on the stairs.'), 'other hidden lines stay hidden';
  assert (select suspended_at is null and suspended_reason is null from public.profiles where handle = 'ben'), 'suspension cleared';
  assert not exists (select 1 from public.suspension_hidden_lines), 'bookkeeping cleared';
  assert exists (select 1 from public.activity where action = 'user.unsuspended'), 'lifting logged';
end $$;
select pg_temp.as_user('ben');
set role authenticated;
select pg_temp.write('Ben: the keeper lit a candle.', 'Ben is back, writing again.');
do $$ begin assert exists (select 1 from public.lines where text = 'Ben is back, writing again.'), 'Ben can write again'; end $$;
reset role;

------------------------------------------------------------------ suspend without hiding, for a set time
select pg_temp.as_user('ada');
set role authenticated;
do $$ begin assert public.admin_suspend_user('cyra', 'Cooling off', now() + interval '7 days', false) = 0, 'nothing hidden'; end $$;
select public.admin_unsuspend_user('cyra', false);
reset role;
do $$ begin assert (select suspended_at is null from public.profiles where handle = 'cyra'), 'Cy lifted'; end $$;

select 'user_admin tests passed';
