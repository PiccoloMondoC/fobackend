The following findings arose from my manual testing. I have included proposals for addressing them and expanding certain capabilities.

These proposals are intended to inform your product design. As CE, you are responsible for leading the design process, identifying gaps or inconsistencies in my proposals, and developing final specifications for my review and agreement before implementation.

1) Merchant Center navigation

Merchant Center is missing from the account dropdown. The footer still correctly shows Merchant Center.

I propose restoring the dropdown entry for authorized merchant accounts and verifying that both links open Merchant Center.

2) Watch state

An offering I’m already watching still asks me to Watch. The offering appears in myRadar, but Home and the offering detail page still show Watch on myRadar.

I propose that both pages show Watching for my account, including after a refresh. Removing the Watch in myRadar should restore Watch on myRadar on both pages.

3) myRadar interface

myRadar needs a usable offering view. It currently shows a bare title link and a Remove Watch button.

Consumers should be able to identify and open each offering, see their saved actions, and change or withdraw them.

We need to get both the visual redesign and the workflows right. I look forward to your proposed design.

4) Misplaced myRadar functionality

The myRadar card belongs on the myRadar page. I propose moving the card marked in the screenshot to myRadar while retaining pricing information, availability, and Watch count on the offering detail page.

On public offering cards, both on Home and the offering detail page, I propose displaying View ways to take part immediately above Watch on myRadar when the merchant has enabled additional actions.

The link would show all enabled choices, with selection governed by the merchant’s terms and configured limits.

The consumer's saved offerings, engagement records, and management controls belong on the myRadar page.

5) Pricing information — proposed expansion

The current Estimated Price section does not accommodate the full range of offering pricing arrangements. It also indicates that saving the new fields will come in a later update.

I propose renaming the section Pricing information and expanding the available choices as follows.

Available to all merchants:
- Estimated price: An amount and currency.
- Price not yet available: Pricing is undecided or undisclosed.
- Free to join: The offering provides free registration or membership, such as joining a website or online platform.
- Free: The offering is a product or service provided at no charge, without requiring registration or membership.
- Not applicable: The offering has no applicable price.
- Varied: The offering includes products or services with different prices, determined by the merchant.
- Starting at: The offering has a minimum price, with higher prices depending on the product, service, or selected options. Requires an amount and currency.
- Bidding: The offering's price is determined through a competitive bidding process, subject to the merchant's terms.
- Custom: The merchant defines a pricing arrangement not adequately represented by the predefined choices.
Available only for Sagrenti's own offerings:
- Free to engage. Express your interest in upcoming products and services at no cost.
- Free priority-access QR tokens. Receive QR tokens that provide priority access to acquire products and services you've expressed interest in, subject to merchant terms.
- Merchant-set prices. Each merchant independently determines the prices of their upcoming products and services.
5.1) Multiple pricing selections

I propose allowing multiple compatible pricing selections for an offering.

For example, Sagrenti's consumer offering may include:
- Free to join
- Free to engage
- Free priority-access QR tokens
- Merchant-set prices
Sagrenti's merchant offering, on the other hand, may combine an Activation price with Bidding:

Starting at $X + Bidding

These examples illustrate why restricting an offering to a single pricing choice may be inadequate.

I would appreciate your proposed approach to supporting compatible combinations while preventing contradictory selections.

5.2) Custom pricing

I propose allowing merchants to describe pricing arrangements that the predefined choices do not adequately cover.

Examples include:
- Pricing based on volume.
- Free membership; premium services starting at $10 per month.
- QR token provides an opportunity to request a quote.
Custom pricing would remain subject to the platform's terms, particularly the QR-token-mediated acquisition model. It should not provide a means for merchants to direct consumers to external websites, exchange contact information, or solicit direct contact.

5.3) Custom pricing security and content moderation

My principal concerns regarding Custom pricing are code injection and potential circumvention of the platform's terms.

Possible safeguards include:
- Plain-text input with a reasonable character limit.
- Server-side validation.
- Protection against SQL injection and cross-site scripting (XSS).
- Parameterized database queries and safe text rendering.
- Restrictions on executable markup, scripts, external links, and contact information.
- Automated content moderation to identify attempts to circumvent the platform's terms.
- Human review reserved for exceptional cases.
These are proposed safeguards rather than a prescribed technical implementation.

Please assess the risks and propose an appropriate security and moderation design that minimizes the need for manual intervention.

5.4) General pricing design considerations

In developing the pricing specification, I propose that we consider the following:
- Renaming the section Pricing information.
- Restricting pricing choices according to merchant eligibility.
- Supporting multiple compatible pricing selections.
- Preserving each selected statement as individually identifiable information.
- Supporting meaningful combinations such as Starting at $X + Bidding.
- Persisting and displaying the selected pricing information on the public offering.
- Avoiding the presentation of distinct statements as a single paragraph.
- Preventing contradictory pricing selections.
- Accommodating offerings for which no monetary amount applies.
One important distinction is that pricing describes the offering itself, not consumer engagement actions.

6) Offering Q&A — proposed separate capability

Our pricing discussions have also highlighted the potential value of an Offering Q&A capability through which consumers can post questions about an offering and merchants can publish answers.

I propose the following governing principles:
- Questions and answers are publicly visible on the offering detail page.
- Consumers can ask questions about pricing, features, availability, and other aspects of the offering.
- Merchants can respond publicly.
- No private messaging or exchange of contact information.
- Questions and answers are subject to content moderation.
- Asking or answering a question does not constitute a qualified Signal.
- The capability preserves the QR-token-mediated acquisition model.
I propose treating Offering Q&A as a separate capability requiring its own design and specification, without delaying the current corrections.

7) Availability and presentation of engagement actions

The card currently displays the following message:

“Other enabled engagement actions will appear here when participation is released.”

I am not sure what is meant by “when participation is released.”

This offering already has merchant-enabled engagement actions besides Watch. I expect all enabled actions to be available for consumer selection, subject to the merchant's terms and configured limits.

I raised a concern about giving Watch undue prominence over other potentially more meaningful expressions of consumer anticipation. I agree with your proposed approach:
- View ways to take part appears immediately above Watch on myRadar when the merchant has enabled additional actions.
- The link opens the full set of enabled choices.
- Watch on myRadar remains the last button on the card.
- Four additional actions may serve as a design expectation, rather than a hard limit.
Beyond the presentation, I expect a coherent engagement workflow that allows consumers to discover, select, review, change, and withdraw their engagement choices, with consistent state across the platform.

Relationship between engagement actions and myRadar

Regardless of which engagement action a consumer selects, the offering will automatically appear in myRadar.

myRadar is the consumer's private space to persist, view, and manage their interests. It is not exclusively a collection of watched offerings.

Watch is no longer automatic. It is an independent engagement action that consumers explicitly select, just like any other available action.

Consequently, selecting Waitlist, Preorder Intent, or any other enabled engagement action must persist the offering in myRadar without automatically registering a Watch.

The engineering design should clearly distinguish between persisting an offering in myRadar and recording the consumer's selected engagement actions.

Persistence in myRadar does not constitute a Watch.

8) Merchant Build Decisions

I see no evidence that merchants can record their Build Decisions.

I agree that merchants should be able to record Proceed, Do not Proceed, or Pause and Revisit, and review their decision history.

However, recording a decision is only one part of the capability. I expect the decision to have meaningful consequences for the offering's lifecycle, discovery, consumer engagement, Signal collection, and reporting.

I would appreciate clarification on the current implementation status and your proposed design for integrating Build Decisions into the merchant experience. If the workflow already exists, please provide the steps required to access and test it.

9) Merchant reporting and Anticipation Intelligence

I do not yet see evidence of reports, analysis, or Anticipation Intelligence being made available to merchants.

I agree with your proposal to present the number of distinct consumers engaged, their engagement choices, and changes in activity over time.

However, our objective extends beyond reporting engagement statistics. I expect the merchant experience to reflect the broader Anticipation Intelligence framework we have discussed, including Breadth, Depth, Momentum, Progression, Persistence, and Context.

The presentation should help merchants understand what the accumulated evidence means for their offering and support informed Build Decisions, without the platform making those decisions for them.

I would appreciate a coherent design showing how Signal collection, qualification, measurement, analysis, and presentation work together to deliver this capability.

10) Offering milestones and merchant alerts

I agree with your proposal to track Build Decisions, planned launch dates, changes to those dates, and actual launch dates in the offering's history.

I also agree that merchants should receive alerts when important milestones require attention, while retaining responsibility for confirming the offering's status.

My expectation is that milestone monitoring will form an integral part of the offering lifecycle and Anticipation Intelligence framework, rather than operate as an isolated notification feature.

The platform should maintain sufficient awareness of the offering's lifecycle to preserve the relevant context when analyzing Signals and generating reports.

I would appreciate your proposed design for integrating milestone monitoring, merchant alerts, decision history, and Anticipation Intelligence.

11) myRadar and overall visual coherence

There is a stray Explore the website link leading to the Home page. I am not sure what purpose it serves.

Furthermore, myRadar currently presents offerings as bare bullet points, with a Remove Watch button that is more prominent than the offering itself.

This falls considerably short of my expectations.

I agree with your proposal to develop a well-designed portrait offering card for Home and Search and carry a consistent visual language into myRadar.

However, my concern extends beyond individual offering cards. The platform needs a coherent visual identity across its pages, including Home, Search Results, Offering Detail, myRadar, and Merchant Center.

I expect:
- Thoughtful page composition and visual hierarchy.
- Consistent typography, spacing, colors, and interactive controls.
- Clear prominence for offerings and their relevant information.
- Intuitive engagement and management workflows.
- Responsive designs that work equally well on desktop and mobile.
- Elimination of unnecessary links, redundant information, and misplaced functionality.
myRadar, in particular, should be a thoughtfully designed private consumer workspace that gives prominence to the offerings consumers are interested in, their selected engagement actions, and the progress of those offerings. Its design should accommodate all engagement actions, not merely Watch.

I agree that we should review the proposed desktop and mobile designs before implementation.

What I would like to see is a coherent engineering design complemented by an equally coherent visual design, with the individual capabilities functioning and presenting themselves as parts of one integrated platform.

Next steps

Please review these findings and proposals, identify any gaps, risks, or design inconsistencies, and present your proposed solutions.

As CE, I expect you to lead the product design and develop the final specifications for my review and agreement.

Once we have agreed on the specifications and implementation proceeds, please provide the corresponding verification tests and commands for execution in my configured environment.

