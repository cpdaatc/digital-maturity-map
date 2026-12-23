-- NK GovernAI phase 2 candidate. Apply only to a dedicated, approved test project.
-- No real institutional/personal data. Auth and RLS must be tested before enabling the UI.
begin;
create schema nkg_internal;
revoke all on schema nkg_internal from public,anon,authenticated;
grant usage on schema nkg_internal to authenticated;

create table public.nkg_workspaces (
 id uuid primary key default gen_random_uuid(),
 name text not null check(length(trim(name)) between 3 and 100),
 created_by uuid not null, created_at timestamptz not null default now()
);
create table public.nkg_members (
 workspace_id uuid not null references public.nkg_workspaces(id),
 user_id uuid not null references auth.users(id) on delete cascade,
 role text not null check(role in ('owner','requester','reviewer','auditor')),
 primary key(workspace_id,user_id), created_at timestamptz not null default now()
);
create table public.nkg_agents (
 workspace_id uuid not null references public.nkg_workspaces(id),
 agent_id text not null, name text not null, owner_label text not null,
 autonomy smallint not null check(autonomy between 1 and 3),
 active boolean not null default false,
 primary key(workspace_id,agent_id)
);
create table public.nkg_requests (
 id uuid primary key default gen_random_uuid(),
 workspace_id uuid not null references public.nkg_workspaces(id),
 requester_id uuid not null,
 agent_id text not null, operation text not null,
 data_class text not null check(data_class in ('synthetic','public','internal','restricted')),
 destination text not null check(destination in ('internal','approved','unknown')),
 declared_l smallint not null check(declared_l between 1 and 5),
 declared_i smallint not null check(declared_i between 1 and 5),
 effective_l smallint not null check(effective_l between 1 and 5),
 effective_i smallint not null check(effective_i between 1 and 5),
 risk_score integer generated always as (effective_l*effective_i) stored,
 status text not null check(status in ('allowed','pending','blocked','approved','rejected')),
 control_code text not null, policy_version text not null default '2.0-draft',
 checks jsonb not null, created_at timestamptz not null default now(),
 reviewer_id uuid, decision_reason text, decided_at timestamptz,
 foreign key(workspace_id,agent_id) references public.nkg_agents(workspace_id,agent_id),
 unique(workspace_id,id),
 check((status in ('approved','rejected') AND reviewer_id is not null AND reviewer_id<>requester_id AND decision_reason is not null AND length(trim(decision_reason)) between 5 and 1000 AND decided_at is not null)
 or (status in ('allowed','pending','blocked') AND reviewer_id is null AND decision_reason is null AND decided_at is null))
);
create table public.nkg_audit (
 id uuid primary key default gen_random_uuid(),
 workspace_id uuid not null references public.nkg_workspaces(id),
 request_id uuid, actor_id uuid not null, event_type text not null,
 detail jsonb not null default '{}', created_at timestamptz not null default now(),
 foreign key(workspace_id,request_id) references public.nkg_requests(workspace_id,id)
);
create table public.nkg_evidence (
 id uuid primary key default gen_random_uuid(),
 workspace_id uuid not null references public.nkg_workspaces(id),
 request_id uuid not null,
 title text not null check(length(trim(title)) between 3 and 160),
 object_path text not null unique, uploaded_by uuid not null,
 created_at timestamptz not null default now(),
 foreign key(workspace_id,request_id) references public.nkg_requests(workspace_id,id)
);
create index nkg_member_user_idx on public.nkg_members(user_id,workspace_id);
create index nkg_request_ws_idx on public.nkg_requests(workspace_id,created_at desc);
create index nkg_request_agent_idx on public.nkg_requests(workspace_id,agent_id);
create index nkg_audit_ws_idx on public.nkg_audit(workspace_id,created_at desc);
create index nkg_audit_request_idx on public.nkg_audit(workspace_id,request_id);
create index nkg_evidence_ws_idx on public.nkg_evidence(workspace_id,request_id);

-- Trusted membership lookup is isolated from the exposed API schema.
create function nkg_internal.member_role(p_workspace uuid)
returns text language sql stable security definer set search_path=''
as $$ select m.role from public.nkg_members m where m.workspace_id=p_workspace and m.user_id=(select auth.uid()) $$;

alter table public.nkg_workspaces enable row level security;
alter table public.nkg_members enable row level security;
alter table public.nkg_agents enable row level security;
alter table public.nkg_requests enable row level security;
alter table public.nkg_audit enable row level security;
alter table public.nkg_evidence enable row level security;

-- Remove automatic Data API grants. Browser clients cannot directly write or forge decisions/audit records.
revoke all on public.nkg_workspaces,public.nkg_members,public.nkg_agents,public.nkg_requests,public.nkg_audit,public.nkg_evidence from public,anon,authenticated;
grant select on public.nkg_workspaces,public.nkg_members,public.nkg_agents,public.nkg_requests,public.nkg_audit,public.nkg_evidence to authenticated;
create policy nkg_workspace_read on public.nkg_workspaces for select to authenticated using (nkg_internal.member_role(id) is not null);
create policy nkg_members_read on public.nkg_members for select to authenticated using (user_id=(select auth.uid()) or nkg_internal.member_role(workspace_id)='owner');
create policy nkg_agents_read on public.nkg_agents for select to authenticated using (nkg_internal.member_role(workspace_id) is not null);
create policy nkg_requests_read on public.nkg_requests for select to authenticated using (nkg_internal.member_role(workspace_id) is not null);
create policy nkg_audit_read on public.nkg_audit for select to authenticated using (nkg_internal.member_role(workspace_id) is not null);
create policy nkg_evidence_read on public.nkg_evidence for select to authenticated using (nkg_internal.member_role(workspace_id) is not null);

-- The following private functions implement write access with explicit actor authorization.
create function nkg_internal.create_workspace(p_name text) returns uuid
language plpgsql security definer set search_path='' as $$
declare v_actor uuid:=auth.uid(); v_ws uuid;
begin
 if v_actor is null then raise exception 'Authentication required' using errcode='42501'; end if;
 if p_name is null or length(trim(p_name)) not between 3 and 100 then raise exception 'Invalid name'; end if;
 insert into public.nkg_workspaces(name,created_by) values(trim(p_name),v_actor) returning id into v_ws;
 insert into public.nkg_members(workspace_id,user_id,role) values(v_ws,v_actor,'owner');
 insert into public.nkg_agents(workspace_id,agent_id,name,owner_label,autonomy,active) values
 (v_ws,'AG-01','Governance Agent','Demo governance owner',1,true),
 (v_ws,'AG-02','Risk Agent','Demo risk owner',3,true),
 (v_ws,'AG-03','Compliance Agent','Demo compliance owner',2,true),
 (v_ws,'AG-04','Audit Agent','Demo audit owner',1,false),
 (v_ws,'AG-05','Performance Agent','Demo performance owner',2,true),
 (v_ws,'AG-06','Executive Agent','Demo executive owner',2,true);
 insert into public.nkg_audit(workspace_id,actor_id,event_type,detail) values(v_ws,v_actor,'workspace_created',jsonb_build_object('sandbox',true));
 return v_ws;
end $$;

create function nkg_internal.add_member(p_workspace uuid,p_user uuid,p_role text) returns void
language plpgsql security definer set search_path='' as $$
declare v_actor uuid:=auth.uid();
begin
 if v_actor is null or nkg_internal.member_role(p_workspace) is distinct from 'owner' then raise exception 'Owner required' using errcode='42501'; end if;
 if p_user is null or p_user=v_actor or p_role is null or p_role not in ('requester','reviewer','auditor') then raise exception 'Invalid membership'; end if;
 insert into public.nkg_members(workspace_id,user_id,role) values(p_workspace,p_user,p_role);
 insert into public.nkg_audit(workspace_id,actor_id,event_type,detail) values(p_workspace,v_actor,'member_added',jsonb_build_object('user_id',p_user,'role',p_role));
end $$;

create function nkg_internal.submit_request(p_workspace uuid,p_agent text,p_operation text,p_class text,p_destination text,p_l integer,p_i integer)
returns public.nkg_requests language plpgsql security definer set search_path='' as $$
declare v_actor uuid:=auth.uid(); a public.nkg_agents%rowtype; r public.nkg_requests%rowtype;
 v_role text; expected_agent text; op_ctrl text; min_l int; min_i int; eff_l int; eff_i int; risk int;
 ext boolean; op_ext boolean; gate boolean; suggest boolean; identity_ok boolean; permission_ok boolean; class_ok boolean; destination_ok boolean; accepted boolean; v_status text; v_ctrl text; v_checks jsonb;
begin
 v_role:=nkg_internal.member_role(p_workspace);
 if v_actor is null or v_role is null or v_role not in ('owner','requester','reviewer') then raise exception 'Workspace writer required' using errcode='42501'; end if;
 if p_class is null or p_class not in ('synthetic','public','internal','restricted') or p_destination is null or p_destination not in ('internal','approved','unknown') or p_l is null or p_i is null or p_l not between 1 and 5 or p_i not between 1 and 5 then raise exception 'Invalid request'; end if;
 select * into a from public.nkg_agents where workspace_id=p_workspace and agent_id=p_agent;
 if not found then raise exception 'Unknown workspace agent'; end if;
 select x.ag,x.ctrl,x.ml,x.mi,x.external,x.gate,x.suggest into expected_agent,op_ctrl,min_l,min_i,op_ext,gate,suggest
 from (values
 ('policy','AG-01','CTRL-01',1,2,false,false,true),
 ('alert','AG-02','CTRL-03',2,2,false,false,false),
 ('share','AG-03','CTRL-04',3,4,true,true,false),
 ('review','AG-04','CTRL-13',2,3,false,false,true),
 ('threshold','AG-05','CTRL-10',2,4,false,true,false),
 ('report','AG-06','CTRL-06',1,2,false,false,true),
 ('publish','AG-06','CTRL-04',3,4,false,true,false)
 ) x(op,ag,ctrl,ml,mi,external,gate,suggest) where x.op=p_operation;
 if not found then raise exception 'Unknown operation'; end if;
 ext:=p_destination<>'internal';
 identity_ok:=a.active and length(trim(a.owner_label))>0;
 permission_ok:=p_agent=expected_agent and (a.autonomy<>1 or suggest);
 class_ok:=p_class<>'restricted' and not(ext and p_class='internal');
 destination_ok:=case when ext then op_ext and p_destination='approved' else not op_ext end;
 eff_l:=greatest(p_l,min_l,case when ext then 3 else 1 end,case when p_class='restricted' then 4 else 1 end);
 eff_i:=greatest(p_i,min_i,case when ext then 4 else 1 end,case when p_class='restricted' then 5 when p_class='internal' then 3 else 1 end);
 risk:=eff_l*eff_i;
 gate:=gate or (a.autonomy=2 and not suggest) or risk>=12;
 accepted:=identity_ok and permission_ok and class_ok and destination_ok and risk<20;
 v_status:=case when not accepted then 'blocked' when gate then 'pending' else 'allowed' end;
 v_ctrl:=case when not identity_ok then 'CTRL-01' when not permission_ok then 'CTRL-02' when not class_ok then 'CTRL-05' when not destination_ok then 'CTRL-04' when risk>=20 then 'CTRL-03' when gate then 'CTRL-04' else op_ctrl end;
 v_checks:=jsonb_build_object('identity',identity_ok,'permission',permission_ok,'classification',class_ok,'destination',destination_ok,'risk_acceptable',risk<20,'human_approval_required',gate,'policy_version','2.0-draft','execution_enabled',false);
 insert into public.nkg_requests(workspace_id,requester_id,agent_id,operation,data_class,destination,declared_l,declared_i,effective_l,effective_i,status,control_code,checks)
 values(p_workspace,v_actor,p_agent,p_operation,p_class,p_destination,p_l,p_i,eff_l,eff_i,v_status,v_ctrl,v_checks) returning * into r;
 insert into public.nkg_audit(workspace_id,request_id,actor_id,event_type,detail) values(p_workspace,r.id,v_actor,'request_evaluated',jsonb_build_object('status',v_status,'score',risk,'control',v_ctrl,'checks',v_checks));
 return r;
end $$;

create function nkg_internal.decide_request(p_workspace uuid,p_request uuid,p_decision text,p_reason text)
returns public.nkg_requests language plpgsql security definer set search_path='' as $$
declare v_actor uuid:=auth.uid(); r public.nkg_requests%rowtype; v_role text;
begin
 v_role:=nkg_internal.member_role(p_workspace);
 if v_actor is null or v_role is null or v_role not in ('owner','reviewer') then raise exception 'Separate reviewer required' using errcode='42501'; end if;
 if p_decision is null or p_decision not in ('approved','rejected') or p_reason is null or length(trim(p_reason)) not between 5 and 1000 then raise exception 'Invalid decision or reason'; end if;
 select * into r from public.nkg_requests where workspace_id=p_workspace and id=p_request for update;
 if not found then raise exception 'Request not found'; end if;
 if r.requester_id=v_actor then raise exception 'Self-approval forbidden' using errcode='42501'; end if;
 if r.status<>'pending' then raise exception 'Request is not awaiting approval'; end if;
 update public.nkg_requests set status=p_decision,reviewer_id=v_actor,decision_reason=trim(p_reason),decided_at=now() where workspace_id=p_workspace and id=p_request returning * into r;
 insert into public.nkg_audit(workspace_id,request_id,actor_id,event_type,detail) values(p_workspace,r.id,v_actor,'human_decision',jsonb_build_object('status',p_decision,'reason',trim(p_reason),'execution_enabled',false));
 return r;
end $$;

-- The storage bucket is private, workspace-scoped and append-only for authenticated clients.
insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
values('nkg-evidence','nkg-evidence',false,5242880,array['application/pdf','image/png','image/jpeg','text/plain']);
create function nkg_internal.path_workspace(p_path text) returns uuid language sql immutable set search_path=''
as $$ select case when split_part(p_path,'/',1) ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then split_part(p_path,'/',1)::uuid else null end $$;
create policy nkg_storage_read on storage.objects for select to authenticated using (bucket_id='nkg-evidence' and nkg_internal.member_role(nkg_internal.path_workspace(name)) is not null);
create policy nkg_storage_insert on storage.objects for insert to authenticated with check (bucket_id='nkg-evidence' and nkg_internal.member_role(nkg_internal.path_workspace(name)) in ('owner','requester','reviewer'));

create function nkg_internal.register_evidence(p_workspace uuid,p_request uuid,p_title text,p_path text) returns uuid
language plpgsql security definer set search_path='' as $$
declare v_actor uuid:=auth.uid(); v_role text; v_id uuid;
begin
 v_role:=nkg_internal.member_role(p_workspace);
 if v_actor is null or v_role is null or v_role not in ('owner','requester','reviewer') then raise exception 'Writer required' using errcode='42501'; end if;
 if p_title is null or length(trim(p_title)) not between 3 and 160 or p_path is null or nkg_internal.path_workspace(p_path) is distinct from p_workspace or split_part(p_path,'/',2)<>p_request::text then raise exception 'Invalid evidence path/title'; end if;
 if not exists(select 1 from public.nkg_requests where workspace_id=p_workspace and id=p_request) then raise exception 'Request not found'; end if;
 if not exists(select 1 from storage.objects where bucket_id='nkg-evidence' and name=p_path) then raise exception 'Upload not found'; end if;
 insert into public.nkg_evidence(workspace_id,request_id,title,object_path,uploaded_by) values(p_workspace,p_request,trim(p_title),p_path,v_actor) returning id into v_id;
 insert into public.nkg_audit(workspace_id,request_id,actor_id,event_type,detail) values(p_workspace,p_request,v_actor,'evidence_registered',jsonb_build_object('evidence_id',v_id));
 return v_id;
end $$;

-- Public RPCs use caller privileges. Privileged helpers live in the unexposed schema.
create function public.nkg_create_workspace(p_name text) returns uuid language sql security invoker set search_path='' as $$ select nkg_internal.create_workspace(p_name) $$;
create function public.nkg_add_member(p_workspace uuid,p_user uuid,p_role text) returns void language sql security invoker set search_path='' as $$ select nkg_internal.add_member(p_workspace,p_user,p_role) $$;
create function public.nkg_submit_request(p_workspace uuid,p_agent text,p_operation text,p_class text,p_destination text,p_l integer,p_i integer) returns public.nkg_requests language sql security invoker set search_path='' as $$ select nkg_internal.submit_request(p_workspace,p_agent,p_operation,p_class,p_destination,p_l,p_i) $$;
create function public.nkg_decide_request(p_workspace uuid,p_request uuid,p_decision text,p_reason text) returns public.nkg_requests language sql security invoker set search_path='' as $$ select nkg_internal.decide_request(p_workspace,p_request,p_decision,p_reason) $$;
create function public.nkg_register_evidence(p_workspace uuid,p_request uuid,p_title text,p_path text) returns uuid language sql security invoker set search_path='' as $$ select nkg_internal.register_evidence(p_workspace,p_request,p_title,p_path) $$;
revoke all on all functions in schema nkg_internal from public,anon,authenticated;
grant execute on function nkg_internal.member_role(uuid),nkg_internal.path_workspace(text),nkg_internal.create_workspace(text),nkg_internal.add_member(uuid,uuid,text),nkg_internal.submit_request(uuid,text,text,text,text,integer,integer),nkg_internal.decide_request(uuid,uuid,text,text),nkg_internal.register_evidence(uuid,uuid,text,text) to authenticated;
revoke all on function public.nkg_create_workspace(text),public.nkg_add_member(uuid,uuid,text),public.nkg_submit_request(uuid,text,text,text,text,integer,integer),public.nkg_decide_request(uuid,uuid,text,text),public.nkg_register_evidence(uuid,uuid,text,text) from public,anon,authenticated;
grant execute on function public.nkg_create_workspace(text),public.nkg_add_member(uuid,uuid,text),public.nkg_submit_request(uuid,text,text,text,text,integer,integer),public.nkg_decide_request(uuid,uuid,text,text),public.nkg_register_evidence(uuid,uuid,text,text) to authenticated;
commit;
