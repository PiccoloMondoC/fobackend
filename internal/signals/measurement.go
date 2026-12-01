// Package signals defines anticipation qualification, measurement, lifecycle, and reporting rules.
//
// focodebase/fobackend/internal/signals/measurement.go
package signals

import (
    "errors"
    "time"
)

type Transition string
const (
    Selected Transition = "selected"
    Withdrawn Transition = "withdrawn"
)

// Event is a qualified, server-accepted transition, not a raw click. Internal
// consumer keys never enter merchant DTOs. Events are ordered by the journal's
// aggregate sequence, not wall-clock timestamps supplied by a browser.
type Event struct {
    ID, Consumer, Offering, Period, Segment string
    Sequence uint64
    Action Action
    Transition Transition
    EffectiveAt time.Time
    Source Source
}

type Source string
const (
    Unknown Source = "unknown"
    Organic Source = "organic"
    Sponsored Source = "sponsored"
    ConsumerShare Source = "consumer_share"
)

func ValidSource(s Source) bool { return s==Unknown || s==Organic || s==Sponsored || s==ConsumerShare }

// Snapshot is internal measurement output, without consumer identities. Action
// memberships overlap: their sum is never used as the distinct audience count.
type Snapshot struct {
    Breadth int
    Actions map[Action]int
    ReturningPriorPeriod int
    Sources map[Source]int
}

var ErrEvent = errors.New("invalid or inconsistent Signal event history")

// MeasureCurrent replays one FO's accepted history in sequence. A new period
// starts empty. Prior-period participation identifies aggregate returns only;
// it never restores historical interest as current demand. Withdrawals recorded
// during suspension still affect the first resumed snapshot.
func MeasureCurrent(events []Event, offering, period string, cutoff time.Time) (Snapshot,error) {
    out:=Snapshot{Actions:map[Action]int{},Sources:map[Source]int{}}
    active:=map[string]map[Action]bool{}
    prior:=map[string]bool{}
    sources:=map[string]Source{}
    seen:=map[string]Event{}
    sequences:=map[string]uint64{}
    for _,e:=range events {
        if e.Offering!=offering { continue }
        if e.ID=="" || e.Consumer=="" || e.Period=="" || e.Segment=="" || e.Sequence==0 || e.EffectiveAt.IsZero() || !KnownAction(e.Action) || !ValidSource(e.Source) || (e.Transition!=Selected && e.Transition!=Withdrawn) { return Snapshot{},ErrEvent }
        if previous,ok:=seen[e.ID];ok {
            if previous!=e { return Snapshot{},ErrEvent }; continue
        }
        seen[e.ID]=e
        if e.Sequence<=sequences[e.Consumer] { return Snapshot{},ErrEvent }
        sequences[e.Consumer]=e.Sequence
        if !e.EffectiveAt.Before(cutoff) { continue }
        if e.Period!=period { if e.Transition==Selected {prior[e.Consumer]=true};continue }
        if active[e.Consumer]==nil {active[e.Consumer]=map[Action]bool{}}
        if e.Transition==Selected {
            active[e.Consumer][e.Action]=true
            if _,ok:=sources[e.Consumer];!ok {sources[e.Consumer]=e.Source}
        } else { delete(active[e.Consumer],e.Action) }
    }
    for consumer,actions:=range active {
        if len(actions)==0 {continue}
        out.Breadth++
        if prior[consumer] {out.ReturningPriorPeriod++}
        out.Sources[sources[consumer]]++
        for action:=range actions {out.Actions[action]++}
    }
    return out,nil
}
