// Package signals defines anticipation qualification, measurement, lifecycle, and reporting rules.
//
// focodebase/fobackend/internal/signals/lifecycle.go
package signals

import "errors"

type Status string
const (
    Active Status = "active"
    Paused Status = "paused"
    Closed Status = "closed"
)
type Phase string
const (
    Validation Phase = "validation"
    Cultivation Phase = "cultivation"
)
type Operation string
const (
    Proceed Operation = "proceed"
    Pause Operation = "pause"
    Resume Operation = "resume"
    Close Operation = "close"
    Reactivate Operation = "reactivate"
)
type Lifecycle struct { Status Status; Phase Phase; Period uint64; Segment uint64 }
var ErrLifecycle = errors.New("invalid offering lifecycle transition")

// TransitionLifecycle returns a new state. The application must persist it and
// its actor/time/before/after audit record atomically under the FO row lock.
func TransitionLifecycle(before Lifecycle, operation Operation, sameOffering bool) (Lifecycle,error) {
    if before.Period==0 || before.Segment==0 || (before.Phase!=Validation && before.Phase!=Cultivation) {return Lifecycle{},ErrLifecycle}
    after:=before
    switch operation {
    case Proceed:
        if before.Status!=Active || before.Phase!=Validation {return Lifecycle{},ErrLifecycle}
        after.Phase=Cultivation
    case Pause:
        if before.Status!=Active {return Lifecycle{},ErrLifecycle};after.Status=Paused
    case Resume:
        if before.Status!=Paused {return Lifecycle{},ErrLifecycle};after.Status=Active;after.Segment++
    case Close:
        if before.Status!=Active && before.Status!=Paused {return Lifecycle{},ErrLifecycle};after.Status=Closed
    case Reactivate:
        if before.Status!=Closed || !sameOffering {return Lifecycle{},ErrLifecycle}
        after.Status=Active;after.Phase=Validation;after.Period++;after.Segment++
    default: return Lifecycle{},ErrLifecycle
    }
    return after,nil
}
