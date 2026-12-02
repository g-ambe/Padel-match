import { createClient, type SupabaseClient } from "@supabase/supabase-js";

let client: SupabaseClient | null = null;

function readPublicEnv() {
  const url = process.env.NEXT_PUBLIC_SUPABASE_URL;
  const anonKey = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY;
  return { url, anonKey };
}

export function getSupabaseEnvErrorMessage(): string | null {
  const { url, anonKey } = readPublicEnv();
  if (!url && !anonKey) return "環境変数が未設定です（NEXT_PUBLIC_SUPABASE_URL / NEXT_PUBLIC_SUPABASE_ANON_KEY）";
  if (!url) return "環境変数 NEXT_PUBLIC_SUPABASE_URL が未設定です";
  if (!anonKey) return "環境変数 NEXT_PUBLIC_SUPABASE_ANON_KEY が未設定です";
  return null;
}

export function getSupabaseClient(): SupabaseClient | null {
  if (typeof window === "undefined") return null;
  if (client) return client;

  const { url, anonKey } = readPublicEnv();
  if (!url || !anonKey) return null;

  client = createClient(url, anonKey, {
    auth: { persistSession: true, autoRefreshToken: true }
  });

  return client;
}

// Bind notification reads/writes to the verified token captured for this
// account, even if the shared browser session changes while requests run.
export async function getVerifiedAccountClient(accountId:string):Promise<SupabaseClient|null> {
  const shared=getSupabaseClient();
  if(!shared)return null;
  const {data:sessionData,error:sessionError}=await shared.auth.getSession();
  const token=sessionData.session?.access_token;
  if(sessionError || !token)return null;
  const {data:identity,error:identityError}=await shared.auth.getUser(token);
  if(identityError || identity.user?.id!==accountId)return null;
  const {url,anonKey}=readPublicEnv();
  if(!url||!anonKey)return null;
  return createClient(url,anonKey,{global:{headers:{Authorization:`Bearer ${token}`}},auth:{persistSession:false,autoRefreshToken:false,detectSessionInUrl:false}});
}
