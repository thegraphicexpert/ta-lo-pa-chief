-- TA LO PA CHIEF? — Office Murder Mystery upgrade
-- Run once in Supabase SQL Editor after taking a database backup.
-- This is a migration for the existing schema, not a replacement schema.

begin;

-- Move the existing room/role constraints to the murder-mystery vocabulary.
alter table public.rooms drop constraint if exists rooms_phase_check;
alter table public.rooms drop constraint if exists rooms_winner_check;
-- Close any legacy task-based games and translate legacy winner labels before
-- applying the new phase and winner checks. Lobby rooms remain joinable.
update public.rooms set status='finished',phase='finished',winner=null where status='playing';
update public.rooms set phase='night' where status='lobby';
update public.rooms set winner=case winner when 'crew' then 'innocents' when 'impostors' then 'killers' else null end;
alter table public.rooms add constraint rooms_phase_check
  check (phase in ('night','morning','discussion','interrogation','defence','voting','finished'));
alter table public.rooms add constraint rooms_winner_check
  check (winner is null or winner in ('innocents','killers'));
alter table public.rooms alter column phase set default 'night';
alter table public.rooms add column if not exists last_victim_id uuid;

alter table public.player_roles drop constraint if exists player_roles_role_check;
update public.player_roles set role=case role when 'crewmate' then 'innocent' when 'impostor' then 'killer' else role end;
alter table public.player_roles add constraint player_roles_role_check
  check (role in ('innocent','killer','detective'));

alter table public.players add column if not exists revealed_role text
  check (revealed_role is null or revealed_role in ('innocent','killer','detective'));

-- Secret killer choices are not directly readable by clients.
create table if not exists public.killer_selections (
  room_id uuid not null references public.rooms(id) on delete cascade,
  round int not null,
  killer_id uuid not null,
  target_id uuid not null,
  updated_at timestamptz not null default now(),
  primary key(room_id,round,killer_id)
);
alter table public.killer_selections enable row level security;
revoke all on public.killer_selections from anon, authenticated;

-- Public discussion chat: eliminated players may continue to participate.
create table if not exists public.game_messages (
  id bigint generated always as identity primary key,
  room_id uuid not null references public.rooms(id) on delete cascade,
  user_id uuid not null,
  nickname text not null,
  message text not null check (char_length(message) between 1 and 500),
  created_at timestamptz not null default now()
);
create index if not exists game_messages_room_created_idx
  on public.game_messages(room_id,created_at desc);
alter table public.game_messages enable row level security;
revoke all on public.game_messages from anon, authenticated;

-- Keep the public roster free of secret role data. Only voted-out roles are exposed.
revoke all on public.player_roles, public.votes, public.investigations from anon, authenticated;
revoke all on public.rooms, public.players from anon, authenticated;
grant select on public.rooms, public.players to authenticated;

create or replace function public.start_game(p_room_id uuid)
returns text language plpgsql security definer set search_path=public,pg_temp as $$
declare v_uid uuid:=auth.uid(); v_count int; v_killers int; v_ids uuid[]; v_detective uuid;
begin
  if v_uid is null then raise exception 'Sign in required'; end if;
  perform 1 from public.rooms where id=p_room_id and host_id=v_uid and status='lobby' for update;
  if not found then raise exception 'Only the host can start this lobby'; end if;
  select count(*),array_agg(user_id order by random()) into v_count,v_ids
    from public.players where room_id=p_room_id;
  if v_count<10 then raise exception 'You need at least 10 players'; end if;
  if v_count>20 then raise exception 'Maximum 20 players'; end if;
  v_killers:=case when v_count>=15 then 3 else 2 end;
  v_detective:=v_ids[v_killers+1];
  delete from public.player_roles where room_id=p_room_id;
  insert into public.player_roles(room_id,user_id,role)
    select p_room_id,u,
      case when ord<=v_killers then 'killer'
           when u=v_detective then 'detective' else 'innocent' end
    from unnest(v_ids) with ordinality as t(u,ord);
  delete from public.votes where room_id=p_room_id;
  delete from public.investigations where room_id=p_room_id;
  delete from public.killer_selections where room_id=p_room_id;
  update public.players set is_alive=true,revealed_role=null where room_id=p_room_id;
  update public.rooms set status='playing',phase='night',round=1,winner=null,
    last_victim_id=null,meeting_reason=null where id=p_room_id;
  return 'The office is closed for the night. Check your secret role.';
end $$;

create or replace function public.my_role(p_room_id uuid)
returns text language plpgsql security definer set search_path=public,pg_temp as $$
begin
  if not exists(select 1 from public.players where room_id=p_room_id and user_id=auth.uid()) then
    raise exception 'You are not in this room';
  end if;
  return (select role from public.player_roles where room_id=p_room_id and user_id=auth.uid());
end $$;

create or replace function public.my_killers(p_room_id uuid)
returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare v_role text;
begin
  select role into v_role from public.player_roles where room_id=p_room_id and user_id=auth.uid();
  if coalesce(v_role,'')<>'killer' or not exists(select 1 from public.players where room_id=p_room_id and user_id=auth.uid() and is_alive) then return '[]'::jsonb; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('user_id',p.user_id,'nickname',p.nickname))
    from public.players p join public.player_roles r on r.room_id=p.room_id and r.user_id=p.user_id
    where p.room_id=p_room_id and r.role='killer'), '[]'::jsonb);
end $$;

create or replace function public.my_investigation(p_room_id uuid)
returns text language plpgsql security definer set search_path=public,pg_temp as $$
begin
  if not exists(select 1 from public.player_roles r join public.players p on p.room_id=r.room_id and p.user_id=r.user_id
    where r.room_id=p_room_id and r.user_id=auth.uid() and r.role='detective' and p.is_alive) then
    return null;
  end if;
  return (select i.result from public.investigations i
    where i.room_id=p_room_id and i.detective_id=auth.uid()
      and i.round=(select r.round from public.rooms r where r.id=p_room_id)
    limit 1);
end $$;

create or replace function public.meeting_vote_count(p_room_id uuid)
returns int language plpgsql security definer set search_path=public,pg_temp as $$
begin
  if not exists(select 1 from public.players where room_id=p_room_id and user_id=auth.uid()) then
    raise exception 'You are not in this room';
  end if;
  return (select count(*)::int from public.votes where room_id=p_room_id);
end $$;

create or replace function public.investigate_player(p_room_id uuid,p_target_user uuid)
returns text language plpgsql security definer set search_path=public,pg_temp as $$
declare v_round int; v_target_role text; v_target_name text; v_result text;
begin
  if not exists(select 1 from public.players where room_id=p_room_id and user_id=auth.uid() and is_alive) then
    raise exception 'Only living players can investigate';
  end if;
  if not exists(select 1 from public.player_roles where room_id=p_room_id and user_id=auth.uid() and role='detective') then
    raise exception 'Only the Detective can investigate';
  end if;
  select round into v_round from public.rooms where id=p_room_id and status='playing' and phase='night' for update;
  if not found then raise exception 'Investigations are only available during the night phase'; end if;
  if exists(select 1 from public.investigations where room_id=p_room_id and detective_id=auth.uid() and round=v_round) then
    raise exception 'You have already investigated someone this night';
  end if;
  select r.role,p.nickname into v_target_role,v_target_name
    from public.player_roles r join public.players p on p.room_id=r.room_id and p.user_id=r.user_id
    where r.room_id=p_room_id and r.user_id=p_target_user and p.is_alive;
  if v_target_role is null or p_target_user=auth.uid() then raise exception 'Choose a living player other than yourself'; end if;
  v_result:=case
    when random()<0.12 then 'INCONCLUSIVE: The evidence around '||v_target_name||' is unclear. Do not jump to conclusions.'
    when v_target_role='killer' then 'SUSPICIOUS: Evidence links '||v_target_name||' to suspicious activity. This is a strong lead, not public proof.'
    else 'CLEAR: No killer evidence was found against '||v_target_name||' in this investigation.' end;
  insert into public.investigations(room_id,detective_id,target_id,result,round)
    values(p_room_id,auth.uid(),p_target_user,v_result,v_round);
  return v_result;
end $$;

create or replace function public.killer_select_target(p_room_id uuid,p_target_user uuid)
returns text language plpgsql security definer set search_path=public,pg_temp as $$
declare v_round int; v_killers int; v_selected int; v_distinct int; v_target uuid; v_target_role text;
        v_killer_count int; v_other_count int;
begin
  if not exists(select 1 from public.players where room_id=p_room_id and user_id=auth.uid() and is_alive) then
    raise exception 'Only living players can select a target';
  end if;
  if not exists(select 1 from public.player_roles where room_id=p_room_id and user_id=auth.uid() and role='killer') then
    raise exception 'Only Killers can select a night target';
  end if;
  select round into v_round from public.rooms where id=p_room_id and status='playing' and phase='night' for update;
  if not found then raise exception 'Night selections are closed'; end if;
  select role into v_target_role from public.player_roles where room_id=p_room_id and user_id=p_target_user;
  if v_target_role is null or v_target_role='killer' or p_target_user=auth.uid()
    or not exists(select 1 from public.players where room_id=p_room_id and user_id=p_target_user and is_alive) then
    raise exception 'Choose a living non-Killer';
  end if;
  insert into public.killer_selections(room_id,round,killer_id,target_id)
    values(p_room_id,v_round,auth.uid(),p_target_user)
    on conflict(room_id,round,killer_id) do update set target_id=excluded.target_id,updated_at=now();
  select count(*) into v_killers from public.players p join public.player_roles r
    on r.room_id=p.room_id and r.user_id=p.user_id
    where p.room_id=p_room_id and p.is_alive and r.role='killer';
  select count(*),count(distinct target_id),min(target_id::text)::uuid
    into v_selected,v_distinct,v_target from public.killer_selections
    where room_id=p_room_id and round=v_round
      and killer_id in (select p.user_id from public.players p join public.player_roles r
        on r.room_id=p.room_id and r.user_id=p.user_id where p.room_id=p_room_id and p.is_alive and r.role='killer');
  if v_selected<v_killers then return 'Your choice is secret. Waiting for the other Killer(s) to agree.'; end if;
  if v_distinct<>1 then return 'The Killers have not agreed. Change your selection to match the team.'; end if;
  update public.players set is_alive=false where room_id=p_room_id and user_id=v_target and is_alive;
  update public.rooms set phase='morning',last_victim_id=v_target,
    meeting_reason='A colleague has been found murdered. Their role remains secret.' where id=p_room_id;
  delete from public.killer_selections where room_id=p_room_id;
  select count(*) into v_killer_count from public.players p join public.player_roles r
    on r.room_id=p.room_id and r.user_id=p.user_id where p.room_id=p_room_id and p.is_alive and r.role='killer';
  select count(*) into v_other_count from public.players p join public.player_roles r
    on r.room_id=p.room_id and r.user_id=p.user_id where p.room_id=p_room_id and p.is_alive and r.role<>'killer';
  if v_killer_count=0 then
    update public.rooms set status='finished',phase='finished',winner='innocents' where id=p_room_id;
  elsif v_killer_count>=v_other_count then
    update public.rooms set status='finished',phase='finished',winner='killers' where id=p_room_id;
  end if;
  return 'The Killers agreed. A murder has taken place. The victim is revealed at morning briefing.';
end $$;

create or replace function public.advance_game_phase(p_room_id uuid)
returns text language plpgsql security definer set search_path=public,pg_temp as $$
declare v_phase text; v_host uuid;
begin
  select phase,host_id into v_phase,v_host from public.rooms
    where id=p_room_id and status='playing' for update;
  if v_host is null or v_host<>auth.uid() then raise exception 'Only the host can advance the phase'; end if;
  if v_phase='night' then
    delete from public.killer_selections where room_id=p_room_id;
    update public.rooms set phase='morning',last_victim_id=null,
      meeting_reason='No murder was confirmed during the night.' where id=p_room_id;
  elsif v_phase='morning' then
    update public.rooms set phase='discussion' where id=p_room_id;
  elsif v_phase='discussion' then
    update public.rooms set phase='interrogation' where id=p_room_id;
  elsif v_phase='interrogation' then
    update public.rooms set phase='defence' where id=p_room_id;
  elsif v_phase='defence' then
    delete from public.votes where room_id=p_room_id;
    update public.rooms set phase='voting' where id=p_room_id;
  else
    raise exception 'This phase cannot be advanced';
  end if;
  return 'Game phase updated.';
end $$;

create or replace function public.cast_vote(p_room_id uuid,p_target_user uuid)
returns text language plpgsql security definer set search_path=public,pg_temp as $$
begin
  if not exists(select 1 from public.rooms where id=p_room_id and status='playing' and phase='voting') then
    raise exception 'Voting is not open';
  end if;
  if not exists(select 1 from public.players where room_id=p_room_id and user_id=auth.uid() and is_alive) then
    raise exception 'Only living players can vote';
  end if;
  if p_target_user=auth.uid() then raise exception 'You cannot vote for yourself'; end if;
  if p_target_user is not null and not exists(select 1 from public.players
      where room_id=p_room_id and user_id=p_target_user and is_alive) then
    raise exception 'Choose a living player or abstain';
  end if;
  insert into public.votes(room_id,voter_id,target_id) values(p_room_id,auth.uid(),p_target_user)
    on conflict(room_id,voter_id) do update set target_id=excluded.target_id,created_at=now();
  return 'Your vote has been recorded privately.';
end $$;

create or replace function public.resolve_vote(p_room_id uuid)
returns text language plpgsql security definer set search_path=public,pg_temp as $$
declare v_host uuid; v_total int; v_submitted int; v_target uuid; v_max int; v_ties int;
        v_role text; v_killers int; v_others int;
begin
  select host_id into v_host from public.rooms where id=p_room_id and status='playing' and phase='voting' for update;
  if v_host is null or v_host<>auth.uid() then raise exception 'Only the host can close voting'; end if;
  select count(*) into v_total from public.players where room_id=p_room_id and is_alive;
  select count(*) into v_submitted from public.votes v join public.players p
    on p.room_id=v.room_id and p.user_id=v.voter_id
    where v.room_id=p_room_id and p.is_alive;
  if v_submitted<v_total then raise exception 'Wait for every living player to vote or abstain'; end if;
  select max(c) into v_max from (select count(*) c from public.votes
    where room_id=p_room_id and target_id is not null group by target_id) s;
  if v_max is not null then
    select count(*) into v_ties from (select target_id from public.votes
      where room_id=p_room_id and target_id is not null group by target_id having count(*)=v_max) t;
    if v_ties=1 then
      select target_id into v_target from public.votes where room_id=p_room_id and target_id is not null
        group by target_id having count(*)=v_max limit 1;
      select role into v_role from public.player_roles where room_id=p_room_id and user_id=v_target;
      update public.players set is_alive=false,revealed_role=v_role where room_id=p_room_id and user_id=v_target;
    end if;
  end if;
  delete from public.votes where room_id=p_room_id;
  select count(*) into v_killers from public.players p join public.player_roles r
    on r.room_id=p.room_id and r.user_id=p.user_id where p.room_id=p_room_id and p.is_alive and r.role='killer';
  select count(*) into v_others from public.players p join public.player_roles r
    on r.room_id=p.room_id and r.user_id=p.user_id where p.room_id=p_room_id and p.is_alive and r.role<>'killer';
  if v_killers=0 then
    update public.rooms set status='finished',phase='finished',winner='innocents' where id=p_room_id;
  elsif v_killers>=v_others then
    update public.rooms set status='finished',phase='finished',winner='killers' where id=p_room_id;
  else
    delete from public.killer_selections where room_id=p_room_id;
    update public.rooms set phase='night',round=round+1,last_victim_id=null,meeting_reason=null where id=p_room_id;
  end if;
  return case when v_target is null then 'The vote was tied or everyone abstained. Nobody was eliminated.'
    when v_role='killer' then 'A Killer was voted out. Their role is now public.'
    else 'A player was voted out. Their role is now public.' end;
end $$;

create or replace function public.get_room_messages(p_room_id uuid)
returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
begin
  if not exists(select 1 from public.players where room_id=p_room_id and user_id=auth.uid()) then
    raise exception 'You are not in this room';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id',m.id,'user_id',m.user_id,
    'nickname',m.nickname,'message',m.message,'created_at',m.created_at) order by m.created_at)
    from (select * from public.game_messages where room_id=p_room_id
      order by created_at desc limit 60) m), '[]'::jsonb);
end $$;

create or replace function public.send_room_message(p_room_id uuid,p_message text)
returns text language plpgsql security definer set search_path=public,pg_temp as $$
declare v_nickname text; v_message text:=trim(coalesce(p_message,''));
begin
  select nickname into v_nickname from public.players where room_id=p_room_id and user_id=auth.uid();
  if v_nickname is null then raise exception 'You are not in this room'; end if;
  if char_length(v_message) not between 1 and 500 then raise exception 'Message must be 1–500 characters'; end if;
  insert into public.game_messages(room_id,user_id,nickname,message)
    values(p_room_id,auth.uid(),v_nickname,v_message);
  return 'Message sent.';
end $$;

create or replace function public.room_results(p_room_id uuid)
returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
begin
  if not exists(select 1 from public.rooms where id=p_room_id and status='finished') then
    raise exception 'Final roles are available only after the game ends';
  end if;
  if not exists(select 1 from public.players where room_id=p_room_id and user_id=auth.uid()) then
    raise exception 'You are not in this room';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('user_id',p.user_id,'nickname',p.nickname,'role',r.role)
    order by p.created_at) from public.players p join public.player_roles r
      on r.room_id=p.room_id and r.user_id=p.user_id where p.room_id=p_room_id), '[]'::jsonb);
end $$;

create or replace function public.leave_room(p_room_id uuid)
returns text language plpgsql security definer set search_path=public,pg_temp as $$
declare v_uid uuid:=auth.uid(); v_host uuid;
begin
  select host_id into v_host from public.rooms where id=p_room_id;
  if not exists(select 1 from public.players where room_id=p_room_id and user_id=v_uid) then
    raise exception 'You are not in this room';
  end if;
  if v_host=v_uid then
    update public.rooms set status='finished',phase='finished',winner='innocents' where id=p_room_id;
  end if;
  delete from public.players where room_id=p_room_id and user_id=v_uid;
  delete from public.player_roles where room_id=p_room_id and user_id=v_uid;
  delete from public.killer_selections where room_id=p_room_id and killer_id=v_uid;
  return 'You left the room.';
end $$;

-- Disable obsolete task/meeting actions so old clients cannot invoke old mechanics.
revoke execute on function public.complete_task(uuid) from public,anon,authenticated;
revoke execute on function public.eliminate_player(uuid,uuid) from public,anon,authenticated;
revoke execute on function public.call_meeting(uuid,text) from public,anon,authenticated;
revoke execute on function public.resolve_meeting(uuid) from public,anon,authenticated;

revoke execute on function public.start_game(uuid) from public,anon;
revoke execute on function public.my_role(uuid) from public,anon;
revoke execute on function public.my_killers(uuid) from public,anon;
revoke execute on function public.my_investigation(uuid) from public,anon;
revoke execute on function public.meeting_vote_count(uuid) from public,anon;
revoke execute on function public.investigate_player(uuid,uuid) from public,anon;
revoke execute on function public.killer_select_target(uuid,uuid) from public,anon;
revoke execute on function public.advance_game_phase(uuid) from public,anon;
revoke execute on function public.cast_vote(uuid,uuid) from public,anon;
revoke execute on function public.resolve_vote(uuid) from public,anon;
revoke execute on function public.get_room_messages(uuid) from public,anon;
revoke execute on function public.send_room_message(uuid,text) from public,anon;
revoke execute on function public.room_results(uuid) from public,anon;
revoke execute on function public.leave_room(uuid) from public,anon;
grant execute on function public.start_game(uuid), public.my_role(uuid), public.my_killers(uuid),
  public.my_investigation(uuid), public.meeting_vote_count(uuid), public.investigate_player(uuid,uuid),
  public.killer_select_target(uuid,uuid), public.advance_game_phase(uuid), public.cast_vote(uuid,uuid),
  public.resolve_vote(uuid), public.get_room_messages(uuid), public.send_room_message(uuid,text),
  public.room_results(uuid), public.leave_room(uuid) to authenticated;

commit;

