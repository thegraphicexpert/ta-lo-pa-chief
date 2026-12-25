"use client";

import { useCallback, useEffect, useState } from "react";
import { supabase } from "../lib/supabase";

type Phase = "night" | "morning" | "discussion" | "interrogation" | "defence" | "voting" | "finished";
type Room = {
  id: string; code: string; host_id: string; status: "lobby" | "playing" | "finished";
  phase: Phase; max_players: number; round: number; meeting_reason: string | null;
  winner: "innocents" | "killers" | null; last_victim_id: string | null;
};
type Player = {
  id: string; user_id: string; nickname: string; color: string;
  is_alive: boolean; is_host: boolean; revealed_role: string | null;
};
type Killer = { user_id: string; nickname: string };
type Message = { id: number; user_id: string; nickname: string; message: string; created_at: string };
type Result = { user_id: string; nickname: string; role: string };
const avatars = ["👩🏽‍💼", "👨🏾‍💼", "🧑🏽‍💻", "👩🏾‍💻", "👨🏽‍💼", "👩🏻‍💼", "🧑🏾‍💼", "👨🏿‍💻"];

export default function Home() {
  const [userId, setUserId] = useState("");
  const [nickname, setNickname] = useState("");
  const [codeInput, setCodeInput] = useState("");
  const [room, setRoom] = useState<Room | null>(null);
  const [players, setPlayers] = useState<Player[]>([]);
  const [role, setRole] = useState("unknown");
  const [killers, setKillers] = useState<Killer[]>([]);
  const [scan, setScan] = useState("");
  const [messages, setMessages] = useState<Message[]>([]);
  const [messageInput, setMessageInput] = useState("");
  const [notice, setNotice] = useState("");
  const [error, setError] = useState("");
  const [busy, setBusy] = useState(false);
  const [target, setTarget] = useState("");
  const [votes, setVotes] = useState(0);
  const [results, setResults] = useState<Result[]>([]);
  const [showRules, setShowRules] = useState(false);

  const me = players.find(p => p.user_id === userId);
  const alive = players.filter(p => p.is_alive);
  const host = !!me?.is_host;
  const isConfigured = !!supabase;
  const victim = room?.last_victim_id ? players.find(p => p.user_id === room.last_victim_id) : null;
  const roleName = role === "killer" ? "KILLER" : role === "detective" ? "DETECTIVE" : role === "innocent" ? "INNOCENT" : "WAITING";

  const refresh = useCallback(async (roomCode?: string) => {
    if (!supabase) return;
    const code = roomCode || room?.code;
    if (!code) return;
    const { data: r } = await supabase.from("rooms").select("*").eq("code", code).maybeSingle();
    if (!r) return;
    setRoom(r as Room);
    const { data: p } = await supabase.from("players")
      .select("id,user_id,nickname,color,is_alive,is_host,revealed_role")
      .eq("room_id", r.id).order("created_at");
    setPlayers((p || []) as Player[]);
    const { data: myRole } = await supabase.rpc("my_role", { p_room_id: r.id });
    setRole((myRole as string) || "unknown");
    const { data: myScan } = await supabase.rpc("my_investigation", { p_room_id: r.id });
    setScan((myScan as string) || "");
    const { data: myTeam } = await supabase.rpc("my_killers", { p_room_id: r.id });
    setKillers(Array.isArray(myTeam) ? myTeam as Killer[] : []);
    const { data: voteCount } = await supabase.rpc("meeting_vote_count", { p_room_id: r.id });
    setVotes(Number(voteCount) || 0);
    const { data: chat } = await supabase.rpc("get_room_messages", { p_room_id: r.id });
    setMessages(Array.isArray(chat) ? chat as Message[] : []);
    if (r.status === "finished") {
      const { data: finalRoles } = await supabase.rpc("room_results", { p_room_id: r.id });
      setResults(Array.isArray(finalRoles) ? finalRoles as Result[] : []);
    } else setResults([]);
  }, [room?.code]);

  useEffect(() => {
    if (!supabase) return;
    let active = true;
    (async () => {
      const { data: { session } } = await supabase.auth.getSession();
      if (session?.user && active) { setUserId(session.user.id); return; }
      const { data, error: authError } = await supabase.auth.signInAnonymously();
      if (authError) { setError("Anonymous sign-in is not enabled in Supabase. Check your project settings."); return; }
      if (data.user && active) setUserId(data.user.id);
    })();
    return () => { active = false; };
  }, []);

  useEffect(() => {
    if (!supabase || !room?.id) return;
    refresh(room.code);
    const channel = supabase.channel("office-room-" + room.id)
      .on("postgres_changes", { event: "*", schema: "public", table: "rooms", filter: `id=eq.${room.id}` }, () => refresh(room.code))
      .on("postgres_changes", { event: "*", schema: "public", table: "players", filter: `room_id=eq.${room.id}` }, () => refresh(room.code))
      .subscribe();
    const poll = setInterval(() => refresh(room.code), 3500);
    return () => { supabase?.removeChannel(channel); clearInterval(poll); };
  }, [room?.id, room?.code, refresh]);

  const action = async (fn: string, args: Record<string, unknown>, refreshCode?: string) => {
    if (!supabase) return null;
    setBusy(true); setError(""); setNotice("");
    const { data, error: rpcError } = await supabase.rpc(fn, args);
    setBusy(false);
    if (rpcError) { setError(rpcError.message); return null; }
    if (typeof data === "string" && data.startsWith("ERROR:")) { setError(data.replace("ERROR:", "").trim()); return null; }
    if (typeof data === "string") setNotice(data);
    await refresh(refreshCode);
    return data;
  };

  const createRoom = async () => {
    if (!nickname.trim()) { setError("Choose a nickname first."); return; }
    const data = await action("create_room", { p_nickname: nickname.trim(), p_max_players: 20 });
    if (data && typeof data === "object" && "code" in data) {
      const code = (data as { code: string }).code; setCodeInput(code); await refresh(code);
    }
  };
  const joinRoom = async () => {
    if (!nickname.trim() || !codeInput.trim()) { setError("Enter your nickname and room code."); return; }
    const code = codeInput.trim().toUpperCase();
    const data = await action("join_room", { p_code: code, p_nickname: nickname.trim() }, code);
    if (data) await refresh(code);
  };
  const start = () => room && action("start_game", { p_room_id: room.id });
  const chooseVictim = () => room && target && action("killer_select_target", { p_room_id: room.id, p_target_user: target });
  const investigate = async () => {
    if (!room || !target) return;
    await action("investigate_player", { p_room_id: room.id, p_target_user: target }); setTarget("");
  };
  const advance = () => room && action("advance_game_phase", { p_room_id: room.id });
  const castVote = async () => {
    if (!room) return;
    await action("cast_vote", { p_room_id: room.id, p_target_user: target === "abstain" ? null : target || null });
    setTarget("");
  };
  const resolveVote = () => room && action("resolve_vote", { p_room_id: room.id });
  const sendMessage = async () => {
    if (!room || !messageInput.trim()) return;
    const sent = await action("send_room_message", { p_room_id: room.id, p_message: messageInput.trim() });
    if (sent) { setMessageInput(""); await refresh(room.code); }
  };
  const leave = async () => {
    if (!supabase || !room) return;
    await action("leave_room", { p_room_id: room.id });
    setRoom(null); setPlayers([]); setRole("unknown"); setKillers([]); setMessages([]); setCodeInput("");
  };
  const share = async () => {
    try { await navigator.clipboard.writeText(`${location.origin} — Room code: ${room?.code}`); setNotice("Room code copied. Send it to your friends."); }
    catch { setNotice(`Room code: ${room?.code}`); }
  };

  if (!isConfigured) return <main className="shell"><div className="card setup"><div className="mark">✦</div><p className="eyebrow">ALMOST READY</p><h1>Connect your Supabase project</h1><p>Add your existing Supabase URL and publishable key to <code>.env.local</code>, then restart the website.</p></div></main>;
  if (!userId) return <main className="shell"><div className="card setup"><div className="mark">✦</div><h1>TA LO PA CHIEF?</h1><p>Preparing your private office session…</p>{error && <p className="error">{error}</p>}</div></main>;

  return <main className="shell">
    <header className="topbar"><div className="brand"><div className="brandMark">✦</div><div><b>TA LO PA CHIEF?</b><small>THE OFFICE MURDER MYSTERY</small></div></div><span className="online"><i /> LIVE OFFICE</span></header>
    {!room ? <section className="landing">
      <div className="hero card"><div className="eyebrow">AN OFFICE FULL OF SECRETS</div><h1>Trust no<br /><em>colleague.</em></h1><p>A murder has happened in the office. The Killers are hiding in plain sight. Find the truth before the next person disappears.</p><div className="officeArt"><span>👩🏽‍💼</span><span>🧑🏾‍💻</span><span>👨🏿‍💼</span><span>👩🏾‍💻</span><span>🕵🏽</span></div><div className="tagRow"><span>10–20 PLAYERS</span><span>2–3 KILLERS</span><span>1 DETECTIVE</span></div><button className="textButton" onClick={() => setShowRules(!showRules)}>{showRules ? "Hide rules" : "How to play ↗"}</button>{showRules && <div className="rulesText"><p><b>Innocents:</b> discuss clues and identify the Killers.</p><p><b>Killers:</b> secretly agree on one victim each night.</p><p><b>Detective:</b> investigate one living suspect and receive a private clue.</p><p><b>Everyone:</b> discuss, defend yourself and vote. Eliminated players may still chat.</p></div>}</div>
      <div className="card access"><p className="eyebrow">PLAYER ACCESS</p><h2>Enter the office</h2><label>YOUR PLAYER NAME</label><input value={nickname} maxLength={18} onChange={e => setNickname(e.target.value)} placeholder="e.g. Oga No Evidence" />
        <button className="primary" disabled={busy} onClick={createRoom}>＋ Create a private room</button><div className="separator"><span /> OR JOIN YOUR FRIENDS <span /></div><label>ROOM CODE</label><input value={codeInput} maxLength={6} onChange={e => setCodeInput(e.target.value.toUpperCase().replace(/[^A-Z0-9]/g, ""))} placeholder="6-CHARACTER CODE" />
        <button className="secondary" disabled={busy} onClick={joinRoom}>Join room →</button><small className="muted">No password required. Each phone gets its own player identity.</small></div>
    </section> : <section className="game">
      <div className="roomHeader card"><div><p className="eyebrow">PRIVATE OFFICE</p><h2>{room.code}</h2><small>Share this code with your colleagues</small></div><button className="copyButton" onClick={share}>Copy invite ↗</button><div className="playerCount"><b>{players.length}/20</b><small>STAFF</small></div></div>
      <div className="status"><span className="pulse" /> {room.status.toUpperCase()} <b>·</b> {room.phase.toUpperCase()} <b>·</b> NIGHT {room.round}</div>
      {room.status === "lobby" ? <div className="lobby">
        <div className="card roster"><div className="sectionHead"><h2>Waiting for the staff</h2><span>{players.length} joined</span></div><div className="rosterGrid">{players.map((p, i) => <div className="rosterPlayer" key={p.id}><div className="avatar" style={{ background: p.color }}>{avatars[i % avatars.length]}</div><b>{p.nickname}</b>{p.is_host && <small>HOST</small>}</div>)}</div>
          {host ? <button className="primary full" disabled={busy || players.length < 10} onClick={start}>Start the mystery · {players.length}/10 minimum</button> : <div className="waiting">Waiting for the host to open the case…</div>}
          {players.length < 10 && <p className="muted center">Invite {10 - players.length} more player(s) to start. Maximum 20.</p>}
        </div>
        <div className="card briefing"><h3>Case briefing</h3><p>🧑🏽‍💼 <b>Innocents</b> — find the people responsible.</p><p>🔪 <b>Killers</b> — secretly agree on a victim.</p><p>🕵🏽 <b>Detective</b> — investigate and keep clues private.</p><p>🗳️ <b>Staff meeting</b> — question, defend and vote.</p><div className="tip">Roles are assigned randomly and remain private. The host does not choose the Detective.</div></div>
      </div> : <>
        <div className="gameGrid">
          <div className="card rolePanel"><p className="eyebrow">YOUR SECRET ROLE</p><div className={`roleEmoji ${role}`}>{role === "killer" ? "🔪" : role === "detective" ? "🕵🏽" : role === "innocent" ? "🧑🏽‍💼" : "❔"}</div><h2>{roleName}</h2><p>{role === "killer" ? "Stay calm, chief. Agree with your team at night and keep your cover during the day." : role === "detective" ? "Investigate one living suspect each night. Your findings are private." : role === "innocent" ? "Pay attention to every story. Find the Killers before they take control." : "Your role will appear here."}</p>
            {role === "killer" && <div className="privateNote">🔒 Your team: {killers.map(k => k.nickname).join(", ") || "Loading team…"}</div>}
            {role === "detective" && <div className="privateNote">🔒 {scan || "Your private clue will appear here after an investigation."}</div>}
            {!me?.is_alive && <div className="deadNote">You are out of the game. You can still join the public discussion, but cannot vote or investigate.</div>}
          </div>
          <div className="card missionPanel"><div className="sectionHead"><h2>{phaseTitle(room.phase)}</h2><span>NIGHT {room.round}</span></div>
            {room.phase === "night" && <>
              <div className="phaseBanner nightBanner"><b>THE OFFICE IS ASLEEP</b><p>Keep your screen private. The Killers are making their choice.</p></div>
              {role === "killer" && me?.is_alive && <div className="roleAction"><label>SECRETLY SELECT A VICTIM</label><select value={target} onChange={e => setTarget(e.target.value)}><option value="">Choose a living colleague</option>{alive.filter(p => p.user_id !== userId && !killers.some(k => k.user_id === p.user_id)).map(p => <option key={p.user_id} value={p.user_id}>{p.nickname}</option>)}</select><button className="danger full" disabled={!target || busy} onClick={chooseVictim}>Confirm secret choice</button><small className="muted">All living Killers must select the same person for the murder to happen.</small></div>}
              {role === "detective" && me?.is_alive && <div className="roleAction"><label>PRIVATE INVESTIGATION</label><select value={target} onChange={e => setTarget(e.target.value)}><option value="">Choose one living suspect</option>{alive.filter(p => p.user_id !== userId).map(p => <option key={p.user_id} value={p.user_id}>{p.nickname}</option>)}</select><button className="secondary full" disabled={!target || busy || !!scan} onClick={investigate}>Investigate suspect</button>{scan && <div className="scanResult">{scan}</div>}</div>}
              {role === "innocent" && <p className="meetingIntro">Night has fallen. Keep your phone private and wait for the morning briefing.</p>}
              {host && <button className="secondary full" disabled={busy} onClick={advance}>End night and begin morning briefing</button>}
            </>}
            {room.phase === "morning" && <>
              <div className="phaseBanner morningBanner"><b>THE MORNING BRIEFING</b>{victim ? <p>🚨 <strong>{victim.nickname}</strong> has been found murdered. Their role remains a secret.</p> : <p>{room.meeting_reason || "No murder was confirmed last night."}</p>}</div>
              {host && <button className="primary full" disabled={busy} onClick={advance}>Open staff discussion</button>}
            </>}
            {["discussion", "interrogation", "defence"].includes(room.phase) && <>
              <div className="phaseBanner"><b>{phaseTitle(room.phase).toUpperCase()}</b><p>{phaseDescription(room.phase)}</p></div>
              <p className="meetingIntro">Living and eliminated players can contribute to the public discussion. Only living players may vote later.</p>
              {host && <button className="primary full" disabled={busy} onClick={advance}>{room.phase === "discussion" ? "Begin interrogation" : room.phase === "interrogation" ? "Begin final defence" : "Open voting"}</button>}
            </>}
            {room.phase === "voting" && <>
              <p className="meetingIntro">Choose the colleague you believe is a Killer, or abstain. Your vote is private.</p>
              <div className="voteGrid">{alive.filter(p => p.user_id !== userId).map(p => <button className={`voteOption ${target === p.user_id ? "selected" : ""}`} key={p.user_id} onClick={() => setTarget(p.user_id)}><span className="miniAvatar" style={{ background: p.color }}>👤</span>{p.nickname}</button>)}<button className={`voteOption ${target === "abstain" ? "selected" : ""}`} onClick={() => setTarget("abstain")}>⏭ Abstain</button></div>
              {me?.is_alive && <button className="primary full" disabled={busy || !target} onClick={castVote}>Submit private vote</button>}
              <p className="muted center">{votes} vote(s) submitted</p>
              {host && <button className="secondary full" disabled={busy} onClick={resolveVote}>Close voting and reveal result</button>}
            </>}
            {room.phase === "finished" && <div className="phaseBanner"><b>CASE CLOSED</b><p>{room.winner === "innocents" ? "The Innocents have exposed every Killer." : "The Killers have taken control of the office."}</p></div>}
          </div>
          <div className="card manifest"><div className="sectionHead"><h2>Staff directory</h2><span>{alive.length} active</span></div>{players.map((p, i) => <div className={`manifestRow ${!p.is_alive ? "dead" : ""}`} key={p.id}><span className="miniAvatar" style={{ background: p.color }}>{avatars[i % avatars.length]}</span><b>{p.nickname}</b>{p.user_id === userId && <small>YOU</small>}{!p.is_alive && <small>{p.revealed_role ? p.revealed_role.toUpperCase() : "DECEASED"}</small>}</div>)}</div>
        </div>
        <div className="card chatPanel"><div className="sectionHead"><h2>Office discussion</h2><span>Everyone can speak · including eliminated players</span></div><div className="chatMessages">{messages.map(m => <div className={`chatMessage ${m.user_id === userId ? "mine" : ""}`} key={m.id}><b>{m.nickname}</b><p>{m.message}</p></div>)}{messages.length === 0 && <p className="muted">No messages yet. Start the discussion, chief.</p>}</div><div className="chatComposer"><input value={messageInput} maxLength={500} onChange={e => setMessageInput(e.target.value)} onKeyDown={e => { if (e.key === "Enter") sendMessage(); }} placeholder="Your explanation, accusation or defence…" /><button className="secondary" disabled={busy || !messageInput.trim()} onClick={sendMessage}>Send</button></div></div>
        {room.status === "finished" && <div className="card winner"><div className="eyebrow">CASE CLOSED</div><h2>{room.winner === "innocents" ? "INNOCENTS WIN!" : "KILLERS WIN!"}</h2><p>The full list of secret roles is now revealed.</p><div className="finalRoles">{results.map(r => <div key={r.user_id}><b>{r.nickname}</b><span>{r.role.toUpperCase()}</span></div>)}</div><button className="secondary" onClick={leave}>Leave game</button></div>}
      </>}
      <button className="leaveButton" onClick={leave}>Leave this room</button>
    </section>}
    {(error || notice) && <div className={error ? "toast error" : "toast"}>{error || notice}<button onClick={() => { setError(""); setNotice(""); }}>×</button></div>}
    <footer>TA LO PA CHIEF? <span>·</span> YOUR COLLEAGUE MAY BE THE KILLER.</footer>
  </main>;
}

function phaseTitle(phase: Phase) {
  const titles: Record<Phase, string> = { night: "Secret night phase", morning: "Morning briefing", discussion: "Open discussion", interrogation: "Interrogation", defence: "Final defence", voting: "Staff vote", finished: "Case closed" };
  return titles[phase];
}
function phaseDescription(phase: Phase) {
  if (phase === "discussion") return "Share what you noticed. Compare timelines and question suspicious behaviour.";
  if (phase === "interrogation") return "Ask direct questions. Inconsistencies matter more than confident speeches.";
  return "Each accused player gets a chance to respond before the office votes.";
}
