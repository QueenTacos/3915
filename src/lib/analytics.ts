import { supabase } from "./supabase";

export async function analyticsRequest<T>(body: Record<string,unknown>): Promise<T> {
  const {data: sessionData,error: sessionError}=await supabase.auth.getSession();
  if (sessionError || !sessionData.session) throw new Error("Sign in again to access analytics.");
  const invoke=(token:string)=>supabase.functions.invoke("state-analytics",{body,headers:{Authorization:"Bearer "+token}});
  let reply=await invoke(sessionData.session.access_token);
  // A stale/replaced session can still appear in local storage. Refresh once;
  // the Edge Function always validates the renewed token and current permissions.
  if(reply.error?.context instanceof Response && reply.error.context.status===401){
    const renewed=await supabase.auth.refreshSession();
    if(renewed.error || !renewed.data.session) throw new Error("Your sign-in session expired. Sign out and sign in again.");
    reply=await invoke(renewed.data.session.access_token);
  }
  if(reply.error){
    let message=reply.error.message;
    if(reply.error.context instanceof Response){
      if(reply.error.context.status===401) throw new Error("Your sign-in session expired. Sign out and sign in again.");
      try{ const response=await reply.error.context.json(); message=response.error ?? response.message ?? message; }catch{/* default */}
    }
    throw new Error(message);
  }
  return reply.data as T;
}
