-- منصة الكلية: شغّل هذا الملف كاملاً مرة واحدة في Supabase > SQL Editor
create table public.departments(id uuid primary key default gen_random_uuid(), name text not null unique check(char_length(name)<=100), description text default '');
create table public.subjects(id uuid primary key default gen_random_uuid(), department_id uuid not null references public.departments on delete cascade, name text not null check(char_length(name)<=120), code text default '', semester text default '');
create table public.profiles(id uuid primary key references auth.users on delete cascade, full_name text not null default '' check(char_length(full_name)<=80), role text not null default 'student' check(role in('owner','supervisor','teacher','student')), department_id uuid references public.departments on delete set null, avatar_path text, verified boolean not null default false);
create table public.profile_private(id uuid primary key references public.profiles on delete cascade, email text, student_number text default '' check(char_length(student_number)<=20));
create table public.enrollments(user_id uuid not null default auth.uid() references public.profiles on delete cascade, subject_id uuid not null references public.subjects on delete cascade, primary key(user_id,subject_id));
create table public.settings(id int primary key check(id=1), title text not null, subtitle text default '', about text default '', logo_url text default '');
create table public.posts(id uuid primary key default gen_random_uuid(), author_id uuid default auth.uid() references public.profiles on delete set null, title text not null check(char_length(title)<=150), body text default '' check(char_length(body)<=5000), image_url text, created_at timestamptz not null default now());
create table public.events(id uuid primary key default gen_random_uuid(), title text not null check(char_length(title)<=150), day date not null, note text default '');
create table public.rooms(id uuid primary key default gen_random_uuid(), name text not null check(char_length(name)<=80), description text default '' check(char_length(description)<=300), subject_id uuid references public.subjects on delete set null, is_private boolean not null default false, created_by uuid not null default auth.uid() references public.profiles on delete cascade, created_at timestamptz not null default now());
create table public.room_codes(room_id uuid primary key references public.rooms on delete cascade, code text not null unique default upper(substr(replace(gen_random_uuid()::text,'-',''),1,10)));
create table public.room_members(room_id uuid references public.rooms on delete cascade, user_id uuid references public.profiles on delete cascade, primary key(room_id,user_id));
create table public.messages(id uuid primary key default gen_random_uuid(), room_id uuid not null references public.rooms on delete cascade, user_id uuid not null default auth.uid() references public.profiles on delete cascade, kind text not null default 'message' check(kind in('message','question','answer')), parent_id uuid, body text default '' check(char_length(body)<=4000), file_path text, file_name text, best boolean not null default false, created_at timestamptz not null default now(), unique(id,room_id), foreign key(parent_id,room_id) references public.messages(id,room_id) on delete cascade);
create table public.verifications(user_id uuid primary key default auth.uid() references public.profiles on delete cascade, doc_path text, status text not null default 'pending' check(status in('pending','approved','rejected')), created_at timestamptz not null default now());

-- دوال الصلاحيات
create function public.my_role() returns text language sql stable security definer set search_path=public as $$ select role from profiles where id=auth.uid() $$;
create function public.is_owner() returns boolean language sql stable security definer set search_path=public as $$ select coalesce(my_role()='owner',false) $$;
create function public.is_staff() returns boolean language sql stable security definer set search_path=public as $$ select coalesce(my_role() in('owner','supervisor'),false) $$;
create function public.can_read_room(r uuid) returns boolean language sql stable security definer set search_path=public as $$
 select auth.uid() is not null and exists(select 1 from rooms x where x.id=r and (not x.is_private or x.created_by=auth.uid() or is_owner() or exists(select 1 from room_members m where m.room_id=r and m.user_id=auth.uid()))) $$;
create function public.can_read_room_txt(r text) returns boolean language sql stable security definer set search_path=public as $$ select exists(select 1 from rooms where id::text=r and can_read_room(id)) $$;

create function public.handle_new_user() returns trigger language plpgsql security definer set search_path=public as $$
begin
 insert into profiles(id,full_name) values(new.id, left(coalesce(new.raw_user_meta_data->>'full_name',''),80));
 insert into profile_private(id,email) values(new.id,new.email);
 return new;
end $$;
create trigger on_auth_user_created after insert on auth.users for each row execute function public.handle_new_user();

create function public.after_room() returns trigger language plpgsql security definer set search_path=public as $$
begin
 insert into room_members values(new.id,new.created_by);
 if new.is_private then insert into room_codes(room_id) values(new.id); end if;
 return new;
end $$;
create trigger on_room after insert on public.rooms for each row execute function public.after_room();

-- تغيير الاسم أو رقم القيد يلغي التوثيق
create function public.reset_name() returns trigger language plpgsql security definer set search_path=public as $$
begin if new.full_name is distinct from old.full_name then new.verified=false; delete from verifications where user_id=new.id and status<>'pending'; end if; return new; end $$;
create trigger on_name before update of full_name on public.profiles for each row execute function public.reset_name();
create function public.reset_number() returns trigger language plpgsql security definer set search_path=public as $$
begin if new.student_number is distinct from old.student_number then update profiles set verified=false where id=new.id; delete from verifications where user_id=new.id and status<>'pending'; end if; return new; end $$;
create trigger on_number after update of student_number on public.profile_private for each row execute function public.reset_number();

create function public.set_role(target uuid, new_role text) returns void language plpgsql security definer set search_path=public as $$
begin
 if not is_owner() then raise exception 'للمالك فقط'; end if;
 if new_role not in('supervisor','teacher','student') then raise exception 'دور غير مسموح'; end if;
 update profiles set role=new_role where id=target and role<>'owner';
end $$;
create function public.review_verification(target uuid, approve boolean) returns void language plpgsql security definer set search_path=public as $$
begin
 if not is_owner() then raise exception 'للمالك فقط'; end if;
 update verifications set status=case when approve then 'approved' else 'rejected' end, doc_path=null where user_id=target;
 update profiles set verified=approve where id=target;
end $$;
create function public.join_room(join_code text) returns uuid language plpgsql security definer set search_path=public as $$
declare r uuid;
begin
 if auth.uid() is null then raise exception 'سجّل الدخول أولاً'; end if;
 select room_id into r from room_codes where code=upper(trim(join_code));
 if r is null then raise exception 'الرمز غير صحيح'; end if;
 insert into room_members values(r,auth.uid()) on conflict do nothing;
 return r;
end $$;
create function public.mark_best(msg uuid) returns void language plpgsql security definer set search_path=public as $$
declare a messages; q messages;
begin
 select * into a from messages where id=msg and kind='answer';
 select * into q from messages where id=a.parent_id;
 if q.id is null or not can_read_room(q.room_id) or not(q.user_id=auth.uid() or is_owner() or exists(select 1 from rooms where id=q.room_id and created_by=auth.uid())) then raise exception 'غير مسموح'; end if;
 update messages set best=(id=msg) where parent_id=q.id;
end $$;

-- الصلاحيات: نسحب كل شيء ثم نمنح المطلوب فقط
revoke all on all tables in schema public from anon, authenticated;
revoke execute on all functions in schema public from public, anon;
grant execute on all functions in schema public to authenticated;
grant execute on function public.my_role(), public.is_owner(), public.is_staff() to anon;
grant usage on schema public to anon, authenticated;
grant select on public.settings, public.posts, public.events, public.departments, public.subjects to anon, authenticated;
grant insert, update, delete on public.posts, public.events, public.departments, public.subjects to authenticated;
grant update(title,subtitle,about,logo_url) on public.settings to authenticated;
grant select on public.profiles, public.profile_private, public.enrollments, public.rooms, public.room_codes, public.room_members, public.messages, public.verifications to authenticated;
grant update(full_name,department_id,avatar_path) on public.profiles to authenticated;
grant update(student_number) on public.profile_private to authenticated;
grant insert, delete on public.enrollments to authenticated;
grant insert(name,description,subject_id,is_private), delete on public.rooms to authenticated;
grant delete on public.room_members to authenticated;
grant insert(room_id,kind,parent_id,body,file_path,file_name), delete on public.messages to authenticated;
grant insert(doc_path,status), update(doc_path,status) on public.verifications to authenticated;

do $$ declare t text; begin foreach t in array array['departments','subjects','profiles','profile_private','enrollments','settings','posts','events','rooms','room_codes','room_members','messages','verifications'] loop execute format('alter table public.%I enable row level security',t); end loop; end $$;

do $$ declare t text; begin foreach t in array array['posts','events','departments','subjects'] loop
 execute format('create policy r on public.%I for select using(true)',t);
 execute format('create policy w on public.%I for all to authenticated using(is_staff()) with check(is_staff())',t);
end loop; end $$;
create policy r on public.settings for select using(true);
create policy w on public.settings for update to authenticated using(is_owner()) with check(is_owner());
create policy r on public.profiles for select to authenticated using(true);
create policy u on public.profiles for update to authenticated using(id=auth.uid()) with check(id=auth.uid());
create policy r on public.profile_private for select to authenticated using(id=auth.uid() or is_staff());
create policy u on public.profile_private for update to authenticated using(id=auth.uid()) with check(id=auth.uid());
create policy a on public.enrollments for all to authenticated using(user_id=auth.uid()) with check(user_id=auth.uid());
create policy r on public.rooms for select to authenticated using(created_by=auth.uid() or can_read_room(id) or is_staff());
create policy i on public.rooms for insert to authenticated with check(created_by=auth.uid() and (not is_private or my_role() in('owner','supervisor','teacher')));
create policy d on public.rooms for delete to authenticated using(created_by=auth.uid() or is_staff());
create policy r on public.room_codes for select to authenticated using(is_owner() or exists(select 1 from public.rooms x where x.id=room_id and x.created_by=auth.uid()));
create policy r on public.room_members for select to authenticated using(can_read_room(room_id));
create policy d on public.room_members for delete to authenticated using(user_id=auth.uid() or exists(select 1 from public.rooms x where x.id=room_id and x.created_by=auth.uid()));
create policy r on public.messages for select to authenticated using(can_read_room(room_id));
create policy i on public.messages for insert to authenticated with check(user_id=auth.uid() and can_read_room(room_id) and (file_path is null or file_path like 'rooms/'||room_id||'/'||auth.uid()||'/%'));
create policy d on public.messages for delete to authenticated using(user_id=auth.uid() or is_staff() or exists(select 1 from public.rooms x where x.id=room_id and x.created_by=auth.uid()));
create policy r on public.verifications for select to authenticated using(user_id=auth.uid() or is_owner());
create policy i on public.verifications for insert to authenticated with check(user_id=auth.uid() and status='pending' and doc_path like 'ids/'||auth.uid()||'/%');
create policy u on public.verifications for update to authenticated using(user_id=auth.uid()) with check(user_id=auth.uid() and status='pending' and doc_path like 'ids/'||auth.uid()||'/%');

-- الملفات
insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types) values
 ('public','public',true,5242880,array['image/jpeg','image/png','image/webp']),
 ('files','files',false,10485760,array['image/jpeg','image/png','image/webp','application/pdf','application/msword','application/vnd.openxmlformats-officedocument.wordprocessingml.document','application/vnd.openxmlformats-officedocument.presentationml.presentation']);
create policy pub_write on storage.objects for insert to authenticated with check(bucket_id='public' and public.is_staff());
create policy pub_del on storage.objects for delete to authenticated using(bucket_id='public' and public.is_staff());
create policy f_read on storage.objects for select to authenticated using(bucket_id='files' and (
 (storage.foldername(name))[1]='avatars'
 or ((storage.foldername(name))[1]='rooms' and public.can_read_room_txt((storage.foldername(name))[2]))
 or ((storage.foldername(name))[1]='ids' and ((storage.foldername(name))[2]=auth.uid()::text or public.is_owner()))));
create policy f_write on storage.objects for insert to authenticated with check(bucket_id='files' and (
 ((storage.foldername(name))[1] in('avatars','ids') and (storage.foldername(name))[2]=auth.uid()::text)
 or ((storage.foldername(name))[1]='rooms' and (storage.foldername(name))[3]=auth.uid()::text and public.can_read_room_txt((storage.foldername(name))[2]))));
create policy f_del on storage.objects for delete to authenticated using(bucket_id='files' and (owner_id=auth.uid()::text or public.is_staff() and (storage.foldername(name))[1]<>'ids' or public.is_owner()));

alter publication supabase_realtime add table public.messages;

insert into public.settings(id,title,subtitle,about) values(1,'كلية العلوم الإنسانية التطبيقية','جامعة بنغازي — فرع توكرة','منصة طلابية للإعلانات والدراسة المشتركة.');
insert into public.departments(name) values('تقنية المعلومات');
insert into public.subjects(department_id,name) select id,'أسس علم الحاسوب' from public.departments where name='تقنية المعلومات';
