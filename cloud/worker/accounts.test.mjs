import test from 'node:test';
import assert from 'node:assert/strict';
import {createHmac} from 'node:crypto';
import {DatabaseSync} from 'node:sqlite';
import worker,{AuralisRoom} from './worker.mjs';
function service(){const stores=new Map(),env={AURALIS_SYNC_KEY:'d'.repeat(64),JWT_SECRET:'d'.repeat(64),AURALIS_VERSION:'0.1.76'};env.ROOM={idFromName:n=>n,get(n){if(!stores.has(n)){const db=new DatabaseSync(':memory:'),sockets=[],state={getWebSockets:()=>sockets,storage:{sql:{exec(sql,...args){const s=db.prepare(sql);return s.columns().length?s.all(...args):(s.run(...args),[]);}},transactionSync(fn){db.exec('BEGIN');try{const result=fn();db.exec('COMMIT');return result;}catch(e){db.exec('ROLLBACK');throw e;}}}};stores.set(n,{db,sockets,room:new AuralisRoom(state,env)});}return stores.get(n).room;}};return {env,stores,async call(path,{token,data,method=data?'POST':'GET'}={}){const r=await worker.fetch(new Request('https://sync.example'+path,{method,headers:{'CF-Connecting-IP':'127.0.0.1',...(token?{Authorization:'Bearer '+token}:{})},...(data?{body:JSON.stringify(data)}:{})}),env);return {status:r.status,data:r.headers.get('content-type')?.includes('application/json')?await r.json():await r.text()};},close(){for(const {db} of stores.values())db.close();}};}
const register=(s,name='alice',claimKey='d'.repeat(64))=>s.call('/v1/auth/register',{data:{username:name,password:'test-password',claimKey}});
const record={value:true,clock:1,device:'a'.repeat(32)},key=JSON.stringify(['favorite','one']);

test('credential enrollment converges across devices and is scoped to active account sessions', async () => {
 const s = service();
 try {
   const first = (await register(s)).data;
   const second = (await s.call('/v1/auth/login', {data:{username:'alice', password:'test-password'}})).data;
   const other = (await register(s, 'bob', '')).data;
   const scope = 'a'.repeat(64);
   const enroll = (token, code) => s.call('/v1/account/sync-key', {token, data:{code, scope}});
   const [a, b] = await Promise.all([enroll(first.token, 'b'.repeat(64)), enroll(second.token, 'c'.repeat(64))]);
   assert.equal(a.status, 200);
   assert.deepEqual(a.data, b.data);
   assert.equal(a.data.status, 'ready');
   assert.equal((await enroll(other.token, 'e'.repeat(64))).data.code, 'e'.repeat(64));
   assert.equal((await enroll(undefined, 'f'.repeat(64))).status, 401);
   const db = s.stores.get('account-registry').db;
   const stored = () => db.prepare('SELECT value FROM account_meta WHERE key=?').get('credential-key:' + first.user.id);
   assert.equal(stored().value.includes(a.data.code), false);
   await s.call('/v1/auth/logout', {token:second.token, data:{}});
   assert.equal((await enroll(second.token, 'f'.repeat(64))).status, 401);
   assert.equal((await s.call('/v1/account', {token:first.token, method:'DELETE', data:{password:'test-password'}})).status, 200);
   assert.equal(stored(), undefined);
 } finally { s.close(); }
});

test('credential enrollment migrates a legacy pin only with the existing key', async () => {
 const s = service();
 try {
   const first = (await register(s)).data;
   const second = (await s.call('/v1/auth/login', {data:{username:'alice', password:'test-password'}})).data;
   const code = '1'.repeat(64), scope = '2'.repeat(64);
   const fingerprint = createHmac('sha256', Buffer.from(code, 'hex')).update(scope + ':pairing').digest('hex');
   const pin = await s.call('/v1/account/sync-key', {token:first.token, method:'PUT', data:{fingerprint}});
   assert.equal(pin.status, 200);
   const enroll = (token, candidate) => s.call('/v1/account/sync-key', {token, data:{code:candidate, scope}});
   assert.deepEqual((await enroll(second.token, '3'.repeat(64))).data, {status:'migrationPending'});
   assert.deepEqual((await enroll(first.token, code)).data, {status:'ready', code});
   assert.deepEqual((await enroll(second.token, '3'.repeat(64))).data, {status:'ready', code});
 } finally { s.close(); }
});
test('owner requires deployment proof, inherits legacy data, and later accounts are isolated',async()=>{
 const s=service();try{
 assert.equal((await s.call('/v1/sync',{token:'d'.repeat(64),data:{cursor:0,ops:{[key]:record}}})).status,200);
 assert.equal((await register(s,'alice','')).status,400);
 const a=await register(s);assert.equal(a.status,200);assert.equal(a.data.user.admin,true);
 assert.equal((await s.call('/v1/sync',{token:'d'.repeat(64),data:{cursor:0,ops:{}}})).status,401);
 assert.equal((await s.call('/v1/sync',{token:a.data.token,data:{cursor:0,ops:{}}})).data.records[key].value,true);
 const b=await register(s,'bob','');assert.equal(b.data.user.admin,false);
 assert.deepEqual((await s.call('/v1/sync',{token:b.data.token,data:{cursor:0,ops:{}}})).data.records,{});
 assert.equal((await s.call('/v1/sync',{token:b.data.token,data:{cursor:0,ops:{[key]:record}}})).status,200);
 }finally{s.close();}
});
test('deployment recovery is encrypted, owner-only and forgettable',async()=>{
 const s=service();try{const p={worker:'sync',account:'a'.repeat(32),cloudflareToken:'cf-secret',database:'libsql://test.turso.io',databaseToken:'turso-secret',key:'d'.repeat(64),automatic:true};
 assert.equal((await s.call('/v1/bootstrap/deployment',{method:'PUT',token:'d'.repeat(64),data:p})).status,200);
 const a=(await register(s)).data,b=(await register(s,'bob','')).data;
 assert.equal((await s.call('/v1/account/deployment',{token:b.token})).status,403);
 assert.equal((await s.call('/v1/account/deployment',{token:a.token})).data.deployment.cloudflareToken,'cf-secret');
 await s.call('/v1/auth/logout',{token:a.token,data:{}});
 const signedIn=(await s.call('/v1/auth/login',{data:{username:'alice',password:'test-password'}})).data;
 assert.deepEqual((await s.call('/v1/account/deployment',{token:signedIn.token})).data.deployment,p);
 assert.equal(s.stores.get('account-registry').db.prepare("SELECT value FROM account_meta WHERE key='deployment'").get().value.includes('cf-secret'),false);
 assert.equal((await s.call('/v1/account/deployment',{method:'DELETE',token:signedIn.token})).status,200);
 assert.equal((await s.call('/v1/account/deployment',{token:signedIn.token})).data.deployment,null);
 }finally{s.close();}
});
test('one-use recovery rotates password and revokes old sessions',async()=>{
 const s=service();try{const a=(await register(s)).data;const r=await s.call('/v1/auth/recover',{data:{username:'alice',recoveryCode:a.recoveryCode,newPassword:'changed-password'}});assert.equal(r.status,200);assert.notEqual(r.data.recoveryCode,a.recoveryCode);
 assert.equal((await s.call('/v1/account',{token:a.token})).status,401);
 assert.equal((await s.call('/v1/auth/recover',{data:{username:'alice',recoveryCode:a.recoveryCode,newPassword:'test-password'}})).status,401);
 assert.equal((await s.call('/v1/auth/login',{data:{username:'alice',password:'test-password'}})).status,401);
 assert.equal((await s.call('/v1/auth/login',{data:{username:'alice',password:'changed-password'}})).status,200);
 }finally{s.close();}
});
test('account deletion confirms password, erases only its library, and never grants a new owner',async()=>{
 const s=service();try{const a=(await register(s)).data,b=(await register(s,'bob','')).data;
 for(const u of [a,b])await s.call('/v1/sync',{token:u.token,data:{cursor:0,ops:{[key]:record}}});
 assert.equal((await s.call('/v1/account',{method:'DELETE',token:a.token,data:{password:'wrong'}})).status,401);
 assert.equal((await s.call('/v1/account',{method:'DELETE',token:a.token,data:{password:'test-password'}})).status,200);
 assert.equal((await s.call('/v1/account',{token:a.token})).status,401);
 assert.equal((await s.call('/v1/sync',{token:b.token,data:{cursor:0,ops:{}}})).data.records[key].value,true);
 assert.equal((await register(s,'charlie','')).data.user.admin,false);
 }finally{s.close();}
});
test('logout closes only its session sockets and admin reset revokes another account',async()=>{
 const s=service();try{const a=(await register(s)).data,b=(await register(s,'bob','')).data;let closed=0;
 s.stores.get('account-bogus');const room=s.env.ROOM.get(s.env.ROOM.idFromName(b.user.room));assert.ok(room);
 const db=s.stores.get('account-registry').db,jti=db.prepare('SELECT id FROM sessions WHERE account=?').get(b.user.id).id;
 s.stores.get(b.user.room).sockets.push({deserializeAttachment:()=>({session:jti}),close(){closed++;}});
 assert.equal((await s.call('/v1/auth/logout',{token:b.token,data:{}})).status,200);assert.equal(closed,1);assert.equal((await s.call('/v1/account',{token:b.token})).status,401);
 const reset=await s.call('/v1/admin/reset',{token:a.token,data:{username:'bob',newPassword:'other-password'}});assert.equal(reset.status,200);assert.equal(reset.data.recoveryCode.length,64);
 assert.equal((await s.call('/v1/auth/login',{data:{username:'bob',password:'other-password'}})).status,200);
 const page=await worker.fetch(new Request('https://sync.example/profile'),s.env);assert.match(page.headers.get('Content-Security-Policy'),/frame-ancestors 'none'/);
 }finally{s.close();}
});
test('recovery can be redeemed only once under concurrent requests; authentication is rate limited',async()=>{
 const s=service();try{const a=(await register(s)).data,data={username:'alice',recoveryCode:a.recoveryCode,newPassword:'changed-password'};
 const results=await Promise.all([s.call('/v1/auth/recover',{data}),s.call('/v1/auth/recover',{data})]);assert.equal(results.filter(r=>r.status===200).length,1);
 let last;for(let i=0;i<22;i++)last=await s.call('/v1/auth/login',{data:{username:'alice',password:'wrong'}});assert.equal(last.status,429);
 }finally{s.close();}
});
const tgProfile={userId:123456,name:'Telegram user',apiId:12345,apiHash:'f'.repeat(32)};
const tgLink='tg://login?token='+'a'.repeat(43);
test('Telegram linked identity is encrypted, scoped per Auralis account, and unlink cannot be undone by automatic sync',async()=>{
 const s=service();try{const alice=(await register(s)).data,bob=(await register(s,'bob','')).data;
 assert.equal((await s.call('/v1/account/telegram',{token:alice.token,method:'PUT',data:{...tgProfile,databaseKey:'never store this'}})).status,200);
 const row=s.stores.get('account-registry').db.prepare('SELECT value FROM telegram_accounts WHERE account=?').get(alice.user.id).value;
 assert.equal(row.includes(tgProfile.apiHash),false);assert.equal(row.includes('databaseKey'),false);
 assert.deepEqual((await s.call('/v1/account/telegram',{token:alice.token})).data.profile,tgProfile);
 assert.equal((await s.call('/v1/account/telegram',{token:bob.token})).data.profile,null);
 const db=s.stores.get('account-registry').db;db.prepare('INSERT INTO telegram_accounts VALUES(?,?)').run(bob.user.id,row);
 assert.equal((await s.call('/v1/account/telegram',{token:bob.token})).status,400);db.prepare('DELETE FROM telegram_accounts WHERE account=?').run(bob.user.id);
 assert.equal((await s.call('/v1/account/telegram',{token:alice.token,method:'DELETE'})).status,200);
 assert.equal((await s.call('/v1/account/telegram',{token:alice.token,method:'PUT',data:{...tgProfile,automatic:true}})).status,400);
 assert.equal((await s.call('/v1/account/telegram',{token:alice.token})).data.enabled,false);
 assert.equal((await s.call('/v1/account/telegram',{token:alice.token,method:'PUT',data:tgProfile})).status,200);
 }finally{s.close();}
});
test('Telegram device requests require another session and matching code; the token is disclosed once and erased on completion',async()=>{
 const s=service();try{const a=(await register(s)).data,b=(await s.call('/v1/auth/login',{data:{username:'alice',password:'test-password'}})).data;
 await s.call('/v1/account/telegram',{token:a.token,method:'PUT',data:tgProfile});
 const request=(await s.call('/v1/account/telegram/requests',{token:b.token,data:{link:tgLink}})).data;
 const listing=(await s.call('/v1/account/telegram/requests',{token:a.token})).data;assert.equal(listing.requests[0].id,request.id);assert.equal(JSON.stringify(listing).includes(tgLink),false);assert.equal(JSON.stringify(listing).includes(request.code),false);
 const path='/v1/account/telegram/requests/'+request.id;
 assert.equal((await s.call(path+'/claim',{token:b.token,data:{code:request.code}})).status,409);
 assert.equal((await s.call(path+'/claim',{token:a.token,data:{code:request.code==='000000'?'000001':'000000'}})).status,400);
 const claimed=await s.call(path+'/claim',{token:a.token,data:{code:request.code}});assert.equal(claimed.data.link,tgLink);assert.equal(claimed.data.userId,tgProfile.userId);
 assert.equal((await s.call(path+'/claim',{token:a.token,data:{code:request.code}})).status,409);
 assert.equal((await s.call(path+'/complete',{token:b.token,data:{ok:true}})).status,403);
 assert.equal((await s.call(path+'/complete',{token:a.token,data:{ok:true}})).status,200);
 assert.equal((await s.call(path,{token:b.token})).data.state,'approved');
 assert.equal(s.stores.get('account-registry').db.prepare('SELECT value FROM telegram_links WHERE id=?').get(request.id).value,'');
 }finally{s.close();}
});
test('Telegram requests reject foreign accounts, malformed tokens, expiry and logout',async()=>{
 const s=service();try{const a=(await register(s)).data,requester=(await s.call('/v1/auth/login',{data:{username:'alice',password:'test-password'}})).data,b=(await register(s,'bob','')).data;
 await s.call('/v1/account/telegram',{token:a.token,method:'PUT',data:tgProfile});await s.call('/v1/account/telegram',{token:b.token,method:'PUT',data:tgProfile});
 for(const link of ['https://evil.example/token','tg://login?token=short',tgLink+'&x=y'])assert.equal((await s.call('/v1/account/telegram/requests',{token:requester.token,data:{link}})).status,400);
 const r=(await s.call('/v1/account/telegram/requests',{token:requester.token,data:{link:tgLink}})).data,path='/v1/account/telegram/requests/'+r.id;
 assert.equal((await s.call(path+'/claim',{token:b.token,data:{code:r.code}})).status,404);
 s.stores.get('account-registry').db.prepare('UPDATE telegram_links SET expires=0 WHERE id=?').run(r.id);
 assert.equal((await s.call(path+'/claim',{token:a.token,data:{code:r.code}})).status,404);
 const next=(await s.call('/v1/account/telegram/requests',{token:requester.token,data:{link:tgLink}})).data;
 await s.call('/v1/auth/logout',{token:requester.token,data:{}});
 assert.equal((await s.call('/v1/account/telegram/requests/'+next.id+'/claim',{token:a.token,data:{code:next.code}})).status,404);
 }finally{s.close();}
});
test('Auralis deletion removes its encrypted Telegram link and pending requests',async()=>{
 const s=service();try{const a=(await register(s)).data,b=(await s.call('/v1/auth/login',{data:{username:'alice',password:'test-password'}})).data;
 await s.call('/v1/account/telegram',{token:a.token,method:'PUT',data:tgProfile});await s.call('/v1/account/telegram/requests',{token:b.token,data:{link:tgLink}});
 assert.equal((await s.call('/v1/account',{token:a.token,method:'DELETE',data:{password:'test-password'}})).status,200);
 const db=s.stores.get('account-registry').db;assert.equal(db.prepare('SELECT count(*) AS n FROM telegram_accounts').get().n,0);assert.equal(db.prepare('SELECT count(*) AS n FROM telegram_links').get().n,0);
 }finally{s.close();}
});

test('only one approving session can claim a Telegram login token concurrently',async()=>{
 const s=service();try{const a=(await register(s)).data,b=(await s.call('/v1/auth/login',{data:{username:'alice',password:'test-password'}})).data,c=(await s.call('/v1/auth/login',{data:{username:'alice',password:'test-password'}})).data;
 await s.call('/v1/account/telegram',{token:a.token,method:'PUT',data:tgProfile});const r=(await s.call('/v1/account/telegram/requests',{token:b.token,data:{link:tgLink}})).data;
 const results=await Promise.all([a,c].map(u=>s.call('/v1/account/telegram/requests/'+r.id+'/claim',{token:u.token,data:{code:r.code}})));
 assert.equal(results.filter(r=>r.status===200).length,1);assert.equal(results.filter(r=>r.status===409).length,1);
 }finally{s.close();}
});

test('password login grants a short-lived, same-session automatic Telegram request', async()=>{
 const s=service();try{
   const linked=(await register(s)).data;
   const foreign=(await register(s,'bob','')).data;
   await s.call('/v1/account/telegram',{token:linked.token,method:'PUT',data:tgProfile});
   await s.call('/v1/account/telegram',{token:foreign.token,method:'PUT',data:tgProfile});
   const login=async()=> (await s.call('/v1/auth/login',{
     data:{username:'alice',password:'test-password',automaticTelegram:true},
   })).data;
   const requester=await login(),another=await login();
   const root='/v1/account/telegram',requests=root+'/requests';
   const grant=requester.telegramGrant;
   assert.ok(grant.expires<=Math.floor(Date.now()/1000)+600);
   assert.equal((await s.call('/v1/account',{token:grant.token})).status,401);
   assert.equal((await s.call(root,{token:linked.token})).data.automaticLinking,true);
   for(const [token,proof] of [[requester.token,requester.token],[another.token,grant.token],[foreign.token,grant.token]]){
     assert.equal((await s.call(requests,{token,data:{link:tgLink,grant:proof}})).status,403);
   }
   const created=await s.call(requests,{token:requester.token,data:{link:tgLink,grant:grant.token}});
   assert.equal(created.status,200);
   assert.equal(created.data.automatic,true);
   assert.equal(created.data.code,undefined);
   assert.deepEqual((await s.call(requests,{token:linked.token})).data.requests,[]);
   const listing=(await s.call(requests+'/automatic',{token:linked.token})).data.requests;
   assert.deepEqual(listing,[{id:created.data.id,expires:created.data.expires,automatic:true}]);
   assert.deepEqual((await s.call(requests+'/automatic',{token:requester.token})).data.requests,[]);
   assert.deepEqual((await s.call(requests+'/automatic',{token:foreign.token})).data.requests,[]);
   const path=requests+'/'+created.data.id,proof={automatic:true,userId:tgProfile.userId};
   assert.equal((await s.call(path+'/claim',{token:requester.token,data:proof})).status,409);
   assert.equal((await s.call(path+'/claim',{token:foreign.token,data:proof})).status,404);
   assert.equal((await s.call(path+'/claim',{token:linked.token,data:{automatic:true,userId:123}})).status,403);
   const responses=await Promise.all([linked,another].map(device=>s.call(path+'/claim',{token:device.token,data:proof})));
   assert.equal(responses.filter(r=>r.status===200).length,1);
   const winner=[linked,another][responses.findIndex(r=>r.status===200)];
   assert.equal(responses.find(r=>r.status===200).data.link,tgLink);
   assert.equal((await s.call(path+'/complete',{token:winner.token,data:{ok:true}})).status,200);
   assert.equal((await s.call(path,{token:requester.token})).data.state,'approved');
   assert.equal(s.stores.get('account-registry').db.prepare('SELECT value FROM telegram_links WHERE id=?').get(created.data.id).value,'');
 }finally{s.close();}
});

test('password recovery retains the Telegram profile and requires re-linking for automatic access', async()=>{
 const s=service();try{
   const a=(await register(s)).data,root='/v1/account/telegram';
   await s.call(root,{token:a.token,method:'PUT',data:tgProfile});
   const recovered=await s.call('/v1/auth/recover',{
     data:{username:'alice',recoveryCode:a.recoveryCode,newPassword:'changed-password'},
   });
   assert.equal(recovered.status,200);
   assert.equal(recovered.data.telegramGrant,undefined);
   const login=(await s.call('/v1/auth/login',{
     data:{username:'alice',password:'changed-password',automaticTelegram:true},
   })).data;
   const profile=await s.call(root,{token:login.token});
   assert.deepEqual(profile.data.profile,tgProfile);
   assert.equal(profile.data.automaticLinking,false);
   assert.equal((await s.call(root+'/requests',{
     token:login.token,data:{link:tgLink,grant:login.telegramGrant.token},
   })).status,403);
   assert.equal((await s.call(root+'/requests',{token:login.token,data:{link:tgLink}})).status,200);
 }finally{s.close();}
});

test('credential fingerprint registration and selective device revocation are account-scoped',async()=>{
 const s=service();try{
 const first=(await register(s)).data;
 const second=(await s.call('/v1/auth/login',{data:{username:'alice',password:'test-password'}})).data;
 const other=(await register(s,'bob','')).data;
 const fingerprint='a'.repeat(64);
 const pin=(token,value)=>s.call('/v1/account/sync-key',{method:'PUT',token,data:{fingerprint:value}});
 assert.equal((await pin(first.token,fingerprint)).status,200);
 assert.equal((await pin(second.token,'b'.repeat(64))).status,400);
 assert.equal((await pin(second.token,fingerprint)).status,200);
 assert.equal((await pin(other.token,'b'.repeat(64))).status,200);
 const devices=await s.call('/v1/account/devices',{token:first.token});
 assert.equal(devices.data.devices.length,2);
 const target=devices.data.devices.find(device=>!device.current);
 assert.equal((await s.call('/v1/account/devices',{method:'DELETE',token:other.token,data:{id:target.id}})).status,200);
 assert.equal((await s.call('/v1/account',{token:second.token})).status,200);
 assert.equal((await s.call('/v1/account/devices',{method:'DELETE',token:first.token,data:{id:target.id}})).status,200);
 assert.equal((await s.call('/v1/sync',{token:second.token,data:{cursor:0,ops:{}}})).status,401);
 assert.equal((await s.call('/v1/account/devices',{token:first.token})).data.devices.length,1);
 }finally{s.close();}
});

test('legacy listening rooms keep host control and let guests listen', async () => {
 const s = service();
 try {
   const host = (await register(s)).data;
   const guest = (await register(s, 'bob', '')).data;
   const initial = {queue:['-100:7','-100:8'],index:0,position:6100,playing:true};
   const created = await s.call('/v1/listen', {token:host.token,data:initial});
   assert.equal(created.status, 201);
   assert.match(created.data.code, /^[a-f0-9]{20}$/);
   const path = '/v1/listen/' + created.data.code;
   assert.equal((await s.call(path)).data.canControl, false);
   const joined = await s.call(path, {token:guest.token});
   assert.equal(joined.data.host, false);
   assert.deepEqual(joined.data.state.queue, initial.queue);
   assert.equal(joined.data.state.position, 6100);
   assert.equal((await s.call(path, {token:guest.token,method:'PUT',data:initial})).status, 403);
   assert.equal((await s.call(path, {token:host.token,method:'PUT',data:{...initial,queue:['C:/private.mp3']}})).status, 400);
   const next = {queue:['-100:8','-100:9'],index:0,position:200,playing:false};
   assert.equal((await s.call(path, {token:host.token,method:'PUT',data:next})).status, 200);
   const current = (await s.call(path, {token:guest.token})).data.state;
   assert.deepEqual(current.queue,next.queue);
   assert.equal(current.position,next.position);
   assert.equal(current.playing,false);
   assert.equal((await s.call(path, {token:guest.token,method:'DELETE'})).status, 403);
   assert.equal((await s.call(path, {token:host.token,method:'DELETE'})).status, 200);
   assert.equal((await s.call(path, {token:guest.token})).status, 404);
 } finally { s.close(); }
});

test('shared listening rooms accept guest reads and serialize signed-in controls', async () => {
 const s = service();
 try {
   const host = (await register(s)).data;
   const listener = (await register(s, 'bob', '')).data;
   const initial = {queue:['-100:7','-100:8'],index:0,position:100,playing:true};
   const request = {...initial,sharedControls:true};
   assert.equal((await s.call('/v1/listen',{data:request})).status,401);
   const created = await s.call('/v1/listen',{token:host.token,data:request});
   assert.equal(created.status,201);
   assert.equal(created.data.state.revision,0);
   const path = '/v1/listen/' + created.data.code;
   const guest = await s.call(path);
   assert.equal(guest.status,200);
   assert.equal(guest.data.canControl,false);
   assert.deepEqual(guest.data.state.queue,initial.queue);
   assert.equal((await s.call(path,{token:listener.token})).data.canControl,true);
   const put = (token, data) => s.call(path,{method:'PUT',token,data});
   const paused = {...initial,playing:false,revision:0};
   assert.equal((await put(undefined,paused)).status,401);
   assert.equal((await put(s.env.AURALIS_SYNC_KEY,paused)).status,401);
   const spoofed = await worker.fetch(new Request('https://sync.example'+path,{
     method:'PUT',headers:{'X-Auralis-Session':'a'.repeat(64)},
     body:JSON.stringify(paused),
   }),s.env);
   assert.equal(spoofed.status,401);
   assert.equal((await s.call(path,{method:'DELETE'})).status,401);
   assert.equal((await s.call(path,{method:'DELETE',token:listener.token})).status,403);

   const stopped = await put(listener.token,paused);
   assert.equal(stopped.data.state.playing,false);
   assert.equal(stopped.data.state.revision,1);
   const outdated = await put(host.token,{...initial,revision:0});
   assert.equal(outdated.data.conflict,true);
   assert.deepEqual(outdated.data.state,stopped.data.state);
   const played = await put(host.token,{...initial,index:1,position:0,revision:1});
   assert.equal(played.data.state.playing,true);
   assert.equal(played.data.state.index,1);
   assert.equal(played.data.state.revision,2);
   await s.call('/v1/auth/logout',{token:listener.token,data:{}});
   assert.equal((await s.call(path,{token:listener.token})).data.canControl,false);
   assert.equal((await put(listener.token,{...paused,revision:2})).status,401);
   assert.equal((await s.call(path,{token:host.token,method:'DELETE'})).status,200);
   assert.equal((await s.call(path)).status,404);
 } finally { s.close(); }
});

test('artist merges and AutoMix stay hidden from older clients', async () => {
 const s = service();
 try {
   const client = (await register(s)).data;
   const mergeKey = JSON.stringify(['portable','artistMerge','merge-1']);
   const mixKey = JSON.stringify(['portable','app','autoMix']);
   const result = await s.call('/v1/sync', {token:client.token,data:{
     cursor:0,portableV1:true,artistMergesV1:true,
     ops:{
       [mergeKey]:{...record,value:{target:'Artist A',aliases:['Artist B']}},
       [mixKey]:{...record,value:{v:true}},
     },
   }});
   assert.equal(result.status,200);
   assert.equal(result.data.artistMergesV1,true);
   assert.deepEqual(result.data.records[mergeKey].value.aliases,['Artist B']);
   const old = await s.call('/v1/sync', {token:client.token,data:{cursor:0,ops:{},portableV1:true}});
   assert.equal(old.status,200);
   assert.equal(old.data.records[mergeKey],undefined);
   assert.equal(old.data.records[mixKey],undefined);
   const undo = await s.call('/v1/sync', {token:client.token,data:{
     cursor:result.data.cursor,portableV1:true,artistMergesV1:true,
     ops:{[mergeKey]:{...record,value:null,clock:2}},
   }});
   assert.equal(undo.data.records[mergeKey].value,null);
 } finally { s.close(); }
});
