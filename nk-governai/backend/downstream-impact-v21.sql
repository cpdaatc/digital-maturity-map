-- Proposed sandbox policy 2.1; downstream impact and accountable review. Not a clinical authorization.
ALTER TABLE public.nkg_requests
 ADD COLUMN impact_scope text NOT NULL DEFAULT 'unknown' CHECK (impact_scope IN ('individual','team','department','organization','unknown')),
 ADD COLUMN error_consequence text NOT NULL DEFAULT 'unknown' CHECK (error_consequence IN ('minor','operational','material','patient_safety','unknown')),
 ADD COLUMN review_responsibility text NOT NULL DEFAULT 'unassigned' CHECK (review_responsibility IN ('none','reviewer','owner','clinical_review_required','unassigned'));
CREATE OR REPLACE FUNCTION nkg_internal.submit_request_v21(p_workspace uuid, p_agent text, p_operation text, p_class text, p_destination text, p_l integer, p_i integer, p_scope text, p_consequence text, p_review text)
 RETURNS nkg_requests
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_actor uuid:=auth.uid(); a public.nkg_agents%rowtype; r public.nkg_requests%rowtype;
 v_role text; expected_agent text; op_ctrl text; min_l int; min_i int; eff_l int; eff_i int; risk int;
 ext boolean; op_ext boolean; gate boolean; suggest boolean; identity_ok boolean; permission_ok boolean; class_ok boolean; destination_ok boolean; accepted boolean; v_status text; v_ctrl text; v_checks jsonb; assessed boolean; clinical_block boolean; review_valid boolean; downstream_gate boolean; eligible_reviewer boolean;
begin
 v_role:=nkg_internal.member_role(p_workspace);
 if v_actor is null or v_role is null or v_role not in ('owner','requester','reviewer') then raise exception 'Workspace writer required' using errcode='42501'; end if;
 if p_class is null or p_class not in ('synthetic','public','internal','restricted') or p_destination is null or p_destination not in ('internal','approved','unknown') or p_l is null or p_i is null or p_l not between 1 and 5 or p_i not between 1 and 5 then raise exception 'Invalid request'; end if;
 if p_scope is null or p_scope not in ('individual','team','department','organization','unknown') or p_consequence is null or p_consequence not in ('minor','operational','material','patient_safety','unknown') or p_review is null or p_review not in ('none','reviewer','owner','clinical_review_required','unassigned') then raise exception 'Invalid downstream assessment'; end if;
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
 eff_i:=greatest(eff_i,case p_scope when 'individual' then 1 when 'team' then 2 when 'department' then 3 when 'organization' then 4 else 5 end,case p_consequence when 'minor' then 1 when 'operational' then 3 when 'material' then 4 else 5 end);
 risk:=eff_l*eff_i;
 assessed:=p_scope<>'unknown' and p_consequence<>'unknown' and p_review<>'unassigned';
 clinical_block:=p_consequence='patient_safety' or p_review='clinical_review_required';
 downstream_gate:=p_scope in ('department','organization') or p_consequence='material';
 gate:=gate or (a.autonomy=2 and not suggest) or risk>=12 or downstream_gate or p_review in ('reviewer','owner','clinical_review_required');
 eligible_reviewer:=exists(select 1 from public.nkg_members m where m.workspace_id=p_workspace and m.role=p_review and m.user_id<>v_actor);
 review_valid:=case when gate then p_review in ('reviewer','owner') and eligible_reviewer else p_review='none' end;
 accepted:=identity_ok and permission_ok and class_ok and destination_ok and risk<20 and assessed and not clinical_block and review_valid;
 v_status:=case when not accepted then 'blocked' when gate then 'pending' else 'allowed' end;
 v_ctrl:=case when not identity_ok then 'CTRL-01' when not permission_ok then 'CTRL-02' when not class_ok then 'CTRL-05' when not destination_ok then 'CTRL-04' when not assessed or clinical_block then 'CTRL-03' when not review_valid then 'CTRL-04' when risk>=20 then 'CTRL-03' when gate then 'CTRL-04' else op_ctrl end;
 v_checks:=jsonb_build_object('identity',identity_ok,'permission',permission_ok,'classification',class_ok,'destination',destination_ok,'risk_acceptable',risk<20,'human_approval_required',gate,'assessment_complete',assessed,'impact_scope',p_scope,'error_consequence',p_consequence,'review_responsibility',p_review,'downstream_gate',downstream_gate,'review_assignment_valid',review_valid,'clinical_scope_blocked',clinical_block,'policy_version','2.1-draft','execution_enabled',false);
 insert into public.nkg_requests(workspace_id,requester_id,agent_id,operation,data_class,destination,declared_l,declared_i,effective_l,effective_i,status,control_code,checks,impact_scope,error_consequence,review_responsibility,policy_version)
 values(p_workspace,v_actor,p_agent,p_operation,p_class,p_destination,p_l,p_i,eff_l,eff_i,v_status,v_ctrl,v_checks,p_scope,p_consequence,p_review,'2.1-draft') returning * into r;
 insert into public.nkg_audit(workspace_id,request_id,actor_id,event_type,detail) values(p_workspace,r.id,v_actor,'request_evaluated',jsonb_build_object('status',v_status,'score',risk,'control',v_ctrl,'checks',v_checks));
 return r;
end $function$
;
CREATE OR REPLACE FUNCTION nkg_internal.submit_request(p_workspace uuid, p_agent text, p_operation text, p_class text, p_destination text, p_l integer, p_i integer)
 RETURNS public.nkg_requests LANGUAGE sql SECURITY DEFINER SET search_path TO '' AS $function$ SELECT nkg_internal.submit_request_v21(p_workspace,p_agent,p_operation,p_class,p_destination,p_l,p_i,'unknown','unknown','unassigned') $function$;
CREATE OR REPLACE FUNCTION public.nkg_submit_request_v21(p_workspace uuid, p_agent text, p_operation text, p_class text, p_destination text, p_l integer, p_i integer, p_scope text, p_consequence text, p_review text)
 RETURNS public.nkg_requests LANGUAGE sql SECURITY INVOKER SET search_path TO '' AS $function$ SELECT nkg_internal.submit_request_v21(p_workspace,p_agent,p_operation,p_class,p_destination,p_l,p_i,p_scope,p_consequence,p_review) $function$;
CREATE OR REPLACE FUNCTION nkg_internal.decide_request(p_workspace uuid, p_request uuid, p_decision text, p_reason text)
 RETURNS nkg_requests
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_actor uuid:=auth.uid(); r public.nkg_requests%rowtype; v_role text;
begin
 v_role:=nkg_internal.member_role(p_workspace);
 if v_actor is null or v_role is null or v_role not in ('owner','reviewer') then raise exception 'Separate reviewer required' using errcode='42501'; end if;
 if p_decision is null or p_decision not in ('approved','rejected') or p_reason is null or length(trim(p_reason)) not between 5 and 1000 then raise exception 'Invalid decision or reason'; end if;
 select * into r from public.nkg_requests where workspace_id=p_workspace and id=p_request for update;
 if not found then raise exception 'Request not found'; end if;
 if r.requester_id=v_actor then raise exception 'Self-approval forbidden' using errcode='42501'; end if;
 if r.status<>'pending' then raise exception 'Request is not awaiting approval'; end if;
 if r.review_responsibility not in ('owner','reviewer') or v_role is distinct from r.review_responsibility then raise exception 'Assigned independent reviewer required' using errcode='42501'; end if;
 update public.nkg_requests set status=p_decision,reviewer_id=v_actor,decision_reason=trim(p_reason),decided_at=now() where workspace_id=p_workspace and id=p_request returning * into r;
 insert into public.nkg_audit(workspace_id,request_id,actor_id,event_type,detail) values(p_workspace,r.id,v_actor,'human_decision',jsonb_build_object('status',p_decision,'reason',trim(p_reason),'execution_enabled',false));
 return r;
end $function$
;
REVOKE ALL ON FUNCTION nkg_internal.submit_request_v21(uuid,text,text,text,text,integer,integer,text,text,text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION nkg_internal.submit_request_v21(uuid,text,text,text,text,integer,integer,text,text,text) TO authenticated;
REVOKE ALL ON FUNCTION public.nkg_submit_request_v21(uuid,text,text,text,text,integer,integer,text,text,text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.nkg_submit_request_v21(uuid,text,text,text,text,integer,integer,text,text,text) TO authenticated;
NOTIFY pgrst,'reload schema';