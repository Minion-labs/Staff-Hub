/* Staff Hub online: connects the page to Supabase (database + sign-in).
   Only the publishable key is here. It is meant to be public: the
   database's own access rules decide what each signed-in person can see. */
(function(){
  const SB_URL='https://eavpilslfzesvtpypvkj.supabase.co';
  const SB_KEY='sb_publishable_6nuNsjvbGJJPbDQE4mXFvg_d4ZMGt5x';
  // Hidden sign-in addresses: employee 1042 signs in as 1042-0@<this>. No mail is ever sent.
  const SIGNIN_DOMAIN='minion-labs.github.io'; // a real web address with no mail server, so nothing is ever delivered

  // Downloads (PDF report, backups, CSV) save straight to the device
  if(!window.claude){
    const saver={save:async({filename,data})=>{
      const blob=data instanceof Blob?data:new Blob([data]);
      const a=document.createElement('a');a.href=URL.createObjectURL(blob);a.download=filename||'download';
      document.body.appendChild(a);a.click();setTimeout(()=>{URL.revokeObjectURL(a.href);a.remove()},1500);
    }};
    window.claude={use:async k=>k==='downloads'?saver:null};
  }

  if(!window.supabase||!window.supabase.createClient){window.SH_CLOUD=null;return}
  const sb=window.supabase.createClient(SB_URL,SB_KEY,{auth:{persistSession:true,autoRefreshToken:true,storageKey:'staff-hub-auth'}});

  // Staff Hub's collections and the key column of each table
  const T={employees:'eid',linkcodes:'eid',leave:'id',decisions:'id',changelog:'id',config:'id',showrooms:'id',sales:'id',targets:'id',reasons:'id'};
  const clone=o=>o==null?o:JSON.parse(JSON.stringify(o));
  const denied=e=>e&&(e.code==='42501'||/permission denied|JWT/i.test(e.message||''));
  const fail=e=>{const x=new Error(e&&e.message||'Not saved');x.code=denied(e)||(e&&/row-level security/i.test(e.message||''))?'invalid_argument':(e&&e.code)||'error';return x};

  // Live updates: every view re-reads after each save here, when the
  // page comes back into view, and every 30 seconds.
  const subs=new Set();
  const notify=t=>subs.forEach(s=>{if(!t||s.table===t||(t==='employees'&&s.table==='logins'))s.run()});
  setInterval(()=>{if(!document.hidden)notify()},30000);
  window.addEventListener('focus',()=>notify());
  document.addEventListener('visibilitychange',()=>{if(!document.hidden)notify()});

  async function fetchAll(t){
    if(t==='logins'){ // who has finished their first sign-in
      const {data,error}=await sb.from('employees').select('eid,user_id').not('user_id','is',null);
      if(error){if(denied(error))return [];throw error}
      return data.map(r=>({id:r.eid,data:{linked:true}}));
    }
    if(!T[t])return [];
    let out=[];
    for(let from=0;;from+=1000){
      const {data,error}=await sb.from(t).select(T[t]+',data').order(T[t]).range(from,from+999);
      if(error){if(denied(error))return [];throw error}
      out=out.concat(data.map(r=>({id:r[T[t]],data:r.data})));
      if(data.length<1000)break;
    }
    return out;
  }
  async function fetchOne(t,id){
    if(!T[t])return null;
    const {data,error}=await sb.from(t).select('data').eq(T[t],id).maybeSingle();
    if(error){if(denied(error))return null;throw error}
    return data?data.data:null;
  }
  const snap=(id,d)=>({id,exists:d!=null,data:()=>d==null?undefined:clone(d)});
  function watch(t,load,next,err){
    let seq=0,last=null;
    const run=async()=>{const my=++seq;try{const v=await load();if(my!==seq)return;const k=JSON.stringify(v);if(k===last)return;last=k;next(v)}catch(e){if(err)err(e)}};
    const s={table:t,run};subs.add(s);run();return()=>subs.delete(s);
  }
  function ref(p){
    const i=p.indexOf('/'),t=p.slice(0,i),id=p.slice(i+1);
    return{
      get:async()=>snap(id,await fetchOne(t,id)),
      set:async d=>{
        if(!T[t])return;
        const row={[T[t]]:id,data:clone(d)};if(t==='linkcodes')row.fails=0;
        const {error}=await sb.from(t).upsert(row);if(error)throw fail(error);notify(t);
      },
      update:async d=>{
        const cur=await fetchOne(t,id);if(cur==null)throw fail({message:'missing',code:'invalid_argument'});
        const {error}=await sb.from(t).update({data:Object.assign(cur,clone(d))}).eq(T[t],id);if(error)throw fail(error);notify(t);
      },
      delete:async()=>{if(!T[t])return;const {error}=await sb.from(t).delete().eq(T[t],id);if(error)throw fail(error);notify(t)},
      onSnapshot(next,err){return watch(t,()=>fetchOne(t,id),d=>next(snap(id,d)),err)}
    };
  }
  function query(t,f){
    return{
      where:(k,op,v)=>query(t,[...f,[k,v]]),
      doc:id=>ref(t+'/'+id),
      onSnapshot(next,err){
        return watch(t,async()=>(await fetchAll(t)).filter(r=>f.every(([k,v])=>r.data&&r.data[k]===v)),
          rows=>{const docs=rows.map(r=>snap(r.id,r.data));next({docs,size:docs.length,empty:!docs.length})},err);
      }
    };
  }

  const emailFor=n=>n+'@'+SIGNIN_DOMAIN;
  async function loginName(no){const {data,error}=await sb.rpc('login_name',{p_emp_no:no});if(error)throw error;return data}

  window.SH_CLOUD={
    sb,
    store:{doc:ref,collection:c=>query(c,[])},
    notify,
    async session(){const {data}=await sb.auth.getSession();return data&&data.session||null},
    // Sign in with employee number + password. If the "password" is a valid
    // first sign-in code instead, says so, so the page can ask for a new password.
    async signIn(no,pw){
      const n=await loginName(no);if(!n)return {ok:false};
      const {data,error}=await sb.auth.signInWithPassword({email:emailFor(n),password:pw});
      if(!error&&data&&data.session)return {ok:true};
      const {data:isCode}=await sb.rpc('check_first_code',{p_emp_no:no,p_code:pw.trim()});
      return {ok:false,firstCode:isCode===true};
    },
    // First sign-in: make the account with the chosen password, then link it to the staff record
    async firstPassword(no,code,pw){
      const n=await loginName(no);if(!n)throw new Error('nomatch');
      let {data,error}=await sb.auth.signUp({email:emailFor(n),password:pw});
      if(error&&/already|exists|registered/i.test(error.message||''))({data,error}=await sb.auth.signInWithPassword({email:emailFor(n),password:pw}));
      if(error)throw error;
      if(!data||!data.session)throw new Error('nosession');
      const {data:eid,error:e2}=await sb.rpc('claim_account',{p_emp_no:no,p_code:code});
      if(e2||!eid){await sb.auth.signOut();throw new Error('claim')}
      return eid;
    },
    async signOut(){try{await sb.auth.signOut()}catch(e){}},
    // HR: unlink someone's sign-in and issue a fresh first sign-in code
    async resetSignIn(eid){const {data,error}=await sb.rpc('reset_sign_in',{p_eid:eid});if(error)throw error;notify();return data}
  };
})();
