-- TA LO PA CHIEF? — Supabase schema
-- Run this entire file in Supabase SQL Editor.
create extension if not exists pgcrypto;

create table if not exists public.rooms (
  id uuid primary key default gen_random_uuid(),
  code text not null unique,
  host_id uuid not null,
  status text not null default 'lobby' check (status in ('lobby','playing','finished')),
  phase text not null default 'tasks' check (phase in ('tasks','meeting','finished')),
  max_players int not null default 20 check (max_players between 10 and 20),
  round int not null default 1,
  tasks_required int not null default 35,
  meeting_reason text,
  winner text check (winner in ('crew','impostors')),
  created_at timestamptz not null default now()
);

create table if not exists public.players (
  id uuid primary key default gen_random_uuid(),
  room_id uuid not null references public.rooms(id) on delete cascade,
  user_id uuid not null,
  nickname text not null,
  color text not null,
  is_alive boolean not null default true,
  tasks_done int not null default 0,
  is_host boolean not null default false,
  created_at timestamptz not null default now(),
  unique(room_id,user_id),
  unique(room_id,nickname)
);

-- Role assignments are intentionally kept out of the public players table.
create table if not exists public.player_roles (
  room_id uuid not null references public.rooms(id) on delete cascade,
  user_id uuid not null,
  role text not null check (role in ('crewmate','impostor','detective')),
  primary key(room_id,user_id)
);

create table if not exists public.votes (
  room_id uuid not null references public.rooms(id) on delete cascade,
  voter_id uuid not null,
  target_id uuid,
  created_at timestamptz not null default now(),
  primary key(room_id,voter_id)
);

create table if not exists public.investigations (
  room_id uuid not null references public.rooms(id) on delete cascade,
  detective_id uuid not null,
  target_id uuid not null,
  result text not null,
  round int not null,
  primary key(room_id,detective_id,round)
);

alter table public.rooms enable row level security;
alter table public.players enable row level security;
alter table public.player_roles enable row level security;
alter table public.votes enable row level security;
alter table public.investigations enable row level security;

-- SECURITY DEFINER helper avoids recursive RLS when checking room membership.
create or replace function public.is_room_member(p_room_id uuid)
returns boolean language sql stable security definer set search_path=public,pg_temp as $$
  select exists(select 1 from public.players p where p.room_id=p_room_id and p.user_id=auth.uid())
$$;
grant execute on function public.is_room_member(uuid) to authenticated;

drop policy if exists "room members can read room" on public.rooms;
create policy "room members can read room" on public.rooms for select to authenticated
using (public.is_room_member(id));

drop policy if exists "room members can read roster" on public.players;
create policy "room members can read roster" on public.players for select to authenticated
using (public.is_room_member(room_id));

-- No direct client writes. All state transitions go through security-definer RPCs.
revoke all on public.rooms,public.players,public.player_roles,public.votes,public.investigations from anon,authenticated;
grant select on public.rooms,public.players to authenticated;
grant usage on schema public to authenticated;

create or replace function public.create_room(p_nickname text,p_max_players int default 20)
returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare v_uid uuid:=auth.uid(); v_code text; v_room rooms%rowtype;
begin
 if v_uid is null then raise exception 'Sign in required'; end if;
 if length(trim(p_nickname)) not between 1 and 18 then raise exception 'Nickname must be 1–18 characters'; end if;
 if p_max_players not between 10 and 20 then raise exception 'Room size must be 10–20'; end if;
 loop
   v_code:=upper(substr(encode(gen_random_bytes(5),'hex'),1,6));
   exit when not exists(select 1 from rooms where code=v_code);
 end loop;
 insert into rooms(code,host_id,max_players,tasks_required) values(v_code,v_uid,p_max_players, greatest(24,p_max_players*2))
 returning * into v_room;
 insert into players(room_id,user_id,nickname,color,is_host)
 values(v_room.id,v_uid,trim(p_nickname),'#59d7e8',true);
 return jsonb_build_object('id',v_room.id,'code',v_room.code);
end $$;

create or replace function public.join_room(p_code text,p_nickname text)
returns text language plpgsql security definer set search_path=public,pg_temp as $$
declare v_uid uuid:=auth.uid(); v_room rooms%rowtype; v_count int; v_color text;
begin
 if v_uid is null then raise exception 'Sign in required'; end if;
 if length(trim(p_nickname)) not between 1 and 18 then raise exception 'Nickname must be 1–18 characters'; end if;
 select * into v_room from rooms where code=upper(trim(p_code)) for update;
 if not found then raise exception 'Room code not found'; end if;
 if v_room.status<>'lobby' then raise exception 'This game has already started'; end if;
 if exists(select 1 from players where room_id=v_room.id and user_id=v_uid) then return 'Already in this room'; end if;
 select count(*) into v_count from players where room_id=v_room.id;
 if v_count>=v_room.max_players then raise exception 'Room is full'; end if;
 if exists(select 1 from players where room_id=v_room.id and lower(nickname)=lower(trim(p_nickname))) then raise exception 'That nickname is already taken'; end if;
 v_color:=(array['#ff9caa','#b7a0ff','#8be0a4','#ffb56b','#f18cc9','#90a9ff','#c5e875','#f3cf67','#66d7bd','#d2a0ff','#ffaaa0','#8bc8ff','#d5e88a','#f0a4dd','#ffcf9d','#8ce0d5','#c2c9d6','#e5a3a3','#a8d5b5'])[1+mod(v_count,19)];
 insert into players(room_id,user_id,nickname,color) values(v_room.id,v_uid,trim(p_nickname),v_color);
 return 'Joined room '||v_room.code;
end $$;

create or replace function public.start_game(p_room_id uuid)
returns text language plpgsql security definer set search_path=public,pg_temp as $$
declare v_uid uuid:=auth.uid(); v_count int; v_impostors int; v_det uuid; v_ids uuid[];
begin
 if not exists(select 1 from rooms where id=p_room_id and host_id=v_uid and status='lobby') then raise exception 'Only the host can start this lobby'; end if;
 select count(*),array_agg(user_id order by random()) into v_count,v_ids from players where room_id=p_room_id;
 if v_count<10 then raise exception 'You need at least 10 players'; end if;
 if v_count>20 then raise exception 'Maximum 20 players'; end if;
 v_impostors:=case when v_count>=15 then 3 else 2 end;
 v_det:=v_ids[v_impostors+1];
 delete from player_roles where room_id=p_room_id;
 insert into player_roles(room_id,user_id,role)
 select p_room_id,u,case when ord<=v_impostors then 'impostor' when u=v_det then 'detective' else 'crewmate' end
 from unnest(v_ids) with ordinality as t(u,ord);
 update rooms set status='playing',phase='tasks',round=1 where id=p_room_id;
 return 'Mission launched. Check your private role.';
end $$;

create or replace function public.my_role(p_room_id uuid)
returns text language sql security definer set search_path=public,pg_temp as $$
 select role from player_roles where room_id=p_room_id and user_id=auth.uid()
$$;

create or replace function public.my_investigation(p_room_id uuid)
returns text language sql security definer set search_path=public,pg_temp as $$
 select i.result from investigations i where i.room_id=p_room_id and i.detective_id=auth.uid()
 order by i.round desc limit 1
$$;

create or replace function public.meeting_vote_count(p_room_id uuid)
returns int language sql security definer set search_path=public,pg_temp as $$
 select count(*)::int from votes where room_id=p_room_id
 and exists(select 1 from players p where p.room_id=p_room_id and p.user_id=auth.uid())
$$;

create or replace function public.complete_task(p_room_id uuid)
returns text language plpgsql security definer set search_path=public,pg_temp as $$
declare v_uid uuid:=auth.uid(); v_role text; v_done int; v_goal int;
begin
 select role into v_role from player_roles where room_id=p_room_id and user_id=v_uid;
 if v_role is null then raise exception 'You are not in this game'; end if;
 if v_role='impostor' then raise exception 'Impostors cannot complete crew tasks'; end if;
 if not exists(select 1 from players where room_id=p_room_id and user_id=v_uid and is_alive) then raise exception 'Eliminated players cannot complete tasks'; end if;
 if not exists(select 1 from rooms where id=p_room_id and status='playing' and phase='tasks') then raise exception 'Tasks are not active'; end if;
 update players set tasks_done=tasks_done+1 where room_id=p_room_id and user_id=v_uid;
 select sum(tasks_done) into v_done from players where room_id=p_room_id;
 select tasks_required into v_goal from rooms where id=p_room_id;
 if v_done>=v_goal then update rooms set status='finished',phase='finished',winner='crew' where id=p_room_id; end if;
 return 'Task completed. Keep going, chief!';
end $$;

create or replace function public.eliminate_player(p_room_id uuid,p_target_user uuid)
returns text language plpgsql security definer set search_path=public,pg_temp as $$
declare v_uid uuid:=auth.uid(); v_role text; v_target_role text; v_remaining int; v_impostors int;
begin
 select role into v_role from player_roles where room_id=p_room_id and user_id=v_uid;
 if v_role<>'impostor' then raise exception 'Only impostors can do that'; end if;
 if not exists(select 1 from rooms where id=p_room_id and status='playing' and phase='tasks') then raise exception 'You cannot eliminate during a meeting'; end if;
 if p_target_user=v_uid then raise exception 'You cannot target yourself'; end if;
 select role into v_target_role from player_roles where room_id=p_room_id and user_id=p_target_user;
 if v_target_role is null or v_target_role='impostor' then raise exception 'Invalid target'; end if;
 update players set is_alive=false where room_id=p_room_id and user_id=p_target_user and is_alive;
 if not found then raise exception 'That player is already out'; end if;
 update rooms set phase='meeting',meeting_reason='A player was eliminated' where id=p_room_id;
 delete from votes where room_id=p_room_id;
 select count(*) into v_remaining from players p join player_roles r on r.room_id=p.room_id and r.user_id=p.user_id where p.room_id=p_room_id and p.is_alive and r.role<>'impostor';
 select count(*) into v_impostors from players p join player_roles r on r.room_id=p.room_id and r.user_id=p.user_id where p.room_id=p_room_id and p.is_alive and r.role='impostor';
 if v_impostors=0 then update rooms set status='finished',phase='finished',winner='crew' where id=p_room_id; end if;
 return 'Target eliminated. Emergency meeting called.';
end $$;

create or replace function public.call_meeting(p_room_id uuid,p_reason text default 'Emergency meeting')
returns text language plpgsql security definer set search_path=public,pg_temp as $$
begin
 if not exists(select 1 from players where room_id=p_room_id and user_id=auth.uid() and is_alive) then raise exception 'Only living players can call a meeting'; end if;
 if not exists(select 1 from rooms where id=p_room_id and status='playing' and phase='tasks') then raise exception 'A meeting is already active'; end if;
 update rooms set phase='meeting',meeting_reason=left(coalesce(p_reason,'Emergency meeting'),100) where id=p_room_id;
 delete from votes where room_id=p_room_id;
 return 'Emergency meeting called. Discuss and vote!';
end $$;

create or replace function public.cast_vote(p_room_id uuid,p_target_user uuid)
returns text language plpgsql security definer set search_path=public,pg_temp as $$
declare v_count int; v_target_alive boolean;
begin
 if not exists(select 1 from rooms where id=p_room_id and status='playing' and phase='meeting') then raise exception 'Voting is not open'; end if;
 if not exists(select 1 from players where room_id=p_room_id and user_id=auth.uid() and is_alive) then raise exception 'Only living players can vote'; end if;
 if p_target_user is not null then
   select is_alive into v_target_alive from players where room_id=p_room_id and user_id=p_target_user;
   if coalesce(v_target_alive,false)=false then raise exception 'Invalid vote target'; end if;
 end if;
 insert into votes(room_id,voter_id,target_id) values(p_room_id,auth.uid(),p_target_user)
 on conflict(room_id,voter_id) do update set target_id=excluded.target_id,created_at=now();
 select count(*) into v_count from votes where room_id=p_room_id;
 return 'Vote submitted ('||v_count||' received).';
end $$;

create or replace function public.resolve_meeting(p_room_id uuid)
returns text language plpgsql security definer set search_path=public,pg_temp as $$
declare v_host uuid; v_out uuid; v_role text; v_imp int; v_crew int; v_total int; v_max int;
begin
 select host_id into v_host from rooms where id=p_room_id and status='playing' and phase='meeting' for update;
 if v_host is null or v_host<>auth.uid() then raise exception 'Only the host can close voting'; end if;
 select count(*) into v_total from players where room_id=p_room_id and is_alive;
 if (select count(*) from votes where room_id=p_room_id)<v_total then raise exception 'Wait for every living player to vote'; end if;
 select target_id,count(*) into v_out,v_max from votes where room_id=p_room_id and target_id is not null group by target_id order by count(*) desc limit 1;
 if v_out is not null and (select count(*) from votes where room_id=p_room_id and target_id=v_out)>(select count(*) from votes where room_id=p_room_id and target_id is not null and target_id<>v_out) then
   update players set is_alive=false where room_id=p_room_id and user_id=v_out;
 end if;
 if v_out is not null then select role into v_role from player_roles where room_id=p_room_id and user_id=v_out; end if;
 select count(*) into v_imp from players p join player_roles r on r.room_id=p.room_id and r.user_id=p.user_id where p.room_id=p_room_id and p.is_alive and r.role='impostor';
 select count(*) into v_crew from players p join player_roles r on r.room_id=p.room_id and r.user_id=p.user_id where p.room_id=p_room_id and p.is_alive and r.role<>'impostor';
 delete from votes where room_id=p_room_id;
 if v_imp=0 then
   update rooms set status='finished',phase='finished',winner='crew' where id=p_room_id;
 elsif v_imp>=v_crew then
   update rooms set status='finished',phase='finished',winner='impostors' where id=p_room_id;
 else
   update rooms set phase='tasks',round=round+1,meeting_reason=null where id=p_room_id;
 end if;
 return case when v_out is null then 'The vote was tied or skipped. No one was ejected.'
   when v_role='impostor' then 'Correct! An impostor was ejected.'
   else 'Wrong vote. An innocent crewmate was ejected.' end;
end $$;

create or replace function public.investigate_player(p_room_id uuid,p_target_user uuid)
returns text language plpgsql security definer set search_path=public,pg_temp as $$
declare v_role text; v_target_role text; v_round int; v_result text;
begin
 select role into v_role from player_roles where room_id=p_room_id and user_id=auth.uid();
 if v_role<>'detective' then raise exception 'Only the detective can investigate'; end if;
 if not exists(select 1 from rooms where id=p_room_id and status='playing' and phase='tasks') then raise exception 'Investigations are only available during missions'; end if;
 select round into v_round from rooms where id=p_room_id;
 if exists(select 1 from investigations where room_id=p_room_id and detective_id=auth.uid() and round=v_round) then raise exception 'You have used your scan this round'; end if;
 select role into v_target_role from player_roles where room_id=p_room_id and user_id=p_target_user;
 if v_target_role is null or p_target_user=auth.uid() then raise exception 'Invalid target'; end if;
 v_result:=case when v_target_role='impostor' then 'SUSPICIOUS — this player is an impostor.' else 'CLEARED — this player is not an impostor.' end;
 insert into investigations(room_id,detective_id,target_id,result,round) values(p_room_id,auth.uid(),p_target_user,v_result,v_round);
 return v_result;
end $$;

create or replace function public.leave_room(p_room_id uuid)
returns text language plpgsql security definer set search_path=public,pg_temp as $$
declare v_uid uuid:=auth.uid(); v_host uuid;
begin
 select host_id into v_host from rooms where id=p_room_id;
 delete from players where room_id=p_room_id and user_id=v_uid;
 delete from player_roles where room_id=p_room_id and user_id=v_uid;
 if v_host=v_uid then
   update rooms set status='finished',phase='finished',winner='crew' where id=p_room_id;
 end if;
 return 'You left the room.';
end $$;

grant execute on function public.create_room(text,int), public.join_room(text,text),
 public.start_game(uuid), public.my_role(uuid), public.my_investigation(uuid),
 public.meeting_vote_count(uuid), public.complete_task(uuid), public.eliminate_player(uuid,uuid),
 public.call_meeting(uuid,text), public.cast_vote(uuid,uuid), public.resolve_meeting(uuid),
 public.investigate_player(uuid,uuid), public.leave_room(uuid) to authenticated;

-- Enable Realtime for the public room state and roster tables.
do $$ begin
  alter publication supabase_realtime add table public.rooms;
exception when duplicate_object then null; when undefined_object then null; end $$;
do $$ begin
  alter publication supabase_realtime add table public.players;
exception when duplicate_object then null; when undefined_object then null; end $$;
do $$ begin
  alter publication supabase_realtime add table public.votes;
exception when duplicate_object then null; when undefined_object then null; end $$;
