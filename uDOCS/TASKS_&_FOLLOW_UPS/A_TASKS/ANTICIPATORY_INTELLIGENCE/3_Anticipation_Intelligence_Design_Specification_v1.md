# Anticipation Intelligence Design Specification

**Version:** 1.0 — Proposed for review  
**Date:** 2 November 2026  
**Authority:** Consolidated Response to CE — Signals and Anticipation Intelligence, supplied as Pasted text(20261102-080541).txt. Earlier answers apply where not superseded.  
**Deliverable:** Product and engineering design. This document does not claim implementation or authorise deferred commercial capabilities.

## 1. Purpose and boundaries

Signals transforms authentic consumer engagement with a Future Offering (FO) into understandable findings about consumer anticipation. It supports the merchant's initial **Should we build it?** decision and continues through Launch after Proceed.

The platform does not confirm, guarantee or predict purchases. No purchase forecast, anticipated sales quantity, probability of purchase, revenue estimate, universal anticipation score, commitment ranking or separate uncertainty framework forms part of this design.

The merchant makes business decisions. The platform observes participation in its own services; it does not observe or control the merchant's independent development activities.

The twelve-action catalog is accepted as implemented, as the owner states. Implementation work must connect to its authoritative identifiers and configuration rather than recreate it. Coming up remains the public FO area; Signals is the merchant intelligence capability; myRadar retains consumer engagement selections.

## 2. The measurement contract

### 2.1 Units and population

- **Consumer:** one internal authenticated account satisfying the applicable qualification rules. Account uniqueness does not, by itself, prove one physical person; integrity controls address artificial participation.
- **Action selection:** a consumer's explicit interest in one enabled action on one FO. An API retry or repeat click on an already active selection is not another selection or another consumer.
- **Interest episode:** an interval from an accepted action selection until withdrawal, replacement, invalidation or the end of its applicable participation period.
- **Validation period:** the initial period, or a new period opened after reactivation from Closure. Proceed changes its reporting phase; a temporary pause does not create a new validation period.
- **Activity segment:** an uninterrupted interval during which the FO is publicly active. Pause ends a segment; Resume opens another within the same validation period.
- **Current audience:** distinct consumers with at least one active, qualified, explicit action in the current validation period. Current counts are not lifetime participation totals.
- **Historical audience:** distinct consumers with qualified participation in a stated historical period, including consumers who subsequently withdrew. It is always labelled with its period.

The engine maintains action-level history and consumer-level membership separately. A consumer with Watch, Waitlist and Beta contributes three active action memberships and one consumer to current Breadth. Removing Watch alone does not remove that consumer from Breadth while another qualified action remains active.

If the existing system establishes an automatic/background Watch when another action is selected, that system relationship must be distinguished from an explicit Watch. It must not manufacture an extra consumer action or a Watch-selection event.

### 2.2 Time and comparability

Store effective event times and processing times in UTC. Measurements and charts identify their observation cutoff, period and timezone. Use half-open intervals `[start, end)` so events at a boundary belong to exactly one reporting period.

Standard selectable analytical windows are 24 hours, 7 days, 30 days and the current validation period. These are viewing windows, not merchant-configurable report cadences or imposed validation lengths.

Compare like with like: the same duration, qualification definition, population definition and available collection coverage. For a partial current day, compare with the corresponding elapsed portion of the previous active day when available. Do not compare a partial day with an entire day and call the difference growth.

Pause intervals appear as gaps, not zero-interest days. Rates use clearly identified active observation time. If two windows do not have comparable active coverage, report their measurements independently and omit a directional comparison.

## 3. Qualification and collection

### 3.1 Consumer and offering gates

The server checks every attempted selection against:

1. Verified email and mandatory identity completion: Full Legal Name, User Handle and Date of Birth.
2. Platform age eligibility and applicable offering-specific eligibility.
3. For actions beyond Watch: preferred contact method, with a phone number required only for Phone. Email uses the existing verified account email.
4. An active FO and an enabled catalog action; Watch is platform-owned and cannot be disabled by the merchant.
5. Merchant single/multiple-selection constraints and the compatibility rules in force at that time.
6. Authenticity and integrity checks, correct consumer/FO attribution and valid request authorisation.

Guests can view public offerings but cannot generate qualified engagement Signals. Contact preferences do not disclose contact details to merchants or authorise unrelated marketing.

An unknown discovery source does not disqualify otherwise authentic engagement. Attribution to the correct consumer and FO is mandatory; knowledge of the discovery channel is not.

### 3.2 Events and their consequences

| Event | Required effect |
| --- | --- |
| Explicit action selected | Open an episode if eligible and not already active; update that action and consumer membership. |
| Duplicate selection/retried request | Return the existing result; create no additional effective engagement event or count. |
| Action withdrawn | End that episode; decrement the action count. Decrement consumer Breadth only when no qualified active selection remains. |
| Selections replaced | Apply removals and additions atomically under merchant constraints; retain their common operation identifier and individual transitions. |
| Withdrawn action selected again | Open a new episode. Classify as a return, not another first-time consumer in that validation period. |
| Prior-period consumer explicitly renews after reactivation | Create current-period participation and an aggregate returning-consumer classification. Do not automatically restore historical selections. |
| Qualification invalidated/restored | Record the reason and effective scope; correct affected projections through replayable events, preserving original evidence and decision history. |
| Merchant disables an action or changes selection limits | Preserve existing records. Do not invent consumer withdrawals or silently choose which interests to remove. Apply the configuration to new selections; flag any proposed automatic migration for owner review. |
| FO Pause/Resume/Close/Reactivate/Proceed | Apply the lifecycle behaviour in Section 7, with state-version checks. |
| Exposure/touch recorded | Add contextual evidence only. Do not increase anticipation counts. |

Normal requests are qualified during acceptance. Suspected artificial activity may be held out of qualified projections until resolved; raw submissions and qualification decisions remain separate. Repeated interest without a state change does not increase any public count. Fraud detection rules must not use discovery channel or sponsorship payment as evidence of stronger or weaker anticipation.

## 4. Precise definitions of the six dimensions

Let `A(c,a,t)` mean that consumer `c` has an active, qualified, explicit selection of action `a` in the current validation period at cutoff `t`.

### 4.1 Breadth — how widespread interest is

**Current Breadth** = number of distinct consumers for whom at least one `A(c,a,t)` is true.

Also retain:

- First-time qualified consumers within the period.
- Returning consumers who resume participation after previously having no active selections.
- Consumers leaving the active audience when their last active selection ends.
- Distinct historical participants within the labelled period.
- Reactivation-period participants split into first-ever FO participants and returning prior-period participants.

For an interval, reconcile closing Breadth against opening Breadth plus entries/returns minus departures and signed qualification corrections. Separate first-time entries from returns. Do not sum per-action counts to calculate Breadth.

### 4.2 Depth — the composition of expressed interest

For each of the twelve actions, calculate active qualified consumers and the share of current Breadth selecting it. With overlapping selections, action shares need not sum to 100%.

Also calculate distinct consumers selecting one versus multiple actions and frequently co-selected action combinations where privacy permits. Multiplicity describes variety; it is not a stronger-commitment score.

| Action | Interpretation retained by the engine |
| --- | --- |
| Watch | Following the offering and its developments |
| Waitlist | Joining the queue for an acquisition/access opportunity |
| Early Access Request | Seeking access before general availability |
| Beta | Interest in testing or evaluation |
| Reservation Interest | Interest in securing future availability or allocation under applicable terms |
| Preorder Intent | Interest in ordering before general availability |
| Application Intent | Interest in applying for the opportunity |
| Booking Intent | Interest in booking a service, appointment or experience |
| Enrollment Interest | Interest in joining a structured program or course |
| Purchase Interest | Interest in purchasing when available |
| Sign-up Interest | Interest in registering for the merchant's offering |
| Subscription Interest | Interest in subscribing when available |

No action is assigned a universal numerical weight or purchase probability.

### 4.3 Momentum — change over time

Calculate new qualified consumer entries, returns, audience departures, new action episodes, withdrawals and net audience change for each time bucket. Show per-action trends alongside the unique-audience trend.

Where comparable prior measurements exist:

- Absolute change = current-period value minus previous-period value.
- Percentage change = absolute change divided by the previous-period value, multiplied by 100.
- If the previous value is zero, state the counts or “first recorded participation”; do not report infinite growth.
- A change in action share is measured in percentage points, not percentage growth.

“Growing audience” means current qualified Breadth increased under comparable definitions. More new action events alone cannot establish a growing audience. A qualification correction is shown separately from consumer-driven change.

### 4.4 Progression — how interests change

Track the order and elapsed active time between a consumer's accepted selections. Distinguish adding an action, replacing an action, withdrawing an action and returning to an action.

For an action-to-action observation, count distinct consumers, not repeated transitions by the same consumer. Preserve timing and whether the original action remained active. Call the result a change in expressed interest, not an upgrade, funnel conversion or stronger commitment.

For a selected origin cohort, a transition proportion uses that cohort as the denominator and a stated follow-up window. Only compare cohorts with the same completed follow-up duration. Consumers lacking that duration remain outside that particular comparison; their participation is not discarded from overall Signals.

### 4.5 Persistence — how interests are sustained

Calculate the active duration of action episodes, active duration of consumer participation, withdrawals and returns. For cohort reporting, show the proportion whose explicit interest remains active after stated observation durations, such as 1, 7 or 30 active days.

Only cohort members who have reached the relevant duration enter that denominator. Exclude pause time from active-duration calculations and explain that convention in the supporting definition.

A retained selection is evidence that it has not been withdrawn; it is not proof of recent attention. No login, page revisit or new action is required to prevent an interest from being labelled withdrawn. Never infer falling anticipation from inactivity alone.

### 4.6 Context — audience and circumstances

Use available, privacy-protected demographic aggregates, merchant-supplied offering facts/objectives and reliably captured exposure/source evidence.

For demographic breakdowns, percentages use participants who supplied usable information for that field, with response coverage available beside the chart or in its explanation. Unknown demographic values are not inferred. Preserve event-period cohort characteristics so later profile changes do not silently rewrite historical reports.

Distinguish unique qualified participants by source from non-exclusive multi-touch exposure. Use an exclusive source category, including Unknown, when presenting a source composition that must sum to the total audience. Multi-touch charts must explicitly permit overlap.

Compute engagement relative to exposure only when numerator and denominator describe the same measurable population and period. For example: distinct eligible identified viewers who engage divided by distinct eligible identified viewers in that observation cohort. Do not divide identified consumers by repeated impressions and describe the result as a consumer participation rate. Anonymous views may be shown as exposure counts separately.

Source attribution records association, not causation. Organic, sponsored and external-share engagement have identical qualification standards and no channel weighting. Sponsorship and consumer-sharing workflows remain deferred.

## 5. From measurements to findings

Use a small, versioned rules library over measured relationships. Initial findings use deterministic calculations and controlled language; an unrestricted language model is not required. The system produces fewer findings when fewer relationships are observable.

Each finding stores its rule/version, FO and validation period, observation windows, supporting metric references, processing cutoff and rendered text. Merchant-facing explanations use aggregates; access to internal consumer-linked evidence remains restricted.

| Finding rule | Conditions and supporting relationship | Example wording |
| --- | --- | --- |
| Expanding audience and changing action mix | Breadth increases; an action's distinct participant count and audience share increase over a comparable window. | “The interested audience grew from 80 to 100. Waitlist participation grew from 20 to 35, increasing its share from 25% to 35%.” |
| Growing audience, smaller share for an action | Breadth increases, but the stated action share decreases. Also show whether its count rose or fell. | “The audience expanded, while Preorder Intent accounted for a smaller share of active interest.” |
| Exposure and participation diverge | Reliable comparable exposure rises faster than participation; the matched-population participation proportion declines. | “Visibility increased, while a smaller proportion of measured eligible viewers expressed interest.” |
| New participation alongside departures | New qualified consumers and departures are both greater than in the comparison window. Show their net effect. | “More new consumers joined, while more existing participants withdrew their remaining interests.” |
| Slower arrivals, sustained selections | New-entry rate decreases while the observed retained-interest cohort remains largely active; state the actual cohort result rather than introduce a universal threshold for “strong retention.” | “New participation slowed. Of the 40 consumers observed for seven active days, 34 still hold an active interest.” |
| Evolving interests | A comparable cohort adds or replaces actions; distinct transition counts and follow-up duration are available. | “Among 60 consumers first observed Watching, 12 also joined the Waitlist within seven active days.” |
| Audience concentration | Privacy-eligible group share of an action differs from its share of the overall profiled audience, using compatible demographic coverage. | “This age group represents 20% of participants with age information and 40% of Waitlist participants with age information.” |
| Renewed participation after reactivation | Current-period participation exists and prior-period linkage is available privately. | “Of 50 consumers participating in this validation period, 18 also participated in the earlier period.” |

Examples are illustrative, not findings about an actual merchant. “Largely,” “strong,” “weak,” “ready to build” and similar evaluative labels must not be generated from arbitrary numerical thresholds.

Rules must not infer a purchase outcome, assign a universal action hierarchy, describe a source as causing an engagement or describe elapsed retention as renewed attention. They must also account for action availability: growth immediately after enabling Waitlist cannot be compared with a prior period in which Waitlist was unavailable as if consumer preferences alone changed.

The expanding-audience example reconciles exactly: Waitlist increased from 20/80 to 35/100. The interpretation concerns composition as well as growth. Merely turning “35 joined” into a longer sentence does not qualify as a relationship-based finding.

## 6. Architecture and processing

| Responsibility | Owns | Must not own |
| --- | --- | --- |
| Collection | Authorised selection commands, event acceptance, exposure/touch evidence | Analytical conclusions or commercial reward decisions |
| Qualification | Eligibility, integrity decisions and corrections | Channel-based weighting or merchant-facing interpretation |
| Measurement | Action/consumer projections, time buckets, cohorts and contextual aggregates | Purchase predictions or presentation prose |
| Intelligence | Versioned relationship rules and evidence-backed findings | Mutation of raw engagement history |
| Presentation | Merchant Center charts, explanations and scheduled report snapshots | Independent recalculation that disagrees with the measurement service |

### 6.1 Initial engineering design

Use the existing application and PostgreSQL foundation. Implement these responsibilities as explicit modules with a transactional event ledger, outbox and background workers. Separate responsibilities do not require separate deployed microservices or an additional broker in the first release.

For a consumer command, lock the FO eligibility/state version before the consumer's FO participation aggregate, validate the action configuration, and commit the accepted transition plus outbox entry atomically. Merchant lifecycle changes acquire the same FO lock first. This serialises a Pause or Closure against an in-flight selection: the command is either accepted before the boundary or rejected after it, never ambiguously inserted into a suspended segment.

Use a consistent lock order: FO, consumer/FO aggregate, action memberships. If an existing supplied transaction convention differs, reconcile it during implementation rather than layering conflicting lock orders over it. Multi-action replacements are one atomic command. Idempotency keys are scoped to authenticated consumer, FO and operation, with payload matching; retries return the original result.

Minimum logical records, mapped to existing schema where possible:

- Engagement events: internal IDs, FO, consumer, action code/ID, previous/new state, effective/recorded times, aggregate sequence, operation ID, validation period, activity segment and configuration version.
- Qualification decisions: event reference, rule version, qualified/excluded state, protected reason code and correction lineage.
- Current action memberships and current consumer membership, maintained independently.
- Measurement buckets and cohort projections, keyed by FO/period/segment, metric, time window and definition version.
- Findings and evidence references.
- Merchant decision/status events and immutable report snapshots.
- Exposure/touch evidence with collection coverage and attribution provenance where operationally available.

A worker consumes committed outbox events at least once. Each projection records processed event IDs or sequence checkpoints transactionally with its update. Duplicate delivery produces no duplicate measurement. A failed job leaves the checkpoint unchanged and can retry; later failures do not erase the accepted consumer action.

Process each FO/consumer aggregate in sequence; do not reconstruct consumer order from timestamps alone. Rebuild projections from qualified evidence after correction. Expose the latest fully processed measurement cutoff rather than mixing an updated numerator with an older denominator. Backlogged processing leaves the previous coherent snapshot available with its last-updated time.

### 6.2 Freshness and scaling

Proposed initial engineering targets under normal load: accepted actions appear in current measurements within 60 seconds; affected findings are reevaluated within five minutes. These are implementation targets to validate under load, not claims of present capability.

Index events by FO, validation period, consumer/aggregate sequence and effective time. Keep merchant reads on projections rather than scanning raw history. Start with indexed tables; introduce time partitioning and worker partitioning when measured volume warrants them. Do not prebuild infrastructure for one million merchants before validating the workload.

Use publication/configuration versions to associate exposure with the offering presentation a consumer encountered. Maintain source evidence fields now without pretending sponsorship/referral workflows already exist. Do not label an untracked visit Organic merely because no referral identifier was recorded.

Commercial QAE/reward eligibility remains separate. Repeated actions, withdrawal/return and reactivation do not themselves authorise another initial commercial QAE. No billing, commission, QR acquisition or reward implementation is included here.

## 7. Decisions, FO status and historical periods

Maintain a merchant decision record separately from operational FO status and reporting phase. Pending denotes no decision yet; it is not a merchant choice. Preserve every decision/transition with actor, effective time, preceding/resulting states and version.

| Event/state | Participation and evidence | Measurement/report behaviour |
| --- | --- | --- |
| Initial active validation / Pending | New qualified selections allowed. | Current measurements and daily reports. |
| Proceed | Preserve the same validation period and active interests; record the decision cutoff. | Current measurements continue; scheduled reports switch to weekly. |
| Pause and Revisit / later Pause | Remove from discovery, reject new selections, preserve media and history. | Stop analytical updating and report production. Retain the last snapshot, clearly dated and paused. |
| Resume after temporary Pause | Same validation period; preserve the preceding Pending/Proceed phase. Open a new active segment. | Resume daily if still validating, weekly if previously Proceed. Distinguish pre-pause retained interests from post-resume entries/renewals. |
| Do Not Proceed / later Close | Close public participation; retain evidence and reports. | Stop active measurement/reporting. |
| Reactivate closed FO | Require continuity of the underlying offering; open a new validation period with fresh current participation. | Daily reporting. Historical interests remain historical until consumers explicitly participate again. |
| Launch | Record the platform's merchant-reported Launch boundary. | End this pre-launch intelligence reporting scope; preserve evidence. No purchase processing follows automatically. |

Continuity is established through an explicit merchant declaration that this is substantially the same offering, recorded with the old/new presentation versions. A declaration must not be described as an automated guarantee of semantic sameness. A fundamentally different offering requires a new FO; old engagement records are not transferred.

Paused or closed history remains available for inspection; this is not continued live measurement. Privacy-required redaction and account/data deletion must follow the platform's retention policy rather than a promise of eternal retention of private identity data. An audit record must not expose deleted private identity data to merchants.

## 8. Daily and weekly reporting

Proposed platform schedule: daily at 00:00 UTC during active validation; weekly on Monday at 00:00 UTC after Proceed. The platform may change its service-wide schedule later; individual merchants do not choose report cadence.

Daily reports cover the preceding day or the available partial period after activation/reactivation. After Proceed, the first weekly report covers the segment from the Proceed cutoff to the next weekly boundary; it is explicitly a partial period. Previously issued daily reports remain intact. Report windows and cutoffs are recorded, and overlapping historical comparisons are never summed as new consumers.

Reports show a current snapshot at cutoff, activity during the reporting period, selected comparisons and a small set of distinct findings. An empty period receives an accurate brief summary, not invented intelligence. There is no minimum validation length and no withholding all reports until a predefined cohort duration is reached.

Use a unique report key incorporating FO, validation period, reporting phase, window and revision. Scheduling/retry cannot duplicate a report. Recheck FO status before publication; a report not yet issued when Pause takes effect is not published during Pause. Preserve issued report versions; later corrections create a visible revision with its cause, rather than silently rewriting history.

Merchant Center is the initial report delivery surface. Email, push and other notification delivery are not assumed authorised or implemented by this specification.

## 9. Merchant experience

The routine page begins with current qualified audience count, its trend and up to three non-redundant findings. Then present action composition and activity over time. Add demographic, progression and source charts only when corresponding data can support them.

| Question | Initial presentation |
| --- | --- |
| How widespread is interest? | Current distinct-consumer count and audience trend. |
| What are consumers interested in doing? | Horizontal per-action bars, with a short overlap explanation. |
| How is participation changing? | New consumers, returns, departures and net change by day/week. |
| Are expressed interests sustained? | Cohort retention and withdrawals, labelled as retained selections. |
| How are interests evolving? | Simple transition bars or a concise transition finding. |
| Who is interested? | Privacy-eligible demographic distributions with response coverage. |
| Where is interest coming from? | Exclusive source composition including Unknown; optional multi-touch view with overlap identified. |

Charts use consistent periods, real zeros only where collection was active, visible pause gaps, honest axes and clear action labels. No default confidence classifications, prediction warnings, statistical narratives or composite anticipation rating are shown.

Each finding offers “View supporting Signals” for its periods, definitions and aggregate evidence. More detail remains available on demand. The ordinary report stays short and readable. The platform does not issue an automated Proceed/Do Not Proceed recommendation.

## 10. Privacy and access

Authorise all merchant reads against the FO's merchant account. Merchant responses contain no consumer IDs, handles, legal names, dates of birth, contact details or event-level consumer trails. Internal identifiers remain internal.

Proposed demographic release policy for owner review: at least 20 distinct qualifying respondents in the applicable breakdown and at least 10 in each displayed cell. Suppress complementary cells and derived percentages where subtraction would expose a protected small cell. Restrict combinations of filters and equivalent exports so successive queries cannot bypass suppression. These proposed numbers are business policy, not a claim that thresholds alone guarantee anonymity.

Overall FO participation totals may remain available without demographic breakdowns. Restricted/private event evidence is accessed only through appropriately authorised operational tools with audit logging, never through the merchant chart's supporting-data link.

## 11. Business-policy decisions requiring confirmation

Engineering can implement the rest of the design within the supplied direction. Three decisions need explicit policy confirmation before their affected workflows are released:

1. **Age eligibility:** the platform-wide age threshold and the supported structured offering-specific restrictions. Date of Birth enables enforcement; it does not specify those thresholds. This is separate from general optional demographic reporting.
2. **Demographic release policy:** confirm or adjust the proposed audience/cell minimums and permitted breakdowns in Section 10.
3. **Consumer withdrawals while paused/closed:** new engagements remain prohibited and analytics remains suspended. Proposed treatment: permit a consumer to withdraw privately through myRadar, record that withdrawal in the participation/consent history without running intelligence, and apply it before any resumed current snapshot. This preserves withdrawal rights without collecting new anticipation. The absolute wording “collection suspended” needs this explicit distinction; it must not be silently overridden.

A detailed attribution lookback, referral reward rules, media charges and QR handoff terms remain decisions for their deferred capabilities. They do not block accurate source-agnostic Signals; use verified present evidence or Unknown meanwhile.

## 12. Implementation sequence and acceptance

1. Inspect the latest owner-selected implementation of the twelve actions, eligibility and FO states. Reuse existing contracts. Do not infer the current implementation from the older page-update archive.
2. Implement authoritative consumer transitions and qualification with idempotent events, lifecycle concurrency and outbox delivery.
3. Implement current Breadth/Depth and time buckets; reconcile membership and counts before interpreting them.
4. Add Momentum, Progression and Persistence projections plus available Context, with explicit period/segment boundaries.
5. Implement the initial relationship rules, evidence links and Merchant Center charts together; a counts-only dashboard is not the completed intelligence capability.
6. Add scheduled report snapshots and lifecycle transitions; validate privacy, replay and operational behaviour.

Acceptance must demonstrate:

- One consumer selecting three compatible actions yields three action memberships and one audience member; retries do not increase either.
- Replacing/withdrawing actions preserves history and changes Breadth only at the appropriate consumer membership boundary.
- An unknown discovery source remains a valid qualified interest, with no paid-source weighting.
- Concurrent selection and Pause/Close obey a single state boundary; new participation cannot appear inside a paused segment.
- Pause stops new analytical processing/report publication; Resume preserves the phase; reactivation starts fresh validation without importing historical demand.
- Qualification corrections and duplicate worker delivery reconcile to correct projections without losing evidence or duplicating reports.
- Findings reproduce their supporting measurements and do not infer purchase outcomes, universal commitment strength or causation from attribution.
- Demographic and filtered evidence cannot reveal private consumer records or suppressed small groups.
- Daily/weekly transitions, partial periods, zero baselines, incomplete cohorts and pause gaps display correctly.
- Reporting and presentation remain understandable, with supporting detail available on demand.

**Completion means a working collection-to-intelligence path with traceable findings and simple presentation, not another set of placeholders.**
