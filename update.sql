-- التحديث الثاني: شغّله مرة واحدة بعد schema.sql
alter table public.posts add column urgent boolean not null default false;
alter table public.events add column kind text not null default 'event' check(kind in('event','exam')), add column at_time text default '', add column place text default '', add column subject_id uuid references public.subjects on delete set null;
alter table public.rooms add column type text not null default 'room' check(type in('room','group')), add column cover_url text;
alter table public.settings add column cover_url text default '';
create table public.comments(id uuid primary key default gen_random_uuid(), post_id uuid not null references public.posts on delete cascade, user_id uuid not null default auth.uid() references public.profiles on delete cascade, body text not null check(char_length(body) between 1 and 1000), created_at timestamptz not null default now());
create table public.likes(id uuid primary key default gen_random_uuid(), post_id uuid not null references public.posts on delete cascade, user_id uuid not null default auth.uid() references public.profiles on delete cascade, unique(post_id,user_id));
create table public.gallery(id uuid primary key default gen_random_uuid(), image_url text not null, caption text default '' check(char_length(caption)<=200), created_at timestamptz not null default now());

revoke all on public.comments, public.likes, public.gallery from anon, authenticated;
grant select, insert(post_id,body), delete on public.comments to authenticated;
grant select, insert(post_id), delete on public.likes to authenticated;
grant select on public.gallery to anon, authenticated;
grant insert, update, delete on public.gallery to authenticated;
grant insert(type) on public.rooms to authenticated;
grant update(name,description,subject_id,cover_url) on public.rooms to authenticated;
grant update(cover_url) on public.settings to authenticated;
alter table public.comments enable row level security;
alter table public.likes enable row level security;
alter table public.gallery enable row level security;
create policy r on public.comments for select to authenticated using(true);
create policy i on public.comments for insert to authenticated with check(user_id=auth.uid());
create policy d on public.comments for delete to authenticated using(user_id=auth.uid() or public.is_staff());
create policy r on public.likes for select to authenticated using(true);
create policy i on public.likes for insert to authenticated with check(user_id=auth.uid());
create policy d on public.likes for delete to authenticated using(user_id=auth.uid());
create policy r on public.gallery for select using(true);
create policy w on public.gallery for all to authenticated using(public.is_staff()) with check(public.is_staff());
-- المشرف يعدّل محتوى الموقع أيضاً (الأدوار تبقى للمالك)
drop policy w on public.settings;
create policy w on public.settings for update to authenticated using(public.is_staff()) with check(public.is_staff());
create policy u on public.rooms for update to authenticated using(created_by=auth.uid() or public.is_staff()) with check(created_by=auth.uid() or public.is_staff());

create function public.join_public(r uuid) returns void language plpgsql security definer set search_path=public as $$
begin
 if auth.uid() is null or not exists(select 1 from rooms where id=r and not is_private) then raise exception 'غير مسموح'; end if;
 insert into room_members values(r,auth.uid()) on conflict do nothing;
end $$;
create function public.stats() returns json language sql stable security definer set search_path=public as $$
 select json_build_object('students',(select count(*) from profiles where role='student'),'teachers',(select count(*) from profiles where role='teacher'),
 'departments',(select count(*) from departments),'subjects',(select count(*) from subjects),'groups',(select count(*) from rooms where type='group')) $$;
revoke execute on function public.join_public(uuid), public.stats() from public, anon;
grant execute on function public.join_public(uuid) to authenticated;
grant execute on function public.stats() to anon, authenticated;
