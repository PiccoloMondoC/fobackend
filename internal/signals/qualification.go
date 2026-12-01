// Package signals separates qualification and measurement from collection and
// merchant presentation. It has no dependencies on billing or acquisition.
//
// focodebase/fobackend/internal/signals/qualification.go
package signals

import (
    "errors"
    "time"
)

type Action string

// Existing database codes remain stable; display names belong to the catalog.
const (
    Watch Action = "watch"
    Waitlist Action = "waitlist"
    EarlyAccess Action = "early_access_request"
    Beta Action = "beta"
    Reservation Action = "reservation_interest"
    Preorder Action = "preorder_intent"
    Application Action = "application_intent"
    Booking Action = "booking_intent"
    Enrollment Action = "enrollment_intent"
    Purchase Action = "purchase_intent"
    SignUp Action = "signup_intent"
    Subscription Action = "subscription_intent"
)

func KnownAction(a Action) bool {
    switch a {
    case Watch, Waitlist, EarlyAccess, Beta, Reservation, Preorder,
         Application, Booking, Enrollment, Purchase, SignUp, Subscription:
        return true
    }
    return false
}

var (
    ErrQualification = errors.New("consumer participation requirements not met")
    ErrJurisdiction = errors.New("applicable jurisdictional age requirement is unresolved")
    ErrSelection = errors.New("selection is not permitted")
)

// Evidence is supplied by trusted server reads, never accepted as claims in a
// consumer request. JurisdictionResolved is false until the platform establishes
// the applicable age rule; a blank declaration resolves to 18 under platform policy.
type Evidence struct {
    Authenticated, VerifiedEmail, IdentityComplete, Authentic bool
    BirthDate time.Time
    JurisdictionResolved bool
    JurisdictionMinimum int
    PreferredContact string
    ValidPhone bool
}

type OfferingRules struct {
    Active bool
    MinimumAge int
    Enabled map[Action]bool
}

// Age is completed age at the jurisdiction-local civil date supplied in at.
// BirthDate is a civil date, not a timestamp to shift between time zones.
// For a February 29 birth,
// this initial rule uses March 1 in non-leap years. Jurisdictions requiring
// another convention need an approved resolver before their workflow is released.
func Age(birth, at time.Time) int {
    years := at.Year()-birth.Year()
    if at.Month()<birth.Month() || (at.Month()==birth.Month() && at.Day()<birth.Day()) { years-- }
    return years
}

func Qualify(e Evidence, r OfferingRules, action Action, at time.Time) error {
    if !KnownAction(action) || !r.Active || (action!=Watch && !r.Enabled[action]) { return ErrSelection }
    if !e.Authenticated || !e.VerifiedEmail || !e.IdentityComplete || !e.Authentic || e.BirthDate.IsZero() || at.IsZero() || e.BirthDate.After(at) { return ErrQualification }
    if !e.JurisdictionResolved || e.JurisdictionMinimum<18 { return ErrJurisdiction }
    minimum:=e.JurisdictionMinimum
    if r.MinimumAge>minimum { minimum=r.MinimumAge }
    if Age(e.BirthDate,at)<minimum { return ErrQualification }
    if action!=Watch && (e.PreferredContact!="email" && e.PreferredContact!="phone" || e.PreferredContact=="phone" && !e.ValidPhone) { return ErrQualification }
    return nil
}

// Withdrawal is a participation/consent operation, not a newly qualified Signal.
// It must not depend on FO availability, current profile completeness, or age.
func CanWithdraw(authenticated, ownsParticipation bool) bool { return authenticated && ownsParticipation }

// USMinimum implements the owner's approved US rules. It deliberately requires
// a recognized subdivision when a state is supplied. Blank uses the
// platform default. Other countries require an approved policy resolver.
func USMinimum(state string) (int,error) {
    switch state {
    case "": return 18,nil
    case "AL","NE": return 19,nil
    case "MS": return 21,nil
    case "AK","AZ","AR","CA","CO","CT","DE","DC","FL","GA","HI","ID","IL","IN","IA","KS","KY","LA","ME","MD","MA","MI","MN","MO","MT","NV","NH","NJ","NM","NY","NC","ND","OH","OK","OR","PA","RI","SC","SD","TN","TX","UT","VT","VA","WA","WV","WI","WY": return 18,nil
    }
    return 0,ErrJurisdiction
}
