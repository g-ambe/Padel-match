"use client";
import { useEffect, useMemo, useRef, useState } from "react";
import Link from "next/link";
import { GroupEntryLink, useGroupOriginRestore } from "@/components/group-entry-link";
import { useSessionAccount } from "@/components/use-session-account";
import { Card } from "@/components/ui";
import { ClubOwnerTransfer } from "@/components/club-owner-transfer";
import { ProfileLinkRequests } from "@/components/profile-link-requests";
import { getSupabaseClient, getVerifiedAccountClient } from "@/lib/supabase";
import { listClubInvitations, type ClubInvitation } from "@/lib/club-invitations";

type NotificationFilter = "すべて" | "未読" | "既読";
type AppNotification = { id: string; title: string; body: string | null; is_read: boolean; created_at: string; related_owner_transfer_request_id: string | null; related_profile_link_request_id: string | null; related_club_id: string | null; related_join_request_id: string | null; };

type NotificationProps = { onNavigate?: () => void; onUnreadChange?: (count: number, owner: string | null) => void };
export function NotificationsContent(props: NotificationProps) {
  const account=useSessionAccount();
  useEffect(()=>{props.onUnreadChange?.(0,account.id);},[account.ready,account.id,props.onUnreadChange]);
  if (!account.ready) return <p role="status">ログイン状態を確認しています...</p>;
  if (!account.id) return <p className="text-sm">ログイン後に通知を確認できます。</p>;
  return <NotificationsForAccount key={account.id} accountId={account.id} {...props}/>;
}

function NotificationsForAccount({ accountId, onNavigate, onUnreadChange }: NotificationProps & {accountId:string}) {
  const [rows, setRows] = useState<AppNotification[]>([]);
  const [invitations,setInvitations]=useState<ClubInvitation[]>([]);
  const [inviteError,setInviteError]=useState(false);
  const [filter, setFilter] = useState<NotificationFilter>("すべて");
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState("");
  const [authEpoch,setAuthEpoch]=useState(0);
  const [verified,setVerified]=useState(false);
  const authGeneration=useRef(0);

  useEffect(()=>{
    let current=true;
    const s=getSupabaseClient();
    if (!s) { setLoading(false);setError("通知の取得に失敗しました");return ()=>{current=false;authGeneration.current++;}; }
    let invalidated=false, mounted=true;
    const {data:subscription}=s.auth.onAuthStateChange((_event,session)=>{
      if (!mounted) return;
      if (session?.user.id!==accountId) {
        authGeneration.current++;
        current=false;invalidated=true;
        setRows([]);setInvitations([]);setInviteError(false);setError("");setLoading(true);setVerified(false);onUnreadChange?.(0,null);
      } else if (invalidated) { authGeneration.current++;invalidated=false;setAuthEpoch(n=>n+1); }
    });
    void (async()=>{
      try {
        const scoped=await getVerifiedAccountClient(accountId);
        if (!current) return;
        if (!scoped) { setLoading(false);return; }
        setVerified(true);
        void listClubInvitations(scoped).then(items=>{if(current)setInvitations(items);}).catch(()=>{if(current)setInviteError(true);});
        const {data,error:e}=await scoped.from("notifications").select("id,title,body,is_read,created_at,related_profile_link_request_id,related_club_id,related_join_request_id,related_owner_transfer_request_id").eq("target_auth_user_id",accountId).order("created_at", {ascending:false});
        if(!current)return;
        if(e)setError("通知の取得に失敗しました");
        setRows((data??[]) as AppNotification[]);setLoading(false);
      } catch {if(current){setLoading(false);setError("通知の取得に失敗しました");}}
    })();
    return ()=>{current=false;mounted=false;authGeneration.current++;subscription.subscription.unsubscribe();};
  },[accountId,authEpoch,onUnreadChange]);
  useGroupOriginRestore(accountId,!loading);

  const unreadCount = useMemo(() => rows.filter((r) => !r.is_read).length, [rows]);
  useEffect(()=>{onUnreadChange?.(unreadCount,accountId);},[unreadCount,onUnreadChange,accountId]);
  const visible = useMemo(() => rows.filter((r) => filter === "すべて" ? true : filter === "未読" ? !r.is_read : r.is_read), [rows, filter]);

  const markOneRead = async (id: string) => {
    const generation=authGeneration.current;
    try {
      const s = await getVerifiedAccountClient(accountId);
      if (!s || generation!==authGeneration.current) return;
      const { error: e } = await s.from("notifications").update({ is_read: true }).eq("target_auth_user_id",accountId).eq("id", id).eq("is_read", false);
      if (generation!==authGeneration.current) return;
      if (e) return setError((prev) => generation===authGeneration.current ? "既読更新に失敗しました" : prev);
      setRows((prev) => generation===authGeneration.current ? prev.map((r) => r.id === id ? { ...r, is_read: true } : r) : prev);
    } catch { setError((prev) => generation===authGeneration.current ? "既読更新に失敗しました" : prev); }
  };

  const markAllRead = async () => {
    const generation=authGeneration.current;
    try {
      const s = await getVerifiedAccountClient(accountId);
      if (!s || generation!==authGeneration.current) return;
      const { error: e } = await s.from("notifications").update({ is_read: true }).eq("target_auth_user_id",accountId).eq("is_read", false);
      if (generation!==authGeneration.current) return;
      if (e) return setError((prev) => generation===authGeneration.current ? "既読更新に失敗しました" : prev);
      setRows((prev) => generation===authGeneration.current ? prev.map((r) => ({ ...r, is_read: true })) : prev);
    } catch { setError((prev) => generation===authGeneration.current ? "既読更新に失敗しました" : prev); }
  };

  return <div className="space-y-4" onClick={e=>{if((e.target as HTMLElement).closest("a[href]"))onNavigate?.();}}><Card title="連携申請">{verified?<ProfileLinkRequests />:<p role="status" className="text-xs">確認中...</p>}<Link href="/profile/invitations" className="mt-3 block min-h-11 py-2 text-sm underline">グループ招待を確認する</Link></Card><Card title="グループ招待">{inviteError?<p className="text-sm text-zinc-400">招待を確認できません。時間をおいて再度お試しください。</p>:invitations.length===0?<p className="text-sm text-zinc-400">参加確認待ちの招待はありません。</p>:<div className="space-y-2">{invitations.map(i=><Link key={i.invite_id} href={`/profile/invitations?invite=${encodeURIComponent(i.invite_id)}`} className="block min-h-11 rounded-xl bg-zinc-800 p-3 text-sm">{i.club_name}：参加確認待ち</Link>)}</div>}</Card><Card title="オーナー引継ぎ">{verified?<ClubOwnerTransfer linksOnly />:<p role="status" className="text-xs">確認中...</p>}</Card><Card title="通知"><div className="space-y-3">{error && <p className="text-sm text-red-400">{error}</p>}{loading && <p className="text-xs text-zinc-400">読み込み中...</p>}<div className="flex gap-2 text-xs">{(["すべて", "未読", "既読"] as NotificationFilter[]).map((f) => <button key={f} className={`rounded-lg px-3 py-2 ${filter === f ? "bg-accent text-black" : "bg-zinc-800"}`} onClick={() => setFilter(f)}>{f}</button>)}</div><div className="flex items-center justify-between"><p className="text-xs text-zinc-300">未読 {unreadCount} 件</p><button disabled={unreadCount === 0} className="rounded-lg border border-zinc-600 px-3 py-2 text-xs disabled:text-zinc-500" onClick={() => void markAllRead()}>すべて既読にする</button></div><div className="space-y-2">{visible.length === 0 ? <p className="text-sm text-zinc-400">通知はありません</p> : visible.map((n) => <div key={n.id} className="rounded-xl bg-zinc-800 p-3"><div className="flex items-center justify-between gap-2"><p className="font-semibold">{n.title}</p><span className={`rounded-full px-2 py-0.5 text-[11px] ${n.is_read ? "bg-zinc-700 text-zinc-300" : "bg-emerald-700/40 text-emerald-300"}`}>{n.is_read ? "既読" : "未読"}</span></div>{n.body && <p className="mt-1 text-sm text-zinc-300">{n.body}</p>}<p className="mt-1 text-xs text-zinc-400">{new Date(n.created_at).toLocaleString("ja-JP")}</p>{n.related_owner_transfer_request_id && <Link className="mt-2 block min-h-11 py-2 text-sm underline" href={`/groups/owner-transfers/${n.related_owner_transfer_request_id}`}>オーナー引継ぎを確認する</Link>}{n.related_profile_link_request_id && <Link className="mt-2 block text-sm underline" href={`/profile/links/${n.related_profile_link_request_id}`}>連携申請を確認する</Link>}{n.related_join_request_id && n.related_club_id && <GroupEntryLink origin="notifications" groupId={n.related_club_id} className="mt-2 block text-sm underline">加入申請を確認する</GroupEntryLink>}{!n.is_read && <button className="mt-2 rounded-lg border border-zinc-600 px-3 py-1 text-xs" onClick={() => void markOneRead(n.id)}>既読にする</button>}</div>)}</div></div></Card></div>;
}
