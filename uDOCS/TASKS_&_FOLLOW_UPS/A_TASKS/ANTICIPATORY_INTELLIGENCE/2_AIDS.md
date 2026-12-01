## Review Notes on CE's Anticipation Intelligence Design Specification

### 1. Product Terminology and Functional Hierarchy

Let's clarify the terminology.

**Coming Up** communicates anticipation: something that has not yet arrived, something consumers can express interest in before Build and continue engaging with through Launch.

More importantly, we have already established the following functional hierarchy:

- **Sagrenti:** Platform / Brand
- **Coming Up:** Product — internally referred to by engineering as Future Offerings (FO)
- **Signals:** Anticipation Intelligence capability of Coming Up
- **myRadar:** Consumer Watch and engagement persistence within Signals

The architectural principle is straightforward: **myRadar serves Signals; Signals serves Coming Up; Coming Up is a Sagrenti product.**

Coming Up is **not merely the public FO area**. It is the product itself, with Future Offerings serving as its internal engineering designation.

### 2. Verification of the Twelve Engagement Actions

Engineering should independently verify the owner's statement that the twelve-action engagement catalog has been implemented. After all, this was an engineering claim on which the owner relied.

Currently, all twelve actions are visible in the **Ways to Take Part** section of the FO creation wizard.

However, once an offering becomes active:

- The offering's Details and project assets remain editable, and the interface clearly communicates this.
- Engagement actions can no longer be selected or changed, but the interface provides no explanation of this restriction.

Engineering should verify the intended behavior and address the missing communication.

### 3. Merchant Center — Access to Existing Offerings

When a merchant returns to Merchant Center, there should be a clear, readily accessible path to view and update that merchant's existing Future Offerings.

Currently, that navigation path appears to be missing.

This needs to be investigated and corrected.

## 4. Consumer Qualification — Minimum Age

The specification defines a consumer as:

> One internal authenticated account satisfying the applicable qualification rules.

Our most important platform-wide eligibility requirement must be explicitly stated in our Terms of Service:

**Users must be at least 18 years old or have reached the legal age of majority in their jurisdiction.**

The platform's services may lead consumers and merchants into e-commerce transactions, digital contracting, or other activities involving legally binding agreements.

This age requirement is therefore a fundamental condition of eligibility to use the platform, not merely a demographic consideration or an offering-specific restriction.

It must be clearly reflected in the Terms of Service and consistently enforced through the platform's identity verification, access control, and Signal qualification rules.

### 5. Automatic/Background Watch

The specification states:

> If the existing system establishes an automatic/background Watch when another action is selected, that system relationship must be distinguished from an explicit Watch. It must not manufacture an extra consumer action or a Watch-selection event.

We previously discussed and agreed to discontinue automatic/background Watch.

**Watch must be an explicit consumer choice, just like any other engagement action.** Selecting another action must not automatically create a Watch selection.

Was this agreed change not implemented?

If it was implemented, why does the specification still contemplate automatic/background Watch?

Please verify the implementation and clarify the discrepancy.

## 6. Merchant Changes to Engagement Actions and Selection Limits

In Section 3.2, *Events and Their Consequences*, the specification states:

> Merchant disables an action or changes selection limits:
>
> Preserve existing records. Do not invent consumer withdrawals or silently choose which interests to remove. Apply the configuration to new selections; flag any proposed automatic migration for owner review.

My understanding of the current implementation is that, once a Future Offering becomes active, merchants can no longer disable engagement actions or modify selection limits.

The specification appears to contemplate changes that the existing interface does not permit.

**Please examine the current implementation and confirm whether merchants can modify engagement actions or selection limits after activation.**

If these changes are prohibited, the specification should reflect that restriction rather than introduce behavior that has not been approved.

## 7. User Profile — Required Updates

The User Profile requires two changes.

**A. Mandatory Date of Birth**

Add **Date of Birth (DoB)** as a mandatory identity field.

DoB is required to enforce the platform's age eligibility requirements and must remain private.

**B. Streamlined Demographics**

Remove the following fields from the demographic section:

- Age Group
- Country
- Region / State
- City

These changes should simplify the demographic profile and avoid collecting information unnecessarily.

Please review the existing User Profile implementation and incorporate these corrections into the appropriate engineering work.

## 8. Data Retention Policy

In the final paragraph of Section 7, *Decisions, FO Status and Historical Periods*, the specification states:

> Privacy-required redaction and account/data deletion must follow the platform's retention policy rather than a promise of eternal retention of private identity data.

**Do we currently have an established platform-wide data retention policy?**

If so, please identify the existing policy and explain how it governs consumer identity information, engagement history, Signals, merchant records, and historical intelligence reports.

If no such policy exists, please propose one for owner review and approval.

The proposed policy should address the retention, deletion, anonymization, and preservation of information necessary for privacy protection, historical integrity, and legitimate operational requirements.

Do not assume that a policy exists or introduce retention periods without identifying them as proposals requiring approval.

## 9. Daily and Weekly Reporting Schedule

Section 8, *Daily and Weekly Reporting*, proposes:

> Proposed platform schedule: daily at 00:00 UTC during active validation; weekly on Monday at 00:00 UTC after Proceed. The platform may change its service-wide schedule later; individual merchants do not choose report cadence.

**Agreed, with one correction.**

I understood the reporting week to begin on **Sunday at 00:00 UTC**, rather than Monday.

Please adjust the proposed weekly reporting schedule accordingly.

The established reporting cadence remains unchanged: daily during active validation and weekly after the merchant decides to Proceed.

## 10. Protection of Merchant Innovation Through Controlled Disclosure

### A. Commercial Risk

Coming Up enables merchants to introduce Future Offerings (FOs) before commercial launch, allowing consumers to express interest while the platform collects Signals and generates Anticipation Intelligence.

This creates a significant commercial risk: competitors may discover, imitate, or accelerate competing offerings using information merchants disclose publicly.

The risk is particularly important for innovative products and services whose commercial value depends partly on confidentiality or first-mover advantage.

**The platform must not make unnecessary disclosure of commercially sensitive information a condition of participation.**

### B. Product Policy — Merchant-Controlled Disclosure

Coming Up must operate on the principle of **merchant-controlled disclosure**.

Merchants determine which commercially sensitive details they disclose publicly, subject to the platform's minimum requirements for meaningful consumer engagement.

Merchants must be able to describe an offering through its intended purpose, consumer benefits, and anticipated value without necessarily revealing proprietary designs, technical methods, manufacturing processes, or other confidential information.

This does not require a separate confidential validation product. Public discovery remains central to Coming Up.

### C. Design Requirements

**1. Disclosure Control**

The FO creation workflow must distinguish between information required for public presentation and information merchants may choose to disclose.

Proprietary technical documentation, manufacturing processes, trade secrets, and similarly sensitive materials must not be mandatory for publication.

**2. Meaningful Consumer Information**

Every published FO must provide sufficient information for consumers to understand what is being proposed and make an informed engagement decision.

The platform must not generate apparently meaningful Anticipation Intelligence from descriptions so vague that it is unclear what consumers are responding to.

**3. Disclosure Awareness**

The FO creation workflow should clearly inform merchants that publicly disclosed information may be viewed and used by competitors.

This warning should be informative without unnecessarily discouraging legitimate participation.

**4. Intelligence Integrity**

Anticipation Intelligence must be interpreted in the context of the information actually available to consumers.

The platform must not present interest expressed in a broadly described concept as equivalent evidence of interest in a fully specified offering.

Merchants who limit disclosure must not be subjected to arbitrary numerical penalties or universal weighting adjustments.

**5. Confidentiality Boundaries**

Information designated private must not appear in public FO pages, search results, sponsored placements, consumer-facing APIs, or other public outputs.

The platform must also avoid giving merchants the impression that information they deliberately publish is protected against copying or competitive use.

### D. First-Release Scope

Merchant-controlled disclosure should be implemented within the existing FO creation and publication workflow.

Do not introduce confidential consumer panels, nondisclosure agreements, private marketplaces, or elaborate access-control systems solely to address this risk.

Any additional disclosure mechanisms should be justified by demonstrated merchant requirements.

### E. CE Assignment

Please review the existing FO data model, creation workflow, public presentation, search indexing, and Signals architecture against this directive.

Identify:

- Existing capabilities that already satisfy these requirements.
- Gaps that unnecessarily expose commercially sensitive merchant information.
- Minimal changes required for first-release compliance.
- Any conflicts between merchant-controlled disclosure and meaningful Anticipation Intelligence.

Present your findings and proposed changes for owner approval before implementation.

### Governing Principle

**Coming Up exists to help merchants understand consumer anticipation—not to require them to surrender commercially valuable information in exchange for that understanding.**