import { createContext, useCallback, useContext, useEffect, useState, type ReactNode } from "react";
import type { Session } from "@supabase/supabase-js";
import { supabase, rpc } from "./supabase";

export type Profile = {
  user_id: string; gamer_id: string; ingame_name: string; current_state: number | null;
  alliance_id: string | null; requested_alliance_id: string | null; alliance_text: string | null;
  account_class: "state_member" | "transfer_leader";
  account_status: "pending" | "active" | "suspended" | "rejected" | "deactivated";
  must_change_password: boolean; version: number;
  game_rank: "R5" | "R4" | "R3" | "R2" | "R1" | null; farm_account: boolean;
};
export type AllianceRole = "leader" | "officer" | null;

type Auth = {
  session: Session | null; profile: Profile | null; loading: boolean;
  isOwner: boolean; isAdmin: boolean; isMember: boolean; isLeader: boolean; allianceRole: AllianceRole;
  hasAnalytics: boolean; analyticsLoading: boolean; loginDomain: string | null; refresh: () => Promise<void>;
};

const Ctx = createContext<Auth>(null as unknown as Auth);
export const useAuth = () => useContext(Ctx);

export type PublicConfig = { registration_open: boolean; login_domain: string | null; alliances: { id: string; tag: string; name: string }[] };
export const getPublicConfig = () => rpc<PublicConfig>("core_public_config");

/** Gamer ID -> the private login address (never shown, never emailed). */
export const loginEmail = (gamerId: string, domain: string) => `${gamerId.trim()}@${domain}`;

export function AuthProvider({ children }: { children: ReactNode }) {
  const [session, setSession] = useState<Session | null>(null);
  const [profile, setProfile] = useState<Profile | null>(null);
  const [flags, setFlags] = useState({ isOwner: false, isAdmin: false, isLeader: false });
  const [allianceRole, setAllianceRole] = useState<AllianceRole>(null);
  const [loginDomain, setLoginDomain] = useState<string | null>(null);
  const [loading, setLoading] = useState(true);
  const [analytics, setAnalytics] = useState<{ uid: string; allowed: boolean } | null>(null);

  const load = useCallback(async (s: Session | null) => {
    if (!s) { setProfile(null); setFlags({ isOwner: false, isAdmin: false, isLeader: false }); setAllianceRole(null); return; }
    const uid = s.user.id;
    const { data: p } = await supabase.from("core_profiles").select("*").eq("user_id", uid).maybeSingle();
    setProfile((p as Profile) ?? null);
    const { data: adm } = await supabase.from("core_admins").select("status").eq("user_id", uid).maybeSingle();
    // The Owner is not in core_admins; the Owner-only search succeeds only for the Owner.
    let isOwner = false;
    if (p) { const { error } = await supabase.rpc("core_list_admins"); isOwner = !error; }
    const { count } = await supabase.from("transfer_group_leaders").select("group_id", { count: "exact", head: true })
      .eq("user_id", uid).in("status", ["pending", "active"]);
    const active = (p as Profile | null)?.account_status === "active";
    setFlags({ isOwner, isAdmin: isOwner || (active && adm?.status === "active"),
      isLeader: active && ((count ?? 0) > 0 || (p as Profile).account_class === "transfer_leader") });
    if (isOwner || adm?.status === "active") supabase.rpc("core_touch_activity").then(() => undefined);
    // Alliance privilege (separate from the self-reported rank); valid only in the player's current alliance.
    const { data: role } = await supabase.from("core_alliance_roles").select("role,alliance_id").eq("user_id", uid).maybeSingle();
    setAllianceRole(active && role && role.alliance_id === (p as Profile | null)?.alliance_id ? (role.role as AllianceRole) : null);
  }, []);

  useEffect(() => {
    getPublicConfig().then((c) => setLoginDomain(c.login_domain)).catch(() => undefined);
    supabase.auth.getSession().then(async ({ data }) => { setSession(data.session); await load(data.session); setLoading(false); });
    const { data: sub } = supabase.auth.onAuthStateChange((_e, s) => {
      setSession(s); supabase.realtime.setAuth(s?.access_token ?? null); load(s);
    });
    return () => sub.subscription.unsubscribe();
  }, [load]);

  // Separate, Owner-managed permission. Poll so an open page closes after a revocation.
  useEffect(() => {
    const uid = session?.user.id;
    if (!uid) { setAnalytics(null); return; }
    let active = true;
    const check = async () => {
      const { data, error } = await supabase.from("state_analytics_access").select("user_id").eq("user_id", uid).maybeSingle();
      if (active) setAnalytics({ uid, allowed: !error && !!data });
    };
    void check();
    const timer = setInterval(check, 30000);
    return () => { active = false; clearInterval(timer); };
  }, [session?.user.id]);
  const hasAnalytics = flags.isOwner || (!!session && analytics?.uid === session.user.id && analytics.allowed === true);
  const analyticsLoading = !!session && !flags.isOwner && analytics?.uid !== session.user.id;

  const isMember = profile?.account_class === "state_member" && profile.account_status === "active";
  return (
    <Ctx.Provider value={{ session, profile, loading, ...flags, allianceRole, isMember, hasAnalytics, analyticsLoading, loginDomain, refresh: () => load(session) }}>
      {children}
    </Ctx.Provider>
  );
}
