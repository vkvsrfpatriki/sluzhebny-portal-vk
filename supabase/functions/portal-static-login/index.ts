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
    const {login,password,action,name,code}=await req.json();
    if(typeof login!=="string" || !login.trim() || login.length>40 ||
       typeof password!=="string" || !password || password.length>256) return reject(400);
    if(action==="reset"){
      if(typeof code!=="string" || !/^[a-f0-9]{24}$/.test(code) ||
         Array.from(password).length<6 || new TextEncoder().encode(password).length>72) return reject(400);
      const ticket=await admin.rpc("vk_redeem_reset",{s:login,token:code});
      if(ticket.error) return reject(503);
      if(!ticket.data) return reject(401);
      const update=await admin.auth.admin.updateUserById(ticket.data,{password});
      if(update.error) return reject(422);
      return Response.json({changed:true},{headers});
    }
    if(action==="register"){
      if(typeof name!=="string" || name.length>100 || !/^\S+\s+\S+$/u.test(name.trim()) ||
         !/^[\p{L}\p{N} -]+$/u.test(login) || !login.replace(/[ -]/g,"") ||
         Array.from(password).length<6 || new TextEncoder().encode(password).length>72) return reject(400);
      const ip=req.headers.get("cf-connecting-ip") || req.headers.get("x-forwarded-for")?.split(",")[0] || "unknown";
      const bucket=Array.from(new Uint8Array(await crypto.subtle.digest("SHA-256",new TextEncoder().encode(ip)))).join("-");
      const allowed=await admin.rpc("vk_signup_allowed",{bucket_id:bucket,s:login});
      if(allowed.error) return reject(503);
      if(!allowed.data) return reject(409);
      // A private random Auth identifier, never used for mail or shown as a login.
      const result=await admin.auth.admin.createUser({
        email:crypto.randomUUID()+"@accounts.invalid",email_confirm:true,password,
        app_metadata:{vk_static:login.trim(),vk_name:name.trim()}
      });
      if(result.error) return reject(result.error.status===422?400:503);
      return Response.json({pending:true,player:name.trim(),login:login.trim()},{headers});
    }
    const approved=await admin.rpc("vk_login_id",{s:login});
    if(approved.error) return reject(503);
    let id=approved.data;
    if(!id){
      const applicant=await admin.from("portal_accounts").select("user_id")
        .eq("game_static",login.trim()).is("role",null).maybeSingle();
      if(applicant.error) return reject(503);
      if(!applicant.data) return reject();
      id=applicant.data.user_id;
    }
    const {data:{user}}=await admin.auth.admin.getUserById(id);
    if(!user?.email || !user.email_confirmed_at) return reject();
    const auth=createClient(url,Deno.env.get("SUPABASE_ANON_KEY")!,options);
    const result=await auth.auth.signInWithPassword({email:user.email,password});
    if(result.error?.status===429) return reject(429);
    const session=result.data.session;
    if(!session || session.user.id!==id) return reject();
    // Pending applicants receive only their own registration data, never a portal token.
    if(!approved.data){
      const meta=session.user.app_metadata;
      await auth.auth.signOut({scope:"local"});
      if(!meta?.vk_name || meta.vk_static!==login.trim()) return reject();
      return Response.json({pending:true,player:meta.vk_name,login:meta.vk_static},{headers});
    }
    return Response.json({access_token:session.access_token,refresh_token:session.refresh_token},{headers});
  } catch {return reject(503)}
});
