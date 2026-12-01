I misstated the catalog in my delivery account. The agreed scope is **13 engagement actions: Watch plus 12 merchant-enabled actions.** I checked the delivered source and found the same discrepancy there. The Increment 1 seed defines **11 merchant-enabled actions**, and the qualification code in both the follow-up and `Input_0024_Annotated.zip` recognizes **Watch plus those 11**. One merchant-enabled action is missing from the reviewed delivery. I haven’t verified its approved name or identifier, so I’ll treat it as a specific gap to resolve against the authoritative catalog before finalizing the engagement specification.

I also presented partial work for manual testing without clearly identifying its limits. That cost you time. **I’ll carry forward your existing findings and use them to define regression checks.** For any checks that require your environment, I’ll provide the fixtures, commands, and expected results, then account for the actual results against the identified revision. I’ll present an increment for acceptance only after its declared scope is complete and its engineering verification has been accounted for.

### Current implementation baseline

| Area | What the evidence establishes |
|---|---|
| **Explicit Watch and myRadar** | The source contains Watch creation, withdrawal, and a Watch-only myRadar list. Your manual test showed the saved offering in myRadar and confirmed that Home and Offering Detail still prompted you to Watch. The delivered button never reads the consumer’s saved state. The missing Merchant Center dropdown entry also remains an open defect. |
| **Other engagement and qualification** | The reviewed source defines 11 merchant-enabled actions. It supplies identity and age checks and standalone qualification rules. Complete consumer workflows for all 12 merchant-enabled actions, offering-specific eligibility, and the privacy safeguards for merchant reporting remain outstanding. |
| **Build Decisions, Signals, and milestones** | The drops contain standalone lifecycle, measurement, and reporting rules. I found no integrated merchant Build Decision workflow, complete six-dimension measurement pipeline, merchant findings, scheduled reporting, or milestone alerts in the reviewed source. |
| **Verification** | The delivery records show archive and source checks, TypeScript syntax checks, and eight passing pure profile tests. Your manual observations establish the behavior you saw. I still have no passing Go API, full Angular, or PostgreSQL integration results tied to the exact revision running in your environment. |

The **archive baseline** is traceable. The predeployment correction owns the canonical `database.go`, and the PostgreSQL test correction supplies the current test replacement. The **running baseline** still needs a revision identifier and reconciliation of the affected files against those deliveries. I’ll use that comparison to identify which engineering checks still need to run and carry forward any existing results that can be tied to that revision.

### Proposed development plan

| Increment | Scope and verification boundary |
|---|---|
| **0. Reconcile the baseline and finalize the shared design** | Identify the running revision and applied corrections. Reconcile all 13 action identities across the catalog, configuration, qualification, consumer interfaces, and reporting. Present the specifications for your review, including the relationship between engagement, myRadar, and Signals and the offering lifecycle rules they share. |
| **1. Finish explicit Watch and navigation** | Restore Merchant Center in the authorized account menu. Verify that selecting or withdrawing Watch updates Home, Offering Detail, and myRadar consistently, including after refresh. Cover account isolation, retries, and withdrawal when the offering is unavailable. |
| **2. Deliver merchant-enabled engagement and functional myRadar** | Build on the verified Watch flow with the shared qualification and selection rules. Exercise **all 12 merchant-enabled actions** through selection, change, and withdrawal. Verify that Waitlist or any other selected action places the offering in myRadar without creating a Watch, and that eligibility and merchant selection limits are enforced. |
| **3. Wire Build Decisions and offering lifecycle** | Verify decision history and the effects of Proceed, Pause, Resume, Close, and Reactivate on discovery and participation. Test a selection racing with Pause, withdrawal during suspension, and fresh validation after reactivation. |
| **4. Deliver qualified measurements and privacy safeguards** | Use the verified engagement and lifecycle history to measure all six dimensions. Test known fixtures for distinct-consumer counts, overlapping actions, withdrawals, period boundaries, qualification corrections, and demographic suppression. |
| **5. Deliver merchant intelligence and scheduled reporting** | Trace findings to their supporting measurements in Merchant Center. Verify daily reporting during validation, weekly reporting after Proceed, suspension and resumption, and preservation of issued reports. |
| **6. Deliver offering milestones and alerts** | Track launch plans, date changes, and merchant-confirmed launch in the offering history. Verify that revised dates replace pending alerts and that reports retain the relevant milestone context. |

**Pricing expansion, Offering Q&A, and visual coherence remain on the roadmap.** Pricing has its own specification for compatible selections, merchant eligibility, and Custom pricing moderation. Offering Q&A has its own specification for public questions and answers, moderation, and the QR-token boundary. I’ll establish shared interaction and layout requirements while specifying the workflows, then bring the coordinated desktop and mobile designs for review before the final visual pass.

The table defines the proposed dependency order and verification boundaries. Where a row needs several deliveries, I’ll define each delivery’s scope and tests in its specification. That decomposition is my responsibility.

Every handoff will state **the exact revision, agreed scope, completed work, outstanding work, known limitations, verification commands and actual results, and readiness for acceptance** directly in chat. I’ll also discuss design decisions and anything requiring your attention here. I’ll give simple corrections directly in chat when that’s sufficient and use archives when they make coordinated source delivery easier.

This is the plan for your review and agreement. The exact running baseline remains open, and the next implementation increment is pending that reconciliation and your agreement on the specifications.

### Visual long-description capability

I omitted the visual long-description capability from the delivery account. It is **agreed and outstanding**. The editor screenshot shows an image-and-text preview, but the interface explicitly says those sections cannot yet be saved. The agreed workflow is incomplete.

I propose adding a dedicated **Visual long descriptions** increment after engagement and myRadar, alongside the offering-detail work. It can be delivered and verified independently of Build Decisions and Signals reporting.

- **Wizard:** Merchants upload an image, enter a heading and supporting text, preview the section, save it, and add another if desired.
- **Offering detail:** Saved sections appear in order under **About this offering**. Engineering controls layout, image orientation and placement, typography, spacing, and responsive behavior. Description sections may use wide imagery. Listing cards, the main offering image card, and thumbnails follow the portrait requirement.
- **Verification:** Create and save multiple sections, reopen the draft, and publish it. Verify that the images, text, and order persist, that the public presentation matches the preview on desktop and mobile, and that existing long descriptions remain readable.

I’ll present the wizard and desktop and mobile layouts for your review before implementation. Once the workflow is verified, you’ll review the rendered result and request any visual adjustments.