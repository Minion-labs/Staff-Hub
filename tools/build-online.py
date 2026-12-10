import sys
src, out = sys.argv[1], sys.argv[2]
s = open(src, encoding='utf-8').read()

def rep(old, new, count=1):
    global s
    n = s.count(old)
    if n != count:
        raise SystemExit(f'expected {count} match(es), found {n}: {old[:90]!r}')
    s = s.replace(old, new)

# 1. Load Supabase + the cloud layer before the app's own script
rep('<script>\n', '<script src="vendor/supabase.js"></script>\n<script src="cloud.js"></script>\n<script>\n', 1)

# 2. Start-up: use Supabase for the hub (staff, leave, settings)
rep("""  }else{
    hdb=localStore();hubMode='local';ID.isOwner=false;ID.isAdmin=false;""",
"""  }else if(window.SH_CLOUD){
    // Online version: data in Supabase; the role on the staff record decides what is shown
    hdb=SH_CLOUD.store;hubMode='local';ID.isOwner=false;ID.isAdmin=false;
    let ses=null;try{ses=await SH_CLOUD.session()}catch(e){}
    ID.uid=ses&&ses.user&&ses.user.id||null;ID.signedOut=!ID.uid;
  }else{
    hdb=localStore();hubMode='local';ID.isOwner=false;ID.isAdmin=false;""")

# 3. Start-up: use Supabase for showroom sales too
rep("""  if(d){
    db=d;store.mode='db';
    try{store.canUpload=u?await u.canEdit():true}catch(e){store.canUpload=true}
    try{store.uid=u?await u.id():null}catch(e){}""",
"""  const cloud=!d&&window.SH_CLOUD;
  if(d||cloud){
    db=d||SH_CLOUD.store;store.mode='db';
    if(cloud){store.canUpload=false;try{const ses=await SH_CLOUD.session();store.uid=ses&&ses.user&&ses.user.id||null}catch(e){}}
    else{
    try{store.canUpload=u?await u.canEdit():true}catch(e){store.canUpload=true}
    try{store.uid=u?await u.id():null}catch(e){}
    }""")

# 4. Sign-in screen: no "set up" stage online (the first Administrator is made in Supabase)
rep("function loginStage(){return LOGIN.stage==='newpass'?'newpass':Object.keys(LV.logins).length?'signin':'setup'}",
    "function loginStage(){return LOGIN.stage==='newpass'?'newpass':(window.SH_CLOUD||Object.keys(LV.logins).length)?'signin':'setup'}")
rep("const ready=LV.loaded.emp&&LV.loaded.logins;$('loginForm').hidden=!ready;$('lgReset').hidden=!ready||!Object.keys(LV.logins).length;",
    "const ready=window.SH_CLOUD?true:(LV.loaded.emp&&LV.loaded.logins);$('loginForm').hidden=!ready;$('lgReset').hidden=!!window.SH_CLOUD||!ready||!Object.keys(LV.logins).length;")
rep("$('lgIntro').textContent='Welcome, '+(empName(LOGIN.eid)||'')+'. Your first sign-in code worked.",
    "$('lgIntro').textContent='Welcome'+(empName(LOGIN.eid)?', '+empName(LOGIN.eid):'')+'. Your first sign-in code worked.")

# 5. Passwords: at least 8 characters (matches the Supabase setting)
rep('at least 6 characters', 'at least 8 characters', 3)
rep("if(pw.length<6){", "if(pw.length<8){")

# 6. Sign-in form: online sign-in through Supabase
rep("""  e.preventDefault();const st=loginStage(),msg=$('lgMsg'),pw=$('lgPass').value,pw2=$('lgPass2').value,btn=$('lgBtn');
""",
"""  e.preventDefault();const st=loginStage(),msg=$('lgMsg'),pw=$('lgPass').value,pw2=$('lgPass2').value,btn=$('lgBtn');
  if(window.SH_CLOUD){
    const why=err=>err&&err.message&&!/^(nomatch|nosession|claim)$/.test(err.message)?' ('+err.message+')':'';
    const no=normNo($('lgUser').value);
    const fail=t=>{msg.textContent=t||'That employee number and password don’t match. Check with HR if you’ve forgotten them.';btn.disabled=false};
    if(st==='newpass'){
      if(pw.length<8)return fail('The password needs at least 8 characters.');
      if(pw!==pw2)return fail('The two passwords don’t match.');
      btn.disabled=true;msg.textContent='Saving…';
      try{await SH_CLOUD.firstPassword(LOGIN.no,LOGIN.code,pw);location.hash='#home';location.reload()}
      catch(err){fail('That didn’t work. Ask HR for a new first sign-in code.'+why(err))}
      return;
    }
    if(!no||!pw)return fail();
    btn.disabled=true;msg.textContent='Signing in…';
    try{
      const r=await SH_CLOUD.signIn(no,pw);
      if(r.ok){location.hash='#home';location.reload();return}
      if(r.firstCode){LOGIN.stage='newpass';LOGIN.no=no;LOGIN.code=pw.trim();LOGIN.shown=null;btn.disabled=false;renderLogin();$('lgPass').focus();return}
      fail();
    }catch(err){fail('Couldn’t reach the Staff Hub. Check your internet connection and try again.'+why(err))}
    return;
  }
""")

# 7. Sign out
rep("$('signOut').addEventListener('click',()=>{if(hubMode!=='local'){openSignOutInfo();return}try{sessionStorage.removeItem(SESSION_KEY)}catch(e){}",
    "$('signOut').addEventListener('click',async()=>{if(hubMode!=='local'){openSignOutInfo();return}if(window.SH_CLOUD)await SH_CLOUD.signOut();try{sessionStorage.removeItem(SESSION_KEY)}catch(e){}")

# 8. HR "Reset password": unlink the sign-in and issue a fresh code in Supabase
rep("try{await hdb.doc('logins/'+id).delete();await hdb.doc('linkcodes/'+id).set({code:codeGen()});",
    "try{if(window.SH_CLOUD)await SH_CLOUD.resetSignIn(id);else{await hdb.doc('logins/'+id).delete();await hdb.doc('linkcodes/'+id).set({code:codeGen()})}")

open(out, 'w', encoding='utf-8').write(s)
print('ok', len(s))
