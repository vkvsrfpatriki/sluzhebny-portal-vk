import {createClient} from "npm:@supabase/supabase-js@2.119.2";

const headers = {
  "Access-Control-Allow-Origin":"https://vkvsrfpatriki.github.io",
  "Access-Control-Allow-Headers":"authorization, apikey, content-type, x-client-info",
  "Access-Control-Allow-Methods":"POST, OPTIONS",
  "Cache-Control":"no-store"
};
const url = Deno.env.get("SUPABASE_URL")!;
const options = {auth:{persistSession:false,autoRefreshToken:false,detectSessionInUrl:false}};
const admin = createClient(url,Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,options);
const reject = (status=401) => Response.json({error:"Login unavailable"},{status,headers});

Deno.serve(async req => {
  if(req.method==="OPTIONS") return new Response(null,{headers});
  if(req.method!=="POST" || !req.headers.get("content-type")?.startsWith("application/json")) return reject(400);
  try {
    const {login,password}=await req.json();
    if(typeof login!=="string" || !login.trim() || login.length>40 ||
       typeof password!=="string" || !password || password.length>256) return reject(400);
    // Resolve only approved profiles. Never send the email or admin credentials to the caller.
    const {data:matches,error}=await admin.from("portal_accounts").select("user_id")
      .eq("game_static",login.trim()).not("role","is",null).limit(2);
    if(error) return reject(503);
    if(matches.length!==1) return reject();
    const id=matches[0].user_id;
    const {data:{user}}=await admin.auth.admin.getUserById(id);
    if(!user?.email || !user.email_confirmed_at) return reject();
    const auth=createClient(url,Deno.env.get("SUPABASE_ANON_KEY")!,options);
    const result=await auth.auth.signInWithPassword({email:user.email,password});
    if(result.error?.status===429) return reject(429);
    const session=result.data.session;
    if(!session || session.user.id!==id) return reject();
    return Response.json({access_token:session.access_token,refresh_token:session.refresh_token},{headers});
  } catch {return reject(503)}
});
