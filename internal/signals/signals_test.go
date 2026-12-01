// Package signals defines anticipation qualification, measurement, lifecycle, and reporting rules.
//
// focodebase/fobackend/internal/signals/signals_test.go
package signals

import (
    "errors"
    "testing"
    "time"
)

func date(s string) time.Time { v,err:=time.Parse("2006-01-02",s);if err!=nil {panic(err)};return v }

func TestQualificationBoundariesAndIndependentWatch(t *testing.T) {
    evidence:=Evidence{Authenticated:true,VerifiedEmail:true,IdentityComplete:true,Authentic:true,BirthDate:date("2008-11-05"),JurisdictionResolved:true,JurisdictionMinimum:18}
    rules:=OfferingRules{Active:true,Enabled:map[Action]bool{Waitlist:true}}
    if err:=Qualify(evidence,rules,Watch,date("2026-11-05"));err!=nil {t.Fatal(err)}
    if !errors.Is(Qualify(evidence,rules,Watch,date("2026-11-04")),ErrQualification) {t.Fatal("birthday boundary bypassed")}
    if !errors.Is(Qualify(evidence,rules,Waitlist,date("2026-11-05")),ErrQualification) {t.Fatal("contact requirement bypassed")}
    evidence.PreferredContact="phone"
    if !errors.Is(Qualify(evidence,rules,Waitlist,date("2026-11-05")),ErrQualification) {t.Fatal("conditional phone bypassed")}
    evidence.ValidPhone=true
    if err:=Qualify(evidence,rules,Waitlist,date("2026-11-05"));err!=nil {t.Fatal(err)}
    if !errors.Is(Qualify(evidence,rules,Beta,date("2026-11-05")),ErrSelection) {t.Fatal("disabled action allowed")}
    evidence.JurisdictionResolved=false
    if !errors.Is(Qualify(evidence,rules,Watch,date("2026-11-05")),ErrJurisdiction) {t.Fatal("unknown jurisdiction defaulted to 18")}
    evidence.JurisdictionResolved=true;evidence.JurisdictionMinimum=19
    if !errors.Is(Qualify(evidence,rules,Watch,date("2026-11-05")),ErrQualification) {t.Fatal("higher majority bypassed")}
    evidence.BirthDate=date("2000-01-01");rules.MinimumAge=30
    if !errors.Is(Qualify(evidence,rules,Watch,date("2026-11-05")),ErrQualification) {t.Fatal("offering minimum bypassed")}
    rules.MinimumAge=10;evidence.JurisdictionMinimum=18;evidence.BirthDate=date("2010-01-01")
    if !errors.Is(Qualify(evidence,rules,Watch,date("2026-11-05")),ErrQualification) {t.Fatal("offering lowered platform minimum")}
    if !CanWithdraw(true,true) || CanWithdraw(true,false) || CanWithdraw(false,true) {t.Fatal("withdrawal ownership boundary")}
}

func TestOwnerUSPolicyAndUnknownJurisdictions(t *testing.T) {
    for state,want:=range map[string]int{"":18,"AL":19,"NE":19,"MS":21,"TX":18,"CA":18} {
        got,err:=USMinimum(state);if err!=nil || got!=want {t.Fatalf("%s: %d %v",state,got,err)}
    }
    for _,state:=range []string{"unknown","tx"} {if _,err:=USMinimum(state);!errors.Is(err,ErrJurisdiction) {t.Fatal("unresolved jurisdiction accepted")}}
}

func TestDistinctConsumersWithdrawalsReplayAndReactivation(t *testing.T) {
    events:=[]Event{}
    add:=func(id,consumer,period string,seq uint64,action Action,transition Transition) {
        events=append(events,Event{ID:id,Consumer:consumer,Offering:"offering",Period:period,Segment:"segment",Sequence:seq,Action:action,Transition:transition,EffectiveAt:date("2026-11-01"),Source:Unknown})
    }
    add("1","a","old",1,Watch,Selected)
    add("2","a","new",2,Waitlist,Selected)
    add("3","a","new",3,Beta,Selected)
    add("4","b","new",1,Watch,Selected)
    events=append(events,events[1]) // duplicate worker delivery, same event
    snapshot,err:=MeasureCurrent(events,"offering","new",date("2026-11-02"))
    if err!=nil || snapshot.Breadth!=2 || snapshot.Actions[Watch]!=1 || snapshot.Actions[Waitlist]!=1 || snapshot.ReturningPriorPeriod!=1 {t.Fatalf("incorrect uniqueness/renewal: %+v %v",snapshot,err)}
    add("5","a","new",4,Waitlist,Withdrawn)
    snapshot,err=MeasureCurrent(events,"offering","new",date("2026-11-02"))
    if err!=nil || snapshot.Breadth!=2 {t.Fatal("partial withdrawal removed consumer")}
    add("6","a","new",5,Beta,Withdrawn) // may be recorded while paused
    snapshot,err=MeasureCurrent(events,"offering","new",date("2026-11-02"))
    if err!=nil || snapshot.Breadth!=1 || snapshot.ReturningPriorPeriod!=0 {t.Fatal("suspended withdrawal not reflected")}
    snapshot,err=MeasureCurrent(events,"offering","third",date("2026-11-02"))
    if err!=nil || snapshot.Breadth!=0 {t.Fatal("historical interest became current demand")}
    changed:=events[0];changed.Action=Beta;events=append(events,changed)
    if _,err=MeasureCurrent(events,"offering","new",date("2026-11-02"));!errors.Is(err,ErrEvent) {t.Fatal("same event ID accepted with different payload")}
}

func TestLifecyclePauseResumePreservesPhaseReactivationResets(t *testing.T) {
    state:=Lifecycle{Status:Active,Phase:Validation,Period:1,Segment:1}
    var err error
    for _,op:=range []Operation{Proceed,Pause,Resume} {state,err=TransitionLifecycle(state,op,false);if err!=nil {t.Fatal(err)}}
    if state.Phase!=Cultivation || state.Period!=1 || state.Segment!=2 {t.Fatal("resume lost phase or period")}
    state,err=TransitionLifecycle(state,Close,false);if err!=nil {t.Fatal(err)}
    if _,err=TransitionLifecycle(state,Reactivate,false);!errors.Is(err,ErrLifecycle) {t.Fatal("different offering reactivated")}
    state,err=TransitionLifecycle(state,Reactivate,true)
    if err!=nil || state.Phase!=Validation || state.Period!=2 || state.Segment!=3 {t.Fatal("reactivation failed to open fresh validation")}
}

func TestReportingUTCAndMerchantCalendar(t *testing.T) {
    start,end,err:=CanonicalWindow(date("2026-11-09"),Cultivation)
    if err!=nil || !start.Equal(date("2026-11-02")) || !end.Equal(date("2026-11-09")) {t.Fatal("canonical Monday boundaries")}
    zone,err:=time.LoadLocation("America/Chicago");if err!=nil {t.Fatal(err)}
    at,err:=time.Parse(time.RFC3339,"2026-11-02T12:00:00Z");if err!=nil {t.Fatal(err)}
    start,end,err=CalendarWindow(at,Validation,zone,time.Sunday)
    // November 1 contains the daylight-saving transition: calendar days are
    // not necessarily 24 hours, so duration subtraction would be incorrect.
    if err!=nil || end.Sub(start)!=25*time.Hour {t.Fatalf("DST calendar incorrect: %v %v",end.Sub(start),err)}
    start,end,err=CalendarWindow(date("2026-11-09"),Cultivation,zone,time.Sunday)
    if err!=nil || start.In(zone).Weekday()!=time.Sunday || end.In(zone).Weekday()!=time.Sunday {t.Fatal("merchant Sunday calendar")}
}

func TestDemographicThresholdsAndComplementarySuppression(t *testing.T) {
    for _,c:=range []struct{respondents int;cells []int;want bool}{
        {19,[]int{10,9},false},{20,[]int{10,10},true},
        {50,[]int{41,9},false},{50,[]int{20,30},true},
        {20,[]int{},false},{20,[]int{21},false},{30,[]int{10,10},false},
    } {if got:=ReleasableBreakdown(c.respondents,c.cells);got!=c.want {t.Fatalf("%+v got %v",c,got)}}
}
