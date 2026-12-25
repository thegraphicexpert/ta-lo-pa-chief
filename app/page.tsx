"use client";

import { useCallback, useEffect, useMemo, useState } from "react";
import { supabase } from "../lib/supabase";

type Room = {
  id: string; code: string; host_id: string; status: "lobby"|"playing"|"finished";
  phase: "tasks"|"meeting"|"finished"; max_players: number; round: number;
  tasks_required: number; meeting_reason: string|null; winner: string|null;
};
type Player = {
  id: string; user_id: string; nickname: string; color: string;
  is_alive: boolean; tasks_done: number; is_host: boolean;
};
const palettes = ["#59d7e8","#ff9caa","#b7a0ff","#8be0a4","#ffb56b","#f18cc9","#90a9ff","#c5e875","#f3cf67","#66d7bd","#d2a0ff","#ffaaa0","#8bc8ff","#d5e88a","#f0a4dd","#ffcf9d","#8ce0d5","#c2c9d6","#e5a3a3","#a8d5b5"];

export default function Home() {
  const [userId, setUserId] = useState("");
  const [nickname, setNickname] = useState("");
  const [codeInput, setCodeInput] = useState("");
  const [room, setRoom] = useState<Room|null>(null);
  const [players, setPlayers] = useState<Player[]>([]);
  const [role, setRole] = useState("unknown");
  const [scan, setScan] = useState("");
  const [notice, setNotice] = useState("");
  const [error, setError] = useState("");
  const [busy, setBusy] = useState(false);
  const [target, setTarget] = useState("");
  const [votes, setVotes] = useState(0);
  const [showRules, setShowRules] = useState(false);

  const me = players.find(p => p.user_id === userId);
  const alive = players.filter(p => p.is_alive);
  const host = !!me?.is_host;
  const completed = players.reduce((n,p)=>n+p.tasks_done,0);
  const missionGoal = room?.tasks_required || 1;
  const isConfigured = !!supabase;

  const refresh = useCallback(async (roomCode?: string) => {
    if (!supabase) return;
    const code = roomCode || room?.code;
    if (!code) return;
    const {data:r} = await supabase.from("rooms").select("*").eq("code",code).maybeSingle();
    if (!r) return;
    setRoom(r as Room);
    const {data:p} = await supabase.from("players")
      .select("id,user_id,nickname,color,is_alive,tasks_done,is_host")
      .eq("room_id",r.id).order("created_at");
    setPlayers((p||[]) as Player[]);
    const {data:myRole} = await supabase.rpc("my_role",{p_room_id:r.id});
    setRole((myRole as string)||"unknown");
    const {data:myScan} = await supabase.rpc("my_investigation",{p_room_id:r.id});
    setScan((myScan as string)||"");
    const {data:voteCount} = await supabase.rpc("meeting_vote_count",{p_room_id:r.id});
    setVotes(Number(voteCount)||0);
  },[room?.code]);

  useEffect(() => {
    if (!supabase) return;
    let aliveFlag = true;
    (async()=>{
      const {data:{session}} = await supabase.auth.getSession();
      if (session?.user && aliveFlag) { setUserId(session.user.id); return; }
      const {data,error:e} = await supabase.auth.signInAnonymously();
      if (e) { setError("Anonymous sign-in is not enabled in Supabase. Follow SETUP.md."); return; }
      if (data.user && aliveFlag) setUserId(data.user.id);
    })();
    return ()=>{aliveFlag=false;};
  },[]);

  useEffect(()=>{
    if (!supabase || !room?.id) return;
    refresh(room.code);
    const channel = supabase.channel("room-"+room.id)
      .on("postgres_changes",{event:"*",schema:"public",table:"rooms",filter:`id=eq.${room.id}`},()=>refresh(room.code))
      .on("postgres_changes",{event:"*",schema:"public",table:"players",filter:`room_id=eq.${room.id}`},()=>refresh(room.code))
      .on("postgres_changes",{event:"*",schema:"public",table:"votes",filter:`room_id=eq.${room.id}`},()=>refresh(room.code))
      .subscribe();
    const poll = setInterval(()=>refresh(room.code),3500);
    return ()=>{supabase?.removeChannel(channel);clearInterval(poll);};
  },[room?.id,room?.code,refresh]);

  const action = async (fn:string,args:Record<string,unknown>,refreshCode?:string) => {
    if (!supabase) return;
    setBusy(true);setError("");setNotice("");
    const {data,error:e}=await supabase.rpc(fn,args);
    setBusy(false);
    if(e){setError(e.message);return null;}
    if(typeof data==="string"&&data.startsWith("ERROR:")){setError(data.replace("ERROR:","").trim());return null;}
    if(typeof data==="string")setNotice(data);
    await refresh(refreshCode);
    return data;
  };

  const createRoom = async()=>{
    if(!nickname.trim())return setError("Choose a nickname first.");
    const data=await action("create_room",{p_nickname:nickname.trim(),p_max_players:20});
    if(data&&typeof data==="object"&&"code" in data){
      const code=(data as {code:string}).code;
      setCodeInput(code);await refresh(code);
    }
  };
  const joinRoom = async()=>{
    if(!nickname.trim()||!codeInput.trim())return setError("Enter your nickname and room code.");
    const code=codeInput.trim().toUpperCase();
    const data=await action("join_room",{p_code:code,p_nickname:nickname.trim()},code);
    if(data)await refresh(code);
  };
  const start = ()=>room&&action("start_game",{p_room_id:room.id});
  const task = ()=>room&&action("complete_task",{p_room_id:room.id});
  const meeting = ()=>room&&action("call_meeting",{p_room_id:room.id,p_reason:"Emergency meeting"});
  const eliminate = ()=>room&&target&&action("eliminate_player",{p_room_id:room.id,p_target_user:target});
  const investigate = async()=>{
    if(!room||!target)return;
    const data=await action("investigate_player",{p_room_id:room.id,p_target_user:target});
    if(data)setScan(String(data));
  };
  const castVote = async()=>{
    if(!room||!target)return;
    await action("cast_vote",{p_room_id:room.id,p_target_user:target==="skip"?null:target});
    setTarget("");
  };
  const resolve = ()=>room&&action("resolve_meeting",{p_room_id:room.id});
  const leave = async()=>{
    if(!supabase||!room)return;
    await action("leave_room",{p_room_id:room.id});
    setRoom(null);setPlayers([]);setRole("unknown");setCodeInput("");
  };

  const share = async()=>{
    try { await navigator.clipboard.writeText(`${location.origin} — Room code: ${room?.code}`);setNotice("Room code copied. Send the link and code to your friends."); }
    catch { setNotice(`Room code: ${room?.code}`); }
  };

  if(!isConfigured)return <main className="shell"><div className="card setup"><div className="mark">✦</div><p className="eyebrow">ALMOST READY</p><h1>Connect your Supabase project</h1><p>Add your Supabase project URL and anon key to <code>.env.local</code>, then restart the app. Full instructions are in <b>SETUP.md</b>.</p></div></main>;
  if(!userId)return <main className="shell"><div className="card setup"><div className="mark">✦</div><h1>TA LO PA CHIEF?</h1><p>Preparing your private game session…</p>{error&&<p className="error">{error}</p>}</div></main>;

  return <main className="shell">
    <header className="topbar"><div className="brand"><div className="brandMark">✦</div><div><b>TA LO PA CHIEF?</b><small>WHO IS THE IMPOSTOR?</small></div></div><span className="online"><i/> LIVE PARTY</span></header>
    {!room?<section className="landing">
      <div className="hero card"><div className="eyebrow">A SOCIAL DEDUCTION GAME FOR YOUR CREW</div><h1>Trust your<br/><em>instincts.</em></h1><p>Somebody in the group is playing dirty. Complete missions, spot the lies, and vote out the impostors before it's too late.</p><div className="crewArt"><span>🧑🏽‍🚀</span><span>👩🏻‍🚀</span><span>🧑🏾‍🚀</span><span>👨🏼‍🚀</span><span>👩🏽‍🚀</span></div><div className="tagRow"><span>10–20 PLAYERS</span><span>2–3 IMPOSTORS</span><span>1 DETECTIVE</span></div><button className="textButton" onClick={()=>setShowRules(!showRules)}>{showRules?"Hide rules":"How to play ↗"}</button>{showRules&&<div className="rulesText"><p>🟦 Crewmates finish tasks and vote out impostors.</p><p>🟥 Impostors fake tasks, sabotage and secretly eliminate.</p><p>🕵️ Detective privately checks one player's alignment.</p><p>📣 Meetings pause the mission for discussion and voting.</p></div>}</div>
      <div className="card access"><p className="eyebrow">PLAYER ACCESS</p><h2>Enter the ship</h2><label>YOUR PLAYER NAME</label><input value={nickname} maxLength={18} onChange={e=>setNickname(e.target.value)} placeholder="e.g. Captain Chaos"/>
        <button className="primary" disabled={busy} onClick={createRoom}>＋ Create a private room</button><div className="separator"><span/> OR JOIN YOUR FRIENDS <span/></div><label>ROOM CODE</label><input value={codeInput} maxLength={6} onChange={e=>setCodeInput(e.target.value.toUpperCase().replace(/[^A-Z0-9]/g,""))} placeholder="6-CHARACTER CODE"/>
        <button className="secondary" disabled={busy} onClick={joinRoom}>Join room →</button><small className="muted">No password required. Each phone gets its own player identity.</small></div>
    </section>:<section className="game">
      <div className="roomHeader card"><div><p className="eyebrow">PRIVATE ROOM</p><h2>{room.code}</h2><small>Share this code with your crew</small></div><button className="copyButton" onClick={share}>Copy invite ↗</button><div className="playerCount"><b>{players.length}/20</b><small>PLAYERS</small></div></div>
      <div className="status"><span className="pulse"/> {room.status.toUpperCase()} <b>·</b> {room.phase.toUpperCase()} <b>·</b> ROUND {room.round}</div>
      {room.status==="lobby"?<div className="lobby">
        <div className="card roster"><div className="sectionHead"><h2>Waiting for the crew</h2><span>{players.length} joined</span></div><div className="rosterGrid">{players.map(p=><div className="rosterPlayer" key={p.id}><div className="avatar" style={{background:p.color}}>🚀</div><b>{p.nickname}</b>{p.is_host&&<small>HOST</small>}</div>)}</div>
          {host?<button className="primary full" disabled={busy||players.length<10} onClick={start}>Launch mission · {players.length}/10 minimum</button>:<div className="waiting">Waiting for the host to launch the mission…</div>}
          {players.length<10&&<p className="muted center">Invite {10-players.length} more player(s) to start. Maximum 20.</p>}
        </div>
        <div className="card briefing"><h3>Mission briefing</h3><p>🟦 <b>Crewmates</b> — finish tasks and identify impostors.</p><p>🟥 <b>Impostors</b> — blend in, sabotage and eliminate.</p><p>🕵️ <b>Detective</b> — secretly investigate a player.</p><p>📣 <b>Meetings</b> — discuss and vote as a group.</p><div className="tip">Keep your phone private. Your role is only visible to you.</div></div>
      </div>:<div className="gameGrid">
        <div className="card rolePanel"><p className="eyebrow">YOUR SECRET ROLE</p><div className={"roleEmoji "+role}>{role==="impostor"?"🟥":role==="detective"?"🕵️":"🧑🏽‍🚀"}</div><h2>{role==="impostor"?"IMPOSTOR":role==="detective"?"DETECTIVE":role==="crewmate"?"CREWMATE":"WAITING"}</h2><p>{role==="impostor"?"Blend in. Take out crewmates. Don't get caught.":role==="detective"?"Your scan can reveal whether a player is an impostor. Keep your findings secret.":"Complete missions, stay alert and find the impostors."}</p><div className="privateNote">🔒 This role is private to your phone.</div>
          {role==="detective"&&room.phase==="tasks"&&me?.is_alive&&<div className="roleAction"><label>INVESTIGATE A PLAYER</label><select value={target} onChange={e=>setTarget(e.target.value)}><option value="">Choose a player</option>{alive.filter(p=>p.user_id!==userId).map(p=><option key={p.user_id} value={p.user_id}>{p.nickname}</option>)}</select><button className="secondary full" disabled={!target||busy} onClick={investigate}>Run secret scan</button>{scan&&<div className="scanResult">SCAN RESULT: {scan}</div>}</div>}
        </div>
        <div className="card missionPanel"><div className="sectionHead"><h2>{room.phase==="meeting"?"Emergency meeting":"Mission control"}</h2><span>ROUND {room.round}</span></div>
          {room.phase==="tasks"?<><div className="progressBox"><div><b>Shared mission progress</b><span>{completed}/{missionGoal}</span></div><div className="progressTrack"><i style={{width:`${Math.min(100,completed/missionGoal*100)}%`}}/></div></div>
            {role!=="impostor"&&me?.is_alive&&<button className="primary full" disabled={busy} onClick={task}>✓ Complete a random task</button>}
            {role==="impostor"&&me?.is_alive&&<div className="roleAction"><label>SECRET ACTION — ELIMINATE</label><select value={target} onChange={e=>setTarget(e.target.value)}><option value="">Choose a target</option>{alive.filter(p=>p.user_id!==userId).map(p=><option key={p.user_id} value={p.user_id}>{p.nickname}</option>)}</select><button className="danger full" disabled={!target||busy} onClick={eliminate}>☠ Eliminate target</button></div>}
            <button className="secondary full" disabled={busy||!me?.is_alive} onClick={meeting}>📣 Call emergency meeting</button>
          </>:<><p className="meetingIntro">Talk with your friends by voice or chat outside the game, then vote here. Votes are private until the host closes voting.</p><div className="voteGrid">{alive.filter(p=>p.user_id!==userId).map(p=><button className={"voteOption "+(target===p.user_id?"selected":"")} key={p.user_id} onClick={()=>setTarget(p.user_id)}><span className="miniAvatar" style={{background:p.color}}>🚀</span>{p.nickname}{target===p.user_id?" ✓":""}</button>)}<button className={"voteOption "+(target==="skip"?"selected":"")} onClick={()=>setTarget("skip")}>⏭ Skip vote</button></div><button className="primary full" disabled={!target||busy||!me?.is_alive} onClick={castVote}>Submit my vote</button><p className="muted center">{votes} vote(s) submitted</p>{host&&<button className="secondary full" disabled={busy} onClick={resolve}>Close voting & reveal result</button>}</>}
        </div>
        <div className="card manifest"><div className="sectionHead"><h2>Crew manifest</h2><span>{alive.length} alive</span></div>{players.map(p=><div className={"manifestRow "+(!p.is_alive?"dead":"")} key={p.id}><span className="miniAvatar" style={{background:p.color}}>🚀</span><b>{p.nickname}</b>{p.user_id===userId&&<small>YOU</small>}{!p.is_alive&&<small>OUT</small>}</div>)}</div>
      </div>}
      {room.status==="finished"&&<div className="card winner"><div className="eyebrow">MISSION COMPLETE</div><h2>{room.winner==="crew"?"CREW WINS!":"IMPOSTORS WIN!"}</h2><p>{room.winner==="crew"?"The impostors have been exposed.":"The impostors took over the ship."}</p><button className="secondary" onClick={leave}>Return to lobby screen</button></div>}
      <button className="leaveButton" onClick={leave}>Leave this room</button>
    </section>}
    {(error||notice)&&<div className={error?"toast error":"toast"}>{error||notice}<button onClick={()=>{setError("");setNotice("");}}>×</button></div>}
    <footer>TA LO PA CHIEF? <span>·</span> TRUST NO ONE, CHIEF.</footer>
  </main>;
}
