const enc=new TextEncoder(),dec=new TextDecoder();
export const json=(v,status=200)=>Response.json(v,{status,headers:{'Cache-Control':'no-store'}});
const random=()=>Array.from(crypto.getRandomValues(new Uint8Array(32)),b=>b.toString(16).padStart(2,'0')).join('');
const secret=env=>env.JWT_SECRET || env.AURALIS_SYNC_KEY;
const b64=v=>btoa(String.fromCharCode(...new Uint8Array(v))).replace(/=/g,'').replace(/\+/g,'-').replace(/\//g,'_');
const un64=v=>Uint8Array.from(atob(v.replace(/-/g,'+').replace(/_/g,'/')),c=>c.charCodeAt(0));
export async function equal(a,b) {const h=s=>crypto.subtle.digest('SHA-256',enc.encode(String(s))),[x,y]=await Promise.all([h(a),h(b)]);const a1=new Uint8Array(x),b1=new Uint8Array(y);let diff=0;for(let i=0;i<a1.length;i++)diff|=a1[i]^b1[i];return diff===0;}
async function digest(v,env) {return b64(await crypto.subtle.digest('SHA-256',enc.encode(`${secret(env)}|${v}`)));}
async function passwordHash(v,salt,env) {
 const key=await crypto.subtle.importKey('raw',enc.encode(`${v}\0${secret(env)}`),'PBKDF2',false,['deriveBits']);
 return b64(await crypto.subtle.deriveBits({name:'PBKDF2',hash:'SHA-256',salt:enc.encode(salt),iterations:100000},key,256));
}
const username=v=>{if(typeof v!=='string'||!/^[a-z0-9][a-z0-9_.-]{2,31}$/.test(v.trim().toLowerCase()))throw Error('Use a username of 3–32 letters, numbers, dots, dashes or underscores');return v.trim().toLowerCase();};
const password=v=>{if(typeof v!=='string'||v.length<10||v.length>128)throw Error('Use a password of 10–128 characters');return v;};
async function signingKey(env) {return crypto.subtle.importKey('raw',enc.encode(secret(env)),{name:'HMAC',hash:'SHA-256'},false,['sign','verify']);}
async function tokenFor(claims,env) {const data=`${b64(enc.encode('{"alg":"HS256","typ":"JWT"}'))}.${b64(enc.encode(JSON.stringify(claims)))}`;return `${data}.${b64(await crypto.subtle.sign('HMAC',await signingKey(env),enc.encode(data)))}`;}
async function claimsFor(token,env,audience='auralis-sync') {
 if(typeof token!=='string'||token.length>2000)throw Error('Sign in again');
 const p=token.split('.');if(p.length!==3)throw Error('Sign in again');
 const h=JSON.parse(dec.decode(un64(p[0])));
 if(h.alg!=='HS256'||h.typ!=='JWT'||!await crypto.subtle.verify('HMAC',await signingKey(env),un64(p[2]),enc.encode(`${p[0]}.${p[1]}`)))throw Error('Sign in again');
 const c=JSON.parse(dec.decode(un64(p[1])));if(c.aud!==audience||!Number.isSafeInteger(c.exp)||c.exp<=Date.now()/1000||!/^[a-f0-9]{32}$/.test(c.sub)||!/^[a-f0-9]{64}$/.test(c.jti))throw Error('Sign in again');return c;
}
async function crypt(value,env,decrypt=false,context='auralis-deployment-v1') {
 const key=await crypto.subtle.importKey('raw',await crypto.subtle.digest('SHA-256',enc.encode(`${secret(env)}|auralis-owner-recovery`)),'AES-GCM',false,['encrypt','decrypt']);
 const aad=enc.encode(context);
 if(decrypt)return JSON.parse(dec.decode(await crypto.subtle.decrypt({name:'AES-GCM',iv:un64(value.iv),additionalData:aad},key,un64(value.cipher))));
 const iv=crypto.getRandomValues(new Uint8Array(12));return {iv:b64(iv),cipher:b64(await crypto.subtle.encrypt({name:'AES-GCM',iv,additionalData:aad},key,enc.encode(JSON.stringify(value))))};
}
async function body(request) {
 const reader=request.body?.getReader();if(!reader)throw Error('Missing body');let size=0;const chunks=[];
 try{for(;;){const {done,value}=await reader.read();if(done)break;if((size+=value.length)>16384)throw Error('Request too large');chunks.push(value);}}finally{reader.releaseLock();}
 const bytes=new Uint8Array(size);let i=0;for(const v of chunks){bytes.set(v,i);i+=v.length;}const data=JSON.parse(dec.decode(bytes));if(!data||typeof data!=='object'||Array.isArray(data))throw Error('Invalid request');return data;
}
export class AccountStore {
 constructor(state,env){this.state=state;this.env=env;this.sql=state.storage.sql;
 this.sql.exec('CREATE TABLE IF NOT EXISTS accounts (id TEXT PRIMARY KEY,username TEXT UNIQUE NOT NULL,salt TEXT NOT NULL,password TEXT NOT NULL,recovery TEXT NOT NULL,owner INTEGER NOT NULL,version INTEGER NOT NULL,room TEXT NOT NULL,scope TEXT NOT NULL)');
 this.sql.exec('CREATE TABLE IF NOT EXISTS sessions (id TEXT PRIMARY KEY,account TEXT NOT NULL,expires INTEGER NOT NULL,version INTEGER NOT NULL)');
 this.sql.exec('CREATE TABLE IF NOT EXISTS session_devices (session TEXT PRIMARY KEY,name TEXT NOT NULL,platform TEXT NOT NULL,seen INTEGER NOT NULL)');
 this.sql.exec('CREATE TABLE IF NOT EXISTS account_meta (key TEXT PRIMARY KEY,value TEXT NOT NULL)');
 this.sql.exec('CREATE TABLE IF NOT EXISTS telegram_accounts (account TEXT PRIMARY KEY,value TEXT NOT NULL)');
 this.sql.exec('CREATE TABLE IF NOT EXISTS telegram_links (id TEXT PRIMARY KEY,account TEXT NOT NULL,requester TEXT NOT NULL,value TEXT NOT NULL,expires INTEGER NOT NULL,status TEXT NOT NULL,approver TEXT)');
 this.sql.exec('CREATE TABLE IF NOT EXISTS auth_limits (key TEXT PRIMARY KEY,window INTEGER NOT NULL,count INTEGER NOT NULL)');}
 first(sql,...args){return Array.from(this.sql.exec(sql,...args))[0];}
 get ownerCreated(){return Boolean(this.first("SELECT value FROM account_meta WHERE key='owner-created'"));}
 rate(request,name){const window=Math.floor(Date.now()/900000);this.sql.exec('DELETE FROM auth_limits WHERE window<?',window-1);
 for(const key of [`ip:${request.headers.get('CF-Connecting-IP')||'unknown'}`,`user:${name}`]){
 const old=this.first('SELECT count FROM auth_limits WHERE key=? AND window=?',key,window);if(old?.count>=20)throw Object.assign(Error('Too many attempts. Try again in 15 minutes'),{status:429});
 this.sql.exec('INSERT INTO auth_limits VALUES(?,?,1) ON CONFLICT(key) DO UPDATE SET window=excluded.window,count=CASE WHEN auth_limits.window=excluded.window THEN auth_limits.count+1 ELSE 1 END',key,window);}}
 public(u){return {id:u.id,username:u.username,admin:Boolean(u.owner),room:u.room,scope:u.scope};}
 async identity(request){const claims=await claimsFor(request.headers.get('Authorization')?.replace(/^Bearer /,''),this.env),u=this.first('SELECT * FROM accounts WHERE id=?',claims.sub),s=this.first('SELECT * FROM sessions WHERE id=?',claims.jti);if(!u||!s||s.account!==u.id||s.version!==u.version||s.expires<=Date.now()/1000)throw Error('Sign in again');return {...u,jti:claims.jti,expires:s.expires};}
 async session(u,code,{automaticTelegram=false}={}){
   const now=Math.floor(Date.now()/1000),expires=now+30*86400,jti=random();
   this.sql.exec('DELETE FROM sessions WHERE expires<=?',now);
   this.sql.exec('DELETE FROM session_devices WHERE session NOT IN (SELECT id FROM sessions)');
   if(this.first('SELECT count(*) AS n FROM sessions WHERE account=?',u.id).n>=32)throw Error('Sign out of an older device first');
   this.sql.exec('INSERT INTO sessions VALUES(?,?,?,?)',jti,u.id,expires,u.version);
   const result={user:this.public(u),token:await tokenFor({aud:'auralis-sync',sub:u.id,jti,iat:now,exp:expires},this.env),expires};
   if(code)result.recoveryCode=code;
   if(automaticTelegram){
     const exp=now+600;
     result.telegramGrant={
       token:await tokenFor({aud:'auralis-telegram-login',sub:u.id,jti,exp},this.env),
       expires:exp,
     };
   }
   return result;
 }
 async revoke(u,jti=''){await this.env.ROOM.get(this.env.ROOM.idFromName(u.room)).fetch(new Request('https://internal/_account/revoke',{method:'POST',headers:{'X-Auralis-Session':jti,'X-Auralis-Scope':u.scope}}));}
 async saveDeployment(data){const keys=['worker','account','cloudflareToken','database','databaseToken','key'];if(keys.some(k=>typeof data[k]!=='string'||!data[k]||data[k].length>4096)||!await equal(data.key,secret(this.env)))throw Error('Deployment credentials must match this Worker');this.sql.exec("INSERT INTO account_meta VALUES('deployment',?) ON CONFLICT(key) DO UPDATE SET value=excluded.value",JSON.stringify(await crypt({...Object.fromEntries(keys.map(k=>[k,data[k]])),automatic:data.automatic!==false},this.env)));}
 async telegramProfile(u){const r=this.first('SELECT value FROM telegram_accounts WHERE account=?',u.id);return r?await crypt(JSON.parse(r.value),this.env,true,'auralis-telegram:'+u.id):null;}
 active(u){if(!this.first('SELECT id FROM accounts WHERE id=?',u.id)||!this.first('SELECT id FROM sessions WHERE id=? AND account=? AND version=? AND expires>?',u.jti,u.id,u.version,Math.floor(Date.now()/1000)))throw Error('Sign in again');}
 async credentialKey(request, user) {
   const {code, scope} = await body(request);
   if (typeof code !== 'string' || !/^[a-f0-9]{64}$/.test(code) ||
       typeof scope !== 'string' || !/^[a-f0-9]{64}$/.test(scope)) {
     throw Error('Invalid credential sync key');
   }
   const fingerprintKey = 'sync-key:' + user.id;
   const storageKey = 'credential-key:' + user.id;
   const context = 'auralis-credential-key-v1:' + user.id;
   const bytes = Uint8Array.from(code.match(/../g), hex => parseInt(hex, 16));
   const hmac = await crypto.subtle.importKey('raw', bytes, {name:'HMAC',hash:'SHA-256'}, false, ['sign']);
   const digest = await crypto.subtle.sign('HMAC', hmac, enc.encode(`${scope}:pairing`));
   const fingerprint = Array.from(new Uint8Array(digest), byte => byte.toString(16).padStart(2, '0')).join('');
   const encrypted = JSON.stringify(await crypt({code, scope}, this.env, false, context));
   const stored = this.state.storage.transactionSync(() => {
     this.active(user);
     const existing = this.first('SELECT value FROM account_meta WHERE key=?', storageKey);
     if (existing) return existing.value;
     const pinned = this.first('SELECT value FROM account_meta WHERE key=?', fingerprintKey);
     if (pinned && pinned.value !== fingerprint) return null;
     this.sql.exec('INSERT OR IGNORE INTO account_meta VALUES(?,?)', fingerprintKey, fingerprint);
     this.sql.exec('INSERT INTO account_meta VALUES(?,?)', storageKey, encrypted);
     return encrypted;
   });
   if (!stored) return json({status:'migrationPending'});
   const enrolled = await crypt(JSON.parse(stored), this.env, true, context);
   this.active(user);
   if (enrolled.scope !== scope) return json({status:'differentWorkerUrl'});
   return json({status:'ready', code:enrolled.code});
 }
 async telegram(request,u,path){
   const now=Math.floor(Date.now()/1000);
   const root='/v1/account/telegram';
   this.sql.exec('DELETE FROM telegram_links WHERE expires<=?',now);
   if(path===root){
     if(request.method==='GET'){
       const profile=await this.telegramProfile(u);
       if(!profile||profile.disabled)return json({enabled:profile?.disabled!==true,profile:null});
       const {passwordVersion=1,...details}=profile;
       return json({enabled:true,profile:details,automaticLinking:passwordVersion===u.version});
     }
     if(request.method==='PUT'){
       const data=await body(request);
       if(!Number.isSafeInteger(data.userId)||data.userId<=0||
          !Number.isSafeInteger(data.apiId)||data.apiId<=0||
          typeof data.apiHash!=='string'||!/^[a-fA-F0-9]{32}$/.test(data.apiHash)||
          typeof data.name!=='string'||!data.name.trim()||data.name.length>160)throw Error('Invalid Telegram account');
       const initial=this.first('SELECT value FROM telegram_accounts WHERE account=?',u.id)?.value??null;
       const previous=initial?await crypt(JSON.parse(initial),this.env,true,'auralis-telegram:'+u.id):null;
       if(data.automatic===true&&previous?.disabled)throw Error('Telegram account sync is disabled');
       if(previous&&!previous.disabled&&previous.userId!==data.userId)throw Error('Disable the current Telegram link before linking another account');
       const profile={userId:data.userId,name:data.name.trim(),apiId:data.apiId,apiHash:data.apiHash};
       const passwordVersion=previous&&!previous.disabled?previous.passwordVersion??1:u.version;
       const encrypted=JSON.stringify(await crypt({...profile,passwordVersion},this.env,false,'auralis-telegram:'+u.id));
       this.active(u);
       this.state.storage.transactionSync(()=>{
         if((this.first('SELECT value FROM telegram_accounts WHERE account=?',u.id)?.value??null)!==initial)throw Error('Telegram link changed. Retry sync');
         this.sql.exec('INSERT INTO telegram_accounts VALUES(?,?) ON CONFLICT(account) DO UPDATE SET value=excluded.value',u.id,encrypted);
       });
       return json({enabled:true,profile});
     }
     if(request.method==='DELETE'){
       const encrypted=JSON.stringify(await crypt({disabled:true},this.env,false,'auralis-telegram:'+u.id));
       this.active(u);
       this.state.storage.transactionSync(()=>{
         this.sql.exec('INSERT INTO telegram_accounts VALUES(?,?) ON CONFLICT(account) DO UPDATE SET value=excluded.value',u.id,encrypted);
         this.sql.exec('DELETE FROM telegram_links WHERE account=?',u.id);
       });
       return json({enabled:false,profile:null});
     }
   }

   const profile=await this.telegramProfile(u);
   if(!profile||profile.disabled)return json({error:'Link your Telegram account on a signed-in device first'},409);
   const requestsPath=root+'/requests';
   const automaticPath=requestsPath+'/automatic';
   if(request.method==='GET'&&(path===requestsPath||path===automaticPath)){
     const includeAutomatic=path===automaticPath;
     const requests=Array.from(this.sql.exec(
       "SELECT id,expires,status FROM telegram_links WHERE account=? AND requester<>? AND (status='pending' OR (?=1 AND status='automatic')) ORDER BY expires DESC LIMIT 8",
       u.id,u.jti,includeAutomatic?1:0,
     ));
     return json({requests:requests.map(({id,expires,status})=>({
       id,expires,...(status==='automatic'?{automatic:true}:{}),
     }))});
   }
   if(path===requestsPath&&request.method==='POST'){
     const data=await body(request);
     if(typeof data.link!=='string'||!/^tg:\/\/login\?token=[A-Za-z0-9_-]{20,256}$/.test(data.link))throw Error('Invalid Telegram device link');
     const automatic=data.grant!==undefined;
     let expires=now+120;
     if(automatic){
       if((profile.passwordVersion??1)!==u.version)return json({error:'Re-link Telegram after resetting your Auralis password.'},403);
       let grant;
       try{grant=await claimsFor(data.grant,this.env,'auralis-telegram-login');}
       catch{return json({error:'Sign in to Auralis again to connect Telegram automatically.'},403);}
       if(grant.sub!==u.id||grant.jti!==u.jti)return json({error:'Sign in to Auralis again to connect Telegram automatically.'},403);
       expires=Math.min(expires,grant.exp);
     }
     const id=random();
     const code=automatic?null:String(crypto.getRandomValues(new Uint32Array(1))[0]%1000000).padStart(6,'0');
     const encrypted=JSON.stringify(await crypt({link:data.link,code},this.env,false,'auralis-telegram-link:'+u.id+':'+id));
     this.active(u);
     this.state.storage.transactionSync(()=>{
       const recent=this.first('SELECT expires FROM telegram_links WHERE account=? AND requester=? ORDER BY expires DESC LIMIT 1',u.id,u.jti);
       if(recent&&recent.expires>now+115)throw Object.assign(Error('Wait a moment before retrying device sign-in'),{status:429});
       this.sql.exec('DELETE FROM telegram_links WHERE account=? AND requester=?',u.id,u.jti);
       if(this.first('SELECT count(*) AS n FROM telegram_links WHERE account=?',u.id).n>=8)throw Error('Too many pending device requests');
       this.sql.exec('INSERT INTO telegram_links VALUES(?,?,?,?,?,?,NULL)',id,u.id,u.jti,encrypted,expires,automatic?'automatic':'pending');
     });
     return json({id,expires,...(automatic?{automatic:true}:{code})});
   }

   const match=/^\/v1\/account\/telegram\/requests\/([a-f0-9]{64})(?:\/(claim|complete))?$/.exec(path);
   if(!match)return json({error:'Not found'},404);
   const row=this.first('SELECT * FROM telegram_links WHERE id=? AND account=?',match[1],u.id);
   if(!row)return json({error:'Device request expired. Retry on the new device.'},404);
   if(!match[2]&&request.method==='GET'&&row.requester===u.jti)return json({state:row.status,expires:row.expires});
   if(!match[2]&&request.method==='DELETE'&&row.requester===u.jti){
     this.sql.exec('DELETE FROM telegram_links WHERE id=?',row.id);
     return json({ok:true});
   }
   if(match[2]==='claim'&&request.method==='POST'){
     if(row.requester===u.jti||!['pending','automatic'].includes(row.status))return json({error:'Request is already claimed or belongs to this device'},409);
     const data=await body(request);
     const automatic=row.status==='automatic';
     if(automatic){
       if(data.automatic!==true||data.userId!==profile.userId)return json({error:'Use an updated device signed in to the linked Telegram account'},403);
     }else{
       this.rate(request,'telegram:'+u.id);
     }
     const saved=await crypt(JSON.parse(row.value),this.env,true,'auralis-telegram-link:'+u.id+':'+row.id);
     if(!automatic&&(typeof data.code!=='string'||!/^\d{6}$/.test(data.code)||!await equal(data.code,saved.code)))return json({error:'The code does not match the new device'},400);
     this.active(u);
     if(!this.first("UPDATE telegram_links SET status='claiming',approver=? WHERE id=? AND account=? AND status=? AND expires>? RETURNING id",u.jti,row.id,u.id,row.status,Math.floor(Date.now()/1000)))return json({error:'Device request was already used'},409);
     return json({link:saved.link,userId:profile.userId});
   }
   if(match[2]==='complete'&&request.method==='POST'&&row.approver===u.jti&&row.status==='claiming'){
     const data=await body(request);
     this.active(u);
     this.sql.exec("UPDATE telegram_links SET status=?,value='' WHERE id=? AND approver=? AND status='claiming'",data.ok===true?'approved':'failed',row.id,u.jti);
     return json({ok:true});
   }
   return json({error:'Not permitted'},403);
 }
 async dispatch(request){const path=new URL(request.url).pathname;
 if(path==='/_auth/status')return json({ownerCreated:this.ownerCreated});
 if(path==='/_auth/bootstrap'&&request.method==='PUT'){await this.saveDeployment(await body(request));return json({ok:true});}
 if(path==='/v1/auth/register'&&request.method==='POST'){
 const data=await body(request),name=username(data.username),pass=password(data.password);this.rate(request,name);const owner=!this.ownerCreated;
 if(owner&&!await equal(data.claimKey||'',this.env.AURALIS_SYNC_KEY||secret(this.env)))throw Error('Create the owner on the deploying device or enter the existing sync key');
 const id=random().slice(0,32),salt=random(),code=random(),hash=await passwordHash(pass,salt,this.env),recovery=await digest(code,this.env),u={id,username:name,owner:owner?1:0,version:1,room:owner?'private-library':`account-${id}`,scope:owner?'':id};
 this.state.storage.transactionSync(()=>{if(owner&&this.ownerCreated)throw Error('The owner was just created. Retry');if(this.first('SELECT count(*) AS n FROM accounts').n>=100)throw Error('Account limit reached');if(this.first('SELECT id FROM accounts WHERE username=?',name))throw Error('Choose another username');this.sql.exec('INSERT INTO accounts VALUES(?,?,?,?,?,?,?,?,?)',id,name,salt,hash,recovery,u.owner,1,u.room,u.scope);if(owner)this.sql.exec("INSERT INTO account_meta VALUES('owner-created','true')");});
 if(owner)await this.revoke(u);return json(await this.session(u,code));}
 if(path==='/v1/auth/login'&&request.method==='POST'){
 const data=await body(request),name=username(data.username);this.rate(request,name);const u=this.first('SELECT * FROM accounts WHERE username=?',name),hash=await passwordHash(typeof data.password==='string'&&data.password.length<=128?data.password:'',u?.salt||'missing-account-salt',this.env);
 if(!u||!await equal(hash,u.password))return json({error:'Invalid username or password'},401);return json(await this.session(u,undefined,{automaticTelegram:data.automaticTelegram===true}));}
 if(path==='/v1/auth/recover'&&request.method==='POST'){
 const data=await body(request),name=username(data.username);this.rate(request,name);const u=this.first('SELECT * FROM accounts WHERE username=?',name);
 if(!u||typeof data.recoveryCode!=='string'||!await equal(await digest(data.recoveryCode.trim(),this.env),u.recovery))return json({error:'Invalid username or recovery code'},401);
 const pass=password(data.newPassword),salt=random(),code=random(),hash=await passwordHash(pass,salt,this.env),recovery=await digest(code,this.env);
 this.state.storage.transactionSync(()=>{if(!this.first('UPDATE accounts SET salt=?,password=?,recovery=?,version=version+1 WHERE id=? AND recovery=? RETURNING id',salt,hash,recovery,u.id,u.recovery))throw Error('Recovery code already used');this.sql.exec('DELETE FROM sessions WHERE account=?',u.id);this.sql.exec('DELETE FROM telegram_links WHERE account=?',u.id);});await this.revoke(u);return json(await this.session(this.first('SELECT * FROM accounts WHERE id=?',u.id),code));}
 let u;try{u=await this.identity(request);}catch{return json({error:'Sign in again'},401);}
 if(path.startsWith('/v1/account/telegram'))return this.telegram(request,u,path);
 if(path==='/v1/account/devices' && request.method==='GET'){
 const devices=Array.from(this.sql.exec('SELECT s.id,d.name,d.platform,d.seen FROM sessions s LEFT JOIN session_devices d ON s.id=d.session WHERE s.account=? AND s.version=? AND s.expires>? ORDER BY d.seen DESC,s.id',u.id,u.version,Math.floor(Date.now()/1000)));
 return json({devices:devices.map(d=>({...d, current:d.id===u.jti}))});
 }
 if(path==='/v1/account/devices' && request.method==='DELETE'){
 const data=await body(request);
 if(typeof data.id!=='string'||!/^[a-f0-9]{64}$/.test(data.id)||data.id===u.jti)throw Error('Sign out to disconnect this device');
 this.state.storage.transactionSync(()=>{
   this.active(u);
   const removed=this.first('DELETE FROM sessions WHERE id=? AND account=? RETURNING id',data.id,u.id);
   if(!removed)return;
   this.sql.exec('DELETE FROM session_devices WHERE session=?',data.id);
   this.sql.exec('DELETE FROM telegram_links WHERE account=? AND (requester=? OR approver=?)',u.id,data.id,data.id);
 });
 await this.revoke(u,data.id);
 return json({ok:true});
 }
 if(path==='/v1/account/sync-key' && request.method==='POST')return this.credentialKey(request,u);
 if(path==='/v1/account/sync-key' && request.method==='PUT'){
 const data=await body(request);
 const fingerprint=data.fingerprint;
 if(typeof fingerprint!=='string'||!/^[a-f0-9]{64}$/.test(fingerprint))throw Error('Invalid credential fingerprint');
 const key='sync-key:'+u.id;
 this.state.storage.transactionSync(()=>{
   this.active(u);
   this.sql.exec('INSERT OR IGNORE INTO account_meta VALUES(?,?)',key,fingerprint);
   if(this.first('SELECT value FROM account_meta WHERE key=?',key).value!==fingerprint)throw Error('Use the credential sync code from an already linked device');
 });
 return json({ok:true});
 }
 if(path==='/_auth/session'){
 const platform=request.headers.get('X-Auralis-Platform');
 if(platform==='Android'||platform==='Windows'){
 const name=(request.headers.get('X-Auralis-Device')||platform).replace(/[^ -~]/g,'').slice(0,60)||platform;
 const now=Math.floor(Date.now()/1000);
 this.sql.exec('INSERT INTO session_devices VALUES(?,?,?,?) ON CONFLICT(session) DO UPDATE SET name=excluded.name,platform=excluded.platform,seen=excluded.seen WHERE session_devices.seen<? OR session_devices.name<>excluded.name',u.jti,name,platform,now,now-60);
 }
 return json({...this.public(u),jti:u.jti,expires:u.expires});
 }
 if(path==='/v1/account'&&request.method==='GET')return json({user:this.public(u)});
 if(path==='/v1/auth/logout'&&request.method==='POST'){this.sql.exec('DELETE FROM sessions WHERE id=?',u.jti);this.sql.exec('DELETE FROM telegram_links WHERE requester=? OR approver=?',u.jti,u.jti);await this.revoke(u,u.jti);return json({ok:true});}
 if(path==='/v1/auth/confirm'&&request.method==='POST'){const data=await body(request);this.rate(request,u.username);if(typeof data.password!=='string'||data.password.length>128||!await equal(await passwordHash(data.password,u.salt,this.env),u.password))return json({error:'Incorrect password'},401);return json(this.public(u));}
 if(path==='/_auth/delete'&&request.method==='DELETE'){this.state.storage.transactionSync(()=>{this.sql.exec('DELETE FROM sessions WHERE account=?',u.id);this.sql.exec('DELETE FROM telegram_links WHERE account=?',u.id);this.sql.exec('DELETE FROM accounts WHERE id=?',u.id);this.sql.exec('DELETE FROM telegram_accounts WHERE account=?',u.id);this.sql.exec('DELETE FROM account_meta WHERE key IN (?,?)','sync-key:'+u.id,'credential-key:'+u.id);this.sql.exec('DELETE FROM telegram_links WHERE account=?',u.id);if(u.owner)this.sql.exec("DELETE FROM account_meta WHERE key='deployment'");});return json({ok:true});}
 if(path==='/v1/account/deployment'&&u.owner){if(request.method==='PUT'){await this.saveDeployment(await body(request));return json({ok:true});}if(request.method==='DELETE'){this.sql.exec("DELETE FROM account_meta WHERE key='deployment'");return json({ok:true});}if(request.method==='GET'){const saved=this.first("SELECT value FROM account_meta WHERE key='deployment'");return json({deployment:saved?await crypt(JSON.parse(saved.value),this.env,true):null,version:this.env.AURALIS_VERSION});}}
 if(path==='/v1/admin/reset'&&request.method==='POST'&&u.owner){const data=await body(request),name=username(data.username),pass=password(data.newPassword);this.rate(request,name);const target=this.first('SELECT * FROM accounts WHERE username=?',name);if(!target||target.id===u.id)throw Error('Use recovery for your own account, or enter another username');const salt=random(),code=random(),hash=await passwordHash(pass,salt,this.env);this.sql.exec('UPDATE accounts SET salt=?,password=?,recovery=?,version=version+1 WHERE id=?',salt,hash,await digest(code,this.env),target.id);this.sql.exec('DELETE FROM sessions WHERE account=?',target.id);this.sql.exec('DELETE FROM telegram_links WHERE account=?',target.id);await this.revoke(target);return json({ok:true,recoveryCode:code});}
 return json({error:'Not permitted'},403);}
 async fetch(request){try{return await this.dispatch(request);}catch(e){return json({error:e instanceof SyntaxError?'Invalid request':e.message||'Account request failed'},e.status||400);}}
}
export function profilePage(){const nonce=random();return new Response(`<!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Auralis recovery</title><style nonce="${nonce}">body{font:16px system-ui;background:#111216;color:#eee;max-width:560px;margin:40px auto;padding:20px}input,button{box-sizing:border-box;width:100%;padding:14px;margin:8px 0;border-radius:14px;border:1px solid #555;background:#24252b;color:inherit}button{background:#c4b5fd;color:#171020}p{white-space:pre-wrap;line-height:1.5}</style><h1>Auralis account recovery</h1><form id="recover"><input name="username" autocomplete="username" placeholder="Username" required><input name="recoveryCode" autocomplete="off" placeholder="Recovery code" required><input name="newPassword" type="password" minlength="10" maxlength="128" autocomplete="new-password" placeholder="New password" required><button>Recover account</button></form><h2>Worker administrator</h2><form id="login"><input name="username" autocomplete="username" placeholder="Owner username" required><input name="password" type="password" autocomplete="current-password" placeholder="Password" required><button>Sign in</button></form><form id="reset" hidden><input name="username" placeholder="Account to reset" required><input name="newPassword" type="password" minlength="10" maxlength="128" placeholder="New password" required><button>Reset account password</button></form><p id="status" role="status"></p><script nonce="${nonce}">let token;const status=document.getElementById('status');for(const id of ['recover','login','reset'])document.getElementById(id).addEventListener('submit',async e=>{e.preventDefault();status.textContent='Working…';try{const r=await fetch('/v1/'+(id==='recover'?'auth/recover':id==='login'?'auth/login':'admin/reset'),{method:'POST',headers:{'Content-Type':'application/json',...(id==='reset'?{Authorization:'Bearer '+token}:{})},body:JSON.stringify(Object.fromEntries(new FormData(e.target)))}),v=await r.json();if(!r.ok)throw Error(v.error);if(id==='login'){if(!v.user.admin)throw Error('Owner sign-in required');token=v.token;document.getElementById('reset').hidden=false;status.textContent='Signed in as owner'}else{status.textContent='Save your new recovery code securely: '+v.recoveryCode;e.target.reset()}}catch(err){status.textContent=err.message}});</script></html>`,{headers:{'Content-Type':'text/html; charset=utf-8','Cache-Control':'no-store','Content-Security-Policy':`default-src 'none'; script-src 'nonce-${nonce}'; style-src 'nonce-${nonce}'; connect-src 'self'; form-action 'self'; frame-ancestors 'none'; base-uri 'none'`,'Referrer-Policy':'no-referrer','X-Content-Type-Options':'nosniff'}});}
