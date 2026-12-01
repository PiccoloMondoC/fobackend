--
-- PostgreSQL database dump
--

-- Dumped from database version 17.5 (Debian 17.5-1.pgdg110+1)
-- Dumped by pg_dump version 17.5 (Debian 17.5-1.pgdg110+1)

SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET transaction_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

--
-- Name: public; Type: SCHEMA; Schema: -; Owner: -
--

-- *not* creating schema, since initdb creates it


--
-- Name: btree_gist; Type: EXTENSION; Schema: -; Owner: -
--

CREATE EXTENSION IF NOT EXISTS btree_gist WITH SCHEMA public;


--
-- Name: EXTENSION btree_gist; Type: COMMENT; Schema: -; Owner: -
--

COMMENT ON EXTENSION btree_gist IS 'support for indexing common datatypes in GiST';


--
-- Name: citext; Type: EXTENSION; Schema: -; Owner: -
--

CREATE EXTENSION IF NOT EXISTS citext WITH SCHEMA public;


--
-- Name: EXTENSION citext; Type: COMMENT; Schema: -; Owner: -
--

COMMENT ON EXTENSION citext IS 'data type for case-insensitive character strings';


--
-- Name: pgcrypto; Type: EXTENSION; Schema: -; Owner: -
--

CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA public;


--
-- Name: EXTENSION pgcrypto; Type: COMMENT; Schema: -; Owner: -
--

COMMENT ON EXTENSION pgcrypto IS 'cryptographic functions';


--
-- Name: uuid-ossp; Type: EXTENSION; Schema: -; Owner: -
--

CREATE EXTENSION IF NOT EXISTS "uuid-ossp" WITH SCHEMA public;


--
-- Name: EXTENSION "uuid-ossp"; Type: COMMENT; Schema: -; Owner: -
--

COMMENT ON EXTENSION "uuid-ossp" IS 'generate universally unique identifiers (UUIDs)';


--
-- Name: assert_administrative_consistency(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.assert_administrative_consistency(subject uuid) RETURNS void
    LANGUAGE plpgsql
    AS $$
	DECLARE
		appointment_level TEXT;
		appointment_status TEXT;
		mismatched INTEGER;
		primary_matches BOOLEAN;
	BEGIN
		IF subject IS NULL THEN
			RETURN;
		END IF;

		SELECT aa.level, aa.status
		INTO appointment_level, appointment_status
		FROM public.administrative_appointments aa
		WHERE aa.user_id = subject;

		SELECT COUNT(*)
		INTO mismatched
		FROM public.user_role_assignments ura
		JOIN public.roles r ON r.id = ura.role_id
		WHERE ura.user_id = subject
		  AND ura.deleted_at IS NULL
		  AND r.name IN ('super_admin', 'admin')
		  AND (
			appointment_status IS DISTINCT FROM 'active'
			OR appointment_level IS DISTINCT FROM r.name::text
		  );

		IF mismatched > 0 THEN
			RAISE EXCEPTION 'administrative role assignment has no matching active appointment'
				USING ERRCODE = 'SG003';
		END IF;

		IF appointment_status = 'active' THEN
			SELECT EXISTS (
				SELECT 1
				FROM public.user_role_assignments ura
				JOIN public.roles r ON r.id = ura.role_id
				JOIN public.users u ON u.id = ura.user_id
				WHERE ura.user_id = subject
				  AND ura.deleted_at IS NULL
				  AND ura.is_primary = TRUE
				  AND r.name::text = appointment_level
				  AND u.deleted_at IS NULL
			)
			INTO primary_matches;

			IF NOT primary_matches THEN
				RAISE EXCEPTION 'active administrative appointment is not carried by the primary role'
					USING ERRCODE = 'SG003';
			END IF;
		END IF;
	END;
	$$;


--
-- Name: assert_installation_consistency(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.assert_installation_consistency() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
	DECLARE installed BOOLEAN; rooted BOOLEAN; genesis BOOLEAN;
	BEGIN
	 SELECT EXISTS(SELECT 1 FROM public.platform_installation) INTO installed;
	 SELECT EXISTS(SELECT 1 FROM public.root_super_admin) INTO rooted;
	 SELECT EXISTS(SELECT 1 FROM public.root_succession_events WHERE succession_generation = 1) INTO genesis;
	 IF installed IS DISTINCT FROM rooted OR installed IS DISTINCT FROM genesis THEN
	   RAISE EXCEPTION 'installation and Root must commit together' USING ERRCODE = 'SG006';
	 END IF;
	 IF EXISTS(SELECT 1 FROM public.platform_bootstrap_claims WHERE status = 'completed') AND NOT EXISTS (
	   SELECT 1 FROM public.platform_installation pi JOIN public.platform_bootstrap_claims c ON c.id = pi.bootstrap_claim_id
	   WHERE c.status = 'completed' AND c.completed_user_id = pi.original_bootstrap_user_id
	 ) THEN
	   RAISE EXCEPTION 'completed claim requires installation' USING ERRCODE = 'SG006';
	 END IF;
	 IF installed AND EXISTS(SELECT 1 FROM public.platform_bootstrap_claims WHERE status = 'pending') THEN
	   RAISE EXCEPTION 'installed system cannot retain pending bootstrap' USING ERRCODE = 'SG006';
	 END IF;
	 RETURN NULL;
	END;
	$$;


--
-- Name: assert_maintenance_transition(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.assert_maintenance_transition() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
DECLARE e public.site_maintenance_transitions%ROWTYPE; d jsonb; v bigint; ok boolean;
BEGIN
 IF TG_TABLE_NAME='site_maintenance_state' THEN
  SELECT * INTO e FROM public.site_maintenance_transitions WHERE version=NEW.version AND transaction_id=txid_current();
  IF e.id IS NULL OR e.before_state<>OLD.document OR e.after_state<>NEW.document THEN
   RAISE EXCEPTION 'maintenance transition evidence missing' USING ERRCODE='SG008'; END IF;
 ELSE
  e:=NEW;
 END IF;
 SELECT version,document INTO v,d FROM public.site_maintenance_state WHERE singleton;
 IF v IS DISTINCT FROM e.version OR d IS DISTINCT FROM e.after_state OR e.transaction_id<>txid_current() THEN
  RAISE EXCEPTION 'maintenance transition does not match state' USING ERRCODE='SG008'; END IF;
 CASE e.operation
 WHEN 'publish' THEN ok:=e.before_state->'announcement'='null'::jsonb AND e.after_state->'announcement'<>'null'::jsonb AND e.before_state-'announcement'=e.after_state-'announcement';
 WHEN 'update' THEN ok:=e.before_state->'announcement'<>'null'::jsonb AND e.after_state->'announcement'<>'null'::jsonb AND e.before_state#>>'{announcement,id}'<>e.after_state#>>'{announcement,id}' AND e.before_state-'announcement'=e.after_state-'announcement';
 WHEN 'cancel' THEN ok:=e.before_state->'announcement'<>'null'::jsonb AND e.after_state->'announcement'='null'::jsonb AND e.before_state-'announcement'=e.after_state-'announcement';
 WHEN 'activate' THEN ok:=NOT (e.before_state->>'active')::boolean AND (e.after_state->>'active')::boolean AND e.before_state->'announcement'=e.after_state->'announcement';
 WHEN 'restore' THEN ok:=(e.before_state->>'active')::boolean AND NOT (e.after_state->>'active')::boolean AND (e.after_state->'announcement'='null'::jsonb OR e.before_state->'announcement'=e.after_state->'announcement');
 WHEN 'engineering_restore' THEN ok:=(e.before_state->>'active')::boolean AND NOT (e.after_state->>'active')::boolean AND e.before_state->'announcement'=e.after_state->'announcement' AND jsonb_typeof(e.evidence)='object' AND e.evidence ?& ARRAY['plan_digest','approval'];
 ELSE ok:=false;
 END CASE;
 IF ok IS DISTINCT FROM true THEN RAISE EXCEPTION 'invalid maintenance transition' USING ERRCODE='SG008'; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.audit_logs l JOIN public.actions a ON a.id=l.action_id JOIN public.entity_types t ON t.id=l.entity_type_id
 WHERE l.entity_id=e.id::text AND l.outcome='succeeded' AND a.name='site_maintenance_'||e.operation AND t.name='site_maintenance'
 AND l.user_id IS NOT DISTINCT FROM e.actor_id AND l.context->>'mechanism'=e.mechanism) THEN
  RAISE EXCEPTION 'maintenance success audit missing' USING ERRCODE='SG008'; END IF;
 RETURN NULL;
END; $$;


--
-- Name: assert_offering_beta_capacity(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.assert_offering_beta_capacity() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
DECLARE fo UUID; cap INTEGER; taken BIGINT; engagement UUID;
BEGIN
 IF TG_TABLE_NAME='user_future_offering_engagements' THEN
  IF TG_OP='DELETE' THEN fo:=OLD.future_offering_id; ELSE fo:=NEW.future_offering_id; END IF;
 ELSE
  IF TG_OP='DELETE' THEN engagement:=OLD.engagement_id; ELSE engagement:=NEW.engagement_id; END IF;
  SELECT future_offering_id INTO fo FROM user_future_offering_engagements WHERE id=engagement;
 END IF;
 SELECT seats INTO cap FROM future_offering_beta_capacity WHERE future_offering_id=fo;
 IF cap IS NULL THEN RETURN NULL; END IF;
 SELECT COALESCE(sum(COALESCE(s.quantity,1)),0) INTO taken
 FROM user_future_offering_engagement_action_selections s
 JOIN user_future_offering_engagements e ON e.id=s.engagement_id
 JOIN merchant_future_offering_engagement_options o ON o.id=s.engagement_option_id
 JOIN engagement_actions a ON a.id=o.engagement_action_id
 WHERE e.future_offering_id=fo AND e.deleted_at IS NULL AND e.engagement_status IN ('active','muted') AND a.code='beta';
 IF taken>cap THEN RAISE EXCEPTION 'Beta seat declaration would be exceeded' USING ERRCODE='23514'; END IF;
 RETURN NULL;
END; $$;


--
-- Name: assert_root_continuity(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.assert_root_continuity() RETURNS trigger
    LANGUAGE plpgsql
    AS $_$
DECLARE e public.root_continuity_events%ROWTYPE; n INTEGER; hi INTEGER; lo INTEGER; candidate UUID;
BEGIN
 SELECT * INTO e FROM public.root_continuity_events WHERE transaction_id=txid_current();
 IF e.id IS NULL OR e.after_state IS DISTINCT FROM public.root_continuity_state() OR NOT EXISTS(
 SELECT 1 FROM public.audit_logs a JOIN public.actions ac ON ac.id=a.action_id JOIN public.entity_types et ON et.id=a.entity_type_id
 WHERE a.entity_id=e.id::text AND a.user_id IS NOT DISTINCT FROM e.actor_id AND ac.name='root_continuity' AND et.name='root_super_admin' AND a.outcome='succeeded') THEN
 RAISE EXCEPTION 'continuity change must commit with matching evidence and audit' USING ERRCODE='SG007'; END IF;
 IF e.operation IN ('recovery','consultant_grant','consultant_revoke') AND (
 COALESCE(e.evidence->'approval'->>'cio_signature','') !~ '^[0-9a-f]{128}$' OR
 COALESCE(e.evidence->'approval'->>'cio_key_fingerprint','') !~ '^[0-9a-f]{64}$' OR
 (e.operation='recovery' AND (COALESCE(e.evidence->'approval'->>'board_signature','') !~ '^[0-9a-f]{128}$' OR COALESCE(e.evidence->'approval'->>'board_key_fingerprint','') !~ '^[0-9a-f]{64}$'))) THEN
 RAISE EXCEPTION 'operator ceremony requires recorded verified approvals' USING ERRCODE='SG007'; END IF;
 IF TG_TABLE_NAME='root_honorary_standing' THEN
 IF NOT EXISTS(SELECT 1 FROM public.root_succession_events l JOIN public.root_transfer_evidence te ON te.ledger_id=l.id
 WHERE l.succession_generation=NEW.succession_generation AND l.predecessor_user_id=NEW.user_id AND te.ceremony_id=e.id AND te.departure_without_conflict) THEN
 RAISE EXCEPTION 'honorary standing requires non-conflict departure evidence' USING ERRCODE='SG007'; END IF;
 END IF;
 IF e.operation NOT IN ('accept','recovery','consultant_grant','consultant_revoke') AND e.actor_id IS DISTINCT FROM (SELECT user_id FROM public.root_super_admin WHERE singleton) THEN
 RAISE EXCEPTION 'incumbent authority required' USING ERRCODE='SG007'; END IF;
 IF e.operation='accept' AND e.actor_id IS DISTINCT FROM (SELECT user_id FROM public.root_super_admin WHERE singleton) THEN
 RAISE EXCEPTION 'successor must accept personally' USING ERRCODE='SG007'; END IF;
 SELECT count(*),min(rank),max(rank) INTO n,lo,hi FROM public.root_successor_designations;
 IF n>3 OR (n>0 AND (lo<>1 OR hi<>n)) THEN RAISE EXCEPTION 'successor ranks must be contiguous' USING ERRCODE='SG007'; END IF;
 IF EXISTS(SELECT 1 FROM public.root_successor_designations d JOIN public.root_super_admin r ON d.user_id=r.user_id)
 OR EXISTS(SELECT 1 FROM public.root_co_holder c JOIN public.root_super_admin r ON c.user_id=r.user_id)
 OR EXISTS(SELECT 1 FROM public.root_co_holder c JOIN public.root_successor_designations d ON c.user_id=d.user_id) THEN
 RAISE EXCEPTION 'serving Root standings must be distinct' USING ERRCODE='SG007'; END IF;
 FOR candidate IN SELECT user_id FROM public.root_co_holder UNION SELECT user_id FROM public.root_successor_designations LOOP PERFORM public.validate_root_account(candidate); END LOOP;
 IF EXISTS(SELECT 1 FROM public.root_succession_proposals p WHERE p.status='pending' AND NOT EXISTS(
 SELECT 1 FROM public.root_super_admin r JOIN public.root_co_holder c ON c.user_id=p.successor_id WHERE r.user_id=p.incumbent_id AND r.succession_generation=p.generation)) THEN
 RAISE EXCEPTION 'pending proposal requires current incumbent and appointed co-Root' USING ERRCODE='SG007'; END IF;
 IF e.operation IN ('accept','recovery') AND NOT EXISTS(
 SELECT 1 FROM public.root_super_admin r JOIN public.root_succession_events l ON l.succession_generation=r.succession_generation
 JOIN public.root_transfer_evidence te ON te.ledger_id=l.id WHERE te.ceremony_id=e.id AND
 ((e.operation='accept' AND l.mechanism='voluntary_transfer' AND EXISTS(SELECT 1 FROM public.root_succession_proposals p WHERE p.id=te.proposal_id AND p.status='accepted' AND p.incumbent_id=l.predecessor_user_id AND p.successor_id=l.successor_user_id AND p.generation+1=l.succession_generation AND p.resolved_at<p.expires_at))
 OR (e.operation='recovery' AND l.mechanism='emergency_succession' AND te.proposal_id IS NULL))) THEN
 RAISE EXCEPTION 'transfer evidence does not establish current Root' USING ERRCODE='SG007'; END IF;
 RETURN NULL;
END; $_$;


--
-- Name: assert_root_ledger_continuity(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.assert_root_ledger_continuity() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
 IF NEW.mechanism<>'bootstrap' AND NOT EXISTS(
 SELECT 1 FROM public.root_transfer_evidence te JOIN public.root_continuity_events e ON e.id=te.ceremony_id
 JOIN public.root_super_admin r ON r.succession_generation=NEW.succession_generation AND r.user_id=NEW.successor_user_id
 WHERE te.ledger_id=NEW.id AND e.transaction_id=txid_current()) THEN
 RAISE EXCEPTION 'new ledger generation requires completed continuity evidence' USING ERRCODE='SG007'; END IF;
 RETURN NULL;
END; $$;


--
-- Name: check_administrative_consistency(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.check_administrative_consistency() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
	BEGIN
		IF TG_OP IN ('UPDATE', 'DELETE') THEN
			PERFORM public.assert_administrative_consistency(OLD.user_id);
		END IF;

		IF TG_OP = 'INSERT'
		   OR (TG_OP = 'UPDATE' AND NEW.user_id IS DISTINCT FROM OLD.user_id) THEN
			PERFORM public.assert_administrative_consistency(NEW.user_id);
		END IF;

		RETURN NULL;
	END;
	$$;


--
-- Name: check_administrative_consistency_for_account(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.check_administrative_consistency_for_account() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
	BEGIN
		PERFORM public.assert_administrative_consistency(NEW.id);
		RETURN NULL;
	END;
	$$;


--
-- Name: enforce_commerce_route_event_integrity(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.enforce_commerce_route_event_integrity() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
	DECLARE
		v_route_future_offering_id UUID;
	BEGIN
		SELECT future_offering_id
		INTO v_route_future_offering_id
		FROM public.commerce_routes
		WHERE id = NEW.route_id
		AND deleted_at IS NULL
		AND is_active = TRUE;

		IF NOT FOUND THEN
			RAISE EXCEPTION
				'commerce route "%" does not exist, is deleted, or is inactive',
				NEW.route_id;
		END IF;

		IF NEW.future_offering_id <> v_route_future_offering_id THEN
			RAISE EXCEPTION
				'commerce route event future offering "%" does not match route future offering "%"',
				NEW.future_offering_id,
				v_route_future_offering_id;
		END IF;

		RETURN NEW;
	END;
	$$;


--
-- Name: enforce_commerce_route_future_offering_ownership(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.enforce_commerce_route_future_offering_ownership() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
	DECLARE
		v_merchant_id UUID;
	BEGIN
		SELECT merchant_id
		INTO v_merchant_id
		FROM public.merchant_future_offerings
		WHERE id = NEW.future_offering_id
		AND deleted_at IS NULL;

		IF NOT FOUND THEN
			RAISE EXCEPTION
				'future offering "%" does not exist or is deleted',
				NEW.future_offering_id;
		END IF;

		IF NEW.merchant_id <> v_merchant_id THEN
			RAISE EXCEPTION
				'commerce route merchant "%" does not match future offering merchant "%"',
				NEW.merchant_id,
				v_merchant_id;
		END IF;

		RETURN NEW;
	END;
	$$;


--
-- Name: enforce_lowercase_user_handle(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.enforce_lowercase_user_handle() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
	BEGIN
		IF NEW.user_handle IS NOT NULL THEN
			NEW.user_handle := LOWER(NEW.user_handle);
		END IF;
		RETURN NEW;
	END;
	$$;


--
-- Name: enforce_merchant_billable_event_source_identity(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.enforce_merchant_billable_event_source_identity() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
	DECLARE
		v_merchant_id UUID;
		v_future_offering_id UUID;
	BEGIN
		IF TG_OP = 'UPDATE' AND (
			NEW.merchant_id IS DISTINCT FROM OLD.merchant_id
			OR NEW.future_offering_id IS DISTINCT FROM OLD.future_offering_id
			OR NEW.future_offering_event_id IS DISTINCT FROM OLD.future_offering_event_id
			OR NEW.billing_period_id IS DISTINCT FROM OLD.billing_period_id
			OR NEW.engagement_event_id IS DISTINCT FROM OLD.engagement_event_id
			OR NEW.billable_event_type IS DISTINCT FROM OLD.billable_event_type
			OR NEW.gross_event_value IS DISTINCT FROM OLD.gross_event_value
			OR NEW.currency IS DISTINCT FROM OLD.currency
			OR NEW.occurred_at IS DISTINCT FROM OLD.occurred_at
		) THEN
			RAISE EXCEPTION
				'merchant billable event commercial source identity is immutable'
				USING
					ERRCODE = '23514',
					CONSTRAINT = 'chk_merchant_billable_events_source_identity';
		END IF;

		IF TG_OP = 'UPDATE' THEN
			RETURN NEW;
		END IF;

		IF NEW.future_offering_event_id IS NOT NULL THEN
			SELECT
				mfo.merchant_id,
				mfoe.future_offering_id
			INTO
				v_merchant_id,
				v_future_offering_id
			FROM merchant_future_offerings_events AS mfoe
			JOIN merchant_future_offerings AS mfo
				ON mfo.id = mfoe.future_offering_id
			WHERE mfoe.id = NEW.future_offering_event_id;

		ELSIF NEW.billing_period_id IS NOT NULL THEN
			SELECT
				mfo.merchant_id,
				mfobp.future_offering_id
			INTO
				v_merchant_id,
				v_future_offering_id
			FROM merchant_future_offering_billing_periods AS mfobp
			JOIN merchant_future_offerings AS mfo
				ON mfo.id = mfobp.future_offering_id
			WHERE mfobp.id = NEW.billing_period_id;

		ELSIF NEW.engagement_event_id IS NOT NULL THEN
			SELECT
				mfo.merchant_id,
				mfo.id
			INTO
				v_merchant_id,
				v_future_offering_id
			FROM user_future_offering_engagement_events AS utee
			JOIN user_future_offering_engagements AS ute
				ON ute.id = utee.engagement_id
			JOIN merchant_future_offerings AS mfo
				ON mfo.future_offering_id = ute.future_offering_id
			WHERE utee.id = NEW.engagement_event_id;

		ELSE
			RAISE EXCEPTION
				'merchant billable event requires exactly one authoritative source'
				USING
					ERRCODE = '23514',
					CONSTRAINT = 'chk_merchant_billable_events_source_count';
		END IF;

		IF v_merchant_id IS NULL OR v_future_offering_id IS NULL THEN
			RAISE EXCEPTION
				'merchant billable event authoritative source could not be resolved'
				USING
					ERRCODE = '23503';
		END IF;

		IF NEW.merchant_id <> v_merchant_id THEN
			RAISE EXCEPTION
				'merchant billable event merchant does not match authoritative source merchant'
				USING
					ERRCODE = '23514',
					CONSTRAINT = 'chk_merchant_billable_events_source_identity';
		END IF;

		NEW.future_offering_id := v_future_offering_id;

		RETURN NEW;
	END;
	$$;


--
-- Name: enforce_user_engagement_action_selection_integrity(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.enforce_user_engagement_action_selection_integrity() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
	DECLARE
		v_engagement_future_offering_id UUID;
		v_option_future_offering_id UUID;
		v_group_id UUID;
		v_quantity_enabled BOOLEAN;
		v_min_quantity INTEGER;
		v_max_quantity INTEGER;
		v_option_is_active BOOLEAN;
		v_group_is_active BOOLEAN;
		v_group_max_selections INTEGER;
		v_group_selection_count INTEGER;
	BEGIN
		/*
		* Lock the owning consumer engagement so concurrent selection changes
		* for the same engagement serialize through one durable row.
		*/
		SELECT future_offering_id
		INTO v_engagement_future_offering_id
		FROM user_future_offering_engagements
		WHERE id = NEW.engagement_id
		FOR UPDATE;

		IF NOT FOUND THEN
			RAISE EXCEPTION
				'consumer engagement % does not exist',
				NEW.engagement_id
				USING ERRCODE = '23503';
		END IF;

		/*
		* Resolve the authoritative merchant Engagement Action configuration.
		*/
		SELECT
			future_offering_id,
			engagement_action_group_id,
			quantity_enabled,
			min_quantity,
			max_quantity,
			is_active
		INTO
			v_option_future_offering_id,
			v_group_id,
			v_quantity_enabled,
			v_min_quantity,
			v_max_quantity,
			v_option_is_active
		FROM merchant_future_offering_engagement_options
		WHERE id = NEW.engagement_option_id;

		IF NOT FOUND THEN
			RAISE EXCEPTION
				'engagement option % does not exist',
				NEW.engagement_option_id
				USING ERRCODE = '23503';
		END IF;

		IF v_engagement_future_offering_id
			IS DISTINCT FROM v_option_future_offering_id THEN
			RAISE EXCEPTION
				'consumer engagement and engagement option must belong to the same future offering'
				USING ERRCODE = '23514';
		END IF;

		IF v_option_is_active = FALSE THEN
			RAISE EXCEPTION
				'consumer cannot select an inactive engagement option'
				USING ERRCODE = '23514';
		END IF;

		/*
		* Quantity must agree with the merchant's authoritative configuration.
		*/
		IF v_quantity_enabled = FALSE THEN
			IF NEW.quantity IS NOT NULL THEN
				RAISE EXCEPTION
					'quantity must be absent when quantity is disabled for the engagement option'
					USING ERRCODE = '23514';
			END IF;
		ELSE
			IF NEW.quantity IS NULL THEN
				RAISE EXCEPTION
					'quantity is required when quantity is enabled for the engagement option'
					USING ERRCODE = '23514';
			END IF;

			IF NEW.quantity < v_min_quantity THEN
				RAISE EXCEPTION
					'quantity is below the permitted minimum for the engagement option'
					USING ERRCODE = '23514';
			END IF;

			IF v_max_quantity IS NOT NULL
				AND NEW.quantity > v_max_quantity THEN
				RAISE EXCEPTION
					'quantity exceeds the permitted maximum for the engagement option'
					USING ERRCODE = '23514';
			END IF;
		END IF;

		/*
		* Resolve the owning group and its current selection ceiling.
		*/
		SELECT
			max_selections,
			is_active
		INTO
			v_group_max_selections,
			v_group_is_active
		FROM merchant_future_offering_engagement_action_groups
		WHERE id = v_group_id
			AND future_offering_id = v_option_future_offering_id;

		IF NOT FOUND THEN
			RAISE EXCEPTION
				'engagement option does not have a valid engagement action group'
				USING ERRCODE = '23514';
		END IF;

		IF v_group_is_active = FALSE THEN
			RAISE EXCEPTION
				'consumer cannot select an engagement action from an inactive group'
				USING ERRCODE = '23514';
		END IF;

		/*
		* NULL means that every available action in the group may be selected.
		* Otherwise enforce the merchant-configured ceiling.
		*/
		IF v_group_max_selections IS NOT NULL THEN
			SELECT COUNT(*)
			INTO v_group_selection_count
			FROM user_future_offering_engagement_action_selections AS selection
			JOIN merchant_future_offering_engagement_options AS option
				ON option.id = selection.engagement_option_id
			WHERE selection.engagement_id = NEW.engagement_id
				AND option.engagement_action_group_id = v_group_id
				AND (
					TG_OP <> 'UPDATE'
					OR selection.id <> OLD.id
				);

			IF v_group_selection_count >= v_group_max_selections THEN
				RAISE EXCEPTION
					'engagement action group selection maximum has been reached'
					USING ERRCODE = '23514';
			END IF;
		END IF;

		RETURN NEW;
	END;
	$$;


--
-- Name: guard_merchant_registration(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.guard_merchant_registration() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
    BEGIN
      IF TG_OP = 'UPDATE' THEN
        IF NEW.id IS DISTINCT FROM OLD.id OR
           NEW.principal_user_id IS DISTINCT FROM OLD.principal_user_id OR
           NEW.created_at IS DISTINCT FROM OLD.created_at OR
           NEW.revision <> OLD.revision + 1 OR
           (OLD.registration_status = 'completed' AND
             (NEW.registration_status <> 'completed' OR
              NEW.merchant_id IS DISTINCT FROM OLD.merchant_id OR
              NEW.completed_at IS DISTINCT FROM OLD.completed_at)) THEN
          RAISE EXCEPTION USING ERRCODE='23514', MESSAGE='invalid registration transition';
        END IF;
      END IF;
      IF NEW.registration_status = 'completed' AND NOT EXISTS (
        SELECT 1 FROM merchant_accounts a WHERE a.merchant_id=NEW.merchant_id
        AND a.principal_user_id=NEW.principal_user_id
      ) THEN
        RAISE EXCEPTION USING ERRCODE='23514', MESSAGE='invalid registration ownership';
      END IF;
      RETURN NEW;
    END $$;


--
-- Name: is_root_super_admin(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.is_root_super_admin(candidate uuid) RETURNS boolean
    LANGUAGE sql STABLE
    AS $$
		SELECT EXISTS (
			SELECT 1 FROM public.root_super_admin WHERE user_id = candidate
		);
	$$;


--
-- Name: lock_offering_before_engagement(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.lock_offering_before_engagement() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
DECLARE fo UUID;
BEGIN
 IF TG_OP='DELETE' THEN fo:=OLD.future_offering_id; ELSE fo:=NEW.future_offering_id; END IF;
 IF TG_OP='UPDATE' AND NEW.future_offering_id IS DISTINCT FROM OLD.future_offering_id THEN
  RAISE EXCEPTION 'engagement offering identity is immutable' USING ERRCODE='23514';
 END IF;
 PERFORM 1 FROM merchant_future_offerings WHERE id=fo FOR UPDATE;
 IF TG_OP='DELETE' THEN RETURN OLD; END IF; RETURN NEW;
END; $$;


--
-- Name: lock_offering_before_selection(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.lock_offering_before_selection() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
DECLARE fo UUID; engagement UUID;
BEGIN
 IF TG_OP='DELETE' THEN engagement:=OLD.engagement_id; ELSE engagement:=NEW.engagement_id; END IF;
 SELECT future_offering_id INTO fo FROM user_future_offering_engagements WHERE id=engagement;
 PERFORM 1 FROM merchant_future_offerings WHERE id=fo FOR UPDATE;
 IF TG_OP='DELETE' THEN RETURN OLD; END IF; RETURN NEW;
END; $$;


--
-- Name: maintenance_document_valid(jsonb); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.maintenance_document_valid(d jsonb) RETURNS boolean
    LANGUAGE plpgsql IMMUTABLE
    AS $$
DECLARE a jsonb; st timestamptz; n integer;
BEGIN
 IF jsonb_typeof(d) IS DISTINCT FROM 'object' OR NOT (d ?& ARRAY['active','active_since','message','expected_end_at','announcement'])
 OR d - ARRAY['active','active_since','message','expected_end_at','announcement'] <> '{}'::jsonb
 OR jsonb_typeof(d->'active') IS DISTINCT FROM 'boolean' THEN RETURN false; END IF;
 IF (d->>'active')::boolean THEN
  IF NOT public.maintenance_instant_valid(d->'active_since') THEN RETURN false; END IF;
  st := (d->>'active_since')::timestamptz; IF NOT isfinite(st) THEN RETURN false; END IF;
  IF d->'message' <> 'null'::jsonb THEN
   IF jsonb_typeof(d->'message') IS DISTINCT FROM 'string' OR length(d->>'message') NOT BETWEEN 1 AND 280 OR d->>'message' ~ '[[:cntrl:]]' THEN RETURN false; END IF;
  END IF;
  IF d->'expected_end_at' <> 'null'::jsonb THEN
   IF NOT public.maintenance_instant_valid(d->'expected_end_at') THEN RETURN false; END IF;
   st := (d->>'expected_end_at')::timestamptz; IF NOT isfinite(st) THEN RETURN false; END IF;
  END IF;
 ELSE
  IF d->'active_since' <> 'null'::jsonb OR d->'message' <> 'null'::jsonb OR d->'expected_end_at' <> 'null'::jsonb THEN RETURN false; END IF;
 END IF;
 a:=d->'announcement';
 IF a <> 'null'::jsonb THEN
  IF jsonb_typeof(a) IS DISTINCT FROM 'object' OR NOT (a ?& ARRAY['id','starts_at','duration_minutes','message'])
  OR a - ARRAY['id','starts_at','duration_minutes','message'] <> '{}'::jsonb THEN RETURN false; END IF;
  IF jsonb_typeof(a->'id') IS DISTINCT FROM 'string' OR jsonb_typeof(a->'starts_at') IS DISTINCT FROM 'string'
  OR jsonb_typeof(a->'message') IS DISTINCT FROM 'string' OR jsonb_typeof(a->'duration_minutes') IS DISTINCT FROM 'number' THEN RETURN false; END IF;
  IF (a->>'id')::uuid = '00000000-0000-0000-0000-000000000000'::uuid THEN RETURN false; END IF;
  IF NOT public.maintenance_instant_valid(a->'starts_at') THEN RETURN false; END IF;
  st := (a->>'starts_at')::timestamptz; IF NOT isfinite(st) THEN RETURN false; END IF;
  n := (a->>'duration_minutes')::integer;
  IF n NOT BETWEEN 5 AND 10080 OR length(a->>'message') NOT BETWEEN 1 AND 280 OR a->>'message' ~ '[[:cntrl:]]' THEN RETURN false; END IF;
 END IF;
 RETURN true;
EXCEPTION WHEN OTHERS THEN RETURN false;
END; $$;


--
-- Name: maintenance_instant_valid(jsonb); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.maintenance_instant_valid(v jsonb) RETURNS boolean
    LANGUAGE plpgsql IMMUTABLE
    AS $_$
DECLARE t timestamptz;
BEGIN
 IF jsonb_typeof(v) IS DISTINCT FROM 'string' THEN RETURN false; END IF;
 IF (v #>> '{}') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}T(0[0-9]|1[0-9]|2[0-3]):[0-5][0-9]:[0-5][0-9](\.[0-9]{1,9})?(Z|[+-][0-9]{2}:[0-5][0-9])$' THEN RETURN false; END IF;
 t:=(v #>> '{}')::timestamptz;
 RETURN isfinite(t);
EXCEPTION WHEN OTHERS THEN RETURN false;
END; $_$;


--
-- Name: merchant_future_offering_billing_period_boundary(date, integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.merchant_future_offering_billing_period_boundary(p_anchor date, p_months integer) RETURNS date
    LANGUAGE plpgsql IMMUTABLE STRICT
    AS $$
	DECLARE
		v_anchor_month_end DATE;
		v_target_month_start DATE;
		v_target_month_end DATE;
		v_target_day INTEGER;
	BEGIN
		IF p_months < 0 THEN
			RAISE EXCEPTION
				'merchant_future_offering_billing_period_boundary: month offset must not be negative';
		END IF;

		v_anchor_month_end :=
			(
				date_trunc(
					'month',
					p_anchor::timestamp
				)
				+ interval '1 month'
				- interval '1 day'
			)::date;

		v_target_month_start :=
			(
				date_trunc(
					'month',
					p_anchor::timestamp
				)
				+ make_interval(months => p_months)
			)::date;

		v_target_month_end :=
			(
				v_target_month_start
				+ interval '1 month'
				- interval '1 day'
			)::date;

		-- Original anchor is month-end:
		-- month-end remains month-end.
		IF p_anchor = v_anchor_month_end THEN
			RETURN v_target_month_end;
		END IF;

		v_target_day :=
			LEAST(
				EXTRACT(DAY FROM p_anchor)::INTEGER,
				EXTRACT(DAY FROM v_target_month_end)::INTEGER
			);

		RETURN
			v_target_month_start
			+ (v_target_day - 1);
	END;
	$$;


--
-- Name: merchant_future_offering_billing_periods_enforce_immutability(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.merchant_future_offering_billing_periods_enforce_immutability() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
	BEGIN
		IF TG_OP = 'DELETE' THEN
			RAISE EXCEPTION
				'merchant_future_offering_billing_periods: billing periods cannot be deleted (id=%)',
				OLD.id;
		END IF;

		RAISE EXCEPTION
			'merchant_future_offering_billing_periods: authoritative billing period facts are immutable (id=%)',
			OLD.id;
	END;
	$$;


--
-- Name: merchant_future_offering_billing_periods_validate_insert(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.merchant_future_offering_billing_periods_validate_insert() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
	DECLARE
		v_term_starts_on DATE;
		v_term_ends_on DATE;
		v_term_status TEXT;

		v_successor_starts_on DATE;
		v_effective_term_ends_on DATE;

		v_latest_period_number INTEGER;
		v_latest_period_ends_on DATE;

		v_expected_period_number INTEGER;
		v_expected_starts_on DATE;
		v_expected_ends_on DATE;
	BEGIN
		/*
		* Serialize Billing Period creation through the owning Service Term.
		*
		* Established terms support ordinary JIT creation.
		* Superseded terms support historical catch-up only.
		*/
		SELECT
			st.term_starts_on,
			st.term_ends_on,
			st.term_status,
			successor.term_starts_on
		INTO
			v_term_starts_on,
			v_term_ends_on,
			v_term_status,
			v_successor_starts_on
		FROM merchant_future_offering_service_terms AS st
		LEFT JOIN merchant_future_offering_service_terms AS successor
			ON successor.supersedes_service_term_id = st.id
			AND successor.future_offering_id = st.future_offering_id
		WHERE st.id = NEW.service_term_id
			AND st.future_offering_id = NEW.future_offering_id
		FOR UPDATE OF st;

		IF NOT FOUND THEN
			RAISE EXCEPTION
				'merchant_future_offering_billing_periods: service term % does not belong to future offering %',
				NEW.service_term_id,
				NEW.future_offering_id;
		END IF;

		IF v_term_status NOT IN (
			'established',
			'superseded'
		) THEN
			RAISE EXCEPTION
				'merchant_future_offering_billing_periods: service term must be established or superseded before billing periods may be created (service_term_id=%, status=%)',
				NEW.service_term_id,
				v_term_status;
		END IF;

		IF v_term_starts_on IS NULL
			OR v_term_ends_on IS NULL
		THEN
			RAISE EXCEPTION
				'merchant_future_offering_billing_periods: service term must have a complete authoritative service window (service_term_id=%)',
				NEW.service_term_id;
		END IF;

		/*
		* For an established Service Term, its authoritative term end is the
		* Billing Period coverage ceiling.
		*
		* For a superseded Service Term, historical catch-up may continue only
		* through the boundary at which its direct successor became authoritative.
		* The predecessor's original immutable term_ends_on must not reclaim dates
		* that now belong to the successor.
		*/
		v_effective_term_ends_on := v_term_ends_on;

		IF v_term_status = 'superseded' THEN
			IF v_successor_starts_on IS NULL THEN
				RAISE EXCEPTION
					'merchant_future_offering_billing_periods: superseded service term requires a direct successor boundary for historical billing catch-up (service_term_id=%)',
					NEW.service_term_id;
			END IF;

			v_effective_term_ends_on :=
				LEAST(
					v_term_ends_on,
					v_successor_starts_on
				);
		END IF;

		IF v_effective_term_ends_on <= v_term_starts_on THEN
			RAISE EXCEPTION
				'merchant_future_offering_billing_periods: effective billing window is invalid for service term %',
				NEW.service_term_id;
		END IF;

		/*
		* Billing Periods are accounting facts, not future schedules.
		*
		* Historical catch-up is permitted. Future pre-generation is not.
		*/
		IF NEW.period_starts_on > CURRENT_DATE THEN
			RAISE EXCEPTION
				'merchant_future_offering_billing_periods: future billing periods must not be pre-generated (period_starts_on=%)',
				NEW.period_starts_on;
		END IF;

		SELECT
			period_number,
			period_ends_on
		INTO
			v_latest_period_number,
			v_latest_period_ends_on
		FROM merchant_future_offering_billing_periods
		WHERE service_term_id = NEW.service_term_id
			AND future_offering_id = NEW.future_offering_id
		ORDER BY period_number DESC
		LIMIT 1;

		IF NOT FOUND THEN
			v_expected_period_number := 1;
		ELSE
			v_expected_period_number :=
				v_latest_period_number + 1;
		END IF;

		IF NEW.period_number <> v_expected_period_number THEN
			RAISE EXCEPTION
				'merchant_future_offering_billing_periods: billing period number must be sequential (service_term_id=%, expected_period_number=%, supplied_period_number=%)',
				NEW.service_term_id,
				v_expected_period_number,
				NEW.period_number;
		END IF;

		v_expected_starts_on :=
			merchant_future_offering_billing_period_boundary(
				v_term_starts_on,
				NEW.period_number - 1
			);

		v_expected_ends_on :=
			LEAST(
				merchant_future_offering_billing_period_boundary(
					v_term_starts_on,
					NEW.period_number
				),
				v_effective_term_ends_on
			);

		IF v_expected_starts_on >= v_effective_term_ends_on THEN
			RAISE EXCEPTION
				'merchant_future_offering_billing_periods: no further billing period exists within authoritative service coverage for service term %',
				NEW.service_term_id;
		END IF;

		IF NEW.period_starts_on <> v_expected_starts_on
			OR NEW.period_ends_on <> v_expected_ends_on
		THEN
			RAISE EXCEPTION
				'merchant_future_offering_billing_periods: invalid authoritative monthly window [%, %); expected [%, %) for service_term_id=% period_number=%',
				NEW.period_starts_on,
				NEW.period_ends_on,
				v_expected_starts_on,
				v_expected_ends_on,
				NEW.service_term_id,
				NEW.period_number;
		END IF;

		IF v_latest_period_number IS NOT NULL
			AND v_latest_period_ends_on <> v_expected_starts_on
		THEN
			RAISE EXCEPTION
				'merchant_future_offering_billing_periods: persisted billing chronology is not contiguous (service_term_id=%, preceding_period_number=%, preceding_ends_on=%, expected_next_starts_on=%)',
				NEW.service_term_id,
				v_latest_period_number,
				v_latest_period_ends_on,
				v_expected_starts_on;
		END IF;

		RETURN NEW;
	END;
	$$;


--
-- Name: merchant_future_offering_service_periods_enforce_lifecycle(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.merchant_future_offering_service_periods_enforce_lifecycle() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
	BEGIN
		IF TG_OP = 'DELETE' THEN
			RAISE EXCEPTION
				'merchant_future_offering_service_periods: service periods cannot be deleted (id=%)',
				OLD.id;
		END IF;

		RAISE EXCEPTION
			'merchant_future_offering_service_periods: established service period facts are immutable (id=%)',
			OLD.id;
	END;
	$$;


--
-- Name: merchant_future_offering_service_periods_validate_insert(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.merchant_future_offering_service_periods_validate_insert() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
	DECLARE
		v_term_starts_on DATE;
		v_term_ends_on DATE;
		v_term_status TEXT;
	BEGIN
		SELECT
			term_starts_on,
			term_ends_on,
			term_status
		INTO
			v_term_starts_on,
			v_term_ends_on,
			v_term_status
		FROM merchant_future_offering_service_terms
		WHERE id = NEW.service_term_id
			AND future_offering_id = NEW.future_offering_id
		FOR SHARE;

		IF NOT FOUND THEN
			RAISE EXCEPTION
				'merchant_future_offering_service_periods: service term % does not belong to future offering %',
				NEW.service_term_id,
				NEW.future_offering_id;
		END IF;

		IF v_term_status <> 'established' THEN
			RAISE EXCEPTION
				'merchant_future_offering_service_periods: service term must be established before a service period may be created (service_term_id=%, status=%)',
				NEW.service_term_id,
				v_term_status;
		END IF;

		IF v_term_starts_on IS NULL
			OR v_term_ends_on IS NULL
		THEN
			RAISE EXCEPTION
				'merchant_future_offering_service_periods: established service term must have a complete service window (service_term_id=%)',
				NEW.service_term_id;
		END IF;

		IF NEW.period_starts_on < v_term_starts_on
			OR NEW.period_ends_on > v_term_ends_on
		THEN
			RAISE EXCEPTION
				'merchant_future_offering_service_periods: service period [%, %) must be contained within service term [%, %) (service_term_id=%)',
				NEW.period_starts_on,
				NEW.period_ends_on,
				v_term_starts_on,
				v_term_ends_on,
				NEW.service_term_id;
		END IF;

		RETURN NEW;
	END;
	$$;


--
-- Name: merchant_future_offering_service_terms_enforce_lifecycle(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.merchant_future_offering_service_terms_enforce_lifecycle() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
	BEGIN
		IF TG_OP = 'INSERT' THEN
			IF NEW.term_status <> 'proposed' THEN
				RAISE EXCEPTION
					'merchant_future_offering_service_terms: service terms must be created in proposed status (id=%)',
					NEW.id;
			END IF;

			RETURN NEW;
		END IF;

		IF OLD.term_status = 'superseded' THEN
			RAISE EXCEPTION
				'merchant_future_offering_service_terms: superseded service terms are immutable (id=%)',
				OLD.id;
		END IF;

		IF OLD.future_offering_id <> NEW.future_offering_id THEN
			RAISE EXCEPTION
				'merchant_future_offering_service_terms: future_offering_id is immutable (id=%)',
				OLD.id;
		END IF;

		IF OLD.term_status = 'established' THEN
			IF NEW.duration_months <> OLD.duration_months
				OR NEW.term_starts_on IS DISTINCT FROM OLD.term_starts_on
				OR NEW.term_ends_on IS DISTINCT FROM OLD.term_ends_on
				OR NEW.established_at IS DISTINCT FROM OLD.established_at
				OR NEW.supersedes_service_term_id
					IS DISTINCT FROM OLD.supersedes_service_term_id
			THEN
				RAISE EXCEPTION
					'merchant_future_offering_service_terms: established service term facts are immutable (id=%)',
					OLD.id;
			END IF;

			IF NEW.term_status NOT IN (
				'established',
				'superseded'
			) THEN
				RAISE EXCEPTION
					'merchant_future_offering_service_terms: invalid transition from established to % (id=%)',
					NEW.term_status,
					OLD.id;
			END IF;
		END IF;

		IF OLD.term_status = 'proposed'
			AND NEW.term_status NOT IN (
				'proposed',
				'established'
			)
		THEN
			RAISE EXCEPTION
				'merchant_future_offering_service_terms: invalid transition from proposed to % (id=%)',
				NEW.term_status,
				OLD.id;
		END IF;

		RETURN NEW;
	END;
	$$;


--
-- Name: normalize_slug(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.normalize_slug() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
	BEGIN
		IF NEW.slug IS NOT NULL THEN
			NEW.slug := LOWER(
				REGEXP_REPLACE(
					REGEXP_REPLACE(TRIM(NEW.slug), '\s+', '-', 'g'),
					'[^a-z0-9\-]', '', 'g'
				)
			);
		END IF;
		RETURN NEW;
	END;
	$$;


--
-- Name: prevent_reserved_user_handles(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.prevent_reserved_user_handles() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
	DECLARE
		reserved TEXT[] := ARRAY['admin','support','root','system','help'];
	BEGIN
		IF NEW.user_handle IS NOT NULL AND NEW.user_handle = ANY(reserved) THEN
			RAISE EXCEPTION 'user_handle "%" is reserved', NEW.user_handle;
		END IF;
		RETURN NEW;
	END;
	$$;


--
-- Name: protect_administrative_account_removal(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.protect_administrative_account_removal() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
 BEGIN
  IF TG_OP='DELETE' OR NEW.deleted_at IS NOT NULL THEN
   IF EXISTS(SELECT 1 FROM administrative_appointments WHERE user_id=OLD.id AND status IN ('active','suspended')) THEN
    RAISE EXCEPTION 'revoke administrative standing before closing an account' USING ERRCODE='SG003';
   END IF;
  END IF;
  IF TG_OP='DELETE' THEN RETURN OLD; END IF;
  RETURN NEW;
 END;
 $$;


--
-- Name: protect_continuity_evidence(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.protect_continuity_evidence() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
 IF TG_OP<>'INSERT' THEN RAISE EXCEPTION 'continuity evidence is append-only' USING ERRCODE='SG007'; END IF;
 IF TG_TABLE_NAME='root_continuity_events' THEN
  IF NEW.transaction_id<>txid_current() OR NEW.operation IS DISTINCT FROM current_setting('sagrenti.continuity_operation',true) THEN
   RAISE EXCEPTION 'continuity event marker mismatch' USING ERRCODE='SG007';
  END IF;
 END IF;
 RETURN NEW;
END; $$;


--
-- Name: protect_continuity_state(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.protect_continuity_state() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
 PERFORM pg_advisory_xact_lock(7301195001);
 IF TG_OP='TRUNCATE' OR COALESCE(current_setting('sagrenti.continuity_operation',true),'') NOT IN
 ('designate','reorder','undesignate','appoint_co_root','remove_co_root','replace_co_root','propose','cancel','accept','recovery','consultant_grant','consultant_revoke') THEN
 RAISE EXCEPTION 'continuity ceremony required' USING ERRCODE='SG007'; END IF;
 IF TG_TABLE_NAME='root_honorary_standing' THEN
 IF TG_OP<>'INSERT' OR current_setting('sagrenti.continuity_operation',true) NOT IN ('accept','recovery') THEN
 RAISE EXCEPTION 'honorary standing follows an authorized departure' USING ERRCODE='SG007'; END IF;
 END IF;
 IF TG_TABLE_NAME='root_co_holder' THEN
 IF TG_OP='UPDATE' THEN RAISE EXCEPTION 'co-Root replacement is a distinct ceremony' USING ERRCODE='SG007'; END IF;
 IF TG_OP='INSERT' AND (current_setting('sagrenti.continuity_operation',true) NOT IN ('appoint_co_root','replace_co_root') OR NEW.appointed_by IS DISTINCT FROM (SELECT user_id FROM public.root_super_admin WHERE singleton)) THEN
 RAISE EXCEPTION 'only incumbent appoints the co-Root' USING ERRCODE='SG007'; END IF;
 END IF;
 IF TG_TABLE_NAME='root_successor_designations' THEN
 IF TG_OP='INSERT' AND (current_setting('sagrenti.continuity_operation',true)<>'designate' OR NEW.designated_by IS DISTINCT FROM (SELECT user_id FROM public.root_super_admin WHERE singleton)) THEN
 RAISE EXCEPTION 'only incumbent designates successors' USING ERRCODE='SG007'; END IF;
 IF TG_OP='UPDATE' AND (NEW.user_id IS DISTINCT FROM OLD.user_id OR NEW.designated_by IS DISTINCT FROM OLD.designated_by OR NEW.designated_at IS DISTINCT FROM OLD.designated_at) THEN
 RAISE EXCEPTION 'designation identity is immutable' USING ERRCODE='SG007'; END IF;
 END IF;
 IF TG_TABLE_NAME='root_succession_proposals' THEN
 IF TG_OP='INSERT' AND current_setting('sagrenti.continuity_operation',true)<>'propose' THEN RAISE EXCEPTION 'incumbent proposal ceremony required' USING ERRCODE='SG007'; END IF;
 IF TG_OP='UPDATE' AND NOT (
 (NEW.status='accepted' AND current_setting('sagrenti.continuity_operation',true)='accept') OR
 (NEW.status='cancelled' AND current_setting('sagrenti.continuity_operation',true)='cancel') OR
 (NEW.status='expired' AND current_setting('sagrenti.continuity_operation',true)='propose' AND OLD.expires_at<=clock_timestamp()) OR
 (NEW.status='superseded' AND current_setting('sagrenti.continuity_operation',true) IN ('remove_co_root','replace_co_root','recovery'))) THEN RAISE EXCEPTION 'proposal resolution ceremony mismatch' USING ERRCODE='SG007'; END IF;
 IF TG_OP='DELETE' OR (TG_OP='INSERT' AND NEW.status<>'pending') THEN RAISE EXCEPTION 'invalid proposal lifecycle' USING ERRCODE='SG007'; END IF;
 IF TG_OP='UPDATE' AND (OLD.status<>'pending' OR NEW.status='pending' OR NEW.id<>OLD.id OR NEW.incumbent_id<>OLD.incumbent_id OR NEW.successor_id<>OLD.successor_id OR NEW.generation<>OLD.generation OR NEW.proposed_at<>OLD.proposed_at OR NEW.expires_at<>OLD.expires_at) THEN
 RAISE EXCEPTION 'proposal immutable or already resolved' USING ERRCODE='SG007'; END IF;
 END IF;
 IF TG_TABLE_NAME='root_consultant_grants' AND TG_OP<>'INSERT' THEN
 IF TG_OP<>'UPDATE' THEN RAISE EXCEPTION 'consultant grant retained' USING ERRCODE='SG007'; END IF;
 IF OLD.revoked_at IS NOT NULL OR NEW.revoked_at IS NULL OR (to_jsonb(OLD)-'revoked_at')<>(to_jsonb(NEW)-'revoked_at') THEN RAISE EXCEPTION 'only revocation permitted' USING ERRCODE='SG007'; END IF;
 END IF;
 IF TG_OP='DELETE' THEN RETURN OLD; END IF; RETURN NEW;
END; $$;


--
-- Name: protect_future_offering_revisions(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.protect_future_offering_revisions() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
 BEGIN RAISE EXCEPTION 'offering revision history is immutable'; END; $$;


--
-- Name: protect_governance_roles(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.protect_governance_roles() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
	BEGIN
		IF OLD.name NOT IN ('super_admin', 'admin') THEN
			IF TG_OP = 'DELETE' THEN
				RETURN OLD;
			END IF;
			RETURN NEW;
		END IF;

		IF TG_OP = 'DELETE' THEN
			RAISE EXCEPTION 'governance roles cannot be deleted'
				USING ERRCODE = 'SG002';
		END IF;

		IF NEW.name IS DISTINCT FROM OLD.name
		   OR NEW.hierarchy_level IS DISTINCT FROM OLD.hierarchy_level
		   OR NEW.is_active IS DISTINCT FROM TRUE
		   OR NEW.deleted_at IS NOT NULL
		   OR NEW.is_internal IS DISTINCT FROM TRUE
		   OR NEW.assignable_at_signup IS DISTINCT FROM FALSE THEN
			RAISE EXCEPTION 'governance roles cannot be renamed, re-ranked, deactivated, or deleted'
				USING ERRCODE = 'SG002';
		END IF;

		RETURN NEW;
	END;
	$$;


--
-- Name: protect_governing_permission_identity(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.protect_governing_permission_identity() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
 BEGIN
  IF TG_OP='DELETE' OR NEW.name IS DISTINCT FROM OLD.name THEN
   IF EXISTS (SELECT 1 FROM role_permissions rp JOIN roles r ON r.id=rp.role_id
    WHERE rp.permission_id=OLD.id AND r.name='super_admin') THEN
    RAISE EXCEPTION 'governing permission identities are seed-owned' USING ERRCODE='SG002';
   END IF;
  END IF;
  IF TG_OP='DELETE' THEN RETURN OLD; END IF;
  RETURN NEW;
 END;
 $$;


--
-- Name: protect_maintenance_evidence(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.protect_maintenance_evidence() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN RAISE EXCEPTION 'maintenance evidence is immutable' USING ERRCODE='SG008'; END; $$;


--
-- Name: protect_maintenance_state(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.protect_maintenance_state() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
 IF TG_OP IN ('DELETE','TRUNCATE') THEN RAISE EXCEPTION 'maintenance state cannot be removed' USING ERRCODE='SG008'; END IF;
 IF TG_OP='INSERT' THEN
  IF NEW.version<>1 OR NEW.document<>'{"active":false,"active_since":null,"message":null,"expected_end_at":null,"announcement":null}'::jsonb THEN
   RAISE EXCEPTION 'maintenance initialization must be neutral' USING ERRCODE='SG008'; END IF;
 ELSE
  IF NEW.singleton IS DISTINCT FROM OLD.singleton OR NEW.version<>OLD.version+1 THEN
   RAISE EXCEPTION 'maintenance version must advance once' USING ERRCODE='SG008'; END IF;
 END IF;
 RETURN NEW;
END; $$;


--
-- Name: protect_platform_bootstrap_claim(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.protect_platform_bootstrap_claim() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
	DECLARE ceremony TEXT;
	BEGIN
	 PERFORM pg_advisory_xact_lock(7301195001);
	 ceremony := current_setting('sagrenti.installation_ceremony', true);
	 IF TG_OP = 'INSERT' THEN
	   IF ceremony IS DISTINCT FROM 'issue' OR NEW.status <> 'pending'
	      OR EXISTS(SELECT 1 FROM public.platform_installation)
	      OR EXISTS(SELECT 1 FROM public.root_super_admin) THEN
	     RAISE EXCEPTION 'bootstrap claim issuance refused' USING ERRCODE = 'SG006';
	   END IF;
	   RETURN NEW;
	 END IF;
	 IF TG_OP = 'UPDATE' THEN
	   IF OLD.status <> 'pending' OR NEW.status NOT IN ('completed','superseded')
	      OR NEW.id IS DISTINCT FROM OLD.id OR NEW.issued_at IS DISTINCT FROM OLD.issued_at
	      OR NEW.expires_at IS DISTINCT FROM OLD.expires_at
	      OR EXISTS(SELECT 1 FROM public.platform_installation)
	      OR (NEW.status = 'superseded' AND (ceremony IS DISTINCT FROM 'issue' OR EXISTS(SELECT 1 FROM public.root_super_admin)))
	      OR (NEW.status = 'completed' AND (ceremony IS DISTINCT FROM 'complete' OR OLD.expires_at <= clock_timestamp())) THEN
	     RAISE EXCEPTION 'bootstrap claim resolution refused' USING ERRCODE = 'SG006';
	   END IF;
	   IF NEW.status = 'completed' AND NOT EXISTS (
	     SELECT 1 FROM public.users u JOIN public.root_super_admin r ON r.user_id = u.id
	     WHERE u.id = NEW.completed_user_id AND u.email = OLD.claimant_email
	       AND u.is_active AND u.deleted_at IS NULL
	   ) THEN
	     RAISE EXCEPTION 'bootstrap claimant mismatch' USING ERRCODE = 'SG006';
	   END IF;
	   RETURN NEW;
	 END IF;
	 RAISE EXCEPTION 'bootstrap claims are retained' USING ERRCODE = 'SG006';
	END;
	$$;


--
-- Name: protect_platform_installation(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.protect_platform_installation() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
	DECLARE ceremony TEXT;
	BEGIN
	 PERFORM pg_advisory_xact_lock(7301195001);
	 ceremony := current_setting('sagrenti.installation_ceremony', true);
	 IF TG_OP <> 'INSERT' THEN
	   RAISE EXCEPTION 'installation is immutable' USING ERRCODE = 'SG006';
	 END IF;
	 IF NOT EXISTS(SELECT 1 FROM public.root_super_admin r WHERE r.user_id = NEW.original_bootstrap_user_id AND r.succession_generation = 1) THEN
	   RAISE EXCEPTION 'installation requires the established Root' USING ERRCODE = 'SG006';
	 END IF;
	 IF NEW.establishment_source = 'email_claim' THEN
	   IF ceremony IS DISTINCT FROM 'complete' OR NOT EXISTS (
	     SELECT 1 FROM public.platform_bootstrap_claims c WHERE c.id = NEW.bootstrap_claim_id
	      AND c.status = 'completed' AND c.completed_user_id = NEW.original_bootstrap_user_id
	   ) THEN
	     RAISE EXCEPTION 'installation requires its completed claim' USING ERRCODE = 'SG006';
	   END IF;
	 ELSE
	   IF ceremony IS DISTINCT FROM 'recognize_existing' OR EXISTS(SELECT 1 FROM public.platform_bootstrap_claims WHERE status = 'pending') THEN
	     RAISE EXCEPTION 'existing Root recognition refused' USING ERRCODE = 'SG006';
	   END IF;
	 END IF;
	 RETURN NEW;
	END;
	$$;


--
-- Name: protect_root_continuity_subject(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.protect_root_continuity_subject() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
DECLARE candidate UUID;
BEGIN
 IF TG_TABLE_NAME='users' THEN candidate:=OLD.id; ELSE candidate:=OLD.user_id; END IF;
 IF EXISTS(SELECT 1 FROM public.root_co_holder WHERE user_id=candidate) OR EXISTS(SELECT 1 FROM public.root_successor_designations WHERE user_id=candidate) THEN
 IF TG_OP='DELETE' THEN RAISE EXCEPTION 'remove continuity standing first' USING ERRCODE='SG007'; END IF;
 IF TG_TABLE_NAME='users' THEN
 IF NEW.id IS DISTINCT FROM OLD.id OR NOT NEW.is_active OR NEW.deleted_at IS NOT NULL THEN RAISE EXCEPTION 'continuity account protected' USING ERRCODE='SG007'; END IF;
 ELSIF TG_TABLE_NAME='administrative_appointments' THEN
 IF NEW.user_id IS DISTINCT FROM OLD.user_id OR NEW.level<>'super_admin' OR NEW.status<>'active' THEN RAISE EXCEPTION 'continuity appointment protected' USING ERRCODE='SG007'; END IF;
 ELSE
 IF NEW.user_id IS DISTINCT FROM OLD.user_id OR NEW.role_id IS DISTINCT FROM OLD.role_id OR NEW.deleted_at IS DISTINCT FROM OLD.deleted_at OR NEW.is_primary IS DISTINCT FROM OLD.is_primary THEN RAISE EXCEPTION 'continuity role protected' USING ERRCODE='SG007'; END IF;
 END IF;
 END IF;
 IF TG_OP='DELETE' THEN RETURN OLD; END IF; RETURN NEW;
END; $$;


--
-- Name: protect_root_succession_ledger(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.protect_root_succession_ledger() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
	BEGIN
		RAISE EXCEPTION 'the Root succession ledger is append-only'
			USING ERRCODE = 'SG004';
	END;
	$$;


--
-- Name: protect_root_super_admin_account(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.protect_root_super_admin_account() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
	BEGIN
		IF NOT public.is_root_super_admin(OLD.id) THEN
			IF TG_OP = 'DELETE' THEN
				RETURN OLD;
			END IF;
			RETURN NEW;
		END IF;

		IF TG_OP = 'DELETE' THEN
			RAISE EXCEPTION 'the Root Super Admin account cannot be deleted'
				USING ERRCODE = 'SG001';
		END IF;

		IF NEW.id IS DISTINCT FROM OLD.id
		   OR NEW.deleted_at IS NOT NULL
		   OR NEW.is_active IS DISTINCT FROM TRUE THEN
			RAISE EXCEPTION 'the Root Super Admin account cannot be deactivated or deleted'
				USING ERRCODE = 'SG001';
		END IF;

		RETURN NEW;
	END;
	$$;


--
-- Name: protect_root_super_admin_appointment(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.protect_root_super_admin_appointment() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
	BEGIN
		IF NOT public.is_root_super_admin(OLD.user_id) THEN
			IF TG_OP = 'DELETE' THEN
				RETURN OLD;
			END IF;
			RETURN NEW;
		END IF;

		IF TG_OP = 'DELETE' THEN
			RAISE EXCEPTION 'the Root Super Admin appointment cannot be removed'
				USING ERRCODE = 'SG001';
		END IF;

		IF NEW.user_id IS DISTINCT FROM OLD.user_id
		   OR NEW.level IS DISTINCT FROM 'super_admin'
		   OR NEW.status IS DISTINCT FROM 'active' THEN
			RAISE EXCEPTION 'the Root Super Admin cannot be demoted, suspended, or revoked'
				USING ERRCODE = 'SG001';
		END IF;

		RETURN NEW;
	END;
	$$;


--
-- Name: protect_root_super_admin_role_assignment(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.protect_root_super_admin_role_assignment() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
	DECLARE
		super_admin_role_id UUID;
	BEGIN
		SELECT id INTO super_admin_role_id
		FROM public.roles
		WHERE name = 'super_admin';

		IF TG_OP IN ('UPDATE', 'DELETE')
		   AND OLD.deleted_at IS NULL
		   AND OLD.role_id = super_admin_role_id
		   AND public.is_root_super_admin(OLD.user_id) THEN
			IF TG_OP = 'DELETE' THEN
				RAISE EXCEPTION 'the Root Super Admin governing role cannot be removed'
					USING ERRCODE = 'SG001';
			END IF;

			IF NEW.user_id IS DISTINCT FROM OLD.user_id
			   OR NEW.role_id IS DISTINCT FROM OLD.role_id
			   OR NEW.deleted_at IS NOT NULL
			   OR NEW.is_primary IS DISTINCT FROM TRUE THEN
				RAISE EXCEPTION 'the Root Super Admin governing role cannot be revoked or replaced'
					USING ERRCODE = 'SG001';
			END IF;
		END IF;

		IF TG_OP IN ('INSERT', 'UPDATE')
		   AND NEW.deleted_at IS NULL
		   AND NEW.is_primary = TRUE
		   AND NEW.role_id IS DISTINCT FROM super_admin_role_id
		   AND public.is_root_super_admin(NEW.user_id) THEN
			RAISE EXCEPTION 'no other role may become the Root Super Admin primary role'
				USING ERRCODE = 'SG001';
		END IF;

		IF TG_OP = 'DELETE' THEN
			RETURN OLD;
		END IF;
		RETURN NEW;
	END;
	$$;


--
-- Name: protect_root_super_admin_row(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.protect_root_super_admin_row() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
 PERFORM pg_advisory_xact_lock(7301195001);
 IF TG_OP<>'UPDATE' THEN RAISE EXCEPTION 'Root cannot be removed' USING ERRCODE='SG001'; END IF;
 IF NEW.singleton IS DISTINCT FROM OLD.singleton OR NEW.established_at IS DISTINCT FROM OLD.established_at OR NEW.succession_generation<>OLD.succession_generation+1 OR NEW.user_id=OLD.user_id OR NOT EXISTS(
 SELECT 1 FROM public.root_succession_events l WHERE l.succession_generation=NEW.succession_generation AND l.successor_user_id=NEW.user_id AND l.predecessor_user_id=OLD.user_id
 AND ((l.mechanism='voluntary_transfer' AND current_setting('sagrenti.continuity_operation',true)='accept') OR (l.mechanism='emergency_succession' AND current_setting('sagrenti.continuity_operation',true)='recovery'))) THEN
 RAISE EXCEPTION 'Root transfer requires its ceremony ledger' USING ERRCODE='SG007'; END IF;
 PERFORM public.validate_root_account(NEW.user_id);
 RETURN NEW;
END; $$;


--
-- Name: protect_site_identity_history(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.protect_site_identity_history() RETURNS trigger
    LANGUAGE plpgsql
    AS $$ BEGIN
	 RAISE EXCEPTION 'site identity history is immutable';
	END; $$;


--
-- Name: protect_site_identity_history_truncate(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.protect_site_identity_history_truncate() RETURNS trigger
    LANGUAGE plpgsql
    AS $$ BEGIN
	 RAISE EXCEPTION 'site identity history is immutable';
	END; $$;


--
-- Name: protect_super_admin_permissions(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.protect_super_admin_permissions() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
	BEGIN
		IF EXISTS (
			SELECT 1 FROM public.roles
			WHERE id = OLD.role_id
			  AND name = 'super_admin'
		) THEN
			RAISE EXCEPTION 'the Super Admin permission set is owned by platform seeding'
				USING ERRCODE = 'SG002';
		END IF;

		IF TG_OP = 'DELETE' THEN
			RETURN OLD;
		END IF;
		RETURN NEW;
	END;
	$$;


--
-- Name: refuse_governance_truncate(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.refuse_governance_truncate() RETURNS trigger
    LANGUAGE plpgsql
    AS $$ BEGIN
  RAISE EXCEPTION 'administrative authority cannot be removed by truncate' USING ERRCODE='SG002';
 END; $$;


--
-- Name: refuse_maintenance_setting(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.refuse_maintenance_setting() RETURNS trigger
    LANGUAGE plpgsql
    AS $_$
BEGIN
 IF lower(btrim(NEW.setting_key)) ~ '^(site_)?maintenance(_|$)' THEN RAISE EXCEPTION 'maintenance is a dedicated state machine' USING ERRCODE='SG008'; END IF;
 RETURN NEW;
END; $_$;


--
-- Name: require_installation_bootstrap_ceremony(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.require_installation_bootstrap_ceremony() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
DECLARE target UUID; r public.root_super_admin%ROWTYPE;
BEGIN
 PERFORM pg_advisory_xact_lock(7301195001);
 IF TG_TABLE_NAME='root_succession_events' THEN
 IF NEW.mechanism<>'bootstrap' THEN
 SELECT * INTO r FROM public.root_super_admin WHERE singleton;
 IF r.user_id IS NULL OR NEW.succession_generation<>r.succession_generation+1 OR NEW.predecessor_user_id<>r.user_id OR NEW.successor_user_id=r.user_id
 OR NOT EXISTS(SELECT 1 FROM public.platform_installation)
 OR NOT ((NEW.mechanism='voluntary_transfer' AND current_setting('sagrenti.continuity_operation',true)='accept') OR (NEW.mechanism='emergency_succession' AND current_setting('sagrenti.continuity_operation',true)='recovery')) THEN
 RAISE EXCEPTION 'invalid continuity ledger generation' USING ERRCODE='SG007'; END IF;
 RETURN NEW;
 END IF;
 END IF;
 IF current_setting('sagrenti.installation_ceremony',true) IS DISTINCT FROM 'complete' OR EXISTS(SELECT 1 FROM public.platform_installation) THEN
 RAISE EXCEPTION 'Root bootstrap requires email completion' USING ERRCODE='SG006'; END IF;
 IF TG_TABLE_NAME='root_super_admin' THEN target:=NEW.user_id;
 ELSE IF NEW.mechanism<>'bootstrap' OR NEW.succession_generation<>1 THEN RAISE EXCEPTION 'invalid bootstrap generation' USING ERRCODE='SG006'; END IF; target:=NEW.successor_user_id; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.platform_bootstrap_claims c JOIN public.users u ON u.email=c.claimant_email WHERE u.id=target AND c.status='pending' AND c.expires_at>clock_timestamp()) THEN
 RAISE EXCEPTION 'Root bootstrap requires its pending entitlement' USING ERRCODE='SG006'; END IF;
 RETURN NEW;
END; $$;


--
-- Name: root_continuity_state(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.root_continuity_state() RETURNS jsonb
    LANGUAGE sql STABLE
    AS $$
 SELECT jsonb_build_object(
 'incumbent',(SELECT jsonb_build_object('user_id',user_id,'generation',succession_generation) FROM public.root_super_admin WHERE singleton),
 'co_root',(SELECT jsonb_build_object('user_id',user_id,'appointed_by',appointed_by,'appointed_at',appointed_at) FROM public.root_co_holder WHERE singleton),
 'successors',COALESCE((SELECT jsonb_agg(to_jsonb(d) ORDER BY rank) FROM public.root_successor_designations d),'[]'::jsonb),
 'proposals',COALESCE((SELECT jsonb_agg(to_jsonb(p) ORDER BY proposed_at,id) FROM public.root_succession_proposals p),'[]'::jsonb),
 'honorary',COALESCE((SELECT jsonb_agg(to_jsonb(h) ORDER BY user_id) FROM public.root_honorary_standing h),'[]'::jsonb),
 'consultants',COALESCE((SELECT jsonb_agg(to_jsonb(g) ORDER BY id) FROM public.root_consultant_grants g),'[]'::jsonb))
$$;


--
-- Name: set_profile_updated_at(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.set_profile_updated_at() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
    BEGIN
        NEW.updated_at := GREATEST(clock_timestamp(), OLD.updated_at + INTERVAL '1 microsecond');
        RETURN NEW;
    END;
    $$;


--
-- Name: set_updated_at(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.set_updated_at() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
	BEGIN
		NEW.updated_at = NOW();
		RETURN NEW;
	END;
	$$;


--
-- Name: site_presentation_valid(jsonb); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.site_presentation_valid(doc jsonb) RETURNS boolean
    LANGUAGE plpgsql IMMUTABLE
    AS $_$
	DECLARE field TEXT; label TEXT; term RECORD; count_terms INTEGER;
	BEGIN
	 IF jsonb_typeof(doc) IS DISTINCT FROM 'object'
	 OR jsonb_typeof(doc->'identity') IS DISTINCT FROM 'object'
	 OR jsonb_typeof(doc->'terms') IS DISTINCT FROM 'object' THEN RETURN FALSE; END IF;
	 FOREACH field IN ARRAY ARRAY['site_name','tagline','description','copyright_holder'] LOOP
	  IF jsonb_typeof(doc->'identity'->field) IS DISTINCT FROM 'string' THEN RETURN FALSE; END IF;
	  label := doc->'identity'->>field;
	  IF label<>btrim(label) THEN RETURN FALSE; END IF;
	  IF field='description' THEN
	   IF char_length(label)>500 OR label ~ '[\x01-\x09\x0b-\x1f\x7f]' THEN RETURN FALSE; END IF;
	  ELSE
	   IF label ~ '[[:cntrl:]]' THEN RETURN FALSE; END IF;
	   IF field='site_name' AND char_length(label) NOT BETWEEN 1 AND 80 THEN RETURN FALSE; END IF;
	   IF field='tagline' AND char_length(label)>160 THEN RETURN FALSE; END IF;
	   IF field='copyright_holder' AND char_length(label)>120 THEN RETURN FALSE; END IF;
	  END IF;
	 END LOOP;
	 SELECT count(*) INTO count_terms FROM jsonb_object_keys(doc->'terms');
	 IF count_terms>256 THEN RETURN FALSE; END IF;
	 FOR term IN SELECT key,value FROM jsonb_each(doc->'terms') LOOP
	  IF char_length(term.key)>100 OR term.key !~ '^[a-z][a-z0-9_]*(\.[a-z][a-z0-9_]*)*$'
	   OR jsonb_typeof(term.value) IS DISTINCT FROM 'string' THEN RETURN FALSE; END IF;
	  label:=term.value #>> '{}';
	  IF char_length(label) NOT BETWEEN 1 AND 200 OR label<>btrim(label)
	   OR label ~ '[[:cntrl:]]' THEN RETURN FALSE; END IF;
	 END LOOP;
	 RETURN TRUE;
	END; $_$;


--
-- Name: validate_root_account(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.validate_root_account(candidate uuid) RETURNS void
    LANGUAGE plpgsql
    AS $$
BEGIN
 IF NOT EXISTS(SELECT 1 FROM public.users u JOIN public.administrative_appointments a ON a.user_id=u.id
 JOIN public.user_role_assignments ura ON ura.user_id=u.id AND ura.is_primary AND ura.deleted_at IS NULL
 JOIN public.roles ro ON ro.id=ura.role_id AND ro.name='super_admin' AND ro.is_active AND ro.deleted_at IS NULL
 WHERE u.id=candidate AND u.is_active AND u.deleted_at IS NULL AND a.level='super_admin' AND a.status='active') THEN
 RAISE EXCEPTION 'Root standing requires live account appointment and role' USING ERRCODE='SG007'; END IF;
END; $$;


--
-- Name: validate_root_super_admin_insert(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.validate_root_super_admin_insert() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
	BEGIN
		IF NOT EXISTS (
			SELECT 1 FROM public.users u
			WHERE u.id = NEW.user_id
			  AND u.deleted_at IS NULL
			  AND u.is_active = TRUE
		) THEN
			RAISE EXCEPTION 'the Root Super Admin must be an active account'
				USING ERRCODE = 'SG001';
		END IF;

		IF NOT EXISTS (
			SELECT 1 FROM public.administrative_appointments aa
			WHERE aa.user_id = NEW.user_id
			  AND aa.level = 'super_admin'
			  AND aa.status = 'active'
		) THEN
			RAISE EXCEPTION 'the Root Super Admin must hold an active Super Admin appointment'
				USING ERRCODE = 'SG001';
		END IF;

		RETURN NEW;
	END;
	$$;


SET default_tablespace = '';

SET default_table_access_method = heap;

--
-- Name: actions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.actions (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    name text NOT NULL,
    description text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: activation_tokens; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.activation_tokens (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    token_hash text NOT NULL,
    expires_at timestamp with time zone NOT NULL,
    code_hash text,
    code_expires_at timestamp with time zone,
    code_failed_attempts integer DEFAULT 0 NOT NULL,
    code_failed_total integer DEFAULT 0 NOT NULL,
    last_resent_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT activation_tokens_code_failed_attempts_check CHECK ((code_failed_attempts >= 0)),
    CONSTRAINT activation_tokens_code_failed_total_check CHECK ((code_failed_total >= 0)),
    CONSTRAINT activation_tokens_code_pair_chk CHECK (((code_hash IS NULL) = (code_expires_at IS NULL)))
);


--
-- Name: administrative_appointments; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.administrative_appointments (
    user_id uuid NOT NULL,
    level text NOT NULL,
    status text NOT NULL,
    appointed_by uuid,
    appointed_at timestamp with time zone DEFAULT now() NOT NULL,
    status_changed_by uuid,
    status_changed_at timestamp with time zone DEFAULT now() NOT NULL,
    status_reason text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT chk_administrative_appointments_level CHECK ((level = ANY (ARRAY['admin'::text, 'super_admin'::text]))),
    CONSTRAINT chk_administrative_appointments_not_self_appointed CHECK (((appointed_by IS NULL) OR (appointed_by <> user_id))),
    CONSTRAINT chk_administrative_appointments_not_self_governed CHECK (((status_changed_by IS NULL) OR (status_changed_by <> user_id))),
    CONSTRAINT chk_administrative_appointments_reason_length CHECK (((status_reason IS NULL) OR (char_length(status_reason) <= 500))),
    CONSTRAINT chk_administrative_appointments_status CHECK ((status = ANY (ARRAY['active'::text, 'suspended'::text, 'revoked'::text])))
);


--
-- Name: audit_logs; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.audit_logs (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid,
    action_id uuid NOT NULL,
    entity_type_id uuid NOT NULL,
    entity_id text NOT NULL,
    occurred_at timestamp with time zone DEFAULT now() NOT NULL,
    outcome text,
    context jsonb
)
PARTITION BY RANGE (occurred_at);


--
-- Name: audit_logs_default; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.audit_logs_default (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid,
    action_id uuid NOT NULL,
    entity_type_id uuid NOT NULL,
    entity_id text NOT NULL,
    occurred_at timestamp with time zone DEFAULT now() NOT NULL,
    outcome text,
    context jsonb
);


--
-- Name: audit_logs_y2025; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.audit_logs_y2025 (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid,
    action_id uuid NOT NULL,
    entity_type_id uuid NOT NULL,
    entity_id text NOT NULL,
    occurred_at timestamp with time zone DEFAULT now() NOT NULL,
    outcome text,
    context jsonb
);


--
-- Name: audit_logs_y2026; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.audit_logs_y2026 (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid,
    action_id uuid NOT NULL,
    entity_type_id uuid NOT NULL,
    entity_id text NOT NULL,
    occurred_at timestamp with time zone DEFAULT now() NOT NULL,
    outcome text,
    context jsonb
);


--
-- Name: audit_logs_y2027; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.audit_logs_y2027 (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid,
    action_id uuid NOT NULL,
    entity_type_id uuid NOT NULL,
    entity_id text NOT NULL,
    occurred_at timestamp with time zone DEFAULT now() NOT NULL,
    outcome text,
    context jsonb
);


--
-- Name: auth_token_blacklist; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.auth_token_blacklist (
    jti text NOT NULL,
    user_id uuid,
    revoked_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: catalog_installations; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.catalog_installations (
    installation_key text NOT NULL,
    installed_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    prior_active_categories jsonb NOT NULL
);


--
-- Name: categories; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.categories (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    name public.citext NOT NULL,
    slug text NOT NULL,
    department_id uuid NOT NULL,
    parent_id uuid,
    sort_order integer DEFAULT 0 NOT NULL,
    description text,
    deleted_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: commerce_route_events; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.commerce_route_events (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    route_id uuid NOT NULL,
    future_offering_id uuid NOT NULL,
    user_id uuid,
    session_id text,
    source_surface text,
    ip_hash text,
    user_agent_hash text,
    clicked_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT commerce_route_events_source_surface_check CHECK (((source_surface IS NULL) OR (source_surface = ANY (ARRAY['notification'::text, 'direct'::text]))))
);


--
-- Name: commerce_routes; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.commerce_routes (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    future_offering_id uuid NOT NULL,
    merchant_id uuid NOT NULL,
    destination_url text NOT NULL,
    route_token_hash text NOT NULL,
    is_active boolean DEFAULT true NOT NULL,
    expires_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    deleted_at timestamp with time zone,
    CONSTRAINT commerce_routes_destination_url_check CHECK ((destination_url ~* '^https?://'::text))
);


--
-- Name: departments; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.departments (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    name public.citext NOT NULL,
    slug text NOT NULL,
    description text,
    sort_order integer DEFAULT 0 NOT NULL,
    deleted_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: engagement_actions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.engagement_actions (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    code text NOT NULL,
    name text NOT NULL,
    description text,
    is_active boolean DEFAULT true NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT engagement_actions_code_check CHECK (((code = lower(code)) AND (code ~ '^[a-z][a-z0-9_]*$'::text))),
    CONSTRAINT engagement_actions_name_check CHECK ((btrim(name) <> ''::text))
);


--
-- Name: entity_types; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.entity_types (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    name text NOT NULL,
    description text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: future_offering_beta_capacity; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.future_offering_beta_capacity (
    future_offering_id uuid NOT NULL,
    seats integer,
    CONSTRAINT future_offering_beta_capacity_seats_check CHECK (((seats IS NULL) OR ((seats >= 1) AND (seats <= 1000000000))))
);


--
-- Name: future_offering_media; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.future_offering_media (
    id uuid NOT NULL,
    future_offering_id uuid NOT NULL,
    media_kind text NOT NULL,
    alt_text text NOT NULL,
    display_order integer DEFAULT 0 NOT NULL,
    is_main boolean DEFAULT false NOT NULL,
    created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT future_offering_media_alt_text_check CHECK ((char_length(alt_text) <= 300)),
    CONSTRAINT future_offering_media_check CHECK (((NOT is_main) OR (media_kind = 'image'::text))),
    CONSTRAINT future_offering_media_display_order_check CHECK ((display_order >= 0)),
    CONSTRAINT future_offering_media_media_kind_check CHECK ((media_kind = ANY (ARRAY['image'::text, 'video'::text])))
);


--
-- Name: future_offering_media_variants; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.future_offering_media_variants (
    asset_id uuid NOT NULL,
    role text NOT NULL,
    object_id uuid NOT NULL,
    CONSTRAINT future_offering_media_variants_check CHECK ((asset_id <> object_id)),
    CONSTRAINT future_offering_media_variants_role_check CHECK ((role = ANY (ARRAY['card'::text, 'thumbnail'::text, 'original'::text])))
);


--
-- Name: future_offering_publication; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.future_offering_publication (
    future_offering_id uuid NOT NULL,
    brand_visible boolean DEFAULT true NOT NULL,
    activated_from_version timestamp with time zone NOT NULL,
    close_reason text,
    closed_at timestamp with time zone,
    CONSTRAINT future_offering_publication_check CHECK (((close_reason IS NULL) = (closed_at IS NULL))),
    CONSTRAINT future_offering_publication_close_reason_check CHECK (((close_reason IS NULL) OR ((char_length(btrim(close_reason)) >= 1) AND (char_length(btrim(close_reason)) <= 1000))))
);


--
-- Name: future_offering_revisions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.future_offering_revisions (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    future_offering_id uuid NOT NULL,
    version timestamp with time zone NOT NULL,
    operation text NOT NULL,
    actor_id uuid NOT NULL,
    before_facts jsonb NOT NULL,
    after_facts jsonb NOT NULL,
    created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT future_offering_revisions_operation_check CHECK ((operation = ANY (ARRAY['details'::text, 'media'::text, 'brand_visibility'::text, 'beta_capacity'::text, 'discard'::text])))
);


--
-- Name: future_offering_risk_flags; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.future_offering_risk_flags (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    future_offering_id uuid NOT NULL,
    flag_type text NOT NULL,
    severity text DEFAULT 'medium'::text NOT NULL,
    note text,
    resolved_at timestamp with time zone,
    resolved_by uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT future_offering_risk_flags_flag_type_check CHECK ((btrim(flag_type) <> ''::text)),
    CONSTRAINT future_offering_risk_flags_severity_check CHECK ((severity = ANY (ARRAY['low'::text, 'medium'::text, 'high'::text, 'critical'::text])))
);


--
-- Name: future_offering_trust_review_decisions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.future_offering_trust_review_decisions (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    review_id uuid NOT NULL,
    decision text NOT NULL,
    reason text,
    decided_by uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT future_offering_trust_review_decisions_decision_check CHECK ((decision = ANY (ARRAY['approved'::text, 'rejected'::text, 'changes_requested'::text])))
);


--
-- Name: future_offering_trust_reviews; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.future_offering_trust_reviews (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    future_offering_id uuid NOT NULL,
    review_status text DEFAULT 'pending'::text NOT NULL,
    risk_level text DEFAULT 'normal'::text NOT NULL,
    assigned_to uuid,
    reviewed_by uuid,
    reviewed_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT future_offering_trust_reviews_review_status_check CHECK ((review_status = ANY (ARRAY['pending'::text, 'in_review'::text, 'approved'::text, 'rejected'::text, 'changes_requested'::text]))),
    CONSTRAINT future_offering_trust_reviews_risk_level_check CHECK ((risk_level = ANY (ARRAY['low'::text, 'normal'::text, 'elevated'::text, 'high'::text])))
);


--
-- Name: global_handles; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.global_handles (
    handle text NOT NULL,
    entity_type text NOT NULL,
    entity_id uuid NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT chk_global_handles_entity_type CHECK ((entity_type = ANY (ARRAY['user'::text, 'merchant'::text]))),
    CONSTRAINT chk_global_handles_lowercase CHECK ((handle = lower(TRIM(BOTH FROM handle))))
);


--
-- Name: media_objects; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.media_objects (
    id uuid NOT NULL,
    owner_user_id uuid,
    purpose text NOT NULL,
    storage_driver text NOT NULL,
    storage_location text NOT NULL,
    content_type text NOT NULL,
    byte_size bigint NOT NULL,
    sha256 text NOT NULL,
    state text NOT NULL,
    created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    cleanup_after timestamp with time zone DEFAULT (clock_timestamp() + '24:00:00'::interval) NOT NULL,
    CONSTRAINT media_objects_byte_size_check CHECK ((byte_size > 0)),
    CONSTRAINT media_objects_sha256_check CHECK ((sha256 ~ '^[0-9a-f]{64}$'::text)),
    CONSTRAINT media_objects_state_check CHECK ((state = ANY (ARRAY['staged'::text, 'active'::text, 'retired'::text]))),
    CONSTRAINT media_objects_storage_driver_check CHECK ((storage_driver = ANY (ARRAY['filesystem'::text, 'gcs'::text])))
);


--
-- Name: merchant_accounts; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.merchant_accounts (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    merchant_id uuid NOT NULL,
    principal_user_id uuid NOT NULL,
    account_status text DEFAULT 'pending'::text NOT NULL,
    onboarded_at timestamp with time zone,
    first_platform_visit_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    deleted_at timestamp with time zone,
    CONSTRAINT merchant_accounts_account_status_check CHECK ((account_status = ANY (ARRAY['pending'::text, 'active'::text, 'suspended'::text, 'closed'::text])))
);


--
-- Name: merchant_billable_event_fee_types; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.merchant_billable_event_fee_types (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    billable_event_type text NOT NULL,
    fee_type_id uuid NOT NULL,
    is_active boolean DEFAULT true NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: merchant_billable_events; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.merchant_billable_events (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    merchant_id uuid NOT NULL,
    future_offering_id uuid NOT NULL,
    future_offering_event_id uuid,
    billing_period_id uuid,
    engagement_event_id uuid,
    billable_event_type text NOT NULL,
    gross_event_value numeric(19,4),
    currency character(3),
    occurred_at timestamp with time zone NOT NULL,
    confirmed_at timestamp with time zone,
    rejected_at timestamp with time zone,
    reversed_at timestamp with time zone,
    status text DEFAULT 'pending'::text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT chk_merchant_billable_events_currency CHECK (((currency IS NULL) OR (currency ~ '^[A-Z]{3}$'::text))),
    CONSTRAINT chk_merchant_billable_events_gross_event_value CHECK (((gross_event_value IS NULL) OR (gross_event_value >= (0)::numeric))),
    CONSTRAINT chk_merchant_billable_events_source_count CHECK ((num_nonnulls(future_offering_event_id, billing_period_id, engagement_event_id) = 1)),
    CONSTRAINT chk_merchant_billable_events_source_type CHECK ((((billable_event_type = 'anticipation_intelligence_activation'::text) AND (future_offering_event_id IS NOT NULL) AND (billing_period_id IS NULL) AND (engagement_event_id IS NULL)) OR ((billable_event_type = 'platform_service'::text) AND (future_offering_event_id IS NULL) AND (billing_period_id IS NOT NULL) AND (engagement_event_id IS NULL)) OR ((billable_event_type = ANY (ARRAY['watch'::text, 'waitlist'::text, 'early_access_request'::text, 'beta'::text, 'reservation_interest'::text, 'preorder_intent'::text])) AND (future_offering_event_id IS NULL) AND (billing_period_id IS NULL) AND (engagement_event_id IS NOT NULL)))),
    CONSTRAINT chk_merchant_billable_events_status CHECK ((status = ANY (ARRAY['pending'::text, 'confirmed'::text, 'rejected'::text, 'reversed'::text]))),
    CONSTRAINT chk_merchant_billable_events_status_timestamps CHECK ((((status = 'pending'::text) AND (confirmed_at IS NULL) AND (rejected_at IS NULL) AND (reversed_at IS NULL)) OR ((status = 'confirmed'::text) AND (confirmed_at IS NOT NULL) AND (rejected_at IS NULL) AND (reversed_at IS NULL)) OR ((status = 'rejected'::text) AND (confirmed_at IS NULL) AND (rejected_at IS NOT NULL) AND (reversed_at IS NULL)) OR ((status = 'reversed'::text) AND (confirmed_at IS NOT NULL) AND (rejected_at IS NULL) AND (reversed_at IS NOT NULL)))),
    CONSTRAINT chk_merchant_billable_events_type CHECK ((billable_event_type = ANY (ARRAY['anticipation_intelligence_activation'::text, 'platform_service'::text, 'watch'::text, 'waitlist'::text, 'early_access_request'::text, 'beta'::text, 'reservation_interest'::text, 'preorder_intent'::text]))),
    CONSTRAINT chk_merchant_billable_events_value_currency CHECK ((((gross_event_value IS NULL) AND (currency IS NULL)) OR ((gross_event_value IS NOT NULL) AND (currency IS NOT NULL))))
);


--
-- Name: merchant_billing_accounts; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.merchant_billing_accounts (
    merchant_id uuid NOT NULL,
    status text NOT NULL,
    currency character(3) NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT merchant_billing_accounts_currency_check CHECK ((currency ~ '^[A-Z]{3}$'::text)),
    CONSTRAINT merchant_billing_accounts_status_check CHECK ((status = ANY (ARRAY['active'::text, 'suspended'::text, 'closed'::text])))
);


--
-- Name: merchant_billing_ledger_entries; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.merchant_billing_ledger_entries (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    merchant_id uuid NOT NULL,
    entry_type text NOT NULL,
    fee_type_id uuid,
    amount numeric(19,4) NOT NULL,
    currency character(3) DEFAULT 'USD'::bpchar NOT NULL,
    reference_type text,
    reference_id uuid,
    note text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT chk_merchant_billing_ledger_fee_type CHECK ((((entry_type = 'fee_debit'::text) AND (fee_type_id IS NOT NULL)) OR ((entry_type <> 'fee_debit'::text) AND (fee_type_id IS NULL)))),
    CONSTRAINT merchant_billing_ledger_entries_amount_check CHECK ((amount > (0)::numeric)),
    CONSTRAINT merchant_billing_ledger_entries_currency_check CHECK ((currency ~ '^[A-Z]{3}$'::text)),
    CONSTRAINT merchant_billing_ledger_entries_entry_type_check CHECK ((entry_type = ANY (ARRAY['deposit_credit'::text, 'platform_credit_grant'::text, 'platform_credit_application'::text, 'fee_debit'::text, 'refund_credit'::text, 'adjustment_credit'::text, 'adjustment_debit'::text, 'reversal_credit'::text, 'reversal_debit'::text])))
);


--
-- Name: merchant_contacts; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.merchant_contacts (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    merchant_id uuid NOT NULL,
    contact_type text NOT NULL,
    name text NOT NULL,
    email public.citext NOT NULL,
    phone text,
    is_active boolean DEFAULT true NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT merchant_contacts_contact_type_check CHECK ((contact_type = ANY (ARRAY['primary'::text, 'billing'::text, 'technical'::text, 'support'::text])))
);


--
-- Name: merchant_domains; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.merchant_domains (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    merchant_id uuid NOT NULL,
    domain text NOT NULL,
    verification_status text DEFAULT 'pending'::text NOT NULL,
    verified_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT merchant_domains_verification_status_check CHECK ((verification_status = ANY (ARRAY['pending'::text, 'verified'::text, 'failed'::text, 'revoked'::text])))
);


--
-- Name: merchant_fee_calculations; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.merchant_fee_calculations (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    merchant_id uuid NOT NULL,
    billable_event_id uuid NOT NULL,
    fee_schedule_id uuid,
    fee_type_id uuid NOT NULL,
    calculation_method text NOT NULL,
    fee_rate numeric(9,6),
    flat_fee_amount numeric(19,4),
    calculated_fee_amount numeric(19,4) NOT NULL,
    currency character(3) DEFAULT 'USD'::bpchar NOT NULL,
    calculation_basis jsonb DEFAULT '{}'::jsonb NOT NULL,
    calculated_at timestamp with time zone DEFAULT now() NOT NULL,
    status text DEFAULT 'pending'::text NOT NULL,
    approved_at timestamp with time zone,
    settled_at timestamp with time zone,
    waived_at timestamp with time zone,
    reversed_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT chk_merchant_fee_calculations_basis_object CHECK ((jsonb_typeof(calculation_basis) = 'object'::text)),
    CONSTRAINT chk_merchant_fee_calculations_calculated_fee_amount CHECK ((calculated_fee_amount >= (0)::numeric)),
    CONSTRAINT chk_merchant_fee_calculations_calculation_method CHECK ((calculation_method = ANY (ARRAY['flat'::text, 'percentage'::text, 'hybrid'::text, 'negotiated'::text]))),
    CONSTRAINT chk_merchant_fee_calculations_currency CHECK ((currency ~ '^[A-Z]{3}$'::text)),
    CONSTRAINT chk_merchant_fee_calculations_fee_rate CHECK (((fee_rate IS NULL) OR (fee_rate >= (0)::numeric))),
    CONSTRAINT chk_merchant_fee_calculations_flat_fee_amount CHECK (((flat_fee_amount IS NULL) OR (flat_fee_amount >= (0)::numeric))),
    CONSTRAINT chk_merchant_fee_calculations_lifecycle_times CHECK ((((approved_at IS NULL) OR (approved_at >= calculated_at)) AND ((settled_at IS NULL) OR ((approved_at IS NOT NULL) AND (settled_at >= approved_at))) AND ((waived_at IS NULL) OR (waived_at >= COALESCE(approved_at, calculated_at))) AND ((reversed_at IS NULL) OR (reversed_at >= COALESCE(settled_at, waived_at, approved_at, calculated_at))))),
    CONSTRAINT chk_merchant_fee_calculations_method_inputs CHECK ((((calculation_method = 'flat'::text) AND (flat_fee_amount IS NOT NULL) AND (fee_rate IS NULL)) OR ((calculation_method = 'percentage'::text) AND (fee_rate IS NOT NULL) AND (flat_fee_amount IS NULL)) OR ((calculation_method = 'hybrid'::text) AND (fee_rate IS NOT NULL) AND (flat_fee_amount IS NOT NULL)) OR (calculation_method = 'negotiated'::text))),
    CONSTRAINT chk_merchant_fee_calculations_status CHECK ((status = ANY (ARRAY['pending'::text, 'approved'::text, 'settled'::text, 'waived'::text, 'reversed'::text]))),
    CONSTRAINT chk_merchant_fee_calculations_status_timestamps CHECK ((((status = 'pending'::text) AND (approved_at IS NULL) AND (settled_at IS NULL) AND (waived_at IS NULL) AND (reversed_at IS NULL)) OR ((status = 'approved'::text) AND (approved_at IS NOT NULL) AND (settled_at IS NULL) AND (waived_at IS NULL) AND (reversed_at IS NULL)) OR ((status = 'settled'::text) AND (approved_at IS NOT NULL) AND (settled_at IS NOT NULL) AND (waived_at IS NULL) AND (reversed_at IS NULL)) OR ((status = 'waived'::text) AND (settled_at IS NULL) AND (waived_at IS NOT NULL) AND (reversed_at IS NULL)) OR ((status = 'reversed'::text) AND (reversed_at IS NOT NULL) AND (((settled_at IS NULL) AND (waived_at IS NULL)) OR ((approved_at IS NOT NULL) AND (settled_at IS NOT NULL) AND (waived_at IS NULL)) OR ((settled_at IS NULL) AND (waived_at IS NOT NULL))))))
);


--
-- Name: merchant_fee_reversals; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.merchant_fee_reversals (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    merchant_id uuid NOT NULL,
    original_fee_calculation_id uuid NOT NULL,
    reversal_fee_calculation_id uuid NOT NULL,
    reversal_reason text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT chk_fee_reversal_different_calculations CHECK ((original_fee_calculation_id <> reversal_fee_calculation_id))
);


--
-- Name: merchant_fee_types; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.merchant_fee_types (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    code text NOT NULL,
    display_name text NOT NULL,
    is_active boolean DEFAULT true NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT merchant_fee_types_code_check CHECK ((btrim(code) <> ''::text)),
    CONSTRAINT merchant_fee_types_display_name_check CHECK ((btrim(display_name) <> ''::text))
);


--
-- Name: merchant_fee_waivers; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.merchant_fee_waivers (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    merchant_id uuid NOT NULL,
    fee_type_id uuid NOT NULL,
    waiver_type text NOT NULL,
    waiver_value numeric(19,4) DEFAULT 0 NOT NULL,
    currency character(3) DEFAULT 'USD'::bpchar NOT NULL,
    starts_at timestamp with time zone DEFAULT now() NOT NULL,
    ends_at timestamp with time zone,
    is_active boolean DEFAULT true NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    deleted_at timestamp with time zone,
    CONSTRAINT chk_merchant_fee_waivers_effective_window CHECK (((ends_at IS NULL) OR (ends_at > starts_at))),
    CONSTRAINT merchant_fee_waivers_check CHECK (((waiver_value >= (0)::numeric) AND ((waiver_type <> 'percentage'::text) OR (waiver_value <= (100)::numeric)))),
    CONSTRAINT merchant_fee_waivers_currency_check CHECK ((currency ~ '^[A-Z]{3}$'::text)),
    CONSTRAINT merchant_fee_waivers_waiver_type_check CHECK ((waiver_type = ANY (ARRAY['full'::text, 'percentage'::text, 'fixed_amount'::text])))
);


--
-- Name: merchant_future_offering_billing_periods; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.merchant_future_offering_billing_periods (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    service_term_id uuid NOT NULL,
    future_offering_id uuid NOT NULL,
    period_number integer NOT NULL,
    period_starts_on date NOT NULL,
    period_ends_on date NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT chk_merchant_future_offering_billing_periods_window CHECK ((period_ends_on > period_starts_on)),
    CONSTRAINT merchant_future_offering_billing_periods_period_number_check CHECK (((period_number > 0) AND (period_number <= 1188)))
);


--
-- Name: merchant_future_offering_engagement_action_groups; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.merchant_future_offering_engagement_action_groups (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    future_offering_id uuid NOT NULL,
    name text,
    display_order integer DEFAULT 0 NOT NULL,
    max_selections integer,
    is_active boolean DEFAULT true NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT merchant_future_offering_engagement_action__display_order_check CHECK ((display_order >= 0)),
    CONSTRAINT merchant_future_offering_engagement_action_max_selections_check CHECK (((max_selections IS NULL) OR (max_selections >= 1)))
);


--
-- Name: merchant_future_offering_engagement_options; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.merchant_future_offering_engagement_options (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    future_offering_id uuid NOT NULL,
    engagement_action_group_id uuid NOT NULL,
    engagement_action_id uuid NOT NULL,
    quantity_enabled boolean DEFAULT false NOT NULL,
    min_quantity integer,
    max_quantity integer,
    display_order integer DEFAULT 0 NOT NULL,
    is_active boolean DEFAULT true NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT chk_merchant_future_offering_engagement_options_quantity CHECK ((((quantity_enabled = false) AND (min_quantity IS NULL) AND (max_quantity IS NULL)) OR ((quantity_enabled = true) AND (min_quantity IS NOT NULL) AND (min_quantity >= 1) AND ((max_quantity IS NULL) OR (max_quantity >= min_quantity))))),
    CONSTRAINT merchant_future_offering_engagement_options_display_order_check CHECK ((display_order >= 0))
);


--
-- Name: merchant_future_offering_service_periods; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.merchant_future_offering_service_periods (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    service_term_id uuid NOT NULL,
    future_offering_id uuid NOT NULL,
    period_number integer NOT NULL,
    period_starts_on date NOT NULL,
    period_ends_on date NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT chk_merchant_future_offering_service_periods_window CHECK ((period_ends_on > period_starts_on)),
    CONSTRAINT merchant_future_offering_service_periods_period_number_check CHECK ((period_number > 0))
);


--
-- Name: merchant_future_offering_service_terms; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.merchant_future_offering_service_terms (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    future_offering_id uuid NOT NULL,
    duration_months integer NOT NULL,
    term_starts_on date,
    term_ends_on date,
    term_status text DEFAULT 'proposed'::text NOT NULL,
    supersedes_service_term_id uuid,
    established_at timestamp with time zone,
    superseded_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT chk_merchant_future_offering_service_terms_established CHECK (((term_status <> 'established'::text) OR ((term_starts_on IS NOT NULL) AND (term_ends_on IS NOT NULL) AND (established_at IS NOT NULL) AND (superseded_at IS NULL)))),
    CONSTRAINT chk_merchant_future_offering_service_terms_established_after_cr CHECK (((established_at IS NULL) OR (established_at >= created_at))),
    CONSTRAINT chk_merchant_future_offering_service_terms_no_self_supersession CHECK (((supersedes_service_term_id IS NULL) OR (supersedes_service_term_id <> id))),
    CONSTRAINT chk_merchant_future_offering_service_terms_proposed CHECK (((term_status <> 'proposed'::text) OR ((established_at IS NULL) AND (superseded_at IS NULL) AND (supersedes_service_term_id IS NULL)))),
    CONSTRAINT chk_merchant_future_offering_service_terms_superseded CHECK (((term_status <> 'superseded'::text) OR ((term_starts_on IS NOT NULL) AND (term_ends_on IS NOT NULL) AND (established_at IS NOT NULL) AND (superseded_at IS NOT NULL)))),
    CONSTRAINT chk_merchant_future_offering_service_terms_superseded_after_est CHECK (((superseded_at IS NULL) OR ((established_at IS NOT NULL) AND (superseded_at >= established_at)))),
    CONSTRAINT chk_merchant_future_offering_service_terms_window CHECK (((term_starts_on IS NULL) OR (term_ends_on IS NULL) OR (term_ends_on > term_starts_on))),
    CONSTRAINT merchant_future_offering_service_terms_duration_months_check CHECK (((duration_months > 0) AND (duration_months <= 1188))),
    CONSTRAINT merchant_future_offering_service_terms_term_status_check CHECK ((term_status = ANY (ARRAY['proposed'::text, 'established'::text, 'superseded'::text])))
);


--
-- Name: merchant_future_offerings; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.merchant_future_offerings (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    merchant_id uuid NOT NULL,
    project_name text NOT NULL,
    title text,
    summary text DEFAULT ''::text NOT NULL,
    description jsonb,
    category_id uuid,
    offering_type text,
    release_strategy text,
    access_policy text,
    status text DEFAULT 'draft'::text NOT NULL,
    launch_at timestamp with time zone,
    launch_window_precision text,
    launch_window_start date,
    launch_display_text text,
    submitted_at timestamp with time zone,
    approved_at timestamp with time zone,
    published_at timestamp with time zone,
    rejected_at timestamp with time zone,
    unpublished_at timestamp with time zone,
    archived_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    deleted_at timestamp with time zone,
    CONSTRAINT chk_merchant_future_offerings_launch_timing CHECK ((((launch_window_precision IS NULL) = (launch_window_start IS NULL)) AND (NOT ((launch_at IS NOT NULL) AND (launch_window_start IS NOT NULL))) AND ((launch_display_text IS NULL) OR (launch_at IS NOT NULL) OR (launch_window_start IS NOT NULL)))),
    CONSTRAINT chk_merchant_future_offerings_launch_window_alignment CHECK (((launch_window_start IS NULL) OR (launch_window_precision = 'day'::text) OR ((EXTRACT(day FROM launch_window_start) = (1)::numeric) AND ((launch_window_precision = 'month'::text) OR ((launch_window_precision = 'quarter'::text) AND (EXTRACT(month FROM launch_window_start) = ANY (ARRAY[(1)::numeric, (4)::numeric, (7)::numeric, (10)::numeric]))) OR ((launch_window_precision = 'half'::text) AND (EXTRACT(month FROM launch_window_start) = ANY (ARRAY[(1)::numeric, (7)::numeric]))) OR ((launch_window_precision = 'year'::text) AND (EXTRACT(month FROM launch_window_start) = (1)::numeric)))))),
    CONSTRAINT merchant_future_offerings_access_policy_check CHECK (((access_policy IS NULL) OR (access_policy = ANY (ARRAY['public'::text, 'invite_only'::text, 'approval_required'::text])))),
    CONSTRAINT merchant_future_offerings_description_check CHECK (((description IS NULL) OR ((jsonb_typeof(description) = 'object'::text) AND ((description ->> 'type'::text) = 'doc'::text)))),
    CONSTRAINT merchant_future_offerings_launch_display_text_check CHECK (((launch_display_text IS NULL) OR ((btrim(launch_display_text) <> ''::text) AND (char_length(launch_display_text) <= 80)))),
    CONSTRAINT merchant_future_offerings_launch_window_precision_check CHECK (((launch_window_precision IS NULL) OR (launch_window_precision = ANY (ARRAY['day'::text, 'month'::text, 'quarter'::text, 'half'::text, 'year'::text])))),
    CONSTRAINT merchant_future_offerings_offering_type_check CHECK (((offering_type IS NULL) OR (offering_type = ANY (ARRAY['product'::text, 'service'::text, 'event'::text, 'venue'::text, 'development'::text, 'experience'::text])))),
    CONSTRAINT merchant_future_offerings_project_name_check CHECK ((btrim(project_name) <> ''::text)),
    CONSTRAINT merchant_future_offerings_release_strategy_check CHECK (((release_strategy IS NULL) OR (release_strategy = ANY (ARRAY['drop'::text, 'scheduled'::text, 'rolling'::text, 'limited_quantity'::text])))),
    CONSTRAINT merchant_future_offerings_status_check CHECK ((status = ANY (ARRAY['draft'::text, 'submitted'::text, 'trust_review'::text, 'changes_requested'::text, 'approved'::text, 'published'::text, 'paused'::text, 'expired'::text, 'rejected'::text, 'unpublished'::text, 'archived'::text]))),
    CONSTRAINT merchant_future_offerings_title_check CHECK (((title IS NULL) OR (btrim(title) <> ''::text)))
);


--
-- Name: merchant_future_offerings_assets; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.merchant_future_offerings_assets (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    future_offering_id uuid NOT NULL,
    asset_type text NOT NULL,
    url text NOT NULL,
    alt_text text,
    display_order integer DEFAULT 0 NOT NULL,
    is_primary boolean DEFAULT false NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT merchant_future_offerings_assets_asset_type_check CHECK ((asset_type = ANY (ARRAY['hero_image'::text, 'gallery_image'::text, 'video'::text, 'document'::text, 'promo_asset'::text]))),
    CONSTRAINT merchant_future_offerings_assets_url_check CHECK ((url ~* '^https?://'::text))
);


--
-- Name: merchant_future_offerings_events; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.merchant_future_offerings_events (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    future_offering_id uuid NOT NULL,
    event_type text NOT NULL,
    from_status text,
    to_status text,
    note text,
    performed_by uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT merchant_future_offerings_events_event_type_check CHECK ((event_type = ANY (ARRAY['created'::text, 'submitted_for_activation'::text, 'sent_to_trust_review'::text, 'changes_requested'::text, 'approved'::text, 'activation_payment_satisfied'::text, 'activated'::text, 'published'::text, 'paused'::text, 'expired'::text, 'rejected'::text, 'unpublished'::text, 'archived'::text, 'restored'::text])))
);


--
-- Name: merchant_invoice_items; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.merchant_invoice_items (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    invoice_id uuid NOT NULL,
    fee_calculation_id uuid NOT NULL,
    description text NOT NULL,
    quantity numeric(19,4) NOT NULL,
    unit_amount numeric(19,4) NOT NULL,
    line_amount numeric(19,4) NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT chk_merchant_invoice_items_description_length CHECK (((char_length(description) >= 1) AND (char_length(description) <= 500))),
    CONSTRAINT chk_merchant_invoice_items_description_trimmed CHECK ((description = btrim(description))),
    CONSTRAINT chk_merchant_invoice_items_line_amount CHECK ((line_amount = (quantity * unit_amount))),
    CONSTRAINT chk_merchant_invoice_items_quantity CHECK ((quantity > (0)::numeric)),
    CONSTRAINT chk_merchant_invoice_items_unit_amount CHECK ((unit_amount >= (0)::numeric)),
    CONSTRAINT merchant_invoice_items_line_amount_check CHECK ((line_amount >= (0)::numeric))
);


--
-- Name: merchant_invoices; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.merchant_invoices (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    merchant_id uuid NOT NULL,
    future_offering_id uuid NOT NULL,
    invoice_number text NOT NULL,
    invoice_status text DEFAULT 'draft'::text NOT NULL,
    subtotal_amount numeric(19,4) DEFAULT 0 NOT NULL,
    total_amount numeric(19,4) DEFAULT 0 NOT NULL,
    amount_paid numeric(19,4) DEFAULT 0 NOT NULL,
    currency character(3) NOT NULL,
    issued_at timestamp with time zone,
    due_at timestamp with time zone,
    paid_at timestamp with time zone,
    voided_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT chk_merchant_invoice_amount_paid CHECK ((amount_paid <= total_amount)),
    CONSTRAINT chk_merchant_invoice_draft_state CHECK (((invoice_status <> 'draft'::text) OR ((amount_paid = (0)::numeric) AND (issued_at IS NULL) AND (due_at IS NULL) AND (paid_at IS NULL) AND (voided_at IS NULL)))),
    CONSTRAINT chk_merchant_invoice_due_after_issue CHECK (((due_at IS NULL) OR ((issued_at IS NOT NULL) AND (due_at >= issued_at)))),
    CONSTRAINT chk_merchant_invoice_issued_state CHECK (((invoice_status <> 'issued'::text) OR ((amount_paid = (0)::numeric) AND (issued_at IS NOT NULL) AND (paid_at IS NULL) AND (voided_at IS NULL)))),
    CONSTRAINT chk_merchant_invoice_number_canonical CHECK (((invoice_number = btrim(invoice_number)) AND (invoice_number <> ''::text))),
    CONSTRAINT chk_merchant_invoice_overdue_state CHECK (((invoice_status <> 'overdue'::text) OR ((amount_paid < total_amount) AND (issued_at IS NOT NULL) AND (due_at IS NOT NULL) AND (paid_at IS NULL) AND (voided_at IS NULL)))),
    CONSTRAINT chk_merchant_invoice_paid_after_issue CHECK (((paid_at IS NULL) OR ((issued_at IS NOT NULL) AND (paid_at >= issued_at)))),
    CONSTRAINT chk_merchant_invoice_paid_state CHECK (((invoice_status <> 'paid'::text) OR ((amount_paid = total_amount) AND (issued_at IS NOT NULL) AND (paid_at IS NOT NULL) AND (voided_at IS NULL)))),
    CONSTRAINT chk_merchant_invoice_partially_paid_state CHECK (((invoice_status <> 'partially_paid'::text) OR ((amount_paid > (0)::numeric) AND (amount_paid < total_amount) AND (issued_at IS NOT NULL) AND (paid_at IS NULL) AND (voided_at IS NULL)))),
    CONSTRAINT chk_merchant_invoice_void_state CHECK (((invoice_status <> 'void'::text) OR ((amount_paid = (0)::numeric) AND (issued_at IS NOT NULL) AND (paid_at IS NULL) AND (voided_at IS NOT NULL)))),
    CONSTRAINT chk_merchant_invoice_voided_after_issue CHECK (((voided_at IS NULL) OR ((issued_at IS NOT NULL) AND (voided_at >= issued_at)))),
    CONSTRAINT chk_merchant_invoices_invoice_number_length CHECK ((char_length(invoice_number) <= 64)),
    CONSTRAINT merchant_invoices_amount_paid_check CHECK ((amount_paid >= (0)::numeric)),
    CONSTRAINT merchant_invoices_currency_check CHECK ((currency ~ '^[A-Z]{3}$'::text)),
    CONSTRAINT merchant_invoices_invoice_status_check CHECK ((invoice_status = ANY (ARRAY['draft'::text, 'issued'::text, 'partially_paid'::text, 'paid'::text, 'overdue'::text, 'void'::text]))),
    CONSTRAINT merchant_invoices_subtotal_amount_check CHECK ((subtotal_amount >= (0)::numeric)),
    CONSTRAINT merchant_invoices_total_amount_check CHECK ((total_amount >= (0)::numeric))
);


--
-- Name: merchant_payment_methods; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.merchant_payment_methods (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    merchant_id uuid NOT NULL,
    payment_method_type text NOT NULL,
    display_label text,
    last_four text,
    status text DEFAULT 'active'::text NOT NULL,
    is_default boolean DEFAULT false NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    deleted_at timestamp with time zone,
    CONSTRAINT ck_merchant_payment_methods_default_operational CHECK (((is_default = false) OR ((status = 'active'::text) AND (deleted_at IS NULL)))),
    CONSTRAINT ck_merchant_payment_methods_expired_card_only CHECK (((status <> 'expired'::text) OR (payment_method_type = 'card'::text))),
    CONSTRAINT merchant_payment_methods_display_label_check CHECK (((display_label IS NULL) OR (char_length(display_label) <= 255))),
    CONSTRAINT merchant_payment_methods_last_four_check CHECK (((last_four IS NULL) OR (last_four ~ '^[0-9]{4}$'::text))),
    CONSTRAINT merchant_payment_methods_payment_method_type_check CHECK ((payment_method_type = ANY (ARRAY['card'::text, 'bank_account'::text, 'wire'::text, 'manual_invoice'::text]))),
    CONSTRAINT merchant_payment_methods_status_check CHECK ((status = ANY (ARRAY['active'::text, 'inactive'::text, 'expired'::text, 'revoked'::text])))
);


--
-- Name: merchant_payments; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.merchant_payments (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    merchant_id uuid NOT NULL,
    invoice_id uuid,
    payment_method_id uuid,
    payment_status text DEFAULT 'pending'::text NOT NULL,
    amount numeric(19,4) NOT NULL,
    currency character(3) DEFAULT 'USD'::bpchar NOT NULL,
    processor_name text,
    processor_transaction_id text,
    received_at timestamp with time zone,
    failed_at timestamp with time zone,
    failure_reason text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT chk_merchant_payment_failed_at CHECK (((payment_status <> 'failed'::text) OR (failed_at IS NOT NULL))),
    CONSTRAINT chk_merchant_payment_failure_reason CHECK (((payment_status <> 'failed'::text) OR (failure_reason IS NOT NULL))),
    CONSTRAINT chk_merchant_payment_processor_transaction_id CHECK (((payment_status <> 'succeeded'::text) OR (processor_transaction_id IS NOT NULL))),
    CONSTRAINT chk_merchant_payment_received_at CHECK (((payment_status <> 'succeeded'::text) OR (received_at IS NOT NULL))),
    CONSTRAINT merchant_payments_amount_check CHECK ((amount > (0)::numeric)),
    CONSTRAINT merchant_payments_currency_check CHECK ((currency ~ '^[A-Z]{3}$'::text)),
    CONSTRAINT merchant_payments_payment_status_check CHECK ((payment_status = ANY (ARRAY['pending'::text, 'processing'::text, 'succeeded'::text, 'failed'::text, 'refunded'::text, 'cancelled'::text])))
);


--
-- Name: merchant_platform_credit_accounts; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.merchant_platform_credit_accounts (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    merchant_id uuid NOT NULL,
    status text DEFAULT 'active'::text NOT NULL,
    original_amount numeric(19,4) NOT NULL,
    remaining_amount numeric(19,4) NOT NULL,
    currency character(3) NOT NULL,
    starts_at timestamp with time zone DEFAULT now() NOT NULL,
    expires_at timestamp with time zone,
    source_code text,
    note text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT chk_merchant_platform_credit_accounts_amounts CHECK ((remaining_amount <= original_amount)),
    CONSTRAINT chk_merchant_platform_credit_accounts_dates CHECK (((expires_at IS NULL) OR (expires_at > starts_at))),
    CONSTRAINT merchant_platform_credit_accounts_currency_check CHECK ((currency ~ '^[A-Z]{3}$'::text)),
    CONSTRAINT merchant_platform_credit_accounts_note_check CHECK (((note IS NULL) OR (char_length(note) <= 2000))),
    CONSTRAINT merchant_platform_credit_accounts_original_amount_check CHECK ((original_amount > (0)::numeric)),
    CONSTRAINT merchant_platform_credit_accounts_remaining_amount_check CHECK ((remaining_amount >= (0)::numeric)),
    CONSTRAINT merchant_platform_credit_accounts_source_code_check CHECK (((source_code IS NULL) OR (char_length(source_code) <= 128))),
    CONSTRAINT merchant_platform_credit_accounts_status_check CHECK ((status = ANY (ARRAY['active'::text, 'exhausted'::text, 'expired'::text, 'cancelled'::text])))
);


--
-- Name: merchant_platform_credit_applications; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.merchant_platform_credit_applications (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    credit_account_id uuid NOT NULL,
    fee_calculation_id uuid NOT NULL,
    applied_amount numeric(19,4) NOT NULL,
    currency character(3) NOT NULL,
    applied_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT merchant_platform_credit_applications_applied_amount_positive_c CHECK ((applied_amount > (0)::numeric)),
    CONSTRAINT merchant_platform_credit_applications_currency_format_chk CHECK ((currency ~ '^[A-Z]{3}$'::text))
);


--
-- Name: merchant_platform_credit_eligible_fee_types; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.merchant_platform_credit_eligible_fee_types (
    credit_account_id uuid NOT NULL,
    fee_type_id uuid NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: merchant_program_fee_schedules; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.merchant_program_fee_schedules (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    fee_type_id uuid NOT NULL,
    billing_interval text NOT NULL,
    calculation_method text NOT NULL,
    flat_amount numeric(19,4),
    percentage_rate numeric(9,6),
    minimum_fee numeric(19,4),
    maximum_fee numeric(19,4),
    currency character(3) DEFAULT 'USD'::bpchar NOT NULL,
    is_active boolean DEFAULT true NOT NULL,
    effective_from timestamp with time zone DEFAULT now() NOT NULL,
    effective_to timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    deleted_at timestamp with time zone,
    CONSTRAINT chk_fee_schedule_effective_window CHECK (((effective_to IS NULL) OR (effective_to > effective_from))),
    CONSTRAINT chk_fee_schedule_flat_requires_amount CHECK (((calculation_method <> 'flat'::text) OR (flat_amount IS NOT NULL))),
    CONSTRAINT chk_fee_schedule_hybrid_requires_both CHECK (((calculation_method <> 'hybrid'::text) OR ((flat_amount IS NOT NULL) AND (percentage_rate IS NOT NULL)))),
    CONSTRAINT chk_fee_schedule_min_max CHECK (((maximum_fee IS NULL) OR (minimum_fee IS NULL) OR (maximum_fee >= minimum_fee))),
    CONSTRAINT chk_fee_schedule_percentage_requires_rate CHECK (((calculation_method <> 'percentage'::text) OR (percentage_rate IS NOT NULL))),
    CONSTRAINT merchant_program_fee_schedules_billing_interval_check CHECK ((billing_interval = ANY (ARRAY['one_time'::text, 'monthly'::text, 'annual'::text, 'event'::text]))),
    CONSTRAINT merchant_program_fee_schedules_calculation_method_check CHECK ((calculation_method = ANY (ARRAY['flat'::text, 'percentage'::text, 'hybrid'::text, 'negotiated'::text]))),
    CONSTRAINT merchant_program_fee_schedules_currency_check CHECK ((currency ~ '^[A-Z]{3}$'::text)),
    CONSTRAINT merchant_program_fee_schedules_flat_amount_check CHECK (((flat_amount IS NULL) OR (flat_amount >= (0)::numeric))),
    CONSTRAINT merchant_program_fee_schedules_maximum_fee_check CHECK (((maximum_fee IS NULL) OR (maximum_fee >= (0)::numeric))),
    CONSTRAINT merchant_program_fee_schedules_minimum_fee_check CHECK (((minimum_fee IS NULL) OR (minimum_fee >= (0)::numeric))),
    CONSTRAINT merchant_program_fee_schedules_percentage_rate_check CHECK (((percentage_rate IS NULL) OR (percentage_rate >= (0)::numeric)))
);


--
-- Name: merchant_registrations; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.merchant_registrations (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    principal_user_id uuid NOT NULL,
    registration_status text DEFAULT 'draft'::text NOT NULL,
    revision bigint DEFAULT 1 NOT NULL,
    legal_name text,
    dba_name text,
    tax_id text,
    address_line1 text,
    address_line2 text,
    address_city text,
    address_region text,
    address_postal_code text,
    address_country text,
    corporate_email text,
    contact_name text,
    phone text,
    website text,
    merchant_id uuid,
    completed_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT chk_merchant_registrations_lifecycle CHECK ((((registration_status = 'draft'::text) AND (merchant_id IS NULL) AND (completed_at IS NULL)) OR ((registration_status = 'completed'::text) AND (merchant_id IS NOT NULL) AND (completed_at IS NOT NULL) AND (legal_name IS NOT NULL) AND (dba_name IS NOT NULL) AND (tax_id IS NOT NULL) AND (address_line1 IS NOT NULL) AND (address_city IS NOT NULL) AND (address_country IS NOT NULL) AND (corporate_email IS NOT NULL) AND (contact_name IS NOT NULL) AND (phone IS NOT NULL) AND (website IS NOT NULL)))),
    CONSTRAINT merchant_registrations_address_city_check CHECK (((address_city IS NULL) OR ((char_length(address_city) >= 2) AND (char_length(address_city) <= 100)))),
    CONSTRAINT merchant_registrations_address_country_check CHECK (((address_country IS NULL) OR (address_country ~ '^[A-Z]{2}$'::text))),
    CONSTRAINT merchant_registrations_address_line1_check CHECK (((address_line1 IS NULL) OR ((char_length(address_line1) >= 3) AND (char_length(address_line1) <= 200)))),
    CONSTRAINT merchant_registrations_address_line2_check CHECK (((address_line2 IS NULL) OR ((char_length(address_line2) >= 1) AND (char_length(address_line2) <= 200)))),
    CONSTRAINT merchant_registrations_address_postal_code_check CHECK (((address_postal_code IS NULL) OR ((char_length(address_postal_code) >= 2) AND (char_length(address_postal_code) <= 16) AND (address_postal_code ~ '^[A-Z0-9]([A-Z0-9 -]*[A-Z0-9])?$'::text)))),
    CONSTRAINT merchant_registrations_address_region_check CHECK (((address_region IS NULL) OR ((char_length(address_region) >= 1) AND (char_length(address_region) <= 100)))),
    CONSTRAINT merchant_registrations_contact_name_check CHECK (((contact_name IS NULL) OR ((char_length(contact_name) >= 2) AND (char_length(contact_name) <= 150)))),
    CONSTRAINT merchant_registrations_corporate_email_check CHECK (((corporate_email IS NULL) OR ((char_length(corporate_email) <= 254) AND (corporate_email = lower(corporate_email)) AND (corporate_email ~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$'::text)))),
    CONSTRAINT merchant_registrations_dba_name_check CHECK (((dba_name IS NULL) OR ((char_length(dba_name) >= 2) AND (char_length(dba_name) <= 120)))),
    CONSTRAINT merchant_registrations_legal_name_check CHECK (((legal_name IS NULL) OR ((char_length(legal_name) >= 2) AND (char_length(legal_name) <= 200)))),
    CONSTRAINT merchant_registrations_phone_check CHECK (((phone IS NULL) OR (phone ~ '^\+[1-9][0-9]{9,14}$'::text))),
    CONSTRAINT merchant_registrations_registration_status_check CHECK ((registration_status = ANY (ARRAY['draft'::text, 'completed'::text]))),
    CONSTRAINT merchant_registrations_revision_check CHECK ((revision > 0)),
    CONSTRAINT merchant_registrations_tax_id_check CHECK (((tax_id IS NULL) OR ((char_length(tax_id) >= 4) AND (char_length(tax_id) <= 32) AND (tax_id ~ '^[A-Z0-9]([A-Z0-9 ./-]*[A-Z0-9])?$'::text)))),
    CONSTRAINT merchant_registrations_website_check CHECK (((website IS NULL) OR ((char_length(website) <= 2048) AND (website ~* '^https?://'::text))))
);


--
-- Name: merchant_trust_events; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.merchant_trust_events (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    merchant_id uuid NOT NULL,
    event_type text NOT NULL,
    previous_trust_tier text,
    new_trust_tier text,
    note text,
    performed_by uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: merchant_trust_notes; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.merchant_trust_notes (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    merchant_id uuid NOT NULL,
    note text NOT NULL,
    created_by uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: merchant_trust_profiles; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.merchant_trust_profiles (
    merchant_id uuid NOT NULL,
    trust_tier text DEFAULT 'pending'::text NOT NULL,
    risk_level text DEFAULT 'normal'::text NOT NULL,
    last_reviewed_at timestamp with time zone,
    reviewed_by uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT merchant_trust_profiles_risk_level_check CHECK ((risk_level = ANY (ARRAY['low'::text, 'normal'::text, 'elevated'::text, 'high'::text]))),
    CONSTRAINT merchant_trust_profiles_trust_tier_check CHECK ((trust_tier = ANY (ARRAY['pending'::text, 'verified'::text, 'trusted'::text, 'fast_track'::text, 'restricted'::text, 'suspended'::text])))
);


--
-- Name: merchant_verifications; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.merchant_verifications (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    merchant_id uuid NOT NULL,
    verification_type text NOT NULL,
    status text DEFAULT 'pending'::text NOT NULL,
    verified_at timestamp with time zone,
    expires_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT merchant_verifications_status_check CHECK ((status = ANY (ARRAY['pending'::text, 'verified'::text, 'failed'::text, 'expired'::text, 'revoked'::text]))),
    CONSTRAINT merchant_verifications_verification_type_check CHECK ((verification_type = ANY (ARRAY['email'::text, 'phone'::text, 'domain'::text, 'business'::text, 'identity'::text])))
);


--
-- Name: merchants; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.merchants (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    name public.citext NOT NULL,
    display_name text,
    logo_url text,
    website text,
    deleted_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: notification_channels; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.notification_channels (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    channel public.citext NOT NULL,
    description text DEFAULT ''::text NOT NULL,
    is_active boolean DEFAULT true NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: notification_types; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.notification_types (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    type public.citext NOT NULL,
    description text DEFAULT ''::text NOT NULL,
    is_active boolean DEFAULT true NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: oauth_login_states; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.oauth_login_states (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    state_hash text NOT NULL,
    provider text NOT NULL,
    redirect_uri text,
    code_verifier_hash text,
    nonce_hash text,
    expires_at timestamp with time zone NOT NULL,
    consumed_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT oauth_login_states_provider_check CHECK ((provider = ANY (ARRAY['google'::text, 'apple'::text, 'facebook'::text]))),
    CONSTRAINT oauth_login_states_redirect_uri_check CHECK (((redirect_uri IS NULL) OR (redirect_uri ~* '^https?://'::text)))
);


--
-- Name: outbox_events; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.outbox_events (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    aggregate_type text NOT NULL,
    aggregate_id uuid NOT NULL,
    event_type text NOT NULL,
    event_version integer NOT NULL,
    payload jsonb NOT NULL,
    idempotency_key text NOT NULL,
    correlation_id uuid,
    causation_id uuid,
    occurred_at timestamp with time zone DEFAULT now() NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    published_at timestamp with time zone,
    attempt_count integer DEFAULT 0 NOT NULL,
    next_attempt_at timestamp with time zone,
    claimed_at timestamp with time zone,
    claimed_by text,
    last_error text,
    dead_lettered_at timestamp with time zone,
    CONSTRAINT chk_outbox_events_claim_identity CHECK ((((claimed_at IS NULL) AND (claimed_by IS NULL)) OR ((claimed_at IS NOT NULL) AND (claimed_by IS NOT NULL) AND (btrim(claimed_by) <> ''::text)))),
    CONSTRAINT chk_outbox_events_dead_letter_after_created CHECK (((dead_lettered_at IS NULL) OR (dead_lettered_at >= created_at))),
    CONSTRAINT chk_outbox_events_published_after_created CHECK (((published_at IS NULL) OR (published_at >= created_at))),
    CONSTRAINT outbox_events_aggregate_type_check CHECK ((btrim(aggregate_type) <> ''::text)),
    CONSTRAINT outbox_events_attempt_count_check CHECK ((attempt_count >= 0)),
    CONSTRAINT outbox_events_event_type_check CHECK ((btrim(event_type) <> ''::text)),
    CONSTRAINT outbox_events_event_version_check CHECK ((event_version > 0)),
    CONSTRAINT outbox_events_idempotency_key_check CHECK ((btrim(idempotency_key) <> ''::text))
);


--
-- Name: password_resets; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.password_resets (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    token_hash text NOT NULL,
    expires_at timestamp with time zone NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: permissions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.permissions (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    name text NOT NULL,
    description text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: platform_bootstrap_claims; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.platform_bootstrap_claims (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    claimant_email public.citext,
    credential_hash bytea,
    status text DEFAULT 'pending'::text NOT NULL,
    issued_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    expires_at timestamp with time zone NOT NULL,
    resolved_at timestamp with time zone,
    completed_user_id uuid,
    CONSTRAINT platform_bootstrap_claims_check CHECK (((expires_at > issued_at) AND (expires_at <= (issued_at + '00:30:00'::interval)))),
    CONSTRAINT platform_bootstrap_claims_check1 CHECK ((((status = 'pending'::text) AND (claimant_email IS NOT NULL) AND (credential_hash IS NOT NULL) AND (resolved_at IS NULL) AND (completed_user_id IS NULL)) OR ((status = 'completed'::text) AND (claimant_email IS NULL) AND (credential_hash IS NULL) AND (resolved_at IS NOT NULL) AND (completed_user_id IS NOT NULL)) OR ((status = 'superseded'::text) AND (claimant_email IS NULL) AND (credential_hash IS NULL) AND (resolved_at IS NOT NULL) AND (completed_user_id IS NULL)))),
    CONSTRAINT platform_bootstrap_claims_check2 CHECK (((resolved_at IS NULL) OR (resolved_at >= issued_at))),
    CONSTRAINT platform_bootstrap_claims_credential_hash_check CHECK (((credential_hash IS NULL) OR (octet_length(credential_hash) = 32))),
    CONSTRAINT platform_bootstrap_claims_status_check CHECK ((status = ANY (ARRAY['pending'::text, 'completed'::text, 'superseded'::text])))
);


--
-- Name: platform_installation; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.platform_installation (
    singleton boolean DEFAULT true NOT NULL,
    installation_id uuid DEFAULT gen_random_uuid() NOT NULL,
    original_bootstrap_user_id uuid NOT NULL,
    bootstrap_succession_generation integer NOT NULL,
    bootstrap_claim_id uuid,
    ceremony_version smallint NOT NULL,
    establishment_source text DEFAULT 'email_claim'::text NOT NULL,
    completed_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT platform_installation_bootstrap_succession_generation_check CHECK ((bootstrap_succession_generation = 1)),
    CONSTRAINT platform_installation_ceremony_version_check CHECK ((ceremony_version = 1)),
    CONSTRAINT platform_installation_check CHECK (((establishment_source = 'email_claim'::text) = (bootstrap_claim_id IS NOT NULL))),
    CONSTRAINT platform_installation_establishment_source_check CHECK ((establishment_source = ANY (ARRAY['email_claim'::text, 'existing_root'::text]))),
    CONSTRAINT platform_installation_singleton_check CHECK (singleton)
);


--
-- Name: platform_setting_history; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.platform_setting_history (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    platform_setting_id uuid NOT NULL,
    setting_key text NOT NULL,
    previous_value jsonb,
    new_value jsonb NOT NULL,
    change_reason text,
    changed_by uuid,
    changed_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: platform_settings; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.platform_settings (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    setting_key text NOT NULL,
    setting_value jsonb NOT NULL,
    value_type text NOT NULL,
    description text DEFAULT ''::text NOT NULL,
    is_active boolean DEFAULT true NOT NULL,
    created_by uuid,
    updated_by uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    deleted_at timestamp with time zone,
    CONSTRAINT chk_platform_settings_key_format CHECK ((setting_key ~ '^[a-z][a-z0-9_]*$'::text)),
    CONSTRAINT platform_settings_value_type_check CHECK ((value_type = ANY (ARRAY['boolean'::text, 'integer'::text, 'decimal'::text, 'string'::text, 'json'::text])))
);


--
-- Name: refresh_tokens; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.refresh_tokens (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    token_hash text NOT NULL,
    expires_at timestamp with time zone NOT NULL,
    revoked_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: role_permissions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.role_permissions (
    role_id uuid NOT NULL,
    permission_id uuid NOT NULL
);


--
-- Name: roles; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.roles (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    name public.citext NOT NULL,
    description text NOT NULL,
    hierarchy_level integer NOT NULL,
    is_internal boolean DEFAULT false NOT NULL,
    assignable_at_signup boolean DEFAULT false NOT NULL,
    approval_required boolean DEFAULT false NOT NULL,
    is_active boolean DEFAULT true NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    deleted_at timestamp with time zone,
    CONSTRAINT chk_roles_internal_not_signup_assignable CHECK ((NOT (is_internal AND assignable_at_signup)))
);


--
-- Name: root_co_holder; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.root_co_holder (
    singleton boolean DEFAULT true NOT NULL,
    user_id uuid NOT NULL,
    appointed_by uuid NOT NULL,
    appointed_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT root_co_holder_check CHECK ((user_id <> appointed_by)),
    CONSTRAINT root_co_holder_singleton_check CHECK (singleton)
);


--
-- Name: root_consultant_grants; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.root_consultant_grants (
    id uuid NOT NULL,
    user_id uuid NOT NULL,
    issue_reference text NOT NULL,
    cio_reference text NOT NULL,
    executor text NOT NULL,
    capabilities text[] NOT NULL,
    granted_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    expires_at timestamp with time zone NOT NULL,
    revoked_at timestamp with time zone,
    CONSTRAINT root_consultant_grants_capabilities_check CHECK (((cardinality(capabilities) > 0) AND (capabilities <@ ARRAY['read_continuity'::text, 'read_administrators'::text, 'read_governance_history'::text]))),
    CONSTRAINT root_consultant_grants_check CHECK (((expires_at > granted_at) AND (expires_at <= (granted_at + '7 days'::interval)))),
    CONSTRAINT root_consultant_grants_cio_reference_check CHECK (((length(cio_reference) >= 1) AND (length(cio_reference) <= 200))),
    CONSTRAINT root_consultant_grants_executor_check CHECK (((length(executor) >= 1) AND (length(executor) <= 200))),
    CONSTRAINT root_consultant_grants_issue_reference_check CHECK (((length(issue_reference) >= 1) AND (length(issue_reference) <= 200)))
);


--
-- Name: root_continuity_events; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.root_continuity_events (
    id uuid NOT NULL,
    operation text NOT NULL,
    actor_id uuid,
    target_id uuid,
    transaction_id bigint DEFAULT txid_current() NOT NULL,
    before_state jsonb NOT NULL,
    after_state jsonb NOT NULL,
    evidence jsonb NOT NULL,
    occurred_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT root_continuity_events_check CHECK ((((operation = 'recovery'::text) OR (operation = ANY (ARRAY['consultant_grant'::text, 'consultant_revoke'::text]))) = (actor_id IS NULL))),
    CONSTRAINT root_continuity_events_operation_check CHECK ((operation = ANY (ARRAY['designate'::text, 'reorder'::text, 'undesignate'::text, 'appoint_co_root'::text, 'remove_co_root'::text, 'replace_co_root'::text, 'propose'::text, 'cancel'::text, 'accept'::text, 'recovery'::text, 'consultant_grant'::text, 'consultant_revoke'::text])))
);


--
-- Name: root_honorary_standing; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.root_honorary_standing (
    user_id uuid NOT NULL,
    succession_generation integer NOT NULL,
    recorded_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT root_honorary_standing_succession_generation_check CHECK ((succession_generation > 1))
);


--
-- Name: root_succession_events; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.root_succession_events (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    succession_generation integer NOT NULL,
    predecessor_user_id uuid,
    successor_user_id uuid NOT NULL,
    mechanism text NOT NULL,
    authorization_reference text,
    occurred_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT chk_root_succession_authorization_reference_length CHECK (((authorization_reference IS NULL) OR (char_length(authorization_reference) <= 200))),
    CONSTRAINT chk_root_succession_bootstrap_shape CHECK ((((mechanism = 'bootstrap'::text) = (succession_generation = 1)) AND ((mechanism = 'bootstrap'::text) = (predecessor_user_id IS NULL)))),
    CONSTRAINT chk_root_succession_distinct_successor CHECK (((predecessor_user_id IS NULL) OR (predecessor_user_id <> successor_user_id))),
    CONSTRAINT chk_root_succession_generation_positive CHECK ((succession_generation >= 1)),
    CONSTRAINT chk_root_succession_mechanism CHECK ((mechanism = ANY (ARRAY['bootstrap'::text, 'voluntary_transfer'::text, 'emergency_succession'::text])))
);


--
-- Name: root_succession_proposals; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.root_succession_proposals (
    id uuid NOT NULL,
    incumbent_id uuid NOT NULL,
    successor_id uuid NOT NULL,
    generation integer NOT NULL,
    status text NOT NULL,
    proposed_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    expires_at timestamp with time zone NOT NULL,
    resolved_at timestamp with time zone,
    CONSTRAINT root_succession_proposals_check CHECK ((incumbent_id <> successor_id)),
    CONSTRAINT root_succession_proposals_check1 CHECK (((expires_at > proposed_at) AND (expires_at <= (proposed_at + '72:00:00'::interval)))),
    CONSTRAINT root_succession_proposals_check2 CHECK (((status = 'pending'::text) = (resolved_at IS NULL))),
    CONSTRAINT root_succession_proposals_generation_check CHECK ((generation >= 1)),
    CONSTRAINT root_succession_proposals_status_check CHECK ((status = ANY (ARRAY['pending'::text, 'accepted'::text, 'cancelled'::text, 'expired'::text, 'superseded'::text])))
);


--
-- Name: root_successor_designations; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.root_successor_designations (
    user_id uuid NOT NULL,
    rank smallint NOT NULL,
    designated_by uuid NOT NULL,
    designated_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT root_successor_designations_check CHECK ((user_id <> designated_by)),
    CONSTRAINT root_successor_designations_rank_check CHECK (((rank >= 1) AND (rank <= 3)))
);


--
-- Name: root_super_admin; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.root_super_admin (
    singleton boolean DEFAULT true NOT NULL,
    user_id uuid NOT NULL,
    succession_generation integer NOT NULL,
    established_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT chk_root_super_admin_singleton CHECK (singleton)
);


--
-- Name: root_transfer_evidence; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.root_transfer_evidence (
    ledger_id uuid NOT NULL,
    ceremony_id uuid NOT NULL,
    proposal_id uuid,
    board_reference text,
    cio_reference text,
    executor text,
    reason text,
    predecessor_disposition text NOT NULL,
    departure_without_conflict boolean NOT NULL,
    CONSTRAINT root_transfer_evidence_board_reference_check CHECK (((length(board_reference) >= 1) AND (length(board_reference) <= 200))),
    CONSTRAINT root_transfer_evidence_check CHECK ((((proposal_id IS NOT NULL) AND (board_reference IS NULL) AND (cio_reference IS NULL) AND (executor IS NULL) AND (reason IS NULL) AND departure_without_conflict AND (predecessor_disposition = 'consumer'::text)) OR ((proposal_id IS NULL) AND (board_reference IS NOT NULL) AND (cio_reference IS NOT NULL) AND (executor IS NOT NULL) AND (reason IS NOT NULL)))),
    CONSTRAINT root_transfer_evidence_cio_reference_check CHECK (((length(cio_reference) >= 1) AND (length(cio_reference) <= 200))),
    CONSTRAINT root_transfer_evidence_executor_check CHECK (((length(executor) >= 1) AND (length(executor) <= 200))),
    CONSTRAINT root_transfer_evidence_predecessor_disposition_check CHECK ((predecessor_disposition = ANY (ARRAY['consumer'::text, 'admin'::text, 'super_admin'::text]))),
    CONSTRAINT root_transfer_evidence_reason_check CHECK ((reason = ANY (ARRAY['incumbent_incapacity'::text, 'incumbent_unreachable'::text, 'board_ordered_removal'::text])))
);


--
-- Name: signal_watch_commands; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.signal_watch_commands (
    sequence bigint NOT NULL,
    user_id uuid NOT NULL,
    future_offering_id uuid NOT NULL,
    command_id uuid NOT NULL,
    selected boolean NOT NULL,
    changed boolean NOT NULL,
    occurred_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL
);


--
-- Name: signal_watch_commands_sequence_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.signal_watch_commands ALTER COLUMN sequence ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.signal_watch_commands_sequence_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: site_identity; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.site_identity (
    singleton boolean DEFAULT true NOT NULL,
    presentation jsonb NOT NULL,
    version bigint DEFAULT 1 NOT NULL,
    updated_by uuid,
    created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    updated_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT site_identity_presentation_check CHECK (public.site_presentation_valid(presentation)),
    CONSTRAINT site_identity_singleton_check CHECK (singleton),
    CONSTRAINT site_identity_version_check CHECK ((version >= 1))
);


--
-- Name: site_identity_history; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.site_identity_history (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    version bigint NOT NULL,
    previous_value jsonb NOT NULL,
    new_value jsonb NOT NULL,
    change_reason text DEFAULT ''::text NOT NULL,
    changed_by uuid NOT NULL,
    changed_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT site_identity_history_change_reason_check CHECK ((char_length(change_reason) <= 500)),
    CONSTRAINT site_identity_history_changed_by_check CHECK ((changed_by <> '00000000-0000-0000-0000-000000000000'::uuid)),
    CONSTRAINT site_identity_history_new_value_check CHECK ((jsonb_typeof(new_value) = 'object'::text)),
    CONSTRAINT site_identity_history_previous_value_check CHECK ((jsonb_typeof(previous_value) = 'object'::text)),
    CONSTRAINT site_identity_history_version_check CHECK ((version >= 2))
);


--
-- Name: site_maintenance_state; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.site_maintenance_state (
    singleton boolean DEFAULT true NOT NULL,
    version bigint DEFAULT 1 NOT NULL,
    document jsonb DEFAULT '{"active": false, "message": null, "active_since": null, "announcement": null, "expected_end_at": null}'::jsonb NOT NULL,
    updated_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT site_maintenance_state_document_check CHECK (public.maintenance_document_valid(document)),
    CONSTRAINT site_maintenance_state_singleton_check CHECK (singleton),
    CONSTRAINT site_maintenance_state_version_check CHECK (((version >= 1) AND (version <= '9007199254740991'::bigint)))
);


--
-- Name: site_maintenance_transitions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.site_maintenance_transitions (
    id uuid NOT NULL,
    operation text NOT NULL,
    mechanism text NOT NULL,
    actor_id uuid,
    version bigint NOT NULL,
    before_state jsonb NOT NULL,
    after_state jsonb NOT NULL,
    reason text NOT NULL,
    evidence jsonb NOT NULL,
    transaction_id bigint DEFAULT txid_current() NOT NULL,
    occurred_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT site_maintenance_transitions_after_state_check CHECK (public.maintenance_document_valid(after_state)),
    CONSTRAINT site_maintenance_transitions_before_state_check CHECK (public.maintenance_document_valid(before_state)),
    CONSTRAINT site_maintenance_transitions_check CHECK ((((mechanism = 'administrative'::text) AND (actor_id IS NOT NULL) AND (operation <> 'engineering_restore'::text)) OR ((mechanism = 'engineering_recovery'::text) AND (actor_id IS NULL) AND (operation = 'engineering_restore'::text)))),
    CONSTRAINT site_maintenance_transitions_mechanism_check CHECK ((mechanism = ANY (ARRAY['administrative'::text, 'engineering_recovery'::text]))),
    CONSTRAINT site_maintenance_transitions_operation_check CHECK ((operation = ANY (ARRAY['publish'::text, 'update'::text, 'cancel'::text, 'activate'::text, 'restore'::text, 'engineering_restore'::text]))),
    CONSTRAINT site_maintenance_transitions_reason_check CHECK (((length(reason) <= 500) AND (reason !~ '[[:cntrl:]]'::text))),
    CONSTRAINT site_maintenance_transitions_version_check CHECK ((version > 1))
);


--
-- Name: social_platforms; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.social_platforms (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    name public.citext NOT NULL,
    base_url text,
    description text DEFAULT ''::text NOT NULL,
    is_active boolean DEFAULT true NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: user_external_identities; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.user_external_identities (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    provider text NOT NULL,
    provider_subject text NOT NULL,
    email public.citext,
    email_verified boolean DEFAULT false NOT NULL,
    display_name text,
    avatar_url text,
    linked_at timestamp with time zone DEFAULT now() NOT NULL,
    last_login_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    deleted_at timestamp with time zone,
    CONSTRAINT user_external_identities_avatar_url_check CHECK (((avatar_url IS NULL) OR (avatar_url ~* '^https?://'::text))),
    CONSTRAINT user_external_identities_provider_check CHECK ((provider = ANY (ARRAY['google'::text, 'apple'::text, 'facebook'::text]))),
    CONSTRAINT user_external_identities_provider_subject_check CHECK ((btrim(provider_subject) <> ''::text))
);


--
-- Name: user_future_offering_engagement_action_selections; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.user_future_offering_engagement_action_selections (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    engagement_id uuid NOT NULL,
    engagement_option_id uuid NOT NULL,
    quantity integer,
    selected_at timestamp with time zone DEFAULT now() NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT user_future_offering_engagement_action_selection_quantity_check CHECK (((quantity IS NULL) OR (quantity >= 1)))
);


--
-- Name: user_future_offering_engagement_events; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.user_future_offering_engagement_events (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    engagement_id uuid NOT NULL,
    event_type text NOT NULL,
    source_surface text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT user_future_offering_engagement_events_event_type_check CHECK ((event_type = ANY (ARRAY['watched'::text, 'muted'::text, 'unmuted'::text, 'unwatched'::text, 'notification_enabled'::text, 'notification_disabled'::text, 'waitlisted'::text, 'early_access_requested'::text, 'beta_joined'::text, 'reservation_interest_recorded'::text, 'preorder_intent_recorded'::text, 'engagement_removed'::text, 'expired'::text]))),
    CONSTRAINT user_future_offering_engagement_events_source_surface_check CHECK (((source_surface IS NULL) OR (source_surface = ANY (ARRAY['notification'::text, 'direct'::text]))))
);


--
-- Name: user_future_offering_engagement_submission_items; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.user_future_offering_engagement_submission_items (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    submission_id uuid NOT NULL,
    engagement_option_id uuid NOT NULL,
    quantity integer,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT user_future_offering_engagement_submission_items_quantity_check CHECK (((quantity IS NULL) OR (quantity >= 1)))
);


--
-- Name: user_future_offering_engagement_submissions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.user_future_offering_engagement_submissions (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    engagement_id uuid NOT NULL,
    status text DEFAULT 'submitted'::text NOT NULL,
    submitted_at timestamp with time zone DEFAULT now() NOT NULL,
    cancelled_at timestamp with time zone,
    completed_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT chk_user_future_offering_engagement_submissions_cancelled_time CHECK (((cancelled_at IS NULL) OR (cancelled_at >= submitted_at))),
    CONSTRAINT chk_user_future_offering_engagement_submissions_completed_time CHECK (((completed_at IS NULL) OR (completed_at >= submitted_at))),
    CONSTRAINT chk_user_future_offering_engagement_submissions_lifecycle CHECK ((((status = 'submitted'::text) AND (cancelled_at IS NULL) AND (completed_at IS NULL)) OR ((status = 'cancelled'::text) AND (cancelled_at IS NOT NULL) AND (completed_at IS NULL)) OR ((status = 'completed'::text) AND (cancelled_at IS NULL) AND (completed_at IS NOT NULL)))),
    CONSTRAINT user_future_offering_engagement_submissions_status_check CHECK ((status = ANY (ARRAY['submitted'::text, 'cancelled'::text, 'completed'::text])))
);


--
-- Name: user_future_offering_engagements; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.user_future_offering_engagements (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    future_offering_id uuid NOT NULL,
    engagement_status text DEFAULT 'active'::text NOT NULL,
    watch_state text NOT NULL,
    notification_enabled boolean DEFAULT true NOT NULL,
    source_surface text DEFAULT 'direct'::text NOT NULL,
    first_engaged_at timestamp with time zone DEFAULT now() NOT NULL,
    last_activity_at timestamp with time zone DEFAULT now() NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    deleted_at timestamp with time zone,
    CONSTRAINT user_future_offering_engagements_engagement_status_check CHECK ((engagement_status = ANY (ARRAY['active'::text, 'muted'::text, 'removed'::text]))),
    CONSTRAINT user_future_offering_engagements_source_surface_check CHECK ((source_surface = ANY (ARRAY['notification'::text, 'direct'::text]))),
    CONSTRAINT user_future_offering_engagements_watch_state_check CHECK ((watch_state = ANY (ARRAY['explicit'::text, 'background'::text])))
);


--
-- Name: user_notification_channels; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.user_notification_channels (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_notification_id uuid NOT NULL,
    channel_id uuid NOT NULL
);


--
-- Name: user_notification_preferences; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.user_notification_preferences (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    notification_type_id uuid NOT NULL,
    channel_id uuid NOT NULL,
    is_enabled boolean DEFAULT true NOT NULL,
    frequency text DEFAULT 'instant'::text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT user_notification_preferences_frequency_check CHECK ((frequency = ANY (ARRAY['instant'::text, 'daily_digest'::text, 'weekly_digest'::text, 'disabled'::text])))
);


--
-- Name: user_notifications; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.user_notifications (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    future_offering_id uuid,
    notification_type_id uuid NOT NULL,
    sent_at timestamp with time zone DEFAULT now() NOT NULL,
    deleted_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: user_profile_moderation_logs; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.user_profile_moderation_logs (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    action text NOT NULL,
    note text,
    performed_by uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT user_profile_moderation_logs_action_check CHECK ((action = ANY (ARRAY['flagged'::text, 'unflagged'::text, 'note_added'::text, 'suspended'::text, 'restored'::text])))
);


--
-- Name: user_profile_private_identities; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.user_profile_private_identities (
    user_id uuid NOT NULL,
    full_legal_name text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT user_profile_private_identities_full_legal_name_check CHECK (((char_length(btrim(full_legal_name)) >= 1) AND (char_length(btrim(full_legal_name)) <= 300)))
);


--
-- Name: user_profile_social_links; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.user_profile_social_links (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    platform_id uuid NOT NULL,
    url text NOT NULL,
    handle text,
    is_primary boolean DEFAULT false NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT user_profile_social_links_url_check CHECK ((url ~* '^https?://'::text))
);


--
-- Name: user_profiles; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.user_profiles (
    user_id uuid NOT NULL,
    first_name text NOT NULL,
    last_name text NOT NULL,
    user_handle public.citext,
    phone text,
    preferred_contact text DEFAULT 'email'::text NOT NULL,
    avatar_url text,
    bio text,
    location text,
    company text,
    website text,
    is_flagged boolean DEFAULT false NOT NULL,
    moderation_notes text,
    deleted_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT user_profiles_avatar_url_check CHECK ((avatar_url ~* '^https?://'::text)),
    CONSTRAINT user_profiles_bio_check CHECK ((char_length(bio) <= 1000)),
    CONSTRAINT user_profiles_phone_check CHECK ((phone ~ '^\+[1-9][0-9]{9,14}$'::text)),
    CONSTRAINT user_profiles_preferred_contact_check CHECK ((preferred_contact = ANY (ARRAY['email'::text, 'phone'::text]))),
    CONSTRAINT user_profiles_website_check CHECK ((website ~* '^https?://'::text))
);


--
-- Name: user_role_assignments; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.user_role_assignments (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    role_id uuid NOT NULL,
    assigned_at timestamp with time zone DEFAULT now() NOT NULL,
    assigned_by uuid,
    is_primary boolean DEFAULT false NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    deleted_at timestamp with time zone
);


--
-- Name: users; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.users (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    google_id text,
    facebook_id text,
    email public.citext NOT NULL,
    password_hash text,
    is_active boolean DEFAULT true NOT NULL,
    deleted_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT chk_users_password_hash_not_blank CHECK (((password_hash IS NULL) OR (btrim(password_hash) <> ''::text)))
);


--
-- Name: audit_logs_default; Type: TABLE ATTACH; Schema: public; Owner: -
--

ALTER TABLE ONLY public.audit_logs ATTACH PARTITION public.audit_logs_default DEFAULT;


--
-- Name: audit_logs_y2025; Type: TABLE ATTACH; Schema: public; Owner: -
--

ALTER TABLE ONLY public.audit_logs ATTACH PARTITION public.audit_logs_y2025 FOR VALUES FROM ('2025-01-01 00:00:00+00') TO ('2026-01-01 00:00:00+00');


--
-- Name: audit_logs_y2026; Type: TABLE ATTACH; Schema: public; Owner: -
--

ALTER TABLE ONLY public.audit_logs ATTACH PARTITION public.audit_logs_y2026 FOR VALUES FROM ('2026-01-01 00:00:00+00') TO ('2027-01-01 00:00:00+00');


--
-- Name: audit_logs_y2027; Type: TABLE ATTACH; Schema: public; Owner: -
--

ALTER TABLE ONLY public.audit_logs ATTACH PARTITION public.audit_logs_y2027 FOR VALUES FROM ('2027-01-01 00:00:00+00') TO ('2028-01-01 00:00:00+00');


--
-- Name: actions actions_name_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.actions
    ADD CONSTRAINT actions_name_key UNIQUE (name);


--
-- Name: actions actions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.actions
    ADD CONSTRAINT actions_pkey PRIMARY KEY (id);


--
-- Name: activation_tokens activation_tokens_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.activation_tokens
    ADD CONSTRAINT activation_tokens_pkey PRIMARY KEY (id);


--
-- Name: activation_tokens activation_tokens_token_hash_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.activation_tokens
    ADD CONSTRAINT activation_tokens_token_hash_key UNIQUE (token_hash);


--
-- Name: activation_tokens activation_tokens_user_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.activation_tokens
    ADD CONSTRAINT activation_tokens_user_id_key UNIQUE (user_id);


--
-- Name: administrative_appointments administrative_appointments_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.administrative_appointments
    ADD CONSTRAINT administrative_appointments_pkey PRIMARY KEY (user_id);


--
-- Name: audit_logs audit_logs_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.audit_logs
    ADD CONSTRAINT audit_logs_pkey PRIMARY KEY (id, occurred_at);


--
-- Name: audit_logs_default audit_logs_default_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.audit_logs_default
    ADD CONSTRAINT audit_logs_default_pkey PRIMARY KEY (id, occurred_at);


--
-- Name: audit_logs_y2025 audit_logs_y2025_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.audit_logs_y2025
    ADD CONSTRAINT audit_logs_y2025_pkey PRIMARY KEY (id, occurred_at);


--
-- Name: audit_logs_y2026 audit_logs_y2026_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.audit_logs_y2026
    ADD CONSTRAINT audit_logs_y2026_pkey PRIMARY KEY (id, occurred_at);


--
-- Name: audit_logs_y2027 audit_logs_y2027_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.audit_logs_y2027
    ADD CONSTRAINT audit_logs_y2027_pkey PRIMARY KEY (id, occurred_at);


--
-- Name: auth_token_blacklist auth_token_blacklist_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.auth_token_blacklist
    ADD CONSTRAINT auth_token_blacklist_pkey PRIMARY KEY (jti);


--
-- Name: catalog_installations catalog_installations_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.catalog_installations
    ADD CONSTRAINT catalog_installations_pkey PRIMARY KEY (installation_key);


--
-- Name: categories categories_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.categories
    ADD CONSTRAINT categories_pkey PRIMARY KEY (id);


--
-- Name: categories categories_slug_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.categories
    ADD CONSTRAINT categories_slug_key UNIQUE (slug);


--
-- Name: commerce_route_events commerce_route_events_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.commerce_route_events
    ADD CONSTRAINT commerce_route_events_pkey PRIMARY KEY (id);


--
-- Name: commerce_routes commerce_routes_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.commerce_routes
    ADD CONSTRAINT commerce_routes_pkey PRIMARY KEY (id);


--
-- Name: commerce_routes commerce_routes_route_token_hash_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.commerce_routes
    ADD CONSTRAINT commerce_routes_route_token_hash_key UNIQUE (route_token_hash);


--
-- Name: departments departments_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.departments
    ADD CONSTRAINT departments_pkey PRIMARY KEY (id);


--
-- Name: departments departments_slug_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.departments
    ADD CONSTRAINT departments_slug_key UNIQUE (slug);


--
-- Name: engagement_actions engagement_actions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.engagement_actions
    ADD CONSTRAINT engagement_actions_pkey PRIMARY KEY (id);


--
-- Name: entity_types entity_types_name_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.entity_types
    ADD CONSTRAINT entity_types_name_key UNIQUE (name);


--
-- Name: entity_types entity_types_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.entity_types
    ADD CONSTRAINT entity_types_pkey PRIMARY KEY (id);


--
-- Name: merchant_future_offering_billing_periods excl_merchant_future_offering_billing_periods_no_overlap; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_future_offering_billing_periods
    ADD CONSTRAINT excl_merchant_future_offering_billing_periods_no_overlap EXCLUDE USING gist (future_offering_id WITH =, daterange(period_starts_on, period_ends_on, '[)'::text) WITH &&);


--
-- Name: merchant_future_offering_service_periods excl_merchant_future_offering_service_periods_no_overlap; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_future_offering_service_periods
    ADD CONSTRAINT excl_merchant_future_offering_service_periods_no_overlap EXCLUDE USING gist (future_offering_id WITH =, daterange(period_starts_on, period_ends_on, '[)'::text) WITH &&);


--
-- Name: merchant_program_fee_schedules excl_merchant_program_fee_schedules_active_window; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_program_fee_schedules
    ADD CONSTRAINT excl_merchant_program_fee_schedules_active_window EXCLUDE USING gist (fee_type_id WITH =, billing_interval WITH =, tstzrange(effective_from, effective_to, '[)'::text) WITH &&) WHERE (((is_active = true) AND (deleted_at IS NULL)));


--
-- Name: future_offering_beta_capacity future_offering_beta_capacity_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.future_offering_beta_capacity
    ADD CONSTRAINT future_offering_beta_capacity_pkey PRIMARY KEY (future_offering_id);


--
-- Name: future_offering_media future_offering_media_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.future_offering_media
    ADD CONSTRAINT future_offering_media_pkey PRIMARY KEY (id);


--
-- Name: future_offering_media_variants future_offering_media_variants_object_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.future_offering_media_variants
    ADD CONSTRAINT future_offering_media_variants_object_id_key UNIQUE (object_id);


--
-- Name: future_offering_media_variants future_offering_media_variants_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.future_offering_media_variants
    ADD CONSTRAINT future_offering_media_variants_pkey PRIMARY KEY (asset_id, role);


--
-- Name: future_offering_publication future_offering_publication_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.future_offering_publication
    ADD CONSTRAINT future_offering_publication_pkey PRIMARY KEY (future_offering_id);


--
-- Name: future_offering_revisions future_offering_revisions_future_offering_id_version_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.future_offering_revisions
    ADD CONSTRAINT future_offering_revisions_future_offering_id_version_key UNIQUE (future_offering_id, version);


--
-- Name: future_offering_revisions future_offering_revisions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.future_offering_revisions
    ADD CONSTRAINT future_offering_revisions_pkey PRIMARY KEY (id);


--
-- Name: future_offering_risk_flags future_offering_risk_flags_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.future_offering_risk_flags
    ADD CONSTRAINT future_offering_risk_flags_pkey PRIMARY KEY (id);


--
-- Name: future_offering_trust_review_decisions future_offering_trust_review_decisions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.future_offering_trust_review_decisions
    ADD CONSTRAINT future_offering_trust_review_decisions_pkey PRIMARY KEY (id);


--
-- Name: future_offering_trust_reviews future_offering_trust_reviews_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.future_offering_trust_reviews
    ADD CONSTRAINT future_offering_trust_reviews_pkey PRIMARY KEY (id);


--
-- Name: media_objects media_objects_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.media_objects
    ADD CONSTRAINT media_objects_pkey PRIMARY KEY (id);


--
-- Name: merchant_accounts merchant_accounts_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_accounts
    ADD CONSTRAINT merchant_accounts_pkey PRIMARY KEY (id);


--
-- Name: merchant_billable_event_fee_types merchant_billable_event_fee_types_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_billable_event_fee_types
    ADD CONSTRAINT merchant_billable_event_fee_types_pkey PRIMARY KEY (id);


--
-- Name: merchant_billable_events merchant_billable_events_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_billable_events
    ADD CONSTRAINT merchant_billable_events_pkey PRIMARY KEY (id);


--
-- Name: merchant_billing_accounts merchant_billing_accounts_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_billing_accounts
    ADD CONSTRAINT merchant_billing_accounts_pkey PRIMARY KEY (merchant_id);


--
-- Name: merchant_billing_ledger_entries merchant_billing_ledger_entries_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_billing_ledger_entries
    ADD CONSTRAINT merchant_billing_ledger_entries_pkey PRIMARY KEY (id);


--
-- Name: merchant_contacts merchant_contacts_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_contacts
    ADD CONSTRAINT merchant_contacts_pkey PRIMARY KEY (id);


--
-- Name: merchant_domains merchant_domains_merchant_id_domain_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_domains
    ADD CONSTRAINT merchant_domains_merchant_id_domain_key UNIQUE (merchant_id, domain);


--
-- Name: merchant_domains merchant_domains_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_domains
    ADD CONSTRAINT merchant_domains_pkey PRIMARY KEY (id);


--
-- Name: merchant_fee_calculations merchant_fee_calculations_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_fee_calculations
    ADD CONSTRAINT merchant_fee_calculations_pkey PRIMARY KEY (id);


--
-- Name: merchant_fee_reversals merchant_fee_reversals_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_fee_reversals
    ADD CONSTRAINT merchant_fee_reversals_pkey PRIMARY KEY (id);


--
-- Name: merchant_fee_reversals merchant_fee_reversals_reversal_fee_calculation_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_fee_reversals
    ADD CONSTRAINT merchant_fee_reversals_reversal_fee_calculation_id_key UNIQUE (reversal_fee_calculation_id);


--
-- Name: merchant_fee_types merchant_fee_types_code_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_fee_types
    ADD CONSTRAINT merchant_fee_types_code_key UNIQUE (code);


--
-- Name: merchant_fee_types merchant_fee_types_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_fee_types
    ADD CONSTRAINT merchant_fee_types_pkey PRIMARY KEY (id);


--
-- Name: merchant_fee_waivers merchant_fee_waivers_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_fee_waivers
    ADD CONSTRAINT merchant_fee_waivers_pkey PRIMARY KEY (id);


--
-- Name: merchant_future_offering_billing_periods merchant_future_offering_billing_periods_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_future_offering_billing_periods
    ADD CONSTRAINT merchant_future_offering_billing_periods_pkey PRIMARY KEY (id);


--
-- Name: merchant_future_offering_engagement_action_groups merchant_future_offering_engagement_action_groups_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_future_offering_engagement_action_groups
    ADD CONSTRAINT merchant_future_offering_engagement_action_groups_pkey PRIMARY KEY (id);


--
-- Name: merchant_future_offering_engagement_options merchant_future_offering_engagement_options_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_future_offering_engagement_options
    ADD CONSTRAINT merchant_future_offering_engagement_options_pkey PRIMARY KEY (id);


--
-- Name: merchant_future_offering_service_periods merchant_future_offering_service_periods_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_future_offering_service_periods
    ADD CONSTRAINT merchant_future_offering_service_periods_pkey PRIMARY KEY (id);


--
-- Name: merchant_future_offering_service_terms merchant_future_offering_service_terms_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_future_offering_service_terms
    ADD CONSTRAINT merchant_future_offering_service_terms_pkey PRIMARY KEY (id);


--
-- Name: merchant_future_offerings_assets merchant_future_offerings_assets_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_future_offerings_assets
    ADD CONSTRAINT merchant_future_offerings_assets_pkey PRIMARY KEY (id);


--
-- Name: merchant_future_offerings_events merchant_future_offerings_events_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_future_offerings_events
    ADD CONSTRAINT merchant_future_offerings_events_pkey PRIMARY KEY (id);


--
-- Name: merchant_future_offerings merchant_future_offerings_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_future_offerings
    ADD CONSTRAINT merchant_future_offerings_pkey PRIMARY KEY (id);


--
-- Name: merchant_invoice_items merchant_invoice_items_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_invoice_items
    ADD CONSTRAINT merchant_invoice_items_pkey PRIMARY KEY (id);


--
-- Name: merchant_invoices merchant_invoices_invoice_number_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_invoices
    ADD CONSTRAINT merchant_invoices_invoice_number_key UNIQUE (invoice_number);


--
-- Name: merchant_invoices merchant_invoices_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_invoices
    ADD CONSTRAINT merchant_invoices_pkey PRIMARY KEY (id);


--
-- Name: merchant_payment_methods merchant_payment_methods_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_payment_methods
    ADD CONSTRAINT merchant_payment_methods_pkey PRIMARY KEY (id);


--
-- Name: merchant_payments merchant_payments_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_payments
    ADD CONSTRAINT merchant_payments_pkey PRIMARY KEY (id);


--
-- Name: merchant_platform_credit_accounts merchant_platform_credit_accounts_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_platform_credit_accounts
    ADD CONSTRAINT merchant_platform_credit_accounts_pkey PRIMARY KEY (id);


--
-- Name: merchant_platform_credit_applications merchant_platform_credit_applications_account_fee_uniq; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_platform_credit_applications
    ADD CONSTRAINT merchant_platform_credit_applications_account_fee_uniq UNIQUE (credit_account_id, fee_calculation_id);


--
-- Name: merchant_platform_credit_applications merchant_platform_credit_applications_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_platform_credit_applications
    ADD CONSTRAINT merchant_platform_credit_applications_pkey PRIMARY KEY (id);


--
-- Name: merchant_platform_credit_eligible_fee_types merchant_platform_credit_eligible_fee_types_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_platform_credit_eligible_fee_types
    ADD CONSTRAINT merchant_platform_credit_eligible_fee_types_pkey PRIMARY KEY (credit_account_id, fee_type_id);


--
-- Name: merchant_program_fee_schedules merchant_program_fee_schedules_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_program_fee_schedules
    ADD CONSTRAINT merchant_program_fee_schedules_pkey PRIMARY KEY (id);


--
-- Name: merchant_registrations merchant_registrations_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_registrations
    ADD CONSTRAINT merchant_registrations_pkey PRIMARY KEY (id);


--
-- Name: merchant_trust_events merchant_trust_events_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_trust_events
    ADD CONSTRAINT merchant_trust_events_pkey PRIMARY KEY (id);


--
-- Name: merchant_trust_notes merchant_trust_notes_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_trust_notes
    ADD CONSTRAINT merchant_trust_notes_pkey PRIMARY KEY (id);


--
-- Name: merchant_trust_profiles merchant_trust_profiles_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_trust_profiles
    ADD CONSTRAINT merchant_trust_profiles_pkey PRIMARY KEY (merchant_id);


--
-- Name: merchant_verifications merchant_verifications_merchant_id_verification_type_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_verifications
    ADD CONSTRAINT merchant_verifications_merchant_id_verification_type_key UNIQUE (merchant_id, verification_type);


--
-- Name: merchant_verifications merchant_verifications_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_verifications
    ADD CONSTRAINT merchant_verifications_pkey PRIMARY KEY (id);


--
-- Name: merchants merchants_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchants
    ADD CONSTRAINT merchants_pkey PRIMARY KEY (id);


--
-- Name: notification_channels notification_channels_channel_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.notification_channels
    ADD CONSTRAINT notification_channels_channel_key UNIQUE (channel);


--
-- Name: notification_channels notification_channels_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.notification_channels
    ADD CONSTRAINT notification_channels_pkey PRIMARY KEY (id);


--
-- Name: notification_types notification_types_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.notification_types
    ADD CONSTRAINT notification_types_pkey PRIMARY KEY (id);


--
-- Name: notification_types notification_types_type_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.notification_types
    ADD CONSTRAINT notification_types_type_key UNIQUE (type);


--
-- Name: oauth_login_states oauth_login_states_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.oauth_login_states
    ADD CONSTRAINT oauth_login_states_pkey PRIMARY KEY (id);


--
-- Name: oauth_login_states oauth_login_states_state_hash_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.oauth_login_states
    ADD CONSTRAINT oauth_login_states_state_hash_key UNIQUE (state_hash);


--
-- Name: outbox_events outbox_events_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.outbox_events
    ADD CONSTRAINT outbox_events_pkey PRIMARY KEY (id);


--
-- Name: password_resets password_resets_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.password_resets
    ADD CONSTRAINT password_resets_pkey PRIMARY KEY (id);


--
-- Name: permissions permissions_name_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.permissions
    ADD CONSTRAINT permissions_name_key UNIQUE (name);


--
-- Name: permissions permissions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.permissions
    ADD CONSTRAINT permissions_pkey PRIMARY KEY (id);


--
-- Name: global_handles pk_global_handles; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.global_handles
    ADD CONSTRAINT pk_global_handles PRIMARY KEY (handle, entity_type);


--
-- Name: platform_bootstrap_claims platform_bootstrap_claims_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.platform_bootstrap_claims
    ADD CONSTRAINT platform_bootstrap_claims_pkey PRIMARY KEY (id);


--
-- Name: platform_installation platform_installation_bootstrap_claim_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.platform_installation
    ADD CONSTRAINT platform_installation_bootstrap_claim_id_key UNIQUE (bootstrap_claim_id);


--
-- Name: platform_installation platform_installation_installation_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.platform_installation
    ADD CONSTRAINT platform_installation_installation_id_key UNIQUE (installation_id);


--
-- Name: platform_installation platform_installation_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.platform_installation
    ADD CONSTRAINT platform_installation_pkey PRIMARY KEY (singleton);


--
-- Name: platform_setting_history platform_setting_history_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.platform_setting_history
    ADD CONSTRAINT platform_setting_history_pkey PRIMARY KEY (id);


--
-- Name: platform_settings platform_settings_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.platform_settings
    ADD CONSTRAINT platform_settings_pkey PRIMARY KEY (id);


--
-- Name: platform_settings platform_settings_setting_key_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.platform_settings
    ADD CONSTRAINT platform_settings_setting_key_key UNIQUE (setting_key);


--
-- Name: refresh_tokens refresh_tokens_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.refresh_tokens
    ADD CONSTRAINT refresh_tokens_pkey PRIMARY KEY (id);


--
-- Name: refresh_tokens refresh_tokens_token_hash_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.refresh_tokens
    ADD CONSTRAINT refresh_tokens_token_hash_key UNIQUE (token_hash);


--
-- Name: role_permissions role_permissions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.role_permissions
    ADD CONSTRAINT role_permissions_pkey PRIMARY KEY (role_id, permission_id);


--
-- Name: roles roles_name_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.roles
    ADD CONSTRAINT roles_name_key UNIQUE (name);


--
-- Name: roles roles_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.roles
    ADD CONSTRAINT roles_pkey PRIMARY KEY (id);


--
-- Name: root_co_holder root_co_holder_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.root_co_holder
    ADD CONSTRAINT root_co_holder_pkey PRIMARY KEY (singleton);


--
-- Name: root_co_holder root_co_holder_user_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.root_co_holder
    ADD CONSTRAINT root_co_holder_user_id_key UNIQUE (user_id);


--
-- Name: root_consultant_grants root_consultant_grants_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.root_consultant_grants
    ADD CONSTRAINT root_consultant_grants_pkey PRIMARY KEY (id);


--
-- Name: root_continuity_events root_continuity_events_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.root_continuity_events
    ADD CONSTRAINT root_continuity_events_pkey PRIMARY KEY (id);


--
-- Name: root_continuity_events root_continuity_events_transaction_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.root_continuity_events
    ADD CONSTRAINT root_continuity_events_transaction_id_key UNIQUE (transaction_id);


--
-- Name: root_honorary_standing root_honorary_standing_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.root_honorary_standing
    ADD CONSTRAINT root_honorary_standing_pkey PRIMARY KEY (user_id);


--
-- Name: root_honorary_standing root_honorary_standing_succession_generation_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.root_honorary_standing
    ADD CONSTRAINT root_honorary_standing_succession_generation_key UNIQUE (succession_generation);


--
-- Name: root_succession_events root_succession_events_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.root_succession_events
    ADD CONSTRAINT root_succession_events_pkey PRIMARY KEY (id);


--
-- Name: root_succession_events root_succession_events_succession_generation_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.root_succession_events
    ADD CONSTRAINT root_succession_events_succession_generation_key UNIQUE (succession_generation);


--
-- Name: root_succession_proposals root_succession_proposals_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.root_succession_proposals
    ADD CONSTRAINT root_succession_proposals_pkey PRIMARY KEY (id);


--
-- Name: root_successor_designations root_successor_designations_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.root_successor_designations
    ADD CONSTRAINT root_successor_designations_pkey PRIMARY KEY (user_id);


--
-- Name: root_successor_designations root_successor_designations_rank_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.root_successor_designations
    ADD CONSTRAINT root_successor_designations_rank_key UNIQUE (rank) DEFERRABLE INITIALLY DEFERRED;


--
-- Name: root_super_admin root_super_admin_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.root_super_admin
    ADD CONSTRAINT root_super_admin_pkey PRIMARY KEY (singleton);


--
-- Name: root_super_admin root_super_admin_user_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.root_super_admin
    ADD CONSTRAINT root_super_admin_user_id_key UNIQUE (user_id);


--
-- Name: root_transfer_evidence root_transfer_evidence_ceremony_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.root_transfer_evidence
    ADD CONSTRAINT root_transfer_evidence_ceremony_id_key UNIQUE (ceremony_id);


--
-- Name: root_transfer_evidence root_transfer_evidence_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.root_transfer_evidence
    ADD CONSTRAINT root_transfer_evidence_pkey PRIMARY KEY (ledger_id);


--
-- Name: root_transfer_evidence root_transfer_evidence_proposal_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.root_transfer_evidence
    ADD CONSTRAINT root_transfer_evidence_proposal_id_key UNIQUE (proposal_id);


--
-- Name: signal_watch_commands signal_watch_commands_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.signal_watch_commands
    ADD CONSTRAINT signal_watch_commands_pkey PRIMARY KEY (sequence);


--
-- Name: signal_watch_commands signal_watch_commands_user_id_future_offering_id_command_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.signal_watch_commands
    ADD CONSTRAINT signal_watch_commands_user_id_future_offering_id_command_id_key UNIQUE (user_id, future_offering_id, command_id);


--
-- Name: site_identity_history site_identity_history_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.site_identity_history
    ADD CONSTRAINT site_identity_history_pkey PRIMARY KEY (id);


--
-- Name: site_identity_history site_identity_history_version_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.site_identity_history
    ADD CONSTRAINT site_identity_history_version_key UNIQUE (version);


--
-- Name: site_identity site_identity_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.site_identity
    ADD CONSTRAINT site_identity_pkey PRIMARY KEY (singleton);


--
-- Name: site_maintenance_state site_maintenance_state_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.site_maintenance_state
    ADD CONSTRAINT site_maintenance_state_pkey PRIMARY KEY (singleton);


--
-- Name: site_maintenance_transitions site_maintenance_transitions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.site_maintenance_transitions
    ADD CONSTRAINT site_maintenance_transitions_pkey PRIMARY KEY (id);


--
-- Name: site_maintenance_transitions site_maintenance_transitions_transaction_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.site_maintenance_transitions
    ADD CONSTRAINT site_maintenance_transitions_transaction_id_key UNIQUE (transaction_id);


--
-- Name: site_maintenance_transitions site_maintenance_transitions_version_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.site_maintenance_transitions
    ADD CONSTRAINT site_maintenance_transitions_version_key UNIQUE (version);


--
-- Name: social_platforms social_platforms_name_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.social_platforms
    ADD CONSTRAINT social_platforms_name_key UNIQUE (name);


--
-- Name: social_platforms social_platforms_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.social_platforms
    ADD CONSTRAINT social_platforms_pkey PRIMARY KEY (id);


--
-- Name: merchant_billable_event_fee_types uq_merchant_billable_event_fee_types_event_type; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_billable_event_fee_types
    ADD CONSTRAINT uq_merchant_billable_event_fee_types_event_type UNIQUE (billable_event_type);


--
-- Name: merchant_future_offering_engagement_action_groups uq_merchant_future_offering_engagement_action_groups_identity; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_future_offering_engagement_action_groups
    ADD CONSTRAINT uq_merchant_future_offering_engagement_action_groups_identity UNIQUE (id, future_offering_id);


--
-- Name: merchant_future_offering_service_terms uq_merchant_future_offering_service_terms_identity; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_future_offering_service_terms
    ADD CONSTRAINT uq_merchant_future_offering_service_terms_identity UNIQUE (id, future_offering_id);


--
-- Name: merchant_invoice_items uq_merchant_invoice_items_fee_calculation; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_invoice_items
    ADD CONSTRAINT uq_merchant_invoice_items_fee_calculation UNIQUE (fee_calculation_id);


--
-- Name: user_future_offering_engagement_submission_items uq_user_future_offering_engagement_submission_items_option; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_future_offering_engagement_submission_items
    ADD CONSTRAINT uq_user_future_offering_engagement_submission_items_option UNIQUE (submission_id, engagement_option_id);


--
-- Name: user_external_identities user_external_identities_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_external_identities
    ADD CONSTRAINT user_external_identities_pkey PRIMARY KEY (id);


--
-- Name: user_external_identities user_external_identities_provider_provider_subject_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_external_identities
    ADD CONSTRAINT user_external_identities_provider_provider_subject_key UNIQUE (provider, provider_subject);


--
-- Name: user_future_offering_engagement_action_selections user_future_offering_engagement_action_selections_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_future_offering_engagement_action_selections
    ADD CONSTRAINT user_future_offering_engagement_action_selections_pkey PRIMARY KEY (id);


--
-- Name: user_future_offering_engagement_events user_future_offering_engagement_events_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_future_offering_engagement_events
    ADD CONSTRAINT user_future_offering_engagement_events_pkey PRIMARY KEY (id);


--
-- Name: user_future_offering_engagement_submission_items user_future_offering_engagement_submission_items_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_future_offering_engagement_submission_items
    ADD CONSTRAINT user_future_offering_engagement_submission_items_pkey PRIMARY KEY (id);


--
-- Name: user_future_offering_engagement_submissions user_future_offering_engagement_submissions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_future_offering_engagement_submissions
    ADD CONSTRAINT user_future_offering_engagement_submissions_pkey PRIMARY KEY (id);


--
-- Name: user_future_offering_engagements user_future_offering_engagements_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_future_offering_engagements
    ADD CONSTRAINT user_future_offering_engagements_pkey PRIMARY KEY (id);


--
-- Name: user_notification_channels user_notification_channels_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_notification_channels
    ADD CONSTRAINT user_notification_channels_pkey PRIMARY KEY (id);


--
-- Name: user_notification_channels user_notification_channels_user_notification_id_channel_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_notification_channels
    ADD CONSTRAINT user_notification_channels_user_notification_id_channel_id_key UNIQUE (user_notification_id, channel_id);


--
-- Name: user_notification_preferences user_notification_preferences_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_notification_preferences
    ADD CONSTRAINT user_notification_preferences_pkey PRIMARY KEY (id);


--
-- Name: user_notification_preferences user_notification_preferences_user_id_notification_type_id__key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_notification_preferences
    ADD CONSTRAINT user_notification_preferences_user_id_notification_type_id__key UNIQUE (user_id, notification_type_id, channel_id);


--
-- Name: user_notifications user_notifications_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_notifications
    ADD CONSTRAINT user_notifications_pkey PRIMARY KEY (id);


--
-- Name: user_profile_moderation_logs user_profile_moderation_logs_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_profile_moderation_logs
    ADD CONSTRAINT user_profile_moderation_logs_pkey PRIMARY KEY (id);


--
-- Name: user_profile_private_identities user_profile_private_identities_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_profile_private_identities
    ADD CONSTRAINT user_profile_private_identities_pkey PRIMARY KEY (user_id);


--
-- Name: user_profile_social_links user_profile_social_links_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_profile_social_links
    ADD CONSTRAINT user_profile_social_links_pkey PRIMARY KEY (id);


--
-- Name: user_profile_social_links user_profile_social_links_user_id_platform_id_url_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_profile_social_links
    ADD CONSTRAINT user_profile_social_links_user_id_platform_id_url_key UNIQUE (user_id, platform_id, url);


--
-- Name: user_profiles user_profiles_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_profiles
    ADD CONSTRAINT user_profiles_pkey PRIMARY KEY (user_id);


--
-- Name: user_profiles user_profiles_user_handle_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_profiles
    ADD CONSTRAINT user_profiles_user_handle_key UNIQUE (user_handle);


--
-- Name: user_role_assignments user_role_assignments_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_role_assignments
    ADD CONSTRAINT user_role_assignments_pkey PRIMARY KEY (id);


--
-- Name: user_role_assignments user_role_assignments_user_id_role_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_role_assignments
    ADD CONSTRAINT user_role_assignments_user_id_role_id_key UNIQUE (user_id, role_id);


--
-- Name: users users_email_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.users
    ADD CONSTRAINT users_email_key UNIQUE (email);


--
-- Name: users users_facebook_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.users
    ADD CONSTRAINT users_facebook_id_key UNIQUE (facebook_id);


--
-- Name: users users_google_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.users
    ADD CONSTRAINT users_google_id_key UNIQUE (google_id);


--
-- Name: users users_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.users
    ADD CONSTRAINT users_pkey PRIMARY KEY (id);


--
-- Name: engagement_actions ux_engagement_actions_code; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.engagement_actions
    ADD CONSTRAINT ux_engagement_actions_code UNIQUE (code);


--
-- Name: global_handles ux_global_handles_entity; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.global_handles
    ADD CONSTRAINT ux_global_handles_entity UNIQUE (entity_type, entity_id);


--
-- Name: merchant_accounts ux_merchant_accounts_merchant_id; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_accounts
    ADD CONSTRAINT ux_merchant_accounts_merchant_id UNIQUE (merchant_id);


--
-- Name: merchant_accounts ux_merchant_accounts_principal_user_id; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_accounts
    ADD CONSTRAINT ux_merchant_accounts_principal_user_id UNIQUE (principal_user_id);


--
-- Name: merchant_future_offering_engagement_options ux_merchant_future_offering_engagement_options_action; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_future_offering_engagement_options
    ADD CONSTRAINT ux_merchant_future_offering_engagement_options_action UNIQUE (future_offering_id, engagement_action_id);


--
-- Name: merchant_registrations ux_merchant_registrations_merchant_id; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_registrations
    ADD CONSTRAINT ux_merchant_registrations_merchant_id UNIQUE (merchant_id);


--
-- Name: merchant_registrations ux_merchant_registrations_principal_user_id; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_registrations
    ADD CONSTRAINT ux_merchant_registrations_principal_user_id UNIQUE (principal_user_id);


--
-- Name: merchants ux_merchants_name; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchants
    ADD CONSTRAINT ux_merchants_name UNIQUE (name);


--
-- Name: outbox_events ux_outbox_events_idempotency_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.outbox_events
    ADD CONSTRAINT ux_outbox_events_idempotency_key UNIQUE (idempotency_key);


--
-- Name: password_resets ux_password_resets_user_id; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.password_resets
    ADD CONSTRAINT ux_password_resets_user_id UNIQUE (user_id);


--
-- Name: root_succession_events ux_root_succession_generation_successor; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.root_succession_events
    ADD CONSTRAINT ux_root_succession_generation_successor UNIQUE (succession_generation, successor_user_id);


--
-- Name: user_future_offering_engagement_action_selections ux_user_future_offering_engagement_action_selection; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_future_offering_engagement_action_selections
    ADD CONSTRAINT ux_user_future_offering_engagement_action_selection UNIQUE (engagement_id, engagement_option_id);


--
-- Name: idx_audit_logs_entity; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_audit_logs_entity ON ONLY public.audit_logs USING btree (entity_type_id, entity_id);


--
-- Name: audit_logs_default_entity_type_id_entity_id_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX audit_logs_default_entity_type_id_entity_id_idx ON public.audit_logs_default USING btree (entity_type_id, entity_id);


--
-- Name: idx_audit_logs_timestamp; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_audit_logs_timestamp ON ONLY public.audit_logs USING btree (occurred_at DESC, entity_type_id);


--
-- Name: audit_logs_default_occurred_at_entity_type_id_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX audit_logs_default_occurred_at_entity_type_id_idx ON public.audit_logs_default USING btree (occurred_at DESC, entity_type_id);


--
-- Name: idx_audit_logs_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_audit_logs_user ON ONLY public.audit_logs USING btree (user_id);


--
-- Name: audit_logs_default_user_id_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX audit_logs_default_user_id_idx ON public.audit_logs_default USING btree (user_id);


--
-- Name: audit_logs_y2025_entity_type_id_entity_id_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX audit_logs_y2025_entity_type_id_entity_id_idx ON public.audit_logs_y2025 USING btree (entity_type_id, entity_id);


--
-- Name: audit_logs_y2025_occurred_at_entity_type_id_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX audit_logs_y2025_occurred_at_entity_type_id_idx ON public.audit_logs_y2025 USING btree (occurred_at DESC, entity_type_id);


--
-- Name: audit_logs_y2025_user_id_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX audit_logs_y2025_user_id_idx ON public.audit_logs_y2025 USING btree (user_id);


--
-- Name: audit_logs_y2026_entity_type_id_entity_id_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX audit_logs_y2026_entity_type_id_entity_id_idx ON public.audit_logs_y2026 USING btree (entity_type_id, entity_id);


--
-- Name: audit_logs_y2026_occurred_at_entity_type_id_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX audit_logs_y2026_occurred_at_entity_type_id_idx ON public.audit_logs_y2026 USING btree (occurred_at DESC, entity_type_id);


--
-- Name: audit_logs_y2026_user_id_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX audit_logs_y2026_user_id_idx ON public.audit_logs_y2026 USING btree (user_id);


--
-- Name: audit_logs_y2027_entity_type_id_entity_id_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX audit_logs_y2027_entity_type_id_entity_id_idx ON public.audit_logs_y2027 USING btree (entity_type_id, entity_id);


--
-- Name: audit_logs_y2027_occurred_at_entity_type_id_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX audit_logs_y2027_occurred_at_entity_type_id_idx ON public.audit_logs_y2027 USING btree (occurred_at DESC, entity_type_id);


--
-- Name: audit_logs_y2027_user_id_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX audit_logs_y2027_user_id_idx ON public.audit_logs_y2027 USING btree (user_id);


--
-- Name: idx_activation_tokens_expires_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_activation_tokens_expires_at ON public.activation_tokens USING btree (expires_at);


--
-- Name: idx_administrative_appointments_status_level; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_administrative_appointments_status_level ON public.administrative_appointments USING btree (status, level);


--
-- Name: idx_auth_token_blacklist_revoked_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_auth_token_blacklist_revoked_at ON public.auth_token_blacklist USING btree (revoked_at DESC);


--
-- Name: idx_auth_token_blacklist_user_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_auth_token_blacklist_user_id ON public.auth_token_blacklist USING btree (user_id);


--
-- Name: idx_categories_deleted_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_categories_deleted_at ON public.categories USING btree (deleted_at);


--
-- Name: idx_categories_department_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_categories_department_id ON public.categories USING btree (department_id);


--
-- Name: idx_categories_parent_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_categories_parent_id ON public.categories USING btree (parent_id);


--
-- Name: idx_commerce_route_events_future_offering_clicked; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_commerce_route_events_future_offering_clicked ON public.commerce_route_events USING btree (future_offering_id, clicked_at DESC);


--
-- Name: idx_commerce_route_events_route_clicked; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_commerce_route_events_route_clicked ON public.commerce_route_events USING btree (route_id, clicked_at DESC);


--
-- Name: idx_commerce_routes_future_offering; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_commerce_routes_future_offering ON public.commerce_routes USING btree (future_offering_id) WHERE (deleted_at IS NULL);


--
-- Name: idx_commerce_routes_merchant; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_commerce_routes_merchant ON public.commerce_routes USING btree (merchant_id, future_offering_id) WHERE (deleted_at IS NULL);


--
-- Name: idx_departments_deleted_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_departments_deleted_at ON public.departments USING btree (deleted_at);


--
-- Name: idx_future_offering_category_discovery; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_future_offering_category_discovery ON public.merchant_future_offerings USING btree (category_id, published_at DESC, id DESC) WHERE ((status = 'published'::text) AND (deleted_at IS NULL));


--
-- Name: idx_future_offering_risk_flags_future_offering; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_future_offering_risk_flags_future_offering ON public.future_offering_risk_flags USING btree (future_offering_id) WHERE (resolved_at IS NULL);


--
-- Name: idx_future_offering_trust_reviews_future_offering; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_future_offering_trust_reviews_future_offering ON public.future_offering_trust_reviews USING btree (future_offering_id);


--
-- Name: idx_global_handles_entity_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_global_handles_entity_id ON public.global_handles USING btree (entity_id);


--
-- Name: idx_global_handles_entity_type; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_global_handles_entity_type ON public.global_handles USING btree (entity_type);


--
-- Name: idx_merchant_accounts_principal_active; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_merchant_accounts_principal_active ON public.merchant_accounts USING btree (principal_user_id, created_at, id) WHERE ((deleted_at IS NULL) AND (account_status = 'active'::text));


--
-- Name: idx_merchant_accounts_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_merchant_accounts_status ON public.merchant_accounts USING btree (account_status) WHERE (deleted_at IS NULL);


--
-- Name: idx_merchant_billable_events_future_offering_occurred; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_merchant_billable_events_future_offering_occurred ON public.merchant_billable_events USING btree (future_offering_id, occurred_at DESC, id DESC);


--
-- Name: idx_merchant_billable_events_merchant_occurred; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_merchant_billable_events_merchant_occurred ON public.merchant_billable_events USING btree (merchant_id, occurred_at DESC, id DESC);


--
-- Name: idx_merchant_billable_events_merchant_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_merchant_billable_events_merchant_status ON public.merchant_billable_events USING btree (merchant_id, status, created_at DESC);


--
-- Name: idx_merchant_billable_events_merchant_status_occurred; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_merchant_billable_events_merchant_status_occurred ON public.merchant_billable_events USING btree (merchant_id, status, occurred_at DESC, id DESC);


--
-- Name: idx_merchant_billing_accounts_status_created; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_merchant_billing_accounts_status_created ON public.merchant_billing_accounts USING btree (status, created_at DESC, merchant_id DESC);


--
-- Name: idx_merchant_billing_ledger_entries_merchant; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_merchant_billing_ledger_entries_merchant ON public.merchant_billing_ledger_entries USING btree (merchant_id, created_at DESC);


--
-- Name: idx_merchant_billing_ledger_entries_reference; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_merchant_billing_ledger_entries_reference ON public.merchant_billing_ledger_entries USING btree (reference_type, reference_id) WHERE ((reference_type IS NOT NULL) AND (reference_id IS NOT NULL));


--
-- Name: idx_merchant_fee_calculations_billable_event_timeline; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_merchant_fee_calculations_billable_event_timeline ON public.merchant_fee_calculations USING btree (billable_event_id, calculated_at DESC, id DESC);


--
-- Name: idx_merchant_fee_calculations_fee_schedule; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_merchant_fee_calculations_fee_schedule ON public.merchant_fee_calculations USING btree (fee_schedule_id) WHERE (fee_schedule_id IS NOT NULL);


--
-- Name: idx_merchant_fee_calculations_merchant_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_merchant_fee_calculations_merchant_status ON public.merchant_fee_calculations USING btree (merchant_id, status, calculated_at DESC);


--
-- Name: idx_merchant_fee_calculations_merchant_status_timeline; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_merchant_fee_calculations_merchant_status_timeline ON public.merchant_fee_calculations USING btree (merchant_id, status, calculated_at DESC, id DESC);


--
-- Name: idx_merchant_fee_calculations_merchant_timeline; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_merchant_fee_calculations_merchant_timeline ON public.merchant_fee_calculations USING btree (merchant_id, calculated_at DESC, id DESC);


--
-- Name: idx_merchant_fee_reversals_merchant; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_merchant_fee_reversals_merchant ON public.merchant_fee_reversals USING btree (merchant_id, created_at DESC);


--
-- Name: idx_merchant_fee_reversals_original; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_merchant_fee_reversals_original ON public.merchant_fee_reversals USING btree (original_fee_calculation_id);


--
-- Name: idx_merchant_fee_waivers_merchant_active; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_merchant_fee_waivers_merchant_active ON public.merchant_fee_waivers USING btree (merchant_id, fee_type_id, starts_at DESC) WHERE ((deleted_at IS NULL) AND (is_active = true));


--
-- Name: idx_merchant_future_offering_billing_periods_fo_timeline; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_merchant_future_offering_billing_periods_fo_timeline ON public.merchant_future_offering_billing_periods USING btree (future_offering_id, period_starts_on, id);


--
-- Name: idx_merchant_future_offering_billing_periods_term_timeline; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_merchant_future_offering_billing_periods_term_timeline ON public.merchant_future_offering_billing_periods USING btree (service_term_id, period_starts_on, id);


--
-- Name: idx_merchant_future_offering_engagement_action_groups_active; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_merchant_future_offering_engagement_action_groups_active ON public.merchant_future_offering_engagement_action_groups USING btree (future_offering_id, display_order, id) WHERE (is_active = true);


--
-- Name: idx_merchant_future_offering_engagement_options_active; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_merchant_future_offering_engagement_options_active ON public.merchant_future_offering_engagement_options USING btree (future_offering_id, engagement_action_group_id, display_order, id) WHERE (is_active = true);


--
-- Name: idx_merchant_future_offering_service_periods_fo_timeline; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_merchant_future_offering_service_periods_fo_timeline ON public.merchant_future_offering_service_periods USING btree (future_offering_id, period_starts_on, id);


--
-- Name: idx_merchant_future_offering_service_periods_fo_window; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_merchant_future_offering_service_periods_fo_window ON public.merchant_future_offering_service_periods USING btree (future_offering_id, period_starts_on, period_ends_on, id);


--
-- Name: idx_merchant_future_offering_service_periods_term_sequence; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_merchant_future_offering_service_periods_term_sequence ON public.merchant_future_offering_service_periods USING btree (service_term_id, period_number, id);


--
-- Name: idx_merchant_future_offering_service_periods_term_timeline; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_merchant_future_offering_service_periods_term_timeline ON public.merchant_future_offering_service_periods USING btree (service_term_id, period_starts_on, id);


--
-- Name: idx_merchant_future_offering_service_terms_timeline; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_merchant_future_offering_service_terms_timeline ON public.merchant_future_offering_service_terms USING btree (future_offering_id, created_at DESC, id DESC);


--
-- Name: idx_merchant_future_offerings_assets_future_offering; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_merchant_future_offerings_assets_future_offering ON public.merchant_future_offerings_assets USING btree (future_offering_id, display_order);


--
-- Name: idx_merchant_future_offerings_category_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_merchant_future_offerings_category_status ON public.merchant_future_offerings USING btree (category_id, status, launch_at) WHERE ((deleted_at IS NULL) AND (category_id IS NOT NULL));


--
-- Name: idx_merchant_future_offerings_events_future_offering; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_merchant_future_offerings_events_future_offering ON public.merchant_future_offerings_events USING btree (future_offering_id, created_at DESC);


--
-- Name: idx_merchant_future_offerings_merchant_status_updated; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_merchant_future_offerings_merchant_status_updated ON public.merchant_future_offerings USING btree (merchant_id, status, updated_at DESC, id DESC) WHERE (deleted_at IS NULL);


--
-- Name: idx_merchant_future_offerings_merchant_updated; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_merchant_future_offerings_merchant_updated ON public.merchant_future_offerings USING btree (merchant_id, updated_at DESC, id DESC) WHERE (deleted_at IS NULL);


--
-- Name: idx_merchant_future_offerings_published; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_merchant_future_offerings_published ON public.merchant_future_offerings USING btree (published_at DESC) WHERE ((deleted_at IS NULL) AND (status = 'published'::text));


--
-- Name: idx_merchant_invoice_items_invoice; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_merchant_invoice_items_invoice ON public.merchant_invoice_items USING btree (invoice_id, created_at, id);


--
-- Name: idx_merchant_invoices_due; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_merchant_invoices_due ON public.merchant_invoices USING btree (due_at, id) WHERE ((invoice_status = 'issued'::text) AND (due_at IS NOT NULL));


--
-- Name: idx_merchant_invoices_merchant_created; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_merchant_invoices_merchant_created ON public.merchant_invoices USING btree (merchant_id, created_at DESC, id DESC);


--
-- Name: idx_merchant_invoices_merchant_future_offering_created; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_merchant_invoices_merchant_future_offering_created ON public.merchant_invoices USING btree (merchant_id, future_offering_id, created_at DESC, id DESC);


--
-- Name: idx_merchant_invoices_merchant_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_merchant_invoices_merchant_status ON public.merchant_invoices USING btree (merchant_id, invoice_status, created_at DESC, id DESC);


--
-- Name: idx_merchant_payment_methods_merchant; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_merchant_payment_methods_merchant ON public.merchant_payment_methods USING btree (merchant_id) WHERE (deleted_at IS NULL);


--
-- Name: idx_merchant_payment_methods_merchant_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_merchant_payment_methods_merchant_status ON public.merchant_payment_methods USING btree (merchant_id, status) WHERE (deleted_at IS NULL);


--
-- Name: idx_merchant_payments_invoice; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_merchant_payments_invoice ON public.merchant_payments USING btree (invoice_id) WHERE (invoice_id IS NOT NULL);


--
-- Name: idx_merchant_payments_merchant_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_merchant_payments_merchant_status ON public.merchant_payments USING btree (merchant_id, payment_status, created_at DESC);


--
-- Name: idx_merchant_platform_credit_accounts_active_expiration; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_merchant_platform_credit_accounts_active_expiration ON public.merchant_platform_credit_accounts USING btree (expires_at, id) WHERE ((status = 'active'::text) AND (expires_at IS NOT NULL));


--
-- Name: idx_merchant_platform_credit_accounts_merchant_created; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_merchant_platform_credit_accounts_merchant_created ON public.merchant_platform_credit_accounts USING btree (merchant_id, created_at DESC, id DESC);


--
-- Name: idx_merchant_platform_credit_accounts_usable; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_merchant_platform_credit_accounts_usable ON public.merchant_platform_credit_accounts USING btree (merchant_id, currency, expires_at, created_at, id) WHERE ((status = 'active'::text) AND (remaining_amount > (0)::numeric));


--
-- Name: idx_merchant_platform_credit_applications_credit; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_merchant_platform_credit_applications_credit ON public.merchant_platform_credit_applications USING btree (credit_account_id, applied_at DESC, id DESC);


--
-- Name: idx_merchant_platform_credit_applications_fee; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_merchant_platform_credit_applications_fee ON public.merchant_platform_credit_applications USING btree (fee_calculation_id, applied_at DESC, id DESC);


--
-- Name: idx_merchant_program_fee_schedules_effective; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_merchant_program_fee_schedules_effective ON public.merchant_program_fee_schedules USING btree (fee_type_id, billing_interval, effective_from, effective_to) WHERE ((is_active = true) AND (deleted_at IS NULL));


--
-- Name: idx_merchant_program_fee_schedules_lookup; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_merchant_program_fee_schedules_lookup ON public.merchant_program_fee_schedules USING btree (fee_type_id, billing_interval, effective_from DESC) WHERE (deleted_at IS NULL);


--
-- Name: idx_oauth_login_states_consumable; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_oauth_login_states_consumable ON public.oauth_login_states USING btree (state_hash, expires_at) WHERE (consumed_at IS NULL);


--
-- Name: idx_oauth_login_states_expires_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_oauth_login_states_expires_at ON public.oauth_login_states USING btree (expires_at);


--
-- Name: idx_outbox_events_aggregate_timeline; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_outbox_events_aggregate_timeline ON public.outbox_events USING btree (aggregate_type, aggregate_id, created_at, id);


--
-- Name: idx_outbox_events_publishable; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_outbox_events_publishable ON public.outbox_events USING btree (next_attempt_at, created_at, id) WHERE ((published_at IS NULL) AND (dead_lettered_at IS NULL));


--
-- Name: idx_password_resets_expires_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_password_resets_expires_at ON public.password_resets USING btree (expires_at);


--
-- Name: idx_platform_setting_history_key; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_platform_setting_history_key ON public.platform_setting_history USING btree (setting_key, changed_at DESC);


--
-- Name: idx_platform_setting_history_setting; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_platform_setting_history_setting ON public.platform_setting_history USING btree (platform_setting_id, changed_at DESC);


--
-- Name: idx_platform_settings_active_key; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_platform_settings_active_key ON public.platform_settings USING btree (setting_key) WHERE ((deleted_at IS NULL) AND (is_active = true));


--
-- Name: idx_refresh_tokens_user_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_refresh_tokens_user_id ON public.refresh_tokens USING btree (user_id);


--
-- Name: idx_roles_active_not_deleted; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_roles_active_not_deleted ON public.roles USING btree (hierarchy_level, name) WHERE ((deleted_at IS NULL) AND (is_active = true));


--
-- Name: idx_signal_watch_event_offering; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_signal_watch_event_offering ON public.signal_watch_commands USING btree (future_offering_id, sequence) WHERE changed;


--
-- Name: idx_user_external_identities_user_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_user_external_identities_user_id ON public.user_external_identities USING btree (user_id) WHERE (deleted_at IS NULL);


--
-- Name: idx_user_future_offering_engagement_action_selections_option; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_user_future_offering_engagement_action_selections_option ON public.user_future_offering_engagement_action_selections USING btree (engagement_option_id, selected_at DESC);


--
-- Name: idx_user_future_offering_engagement_events_engagement; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_user_future_offering_engagement_events_engagement ON public.user_future_offering_engagement_events USING btree (engagement_id, created_at DESC);


--
-- Name: idx_user_future_offering_engagement_submission_items_option; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_user_future_offering_engagement_submission_items_option ON public.user_future_offering_engagement_submission_items USING btree (engagement_option_id, submission_id);


--
-- Name: idx_user_future_offering_engagement_submission_items_submission; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_user_future_offering_engagement_submission_items_submission ON public.user_future_offering_engagement_submission_items USING btree (submission_id, id);


--
-- Name: idx_user_future_offering_engagement_submissions_engagement; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_user_future_offering_engagement_submissions_engagement ON public.user_future_offering_engagement_submissions USING btree (engagement_id, submitted_at DESC, id);


--
-- Name: idx_user_future_offering_engagement_submissions_pending; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_user_future_offering_engagement_submissions_pending ON public.user_future_offering_engagement_submissions USING btree (engagement_id, submitted_at, id) WHERE (status = 'submitted'::text);


--
-- Name: idx_user_future_offering_engagements_fo_active; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_user_future_offering_engagements_fo_active ON public.user_future_offering_engagements USING btree (future_offering_id) WHERE ((deleted_at IS NULL) AND (engagement_status = ANY (ARRAY['active'::text, 'muted'::text])));


--
-- Name: idx_user_future_offering_engagements_user_active; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_user_future_offering_engagements_user_active ON public.user_future_offering_engagements USING btree (user_id, last_activity_at DESC) WHERE (deleted_at IS NULL);


--
-- Name: idx_user_notifications_future_offering_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_user_notifications_future_offering_id ON public.user_notifications USING btree (future_offering_id) WHERE ((deleted_at IS NULL) AND (future_offering_id IS NOT NULL));


--
-- Name: idx_user_notifications_type_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_user_notifications_type_id ON public.user_notifications USING btree (notification_type_id) WHERE (deleted_at IS NULL);


--
-- Name: idx_user_notifications_user_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_user_notifications_user_id ON public.user_notifications USING btree (user_id) WHERE (deleted_at IS NULL);


--
-- Name: idx_user_profiles_active_handle; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_user_profiles_active_handle ON public.user_profiles USING btree (user_handle) WHERE (deleted_at IS NULL);


--
-- Name: idx_user_profiles_active_updated_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_user_profiles_active_updated_at ON public.user_profiles USING btree (updated_at DESC) WHERE (deleted_at IS NULL);


--
-- Name: idx_user_profiles_phone; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_user_profiles_phone ON public.user_profiles USING btree (phone);


--
-- Name: idx_user_profiles_search; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_user_profiles_search ON public.user_profiles USING gin (to_tsvector('simple'::regconfig, ((((((COALESCE(first_name, ''::text) || ' '::text) || COALESCE(last_name, ''::text)) || ' '::text) || COALESCE(company, ''::text)) || ' '::text) || COALESCE(location, ''::text))));


--
-- Name: ix_future_offering_media_order; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX ix_future_offering_media_order ON public.future_offering_media USING btree (future_offering_id, display_order, id);


--
-- Name: ix_media_objects_cleanup; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX ix_media_objects_cleanup ON public.media_objects USING btree (cleanup_after) WHERE (state <> 'active'::text);


--
-- Name: uq_merchant_billable_events_billing_period; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_merchant_billable_events_billing_period ON public.merchant_billable_events USING btree (billing_period_id) WHERE (billing_period_id IS NOT NULL);


--
-- Name: uq_merchant_billable_events_engagement_event; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_merchant_billable_events_engagement_event ON public.merchant_billable_events USING btree (engagement_event_id) WHERE (engagement_event_id IS NOT NULL);


--
-- Name: uq_merchant_billable_events_future_offering_event; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_merchant_billable_events_future_offering_event ON public.merchant_billable_events USING btree (future_offering_event_id) WHERE (future_offering_event_id IS NOT NULL);


--
-- Name: uq_merchant_fee_calculations_billable_event_fee_type_active; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_merchant_fee_calculations_billable_event_fee_type_active ON public.merchant_fee_calculations USING btree (billable_event_id, fee_type_id) WHERE (status <> 'reversed'::text);


--
-- Name: ux_future_offering_main_image; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX ux_future_offering_main_image ON public.future_offering_media USING btree (future_offering_id) WHERE is_main;


--
-- Name: ux_global_handles_namespace; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX ux_global_handles_namespace ON public.global_handles USING btree (handle);


--
-- Name: ux_media_objects_active_owner_purpose; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX ux_media_objects_active_owner_purpose ON public.media_objects USING btree (owner_user_id, purpose) WHERE (state = 'active'::text);


--
-- Name: ux_merchant_future_offering_billing_periods_term_number; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX ux_merchant_future_offering_billing_periods_term_number ON public.merchant_future_offering_billing_periods USING btree (service_term_id, period_number);


--
-- Name: ux_merchant_future_offering_service_periods_term_number; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX ux_merchant_future_offering_service_periods_term_number ON public.merchant_future_offering_service_periods USING btree (service_term_id, period_number);


--
-- Name: ux_merchant_future_offering_service_terms_one_established; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX ux_merchant_future_offering_service_terms_one_established ON public.merchant_future_offering_service_terms USING btree (future_offering_id) WHERE (term_status = 'established'::text);


--
-- Name: ux_merchant_future_offering_service_terms_one_proposed; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX ux_merchant_future_offering_service_terms_one_proposed ON public.merchant_future_offering_service_terms USING btree (future_offering_id) WHERE (term_status = 'proposed'::text);


--
-- Name: ux_merchant_future_offering_service_terms_supersedes; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX ux_merchant_future_offering_service_terms_supersedes ON public.merchant_future_offering_service_terms USING btree (supersedes_service_term_id) WHERE (supersedes_service_term_id IS NOT NULL);


--
-- Name: ux_merchant_payment_methods_default; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX ux_merchant_payment_methods_default ON public.merchant_payment_methods USING btree (merchant_id) WHERE ((is_default = true) AND (deleted_at IS NULL) AND (status = 'active'::text));


--
-- Name: ux_password_resets_token_hash; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX ux_password_resets_token_hash ON public.password_resets USING btree (token_hash);


--
-- Name: ux_platform_bootstrap_claims_credential; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX ux_platform_bootstrap_claims_credential ON public.platform_bootstrap_claims USING btree (credential_hash) WHERE (credential_hash IS NOT NULL);


--
-- Name: ux_platform_bootstrap_claims_single_pending; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX ux_platform_bootstrap_claims_single_pending ON public.platform_bootstrap_claims USING btree ((true)) WHERE (status = 'pending'::text);


--
-- Name: ux_root_pending_proposal; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX ux_root_pending_proposal ON public.root_succession_proposals USING btree ((true)) WHERE (status = 'pending'::text);


--
-- Name: ux_user_external_identities_active_user_provider; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX ux_user_external_identities_active_user_provider ON public.user_external_identities USING btree (user_id, provider) WHERE (deleted_at IS NULL);


--
-- Name: ux_user_future_offering_engagements_active_user_fo; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX ux_user_future_offering_engagements_active_user_fo ON public.user_future_offering_engagements USING btree (user_id, future_offering_id) WHERE (deleted_at IS NULL);


--
-- Name: ux_user_profile_social_links_primary; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX ux_user_profile_social_links_primary ON public.user_profile_social_links USING btree (user_id, platform_id) WHERE (is_primary = true);


--
-- Name: ux_user_role_assignments_primary_role; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX ux_user_role_assignments_primary_role ON public.user_role_assignments USING btree (user_id) WHERE ((is_primary = true) AND (deleted_at IS NULL));


--
-- Name: audit_logs_default_entity_type_id_entity_id_idx; Type: INDEX ATTACH; Schema: public; Owner: -
--

ALTER INDEX public.idx_audit_logs_entity ATTACH PARTITION public.audit_logs_default_entity_type_id_entity_id_idx;


--
-- Name: audit_logs_default_occurred_at_entity_type_id_idx; Type: INDEX ATTACH; Schema: public; Owner: -
--

ALTER INDEX public.idx_audit_logs_timestamp ATTACH PARTITION public.audit_logs_default_occurred_at_entity_type_id_idx;


--
-- Name: audit_logs_default_pkey; Type: INDEX ATTACH; Schema: public; Owner: -
--

ALTER INDEX public.audit_logs_pkey ATTACH PARTITION public.audit_logs_default_pkey;


--
-- Name: audit_logs_default_user_id_idx; Type: INDEX ATTACH; Schema: public; Owner: -
--

ALTER INDEX public.idx_audit_logs_user ATTACH PARTITION public.audit_logs_default_user_id_idx;


--
-- Name: audit_logs_y2025_entity_type_id_entity_id_idx; Type: INDEX ATTACH; Schema: public; Owner: -
--

ALTER INDEX public.idx_audit_logs_entity ATTACH PARTITION public.audit_logs_y2025_entity_type_id_entity_id_idx;


--
-- Name: audit_logs_y2025_occurred_at_entity_type_id_idx; Type: INDEX ATTACH; Schema: public; Owner: -
--

ALTER INDEX public.idx_audit_logs_timestamp ATTACH PARTITION public.audit_logs_y2025_occurred_at_entity_type_id_idx;


--
-- Name: audit_logs_y2025_pkey; Type: INDEX ATTACH; Schema: public; Owner: -
--

ALTER INDEX public.audit_logs_pkey ATTACH PARTITION public.audit_logs_y2025_pkey;


--
-- Name: audit_logs_y2025_user_id_idx; Type: INDEX ATTACH; Schema: public; Owner: -
--

ALTER INDEX public.idx_audit_logs_user ATTACH PARTITION public.audit_logs_y2025_user_id_idx;


--
-- Name: audit_logs_y2026_entity_type_id_entity_id_idx; Type: INDEX ATTACH; Schema: public; Owner: -
--

ALTER INDEX public.idx_audit_logs_entity ATTACH PARTITION public.audit_logs_y2026_entity_type_id_entity_id_idx;


--
-- Name: audit_logs_y2026_occurred_at_entity_type_id_idx; Type: INDEX ATTACH; Schema: public; Owner: -
--

ALTER INDEX public.idx_audit_logs_timestamp ATTACH PARTITION public.audit_logs_y2026_occurred_at_entity_type_id_idx;


--
-- Name: audit_logs_y2026_pkey; Type: INDEX ATTACH; Schema: public; Owner: -
--

ALTER INDEX public.audit_logs_pkey ATTACH PARTITION public.audit_logs_y2026_pkey;


--
-- Name: audit_logs_y2026_user_id_idx; Type: INDEX ATTACH; Schema: public; Owner: -
--

ALTER INDEX public.idx_audit_logs_user ATTACH PARTITION public.audit_logs_y2026_user_id_idx;


--
-- Name: audit_logs_y2027_entity_type_id_entity_id_idx; Type: INDEX ATTACH; Schema: public; Owner: -
--

ALTER INDEX public.idx_audit_logs_entity ATTACH PARTITION public.audit_logs_y2027_entity_type_id_entity_id_idx;


--
-- Name: audit_logs_y2027_occurred_at_entity_type_id_idx; Type: INDEX ATTACH; Schema: public; Owner: -
--

ALTER INDEX public.idx_audit_logs_timestamp ATTACH PARTITION public.audit_logs_y2027_occurred_at_entity_type_id_idx;


--
-- Name: audit_logs_y2027_pkey; Type: INDEX ATTACH; Schema: public; Owner: -
--

ALTER INDEX public.audit_logs_pkey ATTACH PARTITION public.audit_logs_y2027_pkey;


--
-- Name: audit_logs_y2027_user_id_idx; Type: INDEX ATTACH; Schema: public; Owner: -
--

ALTER INDEX public.idx_audit_logs_user ATTACH PARTITION public.audit_logs_y2027_user_id_idx;


--
-- Name: user_future_offering_engagements aa_lock_offering_before_engagement; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER aa_lock_offering_before_engagement BEFORE INSERT OR DELETE OR UPDATE ON public.user_future_offering_engagements FOR EACH ROW EXECUTE FUNCTION public.lock_offering_before_engagement();


--
-- Name: user_future_offering_engagement_action_selections aa_lock_offering_before_selection; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER aa_lock_offering_before_selection BEFORE INSERT OR DELETE OR UPDATE ON public.user_future_offering_engagement_action_selections FOR EACH ROW EXECUTE FUNCTION public.lock_offering_before_selection();


--
-- Name: platform_bootstrap_claims assert_installation_consistency; Type: TRIGGER; Schema: public; Owner: -
--

CREATE CONSTRAINT TRIGGER assert_installation_consistency AFTER INSERT OR UPDATE ON public.platform_bootstrap_claims DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.assert_installation_consistency();


--
-- Name: platform_installation assert_installation_consistency; Type: TRIGGER; Schema: public; Owner: -
--

CREATE CONSTRAINT TRIGGER assert_installation_consistency AFTER INSERT ON public.platform_installation DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.assert_installation_consistency();


--
-- Name: root_succession_events assert_installation_consistency; Type: TRIGGER; Schema: public; Owner: -
--

CREATE CONSTRAINT TRIGGER assert_installation_consistency AFTER INSERT ON public.root_succession_events DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.assert_installation_consistency();


--
-- Name: root_super_admin assert_installation_consistency; Type: TRIGGER; Schema: public; Owner: -
--

CREATE CONSTRAINT TRIGGER assert_installation_consistency AFTER INSERT ON public.root_super_admin DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.assert_installation_consistency();


--
-- Name: site_maintenance_transitions assert_maintenance_evidence; Type: TRIGGER; Schema: public; Owner: -
--

CREATE CONSTRAINT TRIGGER assert_maintenance_evidence AFTER INSERT ON public.site_maintenance_transitions DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.assert_maintenance_transition();


--
-- Name: site_maintenance_state assert_maintenance_state; Type: TRIGGER; Schema: public; Owner: -
--

CREATE CONSTRAINT TRIGGER assert_maintenance_state AFTER UPDATE ON public.site_maintenance_state DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.assert_maintenance_transition();


--
-- Name: user_future_offering_engagements assert_offering_beta_engagement; Type: TRIGGER; Schema: public; Owner: -
--

CREATE CONSTRAINT TRIGGER assert_offering_beta_engagement AFTER INSERT OR DELETE OR UPDATE ON public.user_future_offering_engagements DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.assert_offering_beta_capacity();


--
-- Name: user_future_offering_engagement_action_selections assert_offering_beta_selection; Type: TRIGGER; Schema: public; Owner: -
--

CREATE CONSTRAINT TRIGGER assert_offering_beta_selection AFTER INSERT OR DELETE OR UPDATE ON public.user_future_offering_engagement_action_selections DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.assert_offering_beta_capacity();


--
-- Name: root_co_holder assert_root_continuity; Type: TRIGGER; Schema: public; Owner: -
--

CREATE CONSTRAINT TRIGGER assert_root_continuity AFTER INSERT OR DELETE OR UPDATE ON public.root_co_holder DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.assert_root_continuity();


--
-- Name: root_consultant_grants assert_root_continuity; Type: TRIGGER; Schema: public; Owner: -
--

CREATE CONSTRAINT TRIGGER assert_root_continuity AFTER INSERT OR DELETE OR UPDATE ON public.root_consultant_grants DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.assert_root_continuity();


--
-- Name: root_continuity_events assert_root_continuity; Type: TRIGGER; Schema: public; Owner: -
--

CREATE CONSTRAINT TRIGGER assert_root_continuity AFTER INSERT OR DELETE OR UPDATE ON public.root_continuity_events DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.assert_root_continuity();


--
-- Name: root_honorary_standing assert_root_continuity; Type: TRIGGER; Schema: public; Owner: -
--

CREATE CONSTRAINT TRIGGER assert_root_continuity AFTER INSERT OR DELETE OR UPDATE ON public.root_honorary_standing DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.assert_root_continuity();


--
-- Name: root_succession_proposals assert_root_continuity; Type: TRIGGER; Schema: public; Owner: -
--

CREATE CONSTRAINT TRIGGER assert_root_continuity AFTER INSERT OR DELETE OR UPDATE ON public.root_succession_proposals DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.assert_root_continuity();


--
-- Name: root_successor_designations assert_root_continuity; Type: TRIGGER; Schema: public; Owner: -
--

CREATE CONSTRAINT TRIGGER assert_root_continuity AFTER INSERT OR DELETE OR UPDATE ON public.root_successor_designations DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.assert_root_continuity();


--
-- Name: root_transfer_evidence assert_root_continuity; Type: TRIGGER; Schema: public; Owner: -
--

CREATE CONSTRAINT TRIGGER assert_root_continuity AFTER INSERT OR DELETE OR UPDATE ON public.root_transfer_evidence DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.assert_root_continuity();


--
-- Name: root_succession_events assert_root_ledger_continuity; Type: TRIGGER; Schema: public; Owner: -
--

CREATE CONSTRAINT TRIGGER assert_root_ledger_continuity AFTER INSERT ON public.root_succession_events DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.assert_root_ledger_continuity();


--
-- Name: root_super_admin assert_root_transfer; Type: TRIGGER; Schema: public; Owner: -
--

CREATE CONSTRAINT TRIGGER assert_root_transfer AFTER UPDATE ON public.root_super_admin DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.assert_root_continuity();


--
-- Name: users check_administrative_consistency_account; Type: TRIGGER; Schema: public; Owner: -
--

CREATE CONSTRAINT TRIGGER check_administrative_consistency_account AFTER UPDATE ON public.users DEFERRABLE INITIALLY DEFERRED FOR EACH ROW WHEN ((old.deleted_at IS DISTINCT FROM new.deleted_at)) EXECUTE FUNCTION public.check_administrative_consistency_for_account();


--
-- Name: administrative_appointments check_administrative_consistency_appointment; Type: TRIGGER; Schema: public; Owner: -
--

CREATE CONSTRAINT TRIGGER check_administrative_consistency_appointment AFTER INSERT OR DELETE OR UPDATE ON public.administrative_appointments DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.check_administrative_consistency();


--
-- Name: user_role_assignments check_administrative_consistency_assignment; Type: TRIGGER; Schema: public; Owner: -
--

CREATE CONSTRAINT TRIGGER check_administrative_consistency_assignment AFTER INSERT OR DELETE OR UPDATE ON public.user_role_assignments DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.check_administrative_consistency();


--
-- Name: commerce_route_events enforce_commerce_route_event_integrity; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER enforce_commerce_route_event_integrity BEFORE INSERT OR UPDATE OF route_id, future_offering_id ON public.commerce_route_events FOR EACH ROW EXECUTE FUNCTION public.enforce_commerce_route_event_integrity();


--
-- Name: commerce_routes enforce_commerce_route_future_offering_ownership; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER enforce_commerce_route_future_offering_ownership BEFORE INSERT OR UPDATE OF future_offering_id, merchant_id ON public.commerce_routes FOR EACH ROW EXECUTE FUNCTION public.enforce_commerce_route_future_offering_ownership();


--
-- Name: merchant_billable_events enforce_merchant_billable_event_source_identity_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER enforce_merchant_billable_event_source_identity_trigger BEFORE INSERT OR UPDATE OF merchant_id, future_offering_id, future_offering_event_id, billing_period_id, engagement_event_id, billable_event_type, gross_event_value, currency, occurred_at ON public.merchant_billable_events FOR EACH ROW EXECUTE FUNCTION public.enforce_merchant_billable_event_source_identity();


--
-- Name: user_future_offering_engagement_action_selections enforce_user_engagement_action_selection_integrity; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER enforce_user_engagement_action_selection_integrity BEFORE INSERT OR UPDATE OF engagement_id, engagement_option_id, quantity ON public.user_future_offering_engagement_action_selections FOR EACH ROW EXECUTE FUNCTION public.enforce_user_engagement_action_selection_integrity();


--
-- Name: merchant_registrations guard_merchant_registration; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER guard_merchant_registration BEFORE INSERT OR UPDATE ON public.merchant_registrations FOR EACH ROW EXECUTE FUNCTION public.guard_merchant_registration();


--
-- Name: user_profiles lowercase_user_handle_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER lowercase_user_handle_trigger BEFORE INSERT OR UPDATE ON public.user_profiles FOR EACH ROW EXECUTE FUNCTION public.enforce_lowercase_user_handle();


--
-- Name: categories normalize_categories_slug_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER normalize_categories_slug_trigger BEFORE INSERT OR UPDATE OF slug ON public.categories FOR EACH ROW EXECUTE FUNCTION public.normalize_slug();


--
-- Name: departments normalize_departments_slug_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER normalize_departments_slug_trigger BEFORE INSERT OR UPDATE OF slug ON public.departments FOR EACH ROW EXECUTE FUNCTION public.normalize_slug();


--
-- Name: user_profiles prevent_reserved_handles_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER prevent_reserved_handles_trigger BEFORE INSERT OR UPDATE ON public.user_profiles FOR EACH ROW EXECUTE FUNCTION public.prevent_reserved_user_handles();


--
-- Name: users protect_administrative_account_removal; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER protect_administrative_account_removal BEFORE DELETE OR UPDATE ON public.users FOR EACH ROW EXECUTE FUNCTION public.protect_administrative_account_removal();


--
-- Name: root_continuity_events protect_continuity_evidence; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER protect_continuity_evidence BEFORE INSERT OR DELETE OR UPDATE ON public.root_continuity_events FOR EACH ROW EXECUTE FUNCTION public.protect_continuity_evidence();


--
-- Name: root_transfer_evidence protect_continuity_evidence; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER protect_continuity_evidence BEFORE INSERT OR DELETE OR UPDATE ON public.root_transfer_evidence FOR EACH ROW EXECUTE FUNCTION public.protect_continuity_evidence();


--
-- Name: root_continuity_events protect_continuity_evidence_truncate; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER protect_continuity_evidence_truncate BEFORE TRUNCATE ON public.root_continuity_events FOR EACH STATEMENT EXECUTE FUNCTION public.protect_continuity_evidence();


--
-- Name: root_transfer_evidence protect_continuity_evidence_truncate; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER protect_continuity_evidence_truncate BEFORE TRUNCATE ON public.root_transfer_evidence FOR EACH STATEMENT EXECUTE FUNCTION public.protect_continuity_evidence();


--
-- Name: root_co_holder protect_continuity_state; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER protect_continuity_state BEFORE INSERT OR DELETE OR UPDATE ON public.root_co_holder FOR EACH ROW EXECUTE FUNCTION public.protect_continuity_state();


--
-- Name: root_consultant_grants protect_continuity_state; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER protect_continuity_state BEFORE INSERT OR DELETE OR UPDATE ON public.root_consultant_grants FOR EACH ROW EXECUTE FUNCTION public.protect_continuity_state();


--
-- Name: root_honorary_standing protect_continuity_state; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER protect_continuity_state BEFORE INSERT OR DELETE OR UPDATE ON public.root_honorary_standing FOR EACH ROW EXECUTE FUNCTION public.protect_continuity_state();


--
-- Name: root_succession_proposals protect_continuity_state; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER protect_continuity_state BEFORE INSERT OR DELETE OR UPDATE ON public.root_succession_proposals FOR EACH ROW EXECUTE FUNCTION public.protect_continuity_state();


--
-- Name: root_successor_designations protect_continuity_state; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER protect_continuity_state BEFORE INSERT OR DELETE OR UPDATE ON public.root_successor_designations FOR EACH ROW EXECUTE FUNCTION public.protect_continuity_state();


--
-- Name: root_co_holder protect_continuity_truncate; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER protect_continuity_truncate BEFORE TRUNCATE ON public.root_co_holder FOR EACH STATEMENT EXECUTE FUNCTION public.protect_continuity_state();


--
-- Name: root_consultant_grants protect_continuity_truncate; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER protect_continuity_truncate BEFORE TRUNCATE ON public.root_consultant_grants FOR EACH STATEMENT EXECUTE FUNCTION public.protect_continuity_state();


--
-- Name: root_honorary_standing protect_continuity_truncate; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER protect_continuity_truncate BEFORE TRUNCATE ON public.root_honorary_standing FOR EACH STATEMENT EXECUTE FUNCTION public.protect_continuity_state();


--
-- Name: root_succession_proposals protect_continuity_truncate; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER protect_continuity_truncate BEFORE TRUNCATE ON public.root_succession_proposals FOR EACH STATEMENT EXECUTE FUNCTION public.protect_continuity_state();


--
-- Name: root_successor_designations protect_continuity_truncate; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER protect_continuity_truncate BEFORE TRUNCATE ON public.root_successor_designations FOR EACH STATEMENT EXECUTE FUNCTION public.protect_continuity_state();


--
-- Name: future_offering_revisions protect_future_offering_revisions; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER protect_future_offering_revisions BEFORE DELETE OR UPDATE ON public.future_offering_revisions FOR EACH ROW EXECUTE FUNCTION public.protect_future_offering_revisions();


--
-- Name: future_offering_revisions protect_future_offering_revisions_truncate; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER protect_future_offering_revisions_truncate BEFORE TRUNCATE ON public.future_offering_revisions FOR EACH STATEMENT EXECUTE FUNCTION public.protect_future_offering_revisions();


--
-- Name: roles protect_governance_roles; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER protect_governance_roles BEFORE DELETE OR UPDATE ON public.roles FOR EACH ROW EXECUTE FUNCTION public.protect_governance_roles();


--
-- Name: permissions protect_governing_permission_identity; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER protect_governing_permission_identity BEFORE DELETE OR UPDATE ON public.permissions FOR EACH ROW EXECUTE FUNCTION public.protect_governing_permission_identity();


--
-- Name: site_maintenance_transitions protect_maintenance_evidence; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER protect_maintenance_evidence BEFORE DELETE OR UPDATE ON public.site_maintenance_transitions FOR EACH ROW EXECUTE FUNCTION public.protect_maintenance_evidence();


--
-- Name: site_maintenance_transitions protect_maintenance_evidence_truncate; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER protect_maintenance_evidence_truncate BEFORE TRUNCATE ON public.site_maintenance_transitions FOR EACH STATEMENT EXECUTE FUNCTION public.protect_maintenance_evidence();


--
-- Name: site_maintenance_state protect_maintenance_state; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER protect_maintenance_state BEFORE INSERT OR DELETE OR UPDATE ON public.site_maintenance_state FOR EACH ROW EXECUTE FUNCTION public.protect_maintenance_state();


--
-- Name: site_maintenance_state protect_maintenance_state_truncate; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER protect_maintenance_state_truncate BEFORE TRUNCATE ON public.site_maintenance_state FOR EACH STATEMENT EXECUTE FUNCTION public.protect_maintenance_state();


--
-- Name: platform_bootstrap_claims protect_platform_bootstrap_claim; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER protect_platform_bootstrap_claim BEFORE INSERT OR DELETE OR UPDATE ON public.platform_bootstrap_claims FOR EACH ROW EXECUTE FUNCTION public.protect_platform_bootstrap_claim();


--
-- Name: platform_bootstrap_claims protect_platform_bootstrap_claim_truncate; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER protect_platform_bootstrap_claim_truncate BEFORE TRUNCATE ON public.platform_bootstrap_claims FOR EACH STATEMENT EXECUTE FUNCTION public.protect_platform_bootstrap_claim();


--
-- Name: platform_installation protect_platform_installation; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER protect_platform_installation BEFORE INSERT OR DELETE OR UPDATE ON public.platform_installation FOR EACH ROW EXECUTE FUNCTION public.protect_platform_installation();


--
-- Name: platform_installation protect_platform_installation_truncate; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER protect_platform_installation_truncate BEFORE TRUNCATE ON public.platform_installation FOR EACH STATEMENT EXECUTE FUNCTION public.protect_platform_installation();


--
-- Name: administrative_appointments protect_root_continuity_subject; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER protect_root_continuity_subject BEFORE DELETE OR UPDATE ON public.administrative_appointments FOR EACH ROW EXECUTE FUNCTION public.protect_root_continuity_subject();


--
-- Name: user_role_assignments protect_root_continuity_subject; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER protect_root_continuity_subject BEFORE DELETE OR UPDATE ON public.user_role_assignments FOR EACH ROW EXECUTE FUNCTION public.protect_root_continuity_subject();


--
-- Name: users protect_root_continuity_subject; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER protect_root_continuity_subject BEFORE DELETE OR UPDATE ON public.users FOR EACH ROW EXECUTE FUNCTION public.protect_root_continuity_subject();


--
-- Name: root_succession_events protect_root_succession_ledger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER protect_root_succession_ledger BEFORE DELETE OR UPDATE ON public.root_succession_events FOR EACH ROW EXECUTE FUNCTION public.protect_root_succession_ledger();


--
-- Name: root_succession_events protect_root_succession_ledger_truncate; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER protect_root_succession_ledger_truncate BEFORE TRUNCATE ON public.root_succession_events FOR EACH STATEMENT EXECUTE FUNCTION public.protect_root_succession_ledger();


--
-- Name: users protect_root_super_admin_account; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER protect_root_super_admin_account BEFORE DELETE OR UPDATE ON public.users FOR EACH ROW EXECUTE FUNCTION public.protect_root_super_admin_account();


--
-- Name: administrative_appointments protect_root_super_admin_appointment; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER protect_root_super_admin_appointment BEFORE DELETE OR UPDATE ON public.administrative_appointments FOR EACH ROW EXECUTE FUNCTION public.protect_root_super_admin_appointment();


--
-- Name: user_role_assignments protect_root_super_admin_role_assignment; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER protect_root_super_admin_role_assignment BEFORE INSERT OR DELETE OR UPDATE ON public.user_role_assignments FOR EACH ROW EXECUTE FUNCTION public.protect_root_super_admin_role_assignment();


--
-- Name: root_super_admin protect_root_super_admin_row; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER protect_root_super_admin_row BEFORE DELETE OR UPDATE ON public.root_super_admin FOR EACH ROW EXECUTE FUNCTION public.protect_root_super_admin_row();


--
-- Name: root_super_admin protect_root_super_admin_truncate; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER protect_root_super_admin_truncate BEFORE TRUNCATE ON public.root_super_admin FOR EACH STATEMENT EXECUTE FUNCTION public.protect_root_super_admin_row();


--
-- Name: site_identity_history protect_site_identity_history; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER protect_site_identity_history BEFORE DELETE OR UPDATE ON public.site_identity_history FOR EACH ROW EXECUTE FUNCTION public.protect_site_identity_history();


--
-- Name: site_identity_history protect_site_identity_history_truncate; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER protect_site_identity_history_truncate BEFORE TRUNCATE ON public.site_identity_history FOR EACH STATEMENT EXECUTE FUNCTION public.protect_site_identity_history_truncate();


--
-- Name: role_permissions protect_super_admin_permissions; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER protect_super_admin_permissions BEFORE DELETE OR UPDATE ON public.role_permissions FOR EACH ROW EXECUTE FUNCTION public.protect_super_admin_permissions();


--
-- Name: administrative_appointments refuse_governance_truncate; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER refuse_governance_truncate BEFORE TRUNCATE ON public.administrative_appointments FOR EACH STATEMENT EXECUTE FUNCTION public.refuse_governance_truncate();


--
-- Name: role_permissions refuse_governance_truncate; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER refuse_governance_truncate BEFORE TRUNCATE ON public.role_permissions FOR EACH STATEMENT EXECUTE FUNCTION public.refuse_governance_truncate();


--
-- Name: user_role_assignments refuse_governance_truncate; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER refuse_governance_truncate BEFORE TRUNCATE ON public.user_role_assignments FOR EACH STATEMENT EXECUTE FUNCTION public.refuse_governance_truncate();


--
-- Name: platform_settings refuse_maintenance_setting; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER refuse_maintenance_setting BEFORE INSERT OR UPDATE ON public.platform_settings FOR EACH ROW EXECUTE FUNCTION public.refuse_maintenance_setting();


--
-- Name: root_succession_events require_installation_bootstrap_ceremony; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER require_installation_bootstrap_ceremony BEFORE INSERT ON public.root_succession_events FOR EACH ROW EXECUTE FUNCTION public.require_installation_bootstrap_ceremony();


--
-- Name: root_super_admin require_installation_bootstrap_ceremony; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER require_installation_bootstrap_ceremony BEFORE INSERT ON public.root_super_admin FOR EACH ROW EXECUTE FUNCTION public.require_installation_bootstrap_ceremony();


--
-- Name: actions set_updated_at_actions; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER set_updated_at_actions BEFORE UPDATE ON public.actions FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: activation_tokens set_updated_at_activation_tokens; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER set_updated_at_activation_tokens BEFORE UPDATE ON public.activation_tokens FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: administrative_appointments set_updated_at_administrative_appointments; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER set_updated_at_administrative_appointments BEFORE UPDATE ON public.administrative_appointments FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: categories set_updated_at_categories; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER set_updated_at_categories BEFORE UPDATE ON public.categories FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: commerce_routes set_updated_at_commerce_routes; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER set_updated_at_commerce_routes BEFORE UPDATE ON public.commerce_routes FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: departments set_updated_at_departments; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER set_updated_at_departments BEFORE UPDATE ON public.departments FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: future_offering_trust_reviews set_updated_at_future_offering_trust_reviews; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER set_updated_at_future_offering_trust_reviews BEFORE UPDATE ON public.future_offering_trust_reviews FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: merchant_accounts set_updated_at_merchant_accounts; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER set_updated_at_merchant_accounts BEFORE UPDATE ON public.merchant_accounts FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: merchant_billable_events set_updated_at_merchant_billable_events; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER set_updated_at_merchant_billable_events BEFORE UPDATE ON public.merchant_billable_events FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: merchant_billing_accounts set_updated_at_merchant_billing_accounts; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER set_updated_at_merchant_billing_accounts BEFORE UPDATE ON public.merchant_billing_accounts FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: merchant_contacts set_updated_at_merchant_contacts; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER set_updated_at_merchant_contacts BEFORE UPDATE ON public.merchant_contacts FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: merchant_domains set_updated_at_merchant_domains; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER set_updated_at_merchant_domains BEFORE UPDATE ON public.merchant_domains FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: merchant_fee_calculations set_updated_at_merchant_fee_calculations; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER set_updated_at_merchant_fee_calculations BEFORE UPDATE ON public.merchant_fee_calculations FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: merchant_future_offering_engagement_options set_updated_at_merchant_future_offering_engagement_options; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER set_updated_at_merchant_future_offering_engagement_options BEFORE UPDATE ON public.merchant_future_offering_engagement_options FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: merchant_future_offerings set_updated_at_merchant_future_offerings; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER set_updated_at_merchant_future_offerings BEFORE UPDATE ON public.merchant_future_offerings FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: merchant_future_offerings_assets set_updated_at_merchant_future_offerings_assets; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER set_updated_at_merchant_future_offerings_assets BEFORE UPDATE ON public.merchant_future_offerings_assets FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: merchant_invoices set_updated_at_merchant_invoices; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER set_updated_at_merchant_invoices BEFORE UPDATE ON public.merchant_invoices FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: merchant_payment_methods set_updated_at_merchant_payment_methods; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER set_updated_at_merchant_payment_methods BEFORE UPDATE ON public.merchant_payment_methods FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: merchant_payments set_updated_at_merchant_payments; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER set_updated_at_merchant_payments BEFORE UPDATE ON public.merchant_payments FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: merchant_platform_credit_accounts set_updated_at_merchant_platform_credit_accounts; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER set_updated_at_merchant_platform_credit_accounts BEFORE UPDATE ON public.merchant_platform_credit_accounts FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: merchant_program_fee_schedules set_updated_at_merchant_program_fee_schedules; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER set_updated_at_merchant_program_fee_schedules BEFORE UPDATE ON public.merchant_program_fee_schedules FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: merchant_registrations set_updated_at_merchant_registrations; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER set_updated_at_merchant_registrations BEFORE UPDATE ON public.merchant_registrations FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: merchant_trust_profiles set_updated_at_merchant_trust_profiles; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER set_updated_at_merchant_trust_profiles BEFORE UPDATE ON public.merchant_trust_profiles FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: merchant_verifications set_updated_at_merchant_verifications; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER set_updated_at_merchant_verifications BEFORE UPDATE ON public.merchant_verifications FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: merchants set_updated_at_merchants; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER set_updated_at_merchants BEFORE UPDATE ON public.merchants FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: notification_channels set_updated_at_notification_channels; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER set_updated_at_notification_channels BEFORE UPDATE ON public.notification_channels FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: notification_types set_updated_at_notification_types; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER set_updated_at_notification_types BEFORE UPDATE ON public.notification_types FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: permissions set_updated_at_permissions; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER set_updated_at_permissions BEFORE UPDATE ON public.permissions FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: platform_settings set_updated_at_platform_settings; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER set_updated_at_platform_settings BEFORE UPDATE ON public.platform_settings FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: roles set_updated_at_roles; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER set_updated_at_roles BEFORE UPDATE ON public.roles FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: social_platforms set_updated_at_social_platforms; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER set_updated_at_social_platforms BEFORE UPDATE ON public.social_platforms FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: user_external_identities set_updated_at_user_external_identities; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER set_updated_at_user_external_identities BEFORE UPDATE ON public.user_external_identities FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: user_future_offering_engagements set_updated_at_user_future_offering_engagements; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER set_updated_at_user_future_offering_engagements BEFORE UPDATE ON public.user_future_offering_engagements FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: user_notification_preferences set_updated_at_user_notification_preferences; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER set_updated_at_user_notification_preferences BEFORE UPDATE ON public.user_notification_preferences FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: user_notifications set_updated_at_user_notifications; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER set_updated_at_user_notifications BEFORE UPDATE ON public.user_notifications FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: user_profile_social_links set_updated_at_user_profile_social_links; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER set_updated_at_user_profile_social_links BEFORE UPDATE ON public.user_profile_social_links FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: user_profiles set_updated_at_user_profiles; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER set_updated_at_user_profiles BEFORE UPDATE ON public.user_profiles FOR EACH ROW EXECUTE FUNCTION public.set_profile_updated_at();


--
-- Name: user_role_assignments set_updated_at_user_role_assignments; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER set_updated_at_user_role_assignments BEFORE UPDATE ON public.user_role_assignments FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: users set_updated_at_users; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER set_updated_at_users BEFORE UPDATE ON public.users FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: merchant_future_offering_billing_periods trg_merchant_future_offering_billing_periods_enforce_immutabili; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_merchant_future_offering_billing_periods_enforce_immutabili BEFORE DELETE OR UPDATE ON public.merchant_future_offering_billing_periods FOR EACH ROW EXECUTE FUNCTION public.merchant_future_offering_billing_periods_enforce_immutability();


--
-- Name: merchant_future_offering_billing_periods trg_merchant_future_offering_billing_periods_validate_insert; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_merchant_future_offering_billing_periods_validate_insert BEFORE INSERT ON public.merchant_future_offering_billing_periods FOR EACH ROW EXECUTE FUNCTION public.merchant_future_offering_billing_periods_validate_insert();


--
-- Name: merchant_future_offering_service_periods trg_merchant_future_offering_service_periods_enforce_lifecycle; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_merchant_future_offering_service_periods_enforce_lifecycle BEFORE DELETE OR UPDATE ON public.merchant_future_offering_service_periods FOR EACH ROW EXECUTE FUNCTION public.merchant_future_offering_service_periods_enforce_lifecycle();


--
-- Name: merchant_future_offering_service_periods trg_merchant_future_offering_service_periods_validate_insert; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_merchant_future_offering_service_periods_validate_insert BEFORE INSERT ON public.merchant_future_offering_service_periods FOR EACH ROW EXECUTE FUNCTION public.merchant_future_offering_service_periods_validate_insert();


--
-- Name: merchant_future_offering_service_terms trg_merchant_future_offering_service_terms_enforce_lifecycle; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_merchant_future_offering_service_terms_enforce_lifecycle BEFORE INSERT OR UPDATE ON public.merchant_future_offering_service_terms FOR EACH ROW EXECUTE FUNCTION public.merchant_future_offering_service_terms_enforce_lifecycle();


--
-- Name: root_super_admin validate_root_super_admin_insert; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER validate_root_super_admin_insert BEFORE INSERT ON public.root_super_admin FOR EACH ROW EXECUTE FUNCTION public.validate_root_super_admin_insert();


--
-- Name: activation_tokens activation_tokens_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.activation_tokens
    ADD CONSTRAINT activation_tokens_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: administrative_appointments administrative_appointments_appointed_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.administrative_appointments
    ADD CONSTRAINT administrative_appointments_appointed_by_fkey FOREIGN KEY (appointed_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: administrative_appointments administrative_appointments_status_changed_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.administrative_appointments
    ADD CONSTRAINT administrative_appointments_status_changed_by_fkey FOREIGN KEY (status_changed_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: administrative_appointments administrative_appointments_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.administrative_appointments
    ADD CONSTRAINT administrative_appointments_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: audit_logs audit_logs_action_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE public.audit_logs
    ADD CONSTRAINT audit_logs_action_id_fkey FOREIGN KEY (action_id) REFERENCES public.actions(id) ON DELETE RESTRICT;


--
-- Name: audit_logs audit_logs_entity_type_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE public.audit_logs
    ADD CONSTRAINT audit_logs_entity_type_id_fkey FOREIGN KEY (entity_type_id) REFERENCES public.entity_types(id) ON DELETE RESTRICT;


--
-- Name: audit_logs audit_logs_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE public.audit_logs
    ADD CONSTRAINT audit_logs_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: auth_token_blacklist auth_token_blacklist_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.auth_token_blacklist
    ADD CONSTRAINT auth_token_blacklist_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: categories categories_department_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.categories
    ADD CONSTRAINT categories_department_id_fkey FOREIGN KEY (department_id) REFERENCES public.departments(id) ON DELETE CASCADE;


--
-- Name: categories categories_parent_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.categories
    ADD CONSTRAINT categories_parent_id_fkey FOREIGN KEY (parent_id) REFERENCES public.categories(id) ON DELETE CASCADE;


--
-- Name: commerce_route_events commerce_route_events_future_offering_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.commerce_route_events
    ADD CONSTRAINT commerce_route_events_future_offering_id_fkey FOREIGN KEY (future_offering_id) REFERENCES public.merchant_future_offerings(id) ON DELETE CASCADE;


--
-- Name: commerce_route_events commerce_route_events_route_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.commerce_route_events
    ADD CONSTRAINT commerce_route_events_route_id_fkey FOREIGN KEY (route_id) REFERENCES public.commerce_routes(id) ON DELETE CASCADE;


--
-- Name: commerce_route_events commerce_route_events_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.commerce_route_events
    ADD CONSTRAINT commerce_route_events_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: commerce_routes commerce_routes_future_offering_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.commerce_routes
    ADD CONSTRAINT commerce_routes_future_offering_id_fkey FOREIGN KEY (future_offering_id) REFERENCES public.merchant_future_offerings(id) ON DELETE CASCADE;


--
-- Name: commerce_routes commerce_routes_merchant_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.commerce_routes
    ADD CONSTRAINT commerce_routes_merchant_id_fkey FOREIGN KEY (merchant_id) REFERENCES public.merchants(id) ON DELETE CASCADE;


--
-- Name: merchant_billable_event_fee_types fk_merchant_billable_event_fee_types_fee_type; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_billable_event_fee_types
    ADD CONSTRAINT fk_merchant_billable_event_fee_types_fee_type FOREIGN KEY (fee_type_id) REFERENCES public.merchant_fee_types(id) ON DELETE RESTRICT;


--
-- Name: merchant_billable_events fk_merchant_billable_events_billing_period; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_billable_events
    ADD CONSTRAINT fk_merchant_billable_events_billing_period FOREIGN KEY (billing_period_id) REFERENCES public.merchant_future_offering_billing_periods(id) ON DELETE RESTRICT;


--
-- Name: merchant_billable_events fk_merchant_billable_events_engagement_event; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_billable_events
    ADD CONSTRAINT fk_merchant_billable_events_engagement_event FOREIGN KEY (engagement_event_id) REFERENCES public.user_future_offering_engagement_events(id) ON DELETE RESTRICT;


--
-- Name: merchant_billable_events fk_merchant_billable_events_future_offering; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_billable_events
    ADD CONSTRAINT fk_merchant_billable_events_future_offering FOREIGN KEY (future_offering_id) REFERENCES public.merchant_future_offerings(id) ON DELETE RESTRICT;


--
-- Name: merchant_billable_events fk_merchant_billable_events_future_offering_event; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_billable_events
    ADD CONSTRAINT fk_merchant_billable_events_future_offering_event FOREIGN KEY (future_offering_event_id) REFERENCES public.merchant_future_offerings_events(id) ON DELETE RESTRICT;


--
-- Name: merchant_billable_events fk_merchant_billable_events_merchant; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_billable_events
    ADD CONSTRAINT fk_merchant_billable_events_merchant FOREIGN KEY (merchant_id) REFERENCES public.merchants(id) ON DELETE RESTRICT;


--
-- Name: merchant_fee_calculations fk_merchant_fee_calculations_billable_event; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_fee_calculations
    ADD CONSTRAINT fk_merchant_fee_calculations_billable_event FOREIGN KEY (billable_event_id) REFERENCES public.merchant_billable_events(id) ON DELETE RESTRICT;


--
-- Name: merchant_fee_calculations fk_merchant_fee_calculations_fee_schedule; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_fee_calculations
    ADD CONSTRAINT fk_merchant_fee_calculations_fee_schedule FOREIGN KEY (fee_schedule_id) REFERENCES public.merchant_program_fee_schedules(id) ON DELETE RESTRICT;


--
-- Name: merchant_fee_calculations fk_merchant_fee_calculations_fee_type; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_fee_calculations
    ADD CONSTRAINT fk_merchant_fee_calculations_fee_type FOREIGN KEY (fee_type_id) REFERENCES public.merchant_fee_types(id) ON DELETE RESTRICT;


--
-- Name: merchant_fee_calculations fk_merchant_fee_calculations_merchant; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_fee_calculations
    ADD CONSTRAINT fk_merchant_fee_calculations_merchant FOREIGN KEY (merchant_id) REFERENCES public.merchants(id) ON DELETE CASCADE;


--
-- Name: merchant_future_offering_billing_periods fk_merchant_future_offering_billing_periods_service_term; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_future_offering_billing_periods
    ADD CONSTRAINT fk_merchant_future_offering_billing_periods_service_term FOREIGN KEY (service_term_id, future_offering_id) REFERENCES public.merchant_future_offering_service_terms(id, future_offering_id) ON DELETE RESTRICT;


--
-- Name: merchant_future_offering_engagement_options fk_merchant_future_offering_engagement_options_group; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_future_offering_engagement_options
    ADD CONSTRAINT fk_merchant_future_offering_engagement_options_group FOREIGN KEY (engagement_action_group_id, future_offering_id) REFERENCES public.merchant_future_offering_engagement_action_groups(id, future_offering_id) ON DELETE RESTRICT;


--
-- Name: merchant_future_offering_service_periods fk_merchant_future_offering_service_periods_service_term; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_future_offering_service_periods
    ADD CONSTRAINT fk_merchant_future_offering_service_periods_service_term FOREIGN KEY (service_term_id, future_offering_id) REFERENCES public.merchant_future_offering_service_terms(id, future_offering_id) ON DELETE RESTRICT;


--
-- Name: merchant_future_offering_service_terms fk_merchant_future_offering_service_terms_supersedes; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_future_offering_service_terms
    ADD CONSTRAINT fk_merchant_future_offering_service_terms_supersedes FOREIGN KEY (supersedes_service_term_id, future_offering_id) REFERENCES public.merchant_future_offering_service_terms(id, future_offering_id) ON DELETE RESTRICT;


--
-- Name: merchant_invoice_items fk_merchant_invoice_items_fee_calculation; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_invoice_items
    ADD CONSTRAINT fk_merchant_invoice_items_fee_calculation FOREIGN KEY (fee_calculation_id) REFERENCES public.merchant_fee_calculations(id) ON DELETE RESTRICT;


--
-- Name: merchant_invoice_items fk_merchant_invoice_items_invoice; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_invoice_items
    ADD CONSTRAINT fk_merchant_invoice_items_invoice FOREIGN KEY (invoice_id) REFERENCES public.merchant_invoices(id) ON DELETE RESTRICT;


--
-- Name: root_super_admin fk_root_super_admin_succession_event; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.root_super_admin
    ADD CONSTRAINT fk_root_super_admin_succession_event FOREIGN KEY (succession_generation, user_id) REFERENCES public.root_succession_events(succession_generation, successor_user_id) ON DELETE RESTRICT;


--
-- Name: future_offering_beta_capacity future_offering_beta_capacity_future_offering_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.future_offering_beta_capacity
    ADD CONSTRAINT future_offering_beta_capacity_future_offering_id_fkey FOREIGN KEY (future_offering_id) REFERENCES public.merchant_future_offerings(id) ON DELETE RESTRICT;


--
-- Name: future_offering_media future_offering_media_future_offering_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.future_offering_media
    ADD CONSTRAINT future_offering_media_future_offering_id_fkey FOREIGN KEY (future_offering_id) REFERENCES public.merchant_future_offerings(id) ON DELETE RESTRICT;


--
-- Name: future_offering_media future_offering_media_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.future_offering_media
    ADD CONSTRAINT future_offering_media_id_fkey FOREIGN KEY (id) REFERENCES public.media_objects(id) ON DELETE RESTRICT;


--
-- Name: future_offering_media_variants future_offering_media_variants_asset_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.future_offering_media_variants
    ADD CONSTRAINT future_offering_media_variants_asset_id_fkey FOREIGN KEY (asset_id) REFERENCES public.future_offering_media(id) ON DELETE CASCADE;


--
-- Name: future_offering_media_variants future_offering_media_variants_object_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.future_offering_media_variants
    ADD CONSTRAINT future_offering_media_variants_object_id_fkey FOREIGN KEY (object_id) REFERENCES public.media_objects(id) ON DELETE CASCADE;


--
-- Name: future_offering_publication future_offering_publication_future_offering_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.future_offering_publication
    ADD CONSTRAINT future_offering_publication_future_offering_id_fkey FOREIGN KEY (future_offering_id) REFERENCES public.merchant_future_offerings(id) ON DELETE RESTRICT;


--
-- Name: future_offering_revisions future_offering_revisions_future_offering_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.future_offering_revisions
    ADD CONSTRAINT future_offering_revisions_future_offering_id_fkey FOREIGN KEY (future_offering_id) REFERENCES public.merchant_future_offerings(id) ON DELETE RESTRICT;


--
-- Name: future_offering_risk_flags future_offering_risk_flags_future_offering_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.future_offering_risk_flags
    ADD CONSTRAINT future_offering_risk_flags_future_offering_id_fkey FOREIGN KEY (future_offering_id) REFERENCES public.merchant_future_offerings(id) ON DELETE CASCADE;


--
-- Name: future_offering_risk_flags future_offering_risk_flags_resolved_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.future_offering_risk_flags
    ADD CONSTRAINT future_offering_risk_flags_resolved_by_fkey FOREIGN KEY (resolved_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: future_offering_trust_review_decisions future_offering_trust_review_decisions_decided_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.future_offering_trust_review_decisions
    ADD CONSTRAINT future_offering_trust_review_decisions_decided_by_fkey FOREIGN KEY (decided_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: future_offering_trust_review_decisions future_offering_trust_review_decisions_review_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.future_offering_trust_review_decisions
    ADD CONSTRAINT future_offering_trust_review_decisions_review_id_fkey FOREIGN KEY (review_id) REFERENCES public.future_offering_trust_reviews(id) ON DELETE CASCADE;


--
-- Name: future_offering_trust_reviews future_offering_trust_reviews_assigned_to_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.future_offering_trust_reviews
    ADD CONSTRAINT future_offering_trust_reviews_assigned_to_fkey FOREIGN KEY (assigned_to) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: future_offering_trust_reviews future_offering_trust_reviews_future_offering_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.future_offering_trust_reviews
    ADD CONSTRAINT future_offering_trust_reviews_future_offering_id_fkey FOREIGN KEY (future_offering_id) REFERENCES public.merchant_future_offerings(id) ON DELETE CASCADE;


--
-- Name: future_offering_trust_reviews future_offering_trust_reviews_reviewed_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.future_offering_trust_reviews
    ADD CONSTRAINT future_offering_trust_reviews_reviewed_by_fkey FOREIGN KEY (reviewed_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: media_objects media_objects_owner_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.media_objects
    ADD CONSTRAINT media_objects_owner_user_id_fkey FOREIGN KEY (owner_user_id) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: merchant_accounts merchant_accounts_merchant_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_accounts
    ADD CONSTRAINT merchant_accounts_merchant_id_fkey FOREIGN KEY (merchant_id) REFERENCES public.merchants(id) ON DELETE CASCADE;


--
-- Name: merchant_accounts merchant_accounts_principal_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_accounts
    ADD CONSTRAINT merchant_accounts_principal_user_id_fkey FOREIGN KEY (principal_user_id) REFERENCES public.users(id) ON DELETE RESTRICT;


--
-- Name: merchant_billing_accounts merchant_billing_accounts_merchant_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_billing_accounts
    ADD CONSTRAINT merchant_billing_accounts_merchant_id_fkey FOREIGN KEY (merchant_id) REFERENCES public.merchants(id) ON DELETE RESTRICT;


--
-- Name: merchant_billing_ledger_entries merchant_billing_ledger_entries_fee_type_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_billing_ledger_entries
    ADD CONSTRAINT merchant_billing_ledger_entries_fee_type_id_fkey FOREIGN KEY (fee_type_id) REFERENCES public.merchant_fee_types(id) ON DELETE RESTRICT;


--
-- Name: merchant_billing_ledger_entries merchant_billing_ledger_entries_merchant_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_billing_ledger_entries
    ADD CONSTRAINT merchant_billing_ledger_entries_merchant_id_fkey FOREIGN KEY (merchant_id) REFERENCES public.merchants(id) ON DELETE CASCADE;


--
-- Name: merchant_contacts merchant_contacts_merchant_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_contacts
    ADD CONSTRAINT merchant_contacts_merchant_id_fkey FOREIGN KEY (merchant_id) REFERENCES public.merchants(id) ON DELETE CASCADE;


--
-- Name: merchant_domains merchant_domains_merchant_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_domains
    ADD CONSTRAINT merchant_domains_merchant_id_fkey FOREIGN KEY (merchant_id) REFERENCES public.merchants(id) ON DELETE CASCADE;


--
-- Name: merchant_fee_reversals merchant_fee_reversals_merchant_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_fee_reversals
    ADD CONSTRAINT merchant_fee_reversals_merchant_id_fkey FOREIGN KEY (merchant_id) REFERENCES public.merchants(id) ON DELETE CASCADE;


--
-- Name: merchant_fee_reversals merchant_fee_reversals_original_fee_calculation_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_fee_reversals
    ADD CONSTRAINT merchant_fee_reversals_original_fee_calculation_id_fkey FOREIGN KEY (original_fee_calculation_id) REFERENCES public.merchant_fee_calculations(id) ON DELETE RESTRICT;


--
-- Name: merchant_fee_reversals merchant_fee_reversals_reversal_fee_calculation_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_fee_reversals
    ADD CONSTRAINT merchant_fee_reversals_reversal_fee_calculation_id_fkey FOREIGN KEY (reversal_fee_calculation_id) REFERENCES public.merchant_fee_calculations(id) ON DELETE CASCADE;


--
-- Name: merchant_fee_waivers merchant_fee_waivers_fee_type_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_fee_waivers
    ADD CONSTRAINT merchant_fee_waivers_fee_type_id_fkey FOREIGN KEY (fee_type_id) REFERENCES public.merchant_fee_types(id) ON DELETE RESTRICT;


--
-- Name: merchant_fee_waivers merchant_fee_waivers_merchant_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_fee_waivers
    ADD CONSTRAINT merchant_fee_waivers_merchant_id_fkey FOREIGN KEY (merchant_id) REFERENCES public.merchants(id) ON DELETE CASCADE;


--
-- Name: merchant_future_offering_engagement_action_groups merchant_future_offering_engagement_act_future_offering_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_future_offering_engagement_action_groups
    ADD CONSTRAINT merchant_future_offering_engagement_act_future_offering_id_fkey FOREIGN KEY (future_offering_id) REFERENCES public.merchant_future_offerings(id) ON DELETE CASCADE;


--
-- Name: merchant_future_offering_engagement_options merchant_future_offering_engagement_o_engagement_action_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_future_offering_engagement_options
    ADD CONSTRAINT merchant_future_offering_engagement_o_engagement_action_id_fkey FOREIGN KEY (engagement_action_id) REFERENCES public.engagement_actions(id) ON DELETE RESTRICT;


--
-- Name: merchant_future_offering_engagement_options merchant_future_offering_engagement_opt_future_offering_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_future_offering_engagement_options
    ADD CONSTRAINT merchant_future_offering_engagement_opt_future_offering_id_fkey FOREIGN KEY (future_offering_id) REFERENCES public.merchant_future_offerings(id) ON DELETE CASCADE;


--
-- Name: merchant_future_offering_service_terms merchant_future_offering_service_terms_future_offering_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_future_offering_service_terms
    ADD CONSTRAINT merchant_future_offering_service_terms_future_offering_id_fkey FOREIGN KEY (future_offering_id) REFERENCES public.merchant_future_offerings(id) ON DELETE RESTRICT;


--
-- Name: merchant_future_offerings_assets merchant_future_offerings_assets_future_offering_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_future_offerings_assets
    ADD CONSTRAINT merchant_future_offerings_assets_future_offering_id_fkey FOREIGN KEY (future_offering_id) REFERENCES public.merchant_future_offerings(id) ON DELETE CASCADE;


--
-- Name: merchant_future_offerings merchant_future_offerings_category_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_future_offerings
    ADD CONSTRAINT merchant_future_offerings_category_id_fkey FOREIGN KEY (category_id) REFERENCES public.categories(id) ON DELETE RESTRICT;


--
-- Name: merchant_future_offerings_events merchant_future_offerings_events_future_offering_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_future_offerings_events
    ADD CONSTRAINT merchant_future_offerings_events_future_offering_id_fkey FOREIGN KEY (future_offering_id) REFERENCES public.merchant_future_offerings(id) ON DELETE CASCADE;


--
-- Name: merchant_future_offerings_events merchant_future_offerings_events_performed_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_future_offerings_events
    ADD CONSTRAINT merchant_future_offerings_events_performed_by_fkey FOREIGN KEY (performed_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: merchant_future_offerings merchant_future_offerings_merchant_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_future_offerings
    ADD CONSTRAINT merchant_future_offerings_merchant_id_fkey FOREIGN KEY (merchant_id) REFERENCES public.merchants(id) ON DELETE CASCADE;


--
-- Name: merchant_invoices merchant_invoices_future_offering_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_invoices
    ADD CONSTRAINT merchant_invoices_future_offering_id_fkey FOREIGN KEY (future_offering_id) REFERENCES public.merchant_future_offerings(id) ON DELETE RESTRICT;


--
-- Name: merchant_invoices merchant_invoices_merchant_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_invoices
    ADD CONSTRAINT merchant_invoices_merchant_id_fkey FOREIGN KEY (merchant_id) REFERENCES public.merchants(id) ON DELETE RESTRICT;


--
-- Name: merchant_payment_methods merchant_payment_methods_merchant_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_payment_methods
    ADD CONSTRAINT merchant_payment_methods_merchant_id_fkey FOREIGN KEY (merchant_id) REFERENCES public.merchants(id) ON DELETE CASCADE;


--
-- Name: merchant_payments merchant_payments_invoice_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_payments
    ADD CONSTRAINT merchant_payments_invoice_id_fkey FOREIGN KEY (invoice_id) REFERENCES public.merchant_invoices(id) ON DELETE SET NULL;


--
-- Name: merchant_payments merchant_payments_merchant_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_payments
    ADD CONSTRAINT merchant_payments_merchant_id_fkey FOREIGN KEY (merchant_id) REFERENCES public.merchants(id) ON DELETE CASCADE;


--
-- Name: merchant_payments merchant_payments_payment_method_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_payments
    ADD CONSTRAINT merchant_payments_payment_method_id_fkey FOREIGN KEY (payment_method_id) REFERENCES public.merchant_payment_methods(id) ON DELETE SET NULL;


--
-- Name: merchant_platform_credit_accounts merchant_platform_credit_accounts_merchant_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_platform_credit_accounts
    ADD CONSTRAINT merchant_platform_credit_accounts_merchant_id_fkey FOREIGN KEY (merchant_id) REFERENCES public.merchants(id) ON DELETE RESTRICT;


--
-- Name: merchant_platform_credit_applications merchant_platform_credit_applications_credit_account_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_platform_credit_applications
    ADD CONSTRAINT merchant_platform_credit_applications_credit_account_id_fkey FOREIGN KEY (credit_account_id) REFERENCES public.merchant_platform_credit_accounts(id) ON DELETE RESTRICT;


--
-- Name: merchant_platform_credit_applications merchant_platform_credit_applications_fee_calculation_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_platform_credit_applications
    ADD CONSTRAINT merchant_platform_credit_applications_fee_calculation_id_fkey FOREIGN KEY (fee_calculation_id) REFERENCES public.merchant_fee_calculations(id) ON DELETE RESTRICT;


--
-- Name: merchant_platform_credit_eligible_fee_types merchant_platform_credit_eligible_fee_ty_credit_account_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_platform_credit_eligible_fee_types
    ADD CONSTRAINT merchant_platform_credit_eligible_fee_ty_credit_account_id_fkey FOREIGN KEY (credit_account_id) REFERENCES public.merchant_platform_credit_accounts(id) ON DELETE CASCADE;


--
-- Name: merchant_platform_credit_eligible_fee_types merchant_platform_credit_eligible_fee_types_fee_type_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_platform_credit_eligible_fee_types
    ADD CONSTRAINT merchant_platform_credit_eligible_fee_types_fee_type_id_fkey FOREIGN KEY (fee_type_id) REFERENCES public.merchant_fee_types(id) ON DELETE RESTRICT;


--
-- Name: merchant_program_fee_schedules merchant_program_fee_schedules_fee_type_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_program_fee_schedules
    ADD CONSTRAINT merchant_program_fee_schedules_fee_type_id_fkey FOREIGN KEY (fee_type_id) REFERENCES public.merchant_fee_types(id) ON DELETE RESTRICT;


--
-- Name: merchant_registrations merchant_registrations_merchant_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_registrations
    ADD CONSTRAINT merchant_registrations_merchant_id_fkey FOREIGN KEY (merchant_id) REFERENCES public.merchants(id) ON DELETE RESTRICT;


--
-- Name: merchant_registrations merchant_registrations_principal_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_registrations
    ADD CONSTRAINT merchant_registrations_principal_user_id_fkey FOREIGN KEY (principal_user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: merchant_trust_events merchant_trust_events_merchant_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_trust_events
    ADD CONSTRAINT merchant_trust_events_merchant_id_fkey FOREIGN KEY (merchant_id) REFERENCES public.merchants(id) ON DELETE CASCADE;


--
-- Name: merchant_trust_events merchant_trust_events_performed_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_trust_events
    ADD CONSTRAINT merchant_trust_events_performed_by_fkey FOREIGN KEY (performed_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: merchant_trust_notes merchant_trust_notes_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_trust_notes
    ADD CONSTRAINT merchant_trust_notes_created_by_fkey FOREIGN KEY (created_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: merchant_trust_notes merchant_trust_notes_merchant_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_trust_notes
    ADD CONSTRAINT merchant_trust_notes_merchant_id_fkey FOREIGN KEY (merchant_id) REFERENCES public.merchants(id) ON DELETE CASCADE;


--
-- Name: merchant_trust_profiles merchant_trust_profiles_merchant_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_trust_profiles
    ADD CONSTRAINT merchant_trust_profiles_merchant_id_fkey FOREIGN KEY (merchant_id) REFERENCES public.merchants(id) ON DELETE CASCADE;


--
-- Name: merchant_trust_profiles merchant_trust_profiles_reviewed_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_trust_profiles
    ADD CONSTRAINT merchant_trust_profiles_reviewed_by_fkey FOREIGN KEY (reviewed_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: merchant_verifications merchant_verifications_merchant_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchant_verifications
    ADD CONSTRAINT merchant_verifications_merchant_id_fkey FOREIGN KEY (merchant_id) REFERENCES public.merchants(id) ON DELETE CASCADE;


--
-- Name: password_resets password_resets_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.password_resets
    ADD CONSTRAINT password_resets_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: platform_bootstrap_claims platform_bootstrap_claims_completed_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.platform_bootstrap_claims
    ADD CONSTRAINT platform_bootstrap_claims_completed_user_id_fkey FOREIGN KEY (completed_user_id) REFERENCES public.users(id) ON DELETE RESTRICT;


--
-- Name: platform_installation platform_installation_bootstrap_claim_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.platform_installation
    ADD CONSTRAINT platform_installation_bootstrap_claim_id_fkey FOREIGN KEY (bootstrap_claim_id) REFERENCES public.platform_bootstrap_claims(id) ON DELETE RESTRICT;


--
-- Name: platform_installation platform_installation_bootstrap_succession_generation_orig_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.platform_installation
    ADD CONSTRAINT platform_installation_bootstrap_succession_generation_orig_fkey FOREIGN KEY (bootstrap_succession_generation, original_bootstrap_user_id) REFERENCES public.root_succession_events(succession_generation, successor_user_id) ON DELETE RESTRICT;


--
-- Name: platform_installation platform_installation_original_bootstrap_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.platform_installation
    ADD CONSTRAINT platform_installation_original_bootstrap_user_id_fkey FOREIGN KEY (original_bootstrap_user_id) REFERENCES public.users(id) ON DELETE RESTRICT;


--
-- Name: platform_setting_history platform_setting_history_changed_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.platform_setting_history
    ADD CONSTRAINT platform_setting_history_changed_by_fkey FOREIGN KEY (changed_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: platform_setting_history platform_setting_history_platform_setting_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.platform_setting_history
    ADD CONSTRAINT platform_setting_history_platform_setting_id_fkey FOREIGN KEY (platform_setting_id) REFERENCES public.platform_settings(id) ON DELETE RESTRICT;


--
-- Name: platform_settings platform_settings_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.platform_settings
    ADD CONSTRAINT platform_settings_created_by_fkey FOREIGN KEY (created_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: platform_settings platform_settings_updated_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.platform_settings
    ADD CONSTRAINT platform_settings_updated_by_fkey FOREIGN KEY (updated_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: refresh_tokens refresh_tokens_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.refresh_tokens
    ADD CONSTRAINT refresh_tokens_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: role_permissions role_permissions_permission_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.role_permissions
    ADD CONSTRAINT role_permissions_permission_id_fkey FOREIGN KEY (permission_id) REFERENCES public.permissions(id) ON DELETE CASCADE;


--
-- Name: role_permissions role_permissions_role_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.role_permissions
    ADD CONSTRAINT role_permissions_role_id_fkey FOREIGN KEY (role_id) REFERENCES public.roles(id) ON DELETE CASCADE;


--
-- Name: root_co_holder root_co_holder_appointed_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.root_co_holder
    ADD CONSTRAINT root_co_holder_appointed_by_fkey FOREIGN KEY (appointed_by) REFERENCES public.users(id) ON DELETE RESTRICT;


--
-- Name: root_co_holder root_co_holder_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.root_co_holder
    ADD CONSTRAINT root_co_holder_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE RESTRICT;


--
-- Name: root_consultant_grants root_consultant_grants_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.root_consultant_grants
    ADD CONSTRAINT root_consultant_grants_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.root_honorary_standing(user_id) ON DELETE RESTRICT;


--
-- Name: root_continuity_events root_continuity_events_actor_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.root_continuity_events
    ADD CONSTRAINT root_continuity_events_actor_id_fkey FOREIGN KEY (actor_id) REFERENCES public.users(id) ON DELETE RESTRICT;


--
-- Name: root_continuity_events root_continuity_events_target_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.root_continuity_events
    ADD CONSTRAINT root_continuity_events_target_id_fkey FOREIGN KEY (target_id) REFERENCES public.users(id) ON DELETE RESTRICT;


--
-- Name: root_honorary_standing root_honorary_standing_succession_generation_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.root_honorary_standing
    ADD CONSTRAINT root_honorary_standing_succession_generation_fkey FOREIGN KEY (succession_generation) REFERENCES public.root_succession_events(succession_generation) ON DELETE RESTRICT;


--
-- Name: root_honorary_standing root_honorary_standing_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.root_honorary_standing
    ADD CONSTRAINT root_honorary_standing_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE RESTRICT;


--
-- Name: root_succession_events root_succession_events_predecessor_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.root_succession_events
    ADD CONSTRAINT root_succession_events_predecessor_user_id_fkey FOREIGN KEY (predecessor_user_id) REFERENCES public.users(id) ON DELETE RESTRICT;


--
-- Name: root_succession_events root_succession_events_successor_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.root_succession_events
    ADD CONSTRAINT root_succession_events_successor_user_id_fkey FOREIGN KEY (successor_user_id) REFERENCES public.users(id) ON DELETE RESTRICT;


--
-- Name: root_succession_proposals root_succession_proposals_incumbent_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.root_succession_proposals
    ADD CONSTRAINT root_succession_proposals_incumbent_id_fkey FOREIGN KEY (incumbent_id) REFERENCES public.users(id) ON DELETE RESTRICT;


--
-- Name: root_succession_proposals root_succession_proposals_successor_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.root_succession_proposals
    ADD CONSTRAINT root_succession_proposals_successor_id_fkey FOREIGN KEY (successor_id) REFERENCES public.users(id) ON DELETE RESTRICT;


--
-- Name: root_successor_designations root_successor_designations_designated_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.root_successor_designations
    ADD CONSTRAINT root_successor_designations_designated_by_fkey FOREIGN KEY (designated_by) REFERENCES public.users(id) ON DELETE RESTRICT;


--
-- Name: root_successor_designations root_successor_designations_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.root_successor_designations
    ADD CONSTRAINT root_successor_designations_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE RESTRICT;


--
-- Name: root_super_admin root_super_admin_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.root_super_admin
    ADD CONSTRAINT root_super_admin_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE RESTRICT;


--
-- Name: root_transfer_evidence root_transfer_evidence_ceremony_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.root_transfer_evidence
    ADD CONSTRAINT root_transfer_evidence_ceremony_id_fkey FOREIGN KEY (ceremony_id) REFERENCES public.root_continuity_events(id) DEFERRABLE INITIALLY DEFERRED;


--
-- Name: root_transfer_evidence root_transfer_evidence_ledger_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.root_transfer_evidence
    ADD CONSTRAINT root_transfer_evidence_ledger_id_fkey FOREIGN KEY (ledger_id) REFERENCES public.root_succession_events(id) ON DELETE RESTRICT;


--
-- Name: root_transfer_evidence root_transfer_evidence_proposal_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.root_transfer_evidence
    ADD CONSTRAINT root_transfer_evidence_proposal_id_fkey FOREIGN KEY (proposal_id) REFERENCES public.root_succession_proposals(id) ON DELETE RESTRICT;


--
-- Name: signal_watch_commands signal_watch_commands_future_offering_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.signal_watch_commands
    ADD CONSTRAINT signal_watch_commands_future_offering_id_fkey FOREIGN KEY (future_offering_id) REFERENCES public.merchant_future_offerings(id) ON DELETE CASCADE;


--
-- Name: signal_watch_commands signal_watch_commands_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.signal_watch_commands
    ADD CONSTRAINT signal_watch_commands_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: user_external_identities user_external_identities_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_external_identities
    ADD CONSTRAINT user_external_identities_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: user_future_offering_engagement_action_selections user_future_offering_engagement_actio_engagement_option_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_future_offering_engagement_action_selections
    ADD CONSTRAINT user_future_offering_engagement_actio_engagement_option_id_fkey FOREIGN KEY (engagement_option_id) REFERENCES public.merchant_future_offering_engagement_options(id) ON DELETE RESTRICT;


--
-- Name: user_future_offering_engagement_action_selections user_future_offering_engagement_action_selec_engagement_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_future_offering_engagement_action_selections
    ADD CONSTRAINT user_future_offering_engagement_action_selec_engagement_id_fkey FOREIGN KEY (engagement_id) REFERENCES public.user_future_offering_engagements(id) ON DELETE CASCADE;


--
-- Name: user_future_offering_engagement_events user_future_offering_engagement_events_engagement_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_future_offering_engagement_events
    ADD CONSTRAINT user_future_offering_engagement_events_engagement_id_fkey FOREIGN KEY (engagement_id) REFERENCES public.user_future_offering_engagements(id) ON DELETE CASCADE;


--
-- Name: user_future_offering_engagement_submission_items user_future_offering_engagement_submi_engagement_option_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_future_offering_engagement_submission_items
    ADD CONSTRAINT user_future_offering_engagement_submi_engagement_option_id_fkey FOREIGN KEY (engagement_option_id) REFERENCES public.merchant_future_offering_engagement_options(id) ON DELETE RESTRICT;


--
-- Name: user_future_offering_engagement_submission_items user_future_offering_engagement_submission_i_submission_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_future_offering_engagement_submission_items
    ADD CONSTRAINT user_future_offering_engagement_submission_i_submission_id_fkey FOREIGN KEY (submission_id) REFERENCES public.user_future_offering_engagement_submissions(id) ON DELETE CASCADE;


--
-- Name: user_future_offering_engagement_submissions user_future_offering_engagement_submissions_engagement_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_future_offering_engagement_submissions
    ADD CONSTRAINT user_future_offering_engagement_submissions_engagement_id_fkey FOREIGN KEY (engagement_id) REFERENCES public.user_future_offering_engagements(id) ON DELETE CASCADE;


--
-- Name: user_future_offering_engagements user_future_offering_engagements_future_offering_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_future_offering_engagements
    ADD CONSTRAINT user_future_offering_engagements_future_offering_id_fkey FOREIGN KEY (future_offering_id) REFERENCES public.merchant_future_offerings(id) ON DELETE CASCADE;


--
-- Name: user_future_offering_engagements user_future_offering_engagements_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_future_offering_engagements
    ADD CONSTRAINT user_future_offering_engagements_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: user_notification_channels user_notification_channels_channel_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_notification_channels
    ADD CONSTRAINT user_notification_channels_channel_id_fkey FOREIGN KEY (channel_id) REFERENCES public.notification_channels(id) ON DELETE RESTRICT;


--
-- Name: user_notification_channels user_notification_channels_user_notification_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_notification_channels
    ADD CONSTRAINT user_notification_channels_user_notification_id_fkey FOREIGN KEY (user_notification_id) REFERENCES public.user_notifications(id) ON DELETE CASCADE;


--
-- Name: user_notification_preferences user_notification_preferences_channel_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_notification_preferences
    ADD CONSTRAINT user_notification_preferences_channel_id_fkey FOREIGN KEY (channel_id) REFERENCES public.notification_channels(id) ON DELETE RESTRICT;


--
-- Name: user_notification_preferences user_notification_preferences_notification_type_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_notification_preferences
    ADD CONSTRAINT user_notification_preferences_notification_type_id_fkey FOREIGN KEY (notification_type_id) REFERENCES public.notification_types(id) ON DELETE RESTRICT;


--
-- Name: user_notification_preferences user_notification_preferences_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_notification_preferences
    ADD CONSTRAINT user_notification_preferences_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: user_notifications user_notifications_future_offering_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_notifications
    ADD CONSTRAINT user_notifications_future_offering_id_fkey FOREIGN KEY (future_offering_id) REFERENCES public.merchant_future_offerings(id) ON DELETE SET NULL;


--
-- Name: user_notifications user_notifications_notification_type_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_notifications
    ADD CONSTRAINT user_notifications_notification_type_id_fkey FOREIGN KEY (notification_type_id) REFERENCES public.notification_types(id) ON DELETE RESTRICT;


--
-- Name: user_notifications user_notifications_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_notifications
    ADD CONSTRAINT user_notifications_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: user_profile_moderation_logs user_profile_moderation_logs_performed_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_profile_moderation_logs
    ADD CONSTRAINT user_profile_moderation_logs_performed_by_fkey FOREIGN KEY (performed_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: user_profile_moderation_logs user_profile_moderation_logs_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_profile_moderation_logs
    ADD CONSTRAINT user_profile_moderation_logs_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: user_profile_private_identities user_profile_private_identities_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_profile_private_identities
    ADD CONSTRAINT user_profile_private_identities_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.user_profiles(user_id) ON DELETE CASCADE;


--
-- Name: user_profile_social_links user_profile_social_links_platform_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_profile_social_links
    ADD CONSTRAINT user_profile_social_links_platform_id_fkey FOREIGN KEY (platform_id) REFERENCES public.social_platforms(id) ON DELETE RESTRICT;


--
-- Name: user_profile_social_links user_profile_social_links_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_profile_social_links
    ADD CONSTRAINT user_profile_social_links_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: user_profiles user_profiles_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_profiles
    ADD CONSTRAINT user_profiles_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: user_role_assignments user_role_assignments_assigned_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_role_assignments
    ADD CONSTRAINT user_role_assignments_assigned_by_fkey FOREIGN KEY (assigned_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: user_role_assignments user_role_assignments_role_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_role_assignments
    ADD CONSTRAINT user_role_assignments_role_id_fkey FOREIGN KEY (role_id) REFERENCES public.roles(id) ON DELETE RESTRICT;


--
-- Name: user_role_assignments user_role_assignments_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_role_assignments
    ADD CONSTRAINT user_role_assignments_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- PostgreSQL database dump complete
--

