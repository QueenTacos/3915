import { supabase } from "./supabase";

export async function analyticsRequest<T>(body: Record<string,unknown>): Promise<T> {
  const {data: sessionData,error: sessionError}=await supabase.auth.getSession();
  if (sessionError || !sessionData.session) throw new Error("Sign in again to access analytics.");
  const {data,error}=await supabase.functions.invoke("state-analytics",{
    body,headers:{Authorization:"Bearer "+sessionData.session.access_token}
  });
  if(error){
    let message=error.message;
    if(error.context instanceof Response){
      try{ const response=await error.context.json(); message=response.error ?? response.message ?? message; }catch{/* default */}
    }
    throw new Error(message);
  }
  return data as T;
}
